import Foundation
import AppKit
import LumiShotCore

/// Pure AppKit preferences window with 4 tabs:
/// 1. Shortcuts (interactive hotkey recorder, default Option+A)
/// 2. Capture & Save
/// 3. Screen Recording (MP4/GIF, FPS, system audio, mic, cursor)
/// 4. Permissions & About
@MainActor
public final class SettingsWindowController: NSWindowController {
    public static let shared = SettingsWindowController()

    private let settings = AppSettingsStore.shared
    private var tabView: NSTabView!

    // Shortcuts UI state
    private var recordingAction: ShortcutAction?
    private var keyMonitor: Any?
    private var shortcutButtons: [ShortcutAction: NSButton] = [:]
    private var conflictLabels: [ShortcutAction: NSTextField] = [:]

    // General UI controls
    private var saveDirLabel: NSTextField!
    private var imageFormatPopup: NSPopUpButton!
    private var soundCheckbox: NSButton!
    private var launchAtLoginCheckbox: NSButton!
    private var launchStatusLabel: NSTextField!

    // Recording UI controls
    private var videoFormatPopup: NSPopUpButton!
    private var fpsPopup: NSPopUpButton!
    private var countdownCheckbox: NSButton!
    private var sysAudioCheckbox: NSButton!
    private var micCheckbox: NSButton!
    private var cursorCheckbox: NSButton!
    private var clickRippleCheckbox: NSButton!
    private var keystrokeCheckbox: NSButton!

    // Permissions UI labels & buttons
    private var screenPermLabel: NSTextField!
    private var screenPermButton: NSButton!
    private var micPermLabel: NSTextField!
    private var micPermButton: NSButton!
    private var axPermLabel: NSTextField!
    private var axPermButton: NSButton!

    private init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 430),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "LumiShot 设置"
        win.center()
        win.isReleasedWhenClosed = false
        super.init(window: win)

        buildUI()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification,
            object: win
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleHotkeyStatusChanged),
            name: GlobalHotkeyManager.statusDidChangeNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLaunchAtLoginChanged),
            name: LaunchAtLoginManager.statusDidChangeNotification,
            object: nil
        )
    }

    @objc private func handleHotkeyStatusChanged() {
        refreshShortcutsUI()
    }

    @objc private func handleLaunchAtLoginChanged() {
        refreshGeneralUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func show() {
        refreshAllUI()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func windowWillClose() {
        cancelShortcutRecording()
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        tabView = NSTabView()
        tabView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(tabView)
        NSLayoutConstraint.activate([
            tabView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            tabView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            tabView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            tabView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14)
        ])

        let t1 = NSTabViewItem(identifier: "shortcuts")
        t1.label = "快捷键"
        t1.view = buildShortcutsTab()
        tabView.addTabViewItem(t1)

        let t2 = NSTabViewItem(identifier: "general")
        t2.label = "通用与保存"
        t2.view = buildGeneralTab()
        tabView.addTabViewItem(t2)

        let t3 = NSTabViewItem(identifier: "recording")
        t3.label = "录屏设置"
        t3.view = buildRecordingTab()
        tabView.addTabViewItem(t3)

        let t4 = NSTabViewItem(identifier: "permissions")
        t4.label = "权限与关于"
        t4.view = buildPermissionsTab()
        tabView.addTabViewItem(t4)
    }

    // MARK: - Tab 1: Shortcuts

    private func buildShortcutsTab() -> NSView {
        let container = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        pinEdges(stack, to: container)

        let hint = NSTextField(labelWithString: "点击右侧按钮后按下新组合键（需包含 ⌘ / ⌥ / ⇧ / ⌃ 之一），按 ESC 取消。")
        hint.font = NSFont.systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(hint)

        for action in ShortcutAction.allCases {
            let row = makeCardRow()
            let rowStack = NSStackView()
            rowStack.orientation = .horizontal
            rowStack.spacing = 10
            rowStack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 10)
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(rowStack)
            pinEdges(rowStack, to: row)

            let titleLabel = NSTextField(labelWithString: action.title)
            titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            rowStack.addArrangedSubview(titleLabel)

            let conflictLbl = NSTextField(labelWithString: "⚠️ 已被占用")
            conflictLbl.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            conflictLbl.textColor = .systemRed
            conflictLbl.isHidden = true
            conflictLabels[action] = conflictLbl
            rowStack.addArrangedSubview(conflictLbl)

            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            rowStack.addArrangedSubview(spacer)

            let recordBtn = ActionButton()
            recordBtn.bezelStyle = .rounded
            recordBtn.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)
            recordBtn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([recordBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 120)])
            recordBtn.onClick = { [weak self] in
                self?.handleShortcutButtonTap(for: action)
            }
            shortcutButtons[action] = recordBtn
            rowStack.addArrangedSubview(recordBtn)

            let clearBtn = ActionButton()
            clearBtn.title = "清除"
            clearBtn.bezelStyle = .rounded
            clearBtn.controlSize = .small
            clearBtn.onClick = { [weak self] in
                self?.cancelShortcutRecording()
                self?.settings.setCombo(nil, for: action)
                self?.refreshShortcutsUI()
            }
            rowStack.addArrangedSubview(clearBtn)

            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }

        let bottomSpacer = NSView()
        bottomSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.addArrangedSubview(bottomSpacer)

        let footer = NSStackView()
        footer.orientation = .horizontal
        let note = NSTextField(labelWithString: "默认区域截图快捷键为 ⌥A (Option + A)")
        note.font = NSFont.systemFont(ofSize: 11.5)
        note.textColor = .secondaryLabelColor
        footer.addArrangedSubview(note)

        let hSpacer = NSView()
        hSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(hSpacer)

        let resetBtn = ActionButton()
        resetBtn.title = "恢复默认快捷键"
        resetBtn.bezelStyle = .rounded
        resetBtn.onClick = { [weak self] in
            self?.cancelShortcutRecording()
            self?.settings.resetShortcutsToDefault()
            self?.refreshShortcutsUI()
        }
        footer.addArrangedSubview(resetBtn)
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true

        return container
    }

    private func handleShortcutButtonTap(for action: ShortcutAction) {
        if recordingAction == action {
            cancelShortcutRecording()
            return
        }
        cancelShortcutRecording()
        recordingAction = action
        GlobalHotkeyManager.shared.suspend()
        refreshShortcutsUI()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let active = self.recordingAction else { return event }
            if event.keyCode == 53 { // ESC
                self.cancelShortcutRecording()
                return nil
            }
            if let combo = KeyCombo.from(event: event) {
                self.settings.setCombo(combo, for: active)
                self.cancelShortcutRecording()
                return nil
            }
            return nil
        }
    }

    private func cancelShortcutRecording() {
        if let mon = keyMonitor {
            NSEvent.removeMonitor(mon)
            keyMonitor = nil
        }
        if recordingAction != nil {
            recordingAction = nil
            GlobalHotkeyManager.shared.resume()
            refreshShortcutsUI()
        }
    }

    private func refreshShortcutsUI() {
        let failed = GlobalHotkeyManager.shared.failedActions
        for action in ShortcutAction.allCases {
            guard let btn = shortcutButtons[action] else { continue }
            if recordingAction == action {
                btn.title = "请按下快捷键..."
            } else {
                btn.title = settings.combo(for: action)?.displayString ?? "未设置"
            }
            conflictLabels[action]?.isHidden = !failed.contains(action)
        }
    }

    // MARK: - Tab 2: General & Save

    private func buildGeneralTab() -> NSView {
        let container = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        pinEdges(stack, to: container)

        // Launch at Login (top & prominent)
        let launchRow = NSStackView()
        launchRow.orientation = .horizontal
        launchRow.spacing = 10
        launchAtLoginCheckbox = NSButton(checkboxWithTitle: "开机登录时自动启动 LumiShot", target: self, action: #selector(launchAtLoginToggled))
        launchRow.addArrangedSubview(launchAtLoginCheckbox)

        launchStatusLabel = NSTextField(labelWithString: "")
        launchStatusLabel.font = NSFont.systemFont(ofSize: 11.5)
        launchStatusLabel.textColor = .secondaryLabelColor
        launchRow.addArrangedSubview(launchStatusLabel)

        let spacerLaunch = NSView()
        spacerLaunch.setContentHuggingPriority(.defaultLow, for: .horizontal)
        launchRow.addArrangedSubview(spacerLaunch)

        let loginSettingsBtn = ActionButton()
        loginSettingsBtn.title = "系统登录项..."
        loginSettingsBtn.bezelStyle = .rounded
        loginSettingsBtn.controlSize = .small
        loginSettingsBtn.onClick = {
            LaunchAtLoginManager.openLoginItemsSettings()
        }
        launchRow.addArrangedSubview(loginSettingsBtn)

        stack.addArrangedSubview(launchRow)
        launchRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true

        let topSep = NSBox()
        topSep.boxType = .separator
        stack.addArrangedSubview(topSep)
        topSep.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true

        // Save directory row
        let dirRow = NSStackView()
        dirRow.orientation = .horizontal
        dirRow.spacing = 10
        let dirTitle = NSTextField(labelWithString: "默认保存目录：")
        dirTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        dirRow.addArrangedSubview(dirTitle)

        saveDirLabel = NSTextField(labelWithString: "")
        saveDirLabel.lineBreakMode = .byTruncatingMiddle
        saveDirLabel.textColor = .secondaryLabelColor
        saveDirLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dirRow.addArrangedSubview(saveDirLabel)

        let chooseBtn = ActionButton()
        chooseBtn.title = "选择目录..."
        chooseBtn.bezelStyle = .rounded
        chooseBtn.onClick = { [weak self] in
            guard let self else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.directoryURL = URL(fileURLWithPath: self.settings.saveDirectoryPath)
            if panel.runModal() == .OK, let url = panel.url {
                self.settings.saveDirectoryPath = url.path
                self.refreshGeneralUI()
            }
        }
        dirRow.addArrangedSubview(chooseBtn)
        stack.addArrangedSubview(dirRow)
        dirRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true

        // Image format row
        let fmtRow = NSStackView()
        fmtRow.orientation = .horizontal
        fmtRow.spacing = 10
        let fmtTitle = NSTextField(labelWithString: "默认图片格式：")
        fmtTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        fmtRow.addArrangedSubview(fmtTitle)

        imageFormatPopup = NSPopUpButton()
        for fmt in ImageSaveFormat.allCases {
            imageFormatPopup.addItem(withTitle: fmt.displayName)
        }
        imageFormatPopup.target = self
        imageFormatPopup.action = #selector(imageFormatChanged)
        fmtRow.addArrangedSubview(imageFormatPopup)
        stack.addArrangedSubview(fmtRow)

        // Sound checkbox
        soundCheckbox = NSButton(checkboxWithTitle: "截图复制或保存时播放提示音", target: self, action: #selector(soundToggled))
        stack.addArrangedSubview(soundCheckbox)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.addArrangedSubview(spacer)

        return container
    }

    @objc private func imageFormatChanged() {
        let idx = imageFormatPopup.indexOfSelectedItem
        if idx >= 0 && idx < ImageSaveFormat.allCases.count {
            settings.imageFormat = ImageSaveFormat.allCases[idx]
        }
    }

    @objc private func soundToggled() {
        settings.playCaptureSound = (soundCheckbox.state == .on)
    }

    @objc private func launchAtLoginToggled() {
        let enable = (launchAtLoginCheckbox.state == .on)
        if let err = LaunchAtLoginManager.setEnabled(enable) {
            let alert = NSAlert()
            alert.messageText = "设置开机自启动失败"
            alert.informativeText = "\(err.localizedDescription)\n\n请确认 LumiShot.app 已位于 /Applications 目录中。"
            alert.runModal()
        }
        refreshGeneralUI()
    }

    private func refreshGeneralUI() {
        saveDirLabel.stringValue = settings.saveDirectoryPath
        if let idx = ImageSaveFormat.allCases.firstIndex(of: settings.imageFormat) {
            imageFormatPopup.selectItem(at: idx)
        }
        soundCheckbox.state = settings.playCaptureSound ? .on : .off
        launchAtLoginCheckbox.state = LaunchAtLoginManager.isEnabled ? .on : .off
        launchStatusLabel.stringValue = "(\(LaunchAtLoginManager.statusDescription))"
    }

    // MARK: - Tab 3: Recording

    private func buildRecordingTab() -> NSView {
        let container = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        pinEdges(stack, to: container)

        // Video Format
        let fmtRow = NSStackView()
        fmtRow.orientation = .horizontal
        fmtRow.spacing = 10
        let fmtTitle = NSTextField(labelWithString: "录屏导出格式：")
        fmtTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        fmtRow.addArrangedSubview(fmtTitle)

        videoFormatPopup = NSPopUpButton()
        for fmt in VideoSaveFormat.allCases {
            videoFormatPopup.addItem(withTitle: fmt.displayName)
        }
        videoFormatPopup.target = self
        videoFormatPopup.action = #selector(videoFormatChanged)
        fmtRow.addArrangedSubview(videoFormatPopup)
        stack.addArrangedSubview(fmtRow)

        // FPS
        let fpsRow = NSStackView()
        fpsRow.orientation = .horizontal
        fpsRow.spacing = 10
        let fpsTitle = NSTextField(labelWithString: "视频录制帧率：")
        fpsTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        fpsRow.addArrangedSubview(fpsTitle)

        fpsPopup = NSPopUpButton()
        fpsPopup.addItems(withTitles: ["15 FPS (轻体积)", "30 FPS (推荐)", "60 FPS (超流畅)"])
        fpsPopup.target = self
        fpsPopup.action = #selector(fpsChanged)
        fpsRow.addArrangedSubview(fpsPopup)
        stack.addArrangedSubview(fpsRow)

        countdownCheckbox = NSButton(checkboxWithTitle: "开始录屏前显示 3-2-1 倒计时", target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(countdownCheckbox)

        sysAudioCheckbox = NSButton(checkboxWithTitle: "录制系统内部声音（原生内录，无需虚拟声卡）", target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(sysAudioCheckbox)

        micCheckbox = NSButton(checkboxWithTitle: "同时录制麦克风声音（需 macOS 15+ 及麦克风权限）", target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(micCheckbox)

        cursorCheckbox = NSButton(checkboxWithTitle: "在录屏画面中显示鼠标光标", target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(cursorCheckbox)

        clickRippleCheckbox = NSButton(checkboxWithTitle: "录屏时显示鼠标点击高亮涟漪（左键青蓝 / 右键橙色）", target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(clickRippleCheckbox)

        keystrokeCheckbox = NSButton(checkboxWithTitle: "录屏时显示快捷键按键提示（如 ⌘C、⌥A，需辅助功能权限）", target: self, action: #selector(keystrokeCheckboxToggled))
        stack.addArrangedSubview(keystrokeCheckbox)

        let gifTip = NSTextField(labelWithString: "提示：选择 GIF 动图模式时，自动以 12 FPS 优化分辨率导出，不包含音轨。")
        gifTip.font = NSFont.systemFont(ofSize: 11.5)
        gifTip.textColor = .secondaryLabelColor
        stack.addArrangedSubview(gifTip)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.addArrangedSubview(spacer)

        return container
    }

    @objc private func videoFormatChanged() {
        let idx = videoFormatPopup.indexOfSelectedItem
        if idx >= 0 && idx < VideoSaveFormat.allCases.count {
            settings.videoFormat = VideoSaveFormat.allCases[idx]
            refreshRecordingUI()
        }
    }

    @objc private func fpsChanged() {
        let values = [15, 30, 60]
        let idx = fpsPopup.indexOfSelectedItem
        if idx >= 0 && idx < values.count {
            settings.recordingFPS = values[idx]
        }
    }

    @objc private func recordingCheckboxesChanged() {
        settings.recordingCountdown = (countdownCheckbox.state == .on)
        settings.recordSystemAudio = (sysAudioCheckbox.state == .on)
        settings.recordMicrophone = (micCheckbox.state == .on)
        settings.showCursorInRecording = (cursorCheckbox.state == .on)
        settings.showClicksInRecording = (clickRippleCheckbox.state == .on)
    }

    @objc private func keystrokeCheckboxToggled() {
        let enable = (keystrokeCheckbox.state == .on)
        if enable && !PermissionManager.hasAccessibilityPermission {
            let alert = NSAlert()
            alert.messageText = "按键提示需要“辅助功能”权限"
            alert.informativeText = "为了在录屏时捕获并显示组合快捷键（仅显示组合键与功能键，不记录普通文本输入），请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 LumiShot。"
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "仍然开启")
            if alert.runModal() == .alertFirstButtonReturn {
                PermissionManager.requestAccessibilityPermission()
                PermissionManager.openAccessibilitySettings()
            }
        }
        settings.showKeystrokesInRecording = enable
    }

    private func refreshRecordingUI() {
        if let idx = VideoSaveFormat.allCases.firstIndex(of: settings.videoFormat) {
            videoFormatPopup.selectItem(at: idx)
        }
        let fpsIdx = [15, 30, 60].firstIndex(of: settings.recordingFPS) ?? 1
        fpsPopup.selectItem(at: fpsIdx)

        let isGIF = (settings.videoFormat == .gif)
        fpsPopup.isEnabled = !isGIF
        sysAudioCheckbox.isEnabled = !isGIF
        micCheckbox.isEnabled = !isGIF

        countdownCheckbox.state = settings.recordingCountdown ? .on : .off
        sysAudioCheckbox.state = settings.recordSystemAudio ? .on : .off
        micCheckbox.state = settings.recordMicrophone ? .on : .off
        cursorCheckbox.state = settings.showCursorInRecording ? .on : .off
        clickRippleCheckbox.state = settings.showClicksInRecording ? .on : .off
        keystrokeCheckbox.state = settings.showKeystrokesInRecording ? .on : .off
    }

    // MARK: - Tab 4: Permissions & About

    private func buildPermissionsTab() -> NSView {
        let container = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        pinEdges(stack, to: container)

        let (r1, l1, b1) = makePermissionCard(
            title: "屏幕录制与系统录音",
            subtitle: "必需：用于区域/窗口截图、滚动长截图与录屏内录",
            actionTitle: "前往设置"
        ) {
            PermissionManager.requestScreenRecordingPermission()
            PermissionManager.openScreenRecordingSettings()
        }
        screenPermLabel = l1; screenPermButton = b1
        stack.addArrangedSubview(r1)
        r1.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true

        let (r2, l2, b2) = makePermissionCard(
            title: "麦克风",
            subtitle: "可选：仅在录屏勾选“同时录制麦克风声音”时需要",
            actionTitle: "请求 / 设置"
        ) { [weak self] in
            PermissionManager.requestMicrophonePermission { granted in
                if !granted { PermissionManager.openMicrophoneSettings() }
                self?.refreshPermissionsUI()
            }
        }
        micPermLabel = l2; micPermButton = b2
        stack.addArrangedSubview(r2)
        r2.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true

        let (r3, l3, b3) = makePermissionCard(
            title: "辅助功能",
            subtitle: "可选：仅在长截图使用“自动滚动”时需要（手动滚动不需要）",
            actionTitle: "前往设置"
        ) {
            PermissionManager.requestAccessibilityPermission()
            PermissionManager.openAccessibilitySettings()
        }
        axPermLabel = l3; axPermButton = b3
        stack.addArrangedSubview(r3)
        r3.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true

        let footer = NSStackView()
        footer.orientation = .horizontal
        let refreshBtn = ActionButton()
        refreshBtn.title = "刷新权限状态"
        refreshBtn.bezelStyle = .rounded
        refreshBtn.onClick = { [weak self] in
            self?.refreshPermissionsUI()
        }
        footer.addArrangedSubview(refreshBtn)

        let updateBtn = ActionButton()
        updateBtn.title = "检查更新"
        updateBtn.bezelStyle = .rounded
        updateBtn.onClick = {
            UpdateChecker.shared.checkForUpdates(silentIfLatest: false)
        }
        footer.addArrangedSubview(updateBtn)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(spacer)

        let about = NSTextField(labelWithString: "LumiShot v\(UpdateChecker.currentVersion) · MIT 免费开源")
        about.font = NSFont.systemFont(ofSize: 11.5)
        about.textColor = .secondaryLabelColor
        footer.addArrangedSubview(about)

        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true

        let vSpacer = NSView()
        vSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.addArrangedSubview(vSpacer)

        return container
    }

    private func makePermissionCard(title: String, subtitle: String, actionTitle: String, action: @escaping () -> Void) -> (NSView, NSTextField, NSButton) {
        let card = makeCardRow()
        let hStack = NSStackView()
        hStack.orientation = .horizontal
        hStack.spacing = 10
        hStack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        hStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(hStack)
        pinEdges(hStack, to: card)

        let vStack = NSStackView()
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 3

        let statusTitle = NSTextField(labelWithString: title)
        statusTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        vStack.addArrangedSubview(statusTitle)

        let sub = NSTextField(labelWithString: subtitle)
        sub.font = NSFont.systemFont(ofSize: 11.5)
        sub.textColor = .secondaryLabelColor
        vStack.addArrangedSubview(sub)

        hStack.addArrangedSubview(vStack)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hStack.addArrangedSubview(spacer)

        let btn = ActionButton()
        btn.title = actionTitle
        btn.bezelStyle = .rounded
        btn.onClick = action
        hStack.addArrangedSubview(btn)

        return (card, statusTitle, btn)
    }

    private func refreshPermissionsUI() {
        let screenOK = PermissionManager.hasScreenRecordingPermission
        screenPermLabel.stringValue = (screenOK ? "✅ " : "⚠️ ") + "屏幕录制与系统录音"
        screenPermButton.title = screenOK ? "已授权" : "前往设置"
        screenPermButton.isEnabled = !screenOK

        let micOK = PermissionManager.hasMicrophonePermission
        micPermLabel.stringValue = (micOK ? "✅ " : "⚪️ ") + "麦克风"
        micPermButton.title = micOK ? "已授权" : "请求 / 设置"
        micPermButton.isEnabled = !micOK

        let axOK = PermissionManager.hasAccessibilityPermission
        axPermLabel.stringValue = (axOK ? "✅ " : "⚪️ ") + "辅助功能"
        axPermButton.title = axOK ? "已授权" : "前往设置"
        axPermButton.isEnabled = !axOK
    }

    // MARK: - Helpers

    private func refreshAllUI() {
        refreshShortcutsUI()
        refreshGeneralUI()
        refreshRecordingUI()
        refreshPermissionsUI()
    }

    private func makeCardRow() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        v.layer?.cornerRadius = 8
        v.layer?.borderWidth = 0.5
        v.layer?.borderColor = NSColor.separatorColor.cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    private func pinEdges(_ child: NSView, to parent: NSView) {
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }
}
