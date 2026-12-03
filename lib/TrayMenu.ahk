#Requires AutoHotkey v2.0

class TrayMenuController {
    static NOTIFY_ICON := 0x0404 ; AutoHotkey's tray icon ID and callback message.

    __New(app) {
        this.App := app
        this.PunctuationKey := ""
        this.PunctuationMenu := ""
        this.About := AboutDialog()
        this.LastLeftClick := 0
        this.TrayMessageCallback := ObjBindMethod(this, "OnTrayMessage")
        this.ShowMenuCallback := ObjBindMethod(this, "ShowMenu")
        this.RefreshIconTipCallback := ObjBindMethod(this, "RefreshIconTip")
        this.RegisterIconCallback := ObjBindMethod(this, "EnsureIcon")
        this.TaskbarCreatedCallback := ObjBindMethod(this, "OnTaskbarCreated")
        this.TaskbarCreated := 0
        this.RegistrationDeadline := 0
    }

    Start() {
        OnMessage(TrayMenuController.NOTIFY_ICON, this.TrayMessageCallback)
        A_IconTip := this.FormatIconTip(this.App.ResolveMenuPolicy({window: Map(), waiting: false}))
        if !A_IsCompiled && FileExist(A_ScriptDir "\" AppInfo.IconFile)
            TraySetIcon(A_ScriptDir "\" AppInfo.IconFile)
        this.TaskbarCreated := DllCall("user32\RegisterWindowMessageW", "WStr", "TaskbarCreated", "UInt")
        if this.TaskbarCreated {
            OnMessage(this.TaskbarCreated, this.TaskbarCreatedCallback)
            ; Explorer may be running at a lower integrity level than the login task.
            if A_IsAdmin
                DllCall("user32\ChangeWindowMessageFilterEx", "Ptr", A_ScriptHwnd, "UInt", this.TaskbarCreated,
                    "UInt", 1, "Ptr", 0, "Int") ; MSGFLT_ALLOW
        }
        this.OnTaskbarCreated()
    }

    OnTaskbarCreated(*) {
        this.RegistrationDeadline := TickCount64() + 30000
        SetTimer(this.RegisterIconCallback, -1)
    }

    EnsureIcon() {
        if this.IsIconRegistered()
            return
        A_IconHidden := true
        A_IconHidden := false
        if this.IsIconRegistered()
            return
        if TickCount64() < this.RegistrationDeadline
            SetTimer(this.RegisterIconCallback, -2000)
        else
            this.App.Logger.Warn("Windows notification area did not accept the tray icon")
    }

    IsIconRegistered() {
        ; NIM_MODIFY verifies the registration even when Windows puts the icon in overflow.
        ; Reapply the same NIF_MESSAGE callback without changing its visibility or position.
        data := Buffer(A_PtrSize = 8 ? 976 : 956, 0) ; NOTIFYICONDATAW
        message := TrayMenuController.NOTIFY_ICON
        NumPut("UInt", data.Size, data)
        NumPut("Ptr", A_ScriptHwnd, "UInt", message, "UInt", 1, "UInt", message, data, A_PtrSize)
        return !!DllCall("shell32\Shell_NotifyIconW", "UInt", 1, "Ptr", data, "Int")
    }

    Build(context) {
        window := context.window
        exe := WindowIdentity.AppSelectorFor(window)
        appName := WindowIdentity.AppLabel(window)
        tray := A_TrayMenu
        tray.Delete()
        tray.Add("自动切换（全局）", ObjBindMethod(this.App, "ToggleEnabled"))
        if this.App.Config.Enabled
            tray.Check("自动切换（全局）")
        tray.Add("自动记忆（全局）", ObjBindMethod(this.App, "ToggleAutoMemory"))
        if this.App.Config.AutoMemory
            tray.Check("自动记忆（全局）")
        tray.Add("开机自启动", ObjBindMethod(this.App, "ToggleStartup"))
        if this.App.Startup.IsEnabled()
            tray.Check("开机自启动")
        adminLabel := "始终以管理员身份运行" (A_IsAdmin ? "（当前已提权）" : "")
        tray.Add(adminLabel, ObjBindMethod(this.App, "ToggleRunAsAdmin"))
        if this.App.Config.RunAsAdmin
            tray.Check(adminLabel)
        tray.Add()
        if window.Count {
            state := context.actual
            status := "当前：" appName " · " this.ShortState(state)
                . (context.cached ? "（最近检测）" : "")
            this.AddStatus(tray, status)
            entry := this.FormatTarget(context.desired, context.rule)
            hold := context.forceTarget.Count ? this.FormatTarget(context.forceTarget, context.rule) : ""
            if hold != "" && hold == entry
                this.AddStatus(tray, "切入并保持：" entry)
            else {
                this.AddStatus(tray, "切入时：" entry)
                if hold != ""
                    this.AddStatus(tray, "强制目标：" hold)
            }
            this.AddStatus(tray, "当前应用：" this.FormatPolicy(context))
        } else {
            this.AddStatus(tray, context.waiting ? "当前窗口：正在等待就绪" : "当前窗口：无可管理窗口")
        }
        defaultState := this.App.Config.GetNamedState(this.App.Config.DefaultState)
        defaultStatus := "全局默认："
        if defaultState.Count
            defaultStatus .= this.ShortState(defaultState)
        else
            defaultStatus .= "未配置"
        defaultStatus := StrReplace(defaultStatus, "&", "&&")
        tray.Add(defaultStatus, (*) => 0)
        tray.Disable(defaultStatus)
        tray.Add()
        defaultMenu := Menu()
        this.AddInputChoices(defaultMenu, this.App.Config.DefaultState, ObjBindMethod(this.App, "SetDefaultState"))
        tray.Add("全局默认输入法", defaultMenu)
        stateMenu := Menu()
        if window.Count {
            appRule := this.App.MatchInheritedRule(window)
            windowRule := this.App.Config.GetWindowRule(window)
            follow := appRule.Count ? "跟随应用规则" : "全局默认（无用户规则）"
            stateMenu.Add(follow, ObjBindMethod(this.App, "UseInheritedWindowRule", window))
            if !windowRule.Count
                stateMenu.Check(follow)
            selected := MapGet(windowRule, "stateName", "")
            setRule := ObjBindMethod(this.App, "SetCurrentState", window)
            windowScoped := MapGet(window, "mode", "app") = "window"
            if appRule.Count || selected = "@global" {
                globalOverride := windowScoped ? "使用全局默认（当前窗口）" : "使用全局默认（当前应用）"
                stateMenu.Add(globalOverride, ObjBindMethod(setRule, "Call", "@global"))
                if selected = "@global"
                    stateMenu.Check(globalOverride)
            }
            stateMenu.Add()
            this.AddInputChoices(stateMenu, selected, setRule)
            scope := windowScoped ? "当前窗口默认输入法" : "当前应用默认输入法"
            tray.Add(scope, stateMenu)
        } else {
            this.AddStatus(tray, "当前窗口默认输入法")
        }
        appLabel := exe = "" ? "当前应用输入法设置" : "当前应用输入法设置（" StrReplace(appName, "&", "&&") "）"
        if exe = "" {
            tray.Add(appLabel, (*) => 0)
            tray.Disable(appLabel)
        } else {
            tray.Add(appLabel, this.BuildAppInputMenu(context, exe))
        }
        punctuationKey := exe "|" this.App.Config.PunctuationRevision
        if punctuationKey != this.PunctuationKey {
            this.PunctuationMenu := this.BuildPunctuationMenu(window)
            this.PunctuationKey := punctuationKey
        }
        tray.Add("中文符号转英文", this.PunctuationMenu)
        tray.Add()
        memoryMenu := Menu()
        memoryMenu.Add("打开状态文件", ObjBindMethod(this, "OpenState"))
        memoryMenu.Add()
        memoryMenu.Add("清除当前窗口的自动记忆", ObjBindMethod(this.App, "ClearCurrentRecord", window))
        memoryMenu.Add("清除失效记忆…", ObjBindMethod(this.App.Cleanup, "Show", "memory"))
        memoryMenu.Add("清除所有自动记忆…", ObjBindMethod(this.App, "ClearAllRecords"))
        if !context.hasMemory
            memoryMenu.Disable("清除当前窗口的自动记忆")
        tray.Add("记忆管理", memoryMenu)
        tray.Add("打开配置文件", ObjBindMethod(this, "OpenConfig"))
        tray.Add("清除失效配置…", ObjBindMethod(this.App.Cleanup, "Show", "config"))
        tray.Add("重新加载", ObjBindMethod(this.App, "ReloadConfiguration"))
        tray.Add()
        tray.Add("关于 " AppInfo.Name, ObjBindMethod(this, "ShowAbout"))
        tray.Add("退出", ObjBindMethod(this, "ExitApplication"))
    }

    AddStatus(targetMenu, label) {
        label := StrReplace(label, "&", "&&")
        targetMenu.Add(label, (*) => 0)
        targetMenu.Disable(label)
    }

    AddInputChoices(targetMenu, selected, callback) {
        languages := Map()
        for stateName, state in this.App.Config.NamedStates {
            profileId := StrLower(MapGet(state, "profile", "unknown"))
            langId := InputProfiles.LanguageId(profileId)
            if !languages.Has(langId)
                languages[langId] := Map()
            profiles := languages[langId]
            if !profiles.Has(profileId)
                profiles[profileId] := []
            profiles[profileId].Push(state)
        }
        if !languages.Count {
            targetMenu.Add("未找到可用输入法", (*) => 0)
            targetMenu.Disable("未找到可用输入法")
            return
        }
        position := DllCall("user32\GetMenuItemCount", "Ptr", targetMenu.Handle, "Int")
        firstLanguage := true
        for langId, profiles in languages {
            if !firstLanguage {
                targetMenu.Add()
                position += 1
            }
            firstLanguage := false
            heading := InputProfiles.LanguageDisplayName(langId)
            if (heading = "")
                heading := langId ? "语言 " Hex(langId, 4) : "其他输入法"
            targetMenu.Insert("", StrReplace(heading, "&", "&&"), (*) => 0)
            targetMenu.Disable(++position "&")
            for profileId, states in profiles
                this.AddInputSourceChoice(targetMenu, profileId, states, selected, callback, ++position)
        }
    }

    AddInputSourceChoice(targetMenu, profileId, states, selected, callback, position) {
        label := StrReplace(this.App.Profiles.DisplayName(profileId), "&", "&&")
        first := states[1]
        if (states.Length = 1 && ImeMode.ModeLabel(profileId, first["imeOpen"]) = "") {
            targetMenu.Insert("", label, ObjBindMethod(callback, "Call", first["name"]))
            if (first["name"] = selected)
                targetMenu.Check(position "&")
            return
        }
        modes := Menu()
        usedModeLabels := Map()
        checked := false
        for open in ["1", "0", "preserve"] {
            for state in states {
                name := state["name"]
                mode := ImeMode.ModeLabel(profileId, state["imeOpen"])
                if (open = "preserve" ? mode != "" : state["imeOpen"] != open)
                    continue
                modeLabel := mode != "" ? mode : "仅切换输入法"
                if ImeMode.NeedsDetailedMode(state)
                    modeLabel .= " · " (state["description"] != "" ? state["description"] : name)
                modeLabel := TrayMenuController.UniqueLabel(modeLabel, name, usedModeLabels)
                modes.Add(modeLabel, ObjBindMethod(callback, "Call", name))
                if (name = selected) {
                    modes.Check(modeLabel)
                    checked := true
                }
            }
        }
        targetMenu.Insert("", label, modes)
        if checked
            targetMenu.Check(position "&")
    }

    static UniqueLabel(label, key, used) {
        label := StrReplace(label, "&", "&&")
        if used.Has(label)
            label .= " · " SubStr(Fnv1a32(key), 1, 6)
        used[label] := true
        return label
    }

    BuildAppInputMenu(context, exe) {
        window := context.window
        settings := Menu()
        settings.Add("自动记忆", this.BuildInputOverrideMenu(exe, "autoMemory"))
        settings.Add("自动切换", this.BuildInputOverrideMenu(exe, "autoSwitch"))
        forceLabel := "强制保持目标输入法"
        settings.Add(forceLabel, ObjBindMethod(this.App, "ToggleAppForce", exe))
        if context.forced {
            settings.Check(forceLabel)
            label := context.forceTarget.Count ? "强制目标：" this.FormatTarget(context.forceTarget, context.rule)
                : !context.switching ? "强制保持暂停（自动切换已关闭）"
                : !HasKnownProfile(context.desired) ? "强制保持暂无可用目标" : "强制保持待生效"
            this.AddStatus(settings, label)
        }
        if WindowIdentity.CanIsolateInstallation(window) {
            settings.Add()
            label := "为此安装位置单独保存"
            isolated := MapGet(window, "appId", "") != ""
            settings.Add(label, ObjBindMethod(this.App, "SetAppPathIsolation", window, !isolated))
            if isolated
                settings.Check(label)
            this.AddStatus(settings, window["path"])
        }
        return settings
    }

    BuildInputOverrideMenu(exe, option) {
        submenu := Menu()
        selected := this.App.Config.GetAppInputOption(exe, option)
        inherited := this.App.Config.GetInheritedAppInputOption(exe, option)
        for mode, label in Map("inherit", this.InheritedOptionLabel(exe, inherited), "1", "开启", "0", "关闭") {
            submenu.Add(label, ObjBindMethod(this.App, "SetAppInputOption", exe, option, mode))
            if selected = mode
                submenu.Check(label)
        }
        return submenu
    }

    BuildPunctuationMenu(window) {
        config := this.App.Config
        symbols := Menu()
        symbols.Add("启用转换（全局）", ObjBindMethod(this, "TogglePunctuation"))
        if config.PunctuationEnabled
            symbols.Check("启用转换（全局）")
        symbols.Add()
        for group, groupLabel in Map("common", "常用标点", "pairs", "括号与引号", "other", "其他符号") {
            category := Menu()
            for rule in PunctuationCatalog.Rules {
                if (rule["group"] != group)
                    continue
                id := rule["id"]
                if (rule["close"] = "") {
                    category.Add(rule["label"], ObjBindMethod(this, "TogglePunctuationOption", id, false))
                    if config.PunctuationConvert[id]
                        category.Check(rule["label"])
                } else {
                    pairMenu := Menu()
                    pairMenu.Add("转换为英文", ObjBindMethod(this, "TogglePunctuationOption", id, false))
                    if config.PunctuationConvert[id]
                        pairMenu.Check("转换为英文")
                    pairMenu.Add("自动补齐（全局）", ObjBindMethod(this, "TogglePunctuationOption", id, true))
                    if config.PunctuationPairs[id]
                        pairMenu.Check("自动补齐（全局）")
                    if !config.PunctuationEnabled || !config.PunctuationConvert[id]
                        this.AddStatus(pairMenu, "生效需开启全局转换和此符号")
                    category.Add(rule["label"], pairMenu)
                    if config.PunctuationConvert[id]
                        category.Check(rule["label"])
                }
            }
            symbols.Add(groupLabel, category)
        }
        symbols.Add()
        exe := WindowIdentity.AppSelectorFor(window)
        appLabel := "当前应用符号设置" (exe != "" ? "（" StrReplace(WindowIdentity.AppLabel(window), "&", "&&") "）" : "")
        if (exe = "") {
            symbols.Add(appLabel, (*) => 0)
            symbols.Disable(appLabel)
        } else {
            appMenu := Menu()
            inheritLabel := config.BaseAppSelector(exe) != exe ? "全部继承设置" : "全部跟随全局"
            appMenu.Add(inheritLabel, ObjBindMethod(this, "ClearAppPunctuationOptions", exe))
            if !config.PunctuationApps.Has(StrLower(exe))
                appMenu.Check(inheritLabel)
            appMenu.Add()
            appMenu.Add("转换开关", this.BuildAppPunctuationOptionMenu(exe, "", false))
            appConversion := Menu()
            for group, groupLabel in Map("common", "常用标点", "pairs", "括号与引号", "other", "其他符号") {
                category := Menu()
                for rule in PunctuationCatalog.Rules {
                    if (rule["group"] != group)
                        continue
                    category.Add(rule["label"], this.BuildAppPunctuationOptionMenu(exe, rule["id"], false))
                    if config.ResolvePunctuationOption(exe, rule["id"])
                        category.Check(rule["label"])
                }
                appConversion.Add(groupLabel, category)
            }
            appMenu.Add("符号转换", appConversion)
            appPairs := Menu()
            for rule in PunctuationCatalog.Rules {
                if (rule["close"] = "")
                    continue
                id := rule["id"]
                pairLabel := rule["label"] (config.ShouldConvertPunctuation(exe, id) ? "" : "（转换关闭）")
                appPairs.Add(pairLabel, this.BuildAppPunctuationOptionMenu(exe, id, true))
                if config.ShouldPairPunctuation(exe, id)
                    appPairs.Check(pairLabel)
            }
            appMenu.Add("自动补齐", appPairs)
            symbols.Add(appLabel, appMenu)
        }
        return symbols
    }

    BuildAppPunctuationOptionMenu(exe, id, pair) {
        config := this.App.Config
        override := config.GetAppPunctuationOption(exe, id, pair)
        inheritLabel := this.InheritedOptionLabel(exe, config.GetInheritedPunctuationOption(exe, id, pair))
        options := Menu()
        options.Add(inheritLabel, ObjBindMethod(this, "SetAppPunctuationOption", exe, id, pair, "inherit"))
        options.Add("开启", ObjBindMethod(this, "SetAppPunctuationOption", exe, id, pair, "1"))
        options.Add("关闭", ObjBindMethod(this, "SetAppPunctuationOption", exe, id, pair, "0"))
        options.Check(override = "inherit" ? inheritLabel : override ? "开启" : "关闭")
        return options
    }

    InheritedOptionLabel(exe, enabled) {
        return (this.App.Config.BaseAppSelector(exe) != exe ? "继承设置" : "跟随全局") "（" (enabled ? "开启" : "关闭") "）"
    }

    TogglePunctuation(*) {
        this.UpdatePunctuation(ObjBindMethod(this.App.Config, "SetPunctuationEnabled",
            !this.App.Config.PunctuationEnabled))
    }

    TogglePunctuationOption(id, pair, *) {
        options := pair ? this.App.Config.PunctuationPairs : this.App.Config.PunctuationConvert
        this.UpdatePunctuation(ObjBindMethod(this.App.Config, "SetPunctuationOption", id, pair, !options[id]))
    }

    SetAppPunctuationOption(exe, id, pair, mode, *) {
        this.UpdatePunctuation(ObjBindMethod(this.App.Config, "SetAppPunctuationOption", exe, id, pair, mode))
    }

    ClearAppPunctuationOptions(exe, *) {
        this.UpdatePunctuation(ObjBindMethod(this.App.Config, "ClearAppPunctuationOptions", exe))
    }

    UpdatePunctuation(update) {
        try update()
        catch Error as failure {
            this.App.ReportSettingsError(failure)
            return
        }
        this.App.Punctuation.RefreshBindings()
    }

    SourceLabel(source, rule) {
        if source = "learned"
            return "自动记忆"
        if source = "rule" {
            if MapGet(rule, "stateName", "") = "@global"
                return "规则跟随全局"
            return MapGet(rule, "scope", "") = "window" ? "用户规则" : "应用规则"
        }
        return "全局默认"
    }

    ShortState(state) {
        if !state.Count
            return "检测中"
        if !HasKnownProfile(state)
            return "输入法未知"
        profileId := state["profile"]
        name := this.App.Profiles.DisplayName(profileId, true)
        mode := ImeMode.ModeLabel(profileId, MapGet(state, "imeOpen", "unknown"))
        return mode = "" ? name : name "（" mode "）"
    }

    FormatTarget(target, rule, sourceFirst := false) {
        if !HasKnownProfile(target)
            return "跟随 Windows"
        state := this.ShortState(target)
        source := this.SourceLabel(MapGet(target, "source", ""), rule)
        return sourceFirst ? source " · " state : state "（" source "）"
    }

    FormatPolicy(context) {
        switching := "自动切换 " (context.switching ? "开" : "关")
        remembering := context.remembering ? "开" : "关"
        if !context.window.Count
            return "全局 · " switching " · 自动记忆 " remembering
        if context.remembering
            remembering .= context.forceTarget.Count ? "（暂停学习）" : context.hasMemory ? "" : "（暂无记录）"
        else if context.hasMemory
            remembering .= "（记录保留）"
        forced := !context.forced ? "关" : !context.switching ? "暂停"
            : context.forceTarget.Count ? "开" : HasKnownProfile(context.desired) ? "待生效" : "无目标"
        return switching " · 自动记忆 " remembering " · 强制保持 " forced
    }

    FormatIconTip(context) {
        policy := this.FormatPolicy(context)
        window := context.window
        if !window.Count
            return (context.waiting ? "当前窗口正在等待就绪" : "无可管理窗口") "`n" policy
        current := this.ShortState(context.actual) (context.cached ? "（最近检测）" : "")
            . " · " WindowIdentity.AppLabel(window)
        holding := context.forceTarget.Count
        target := (holding ? "强制目标：" : "切入时：")
            . this.FormatTarget(holding ? context.forceTarget : context.desired, context.rule, true)
        current := TrayMenuController.CleanTipLine(current)
        target := TrayMenuController.CleanTipLine(target)
        ; Keep the policy line and the start of both input lines within the native limit.
        available := 125 - StrLen(policy)
        currentLimit := Min(StrLen(current), Max(available - StrLen(target), Floor(available / 2)))
        return TrayMenuController.FitTipLine(current, currentLimit) "`n"
            . TrayMenuController.FitTipLine(target, available - currentLimit) "`n" policy
    }

    static CleanTipLine(line) {
        line := RegExReplace(line, "[\r\n\t]+", " ")
        return VerCompare(A_OSVersion, "10.0.22000") < 0 ? StrReplace(line, "&", "&&&") : line
    }

    static FitTipLine(line, limit) {
        return StrLen(line) <= limit ? line : SubStr(line, 1, limit - 1) "…"
    }

    RefreshIconTip() {
        tip := this.FormatIconTip(this.App.ResolveMenuPolicy(this.App.CaptureMenuContext(false)))
        if !(A_IconTip == tip)
            A_IconTip := tip
    }

    OnTrayMessage(wParam, lParam, message, receiverHwnd) {
        if (receiverHwnd != A_ScriptHwnd)
            return
        eventCode := lParam & 0xFFFF
        if eventCode = 0x0200 { ; WM_MOUSEMOVE over the notification icon.
            SetTimer(this.RefreshIconTipCallback, -60)
            return
        }
        if (eventCode != 0x0202 && eventCode != 0x0205 && eventCode != 0x007B
            && eventCode != 0x0400 && eventCode != 0x0401)
            return
        now := TickCount64()
        if (now - this.LastLeftClick < 250)
            return 0
        this.LastLeftClick := now
        SetTimer(this.ShowMenuCallback, -10)
        return 0
    }

    ShowMenu(*) {
        try {
            context := this.App.CaptureMenuContext()
            if context.waiting && TickCount64() - this.LastLeftClick < 350 {
                SetTimer(this.ShowMenuCallback, -30)
                return
            }
            this.App.RefreshInputProfiles()
            this.Build(this.App.ResolveMenuPolicy(context))
            A_TrayMenu.Show()
        } catch Error as failure {
            this.App.Logger.Error("Could not display tray menu: " failure.Message)
            TrayTip("无法打开托盘菜单。", AppInfo.Name, "Iconx")
        }
    }

    ShowAbout(*) {
        try this.About.Show()
        catch Error as failure {
            this.App.Logger.Error("Could not open About window: " failure.Message)
            TrayTip("无法打开关于窗口。", AppInfo.Name, "Iconx")
        }
    }

    OpenConfig(*) {
        try Run(this.App.Config.Path)
        catch Error as failure
            this.App.ReportSettingsError(failure)
    }

    OpenState(*) {
        this.App.Store.Flush()
        if FileExist(this.App.Config.StatePath) {
            try Run(this.App.Config.StatePath)
            catch Error as failure
                this.App.ReportSettingsError(failure)
        }
        else
            TrayTip("还没有自动记忆记录。", AppInfo.Name)
    }

    ExitApplication(*) {
        ExitApp()
    }

    Dispose() {
        try OnMessage(TrayMenuController.NOTIFY_ICON, this.TrayMessageCallback, 0)
        if this.TaskbarCreated
            OnMessage(this.TaskbarCreated, this.TaskbarCreatedCallback, 0)
        try SetTimer(this.RegisterIconCallback, 0)
        try SetTimer(this.RefreshIconTipCallback, 0)
        try SetTimer(this.ShowMenuCallback, 0)
        try this.About.Dispose()
    }
}
