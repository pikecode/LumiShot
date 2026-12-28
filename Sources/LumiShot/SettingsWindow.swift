import Foundation
import AppKit
import LumiShotCore

/// Unified single-page scrollable preferences window organized into 4 clean sections:
/// 1. 通用与启动 (Launch at Login, save directory, image format, sound)
/// 2. 快捷键设置 (Interactive hotkey recorder + conflict badges)
/// 3. 录屏与动图 (MP4/GIF, FPS, countdown, system audio, mic, cursor, click ripples, keystrokes)
/// 4. 系统权限与关于 (Permissions status + Update checker)
@MainActor
public final class SettingsWindowController: NSWindowController {
    public static let shared = SettingsWindowController()

    private let settings = AppSettingsStore.shared

    // Shortcuts UI state
    private var recordingAction: ShortcutAction?
    private var keyMonitor: Any?
    private var shortcutButtons: [ShortcutAction: NSButton] = [:]
    private var conflictLabels: [ShortcutAction: NSTextField] = [:]

    // General UI controls
    private var saveDirLabel: NSTextField!
    private var imageFormatPopup: NSPopUpButton!
    private var languagePopup: NSPopUpButton!
    private var soundCheckbox: NSButton!
    private var autoSaveOnCopyCheckbox: NSButton!
    private var historyCheckbox: NSButton!
    private var previewCheckbox: NSButton!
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
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 680),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.minSize = NSSize(width: 560, height: 480)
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

    @objc private func handleHotkeyStatusChanged() {
        refreshShortcutsUI()
    }

    @objc private func handleLaunchAtLoginChanged() {
        refreshGeneralUI()
    }

    // MARK: - Unified Single-Page Layout

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        for sub in contentView.subviews { sub.removeFromSuperview() }
        shortcutButtons.removeAll()
        conflictLabels.removeAll()
        window?.title = L10n.tr("LumiShot 偏好设置", "LumiShot Preferences")

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .windowBackgroundColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(scroll)
        pinEdges(scroll, to: contentView)

        let docView = SettingsFlippedView()
        docView.translatesAutoresizingMaskIntoConstraints = false

        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 18
        mainStack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 22, right: 20)
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(mainStack)
        pinEdges(mainStack, to: docView)

        scroll.documentView = docView
        NSLayoutConstraint.activate([
            docView.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])

        // Section 1: 通用与启动
        let s1 = buildSection(title: L10n.tr("通用与启动", "General & Startup"), content: buildGeneralSectionContent())
        mainStack.addArrangedSubview(s1)
        s1.widthAnchor.constraint(equalTo: mainStack.widthAnchor, constant: -40).isActive = true

        // Section 2: 快捷键设置
        let s2 = buildSection(title: L10n.tr("全局快捷键", "Global Shortcuts"), content: buildShortcutsSectionContent())
        mainStack.addArrangedSubview(s2)
        s2.widthAnchor.constraint(equalTo: mainStack.widthAnchor, constant: -40).isActive = true

        // Section 3: 录屏与动图
        let s3 = buildSection(title: L10n.tr("录屏与动图", "Screen Recording & GIF"), content: buildRecordingSectionContent())
        mainStack.addArrangedSubview(s3)
        s3.widthAnchor.constraint(equalTo: mainStack.widthAnchor, constant: -40).isActive = true

        // Section 4: 系统权限与版本更新
        let s4 = buildSection(title: L10n.tr("系统权限与关于", "Permissions & About"), content: buildPermissionsSectionContent())
        mainStack.addArrangedSubview(s4)
        s4.widthAnchor.constraint(equalTo: mainStack.widthAnchor, constant: -40).isActive = true
    }

    private func buildSection(title: String, content: NSView) -> NSView {
        let wrapper = NSStackView()
        wrapper.orientation = .vertical
        wrapper.alignment = .leading
        wrapper.spacing = 8
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let header = NSTextField(labelWithString: title)
        header.font = NSFont.systemFont(ofSize: 14, weight: .bold)
        header.textColor = .labelColor
        wrapper.addArrangedSubview(header)

        let card = makeCardContainer()
        card.addSubview(content)
        pinEdges(content, to: card)
        wrapper.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true

        return wrapper
    }

    // MARK: - Section 1: General & Startup

    private func buildGeneralSectionContent() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Launch at Login row
        let launchRow = NSStackView()
        launchRow.orientation = .horizontal
        launchRow.spacing = 8
        launchAtLoginCheckbox = NSButton(checkboxWithTitle: L10n.tr("开机登录时自动启动 LumiShot", "Launch LumiShot at Login"), target: self, action: #selector(launchAtLoginToggled))
        launchRow.addArrangedSubview(launchAtLoginCheckbox)

        launchStatusLabel = NSTextField(labelWithString: "")
        launchStatusLabel.font = NSFont.systemFont(ofSize: 11.5)
        launchStatusLabel.textColor = .secondaryLabelColor
        launchRow.addArrangedSubview(launchStatusLabel)

        let launchSpacer = NSView()
        launchSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        launchRow.addArrangedSubview(launchSpacer)

        let loginSettingsBtn = ActionButton()
        loginSettingsBtn.title = L10n.tr("系统登录项...", "Login Items...")
        loginSettingsBtn.bezelStyle = .rounded
        loginSettingsBtn.controlSize = .small
        loginSettingsBtn.onClick = { LaunchAtLoginManager.openLoginItemsSettings() }
        launchRow.addArrangedSubview(loginSettingsBtn)

        stack.addArrangedSubview(launchRow)
        launchRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        addSeparator(to: stack)

        // Save directory row
        let dirRow = NSStackView()
        dirRow.orientation = .horizontal
        dirRow.spacing = 10
        let dirTitle = NSTextField(labelWithString: L10n.tr("默认保存目录：", "Save Directory:"))
        dirTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        dirRow.addArrangedSubview(dirTitle)

        saveDirLabel = NSTextField(labelWithString: "")
        saveDirLabel.lineBreakMode = .byTruncatingMiddle
        saveDirLabel.textColor = .secondaryLabelColor
        saveDirLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dirRow.addArrangedSubview(saveDirLabel)

        let dirSpacer = NSView()
        dirSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        dirRow.addArrangedSubview(dirSpacer)

        let openDirBtn = ActionButton()
        openDirBtn.title = L10n.tr("打开", "Open")
        openDirBtn.bezelStyle = .rounded
        openDirBtn.controlSize = .small
        openDirBtn.onClick = { [weak self] in
            guard let path = self?.settings.saveDirectoryPath else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
        }
        dirRow.addArrangedSubview(openDirBtn)

        let chooseBtn = ActionButton()
        chooseBtn.title = L10n.tr("更改...", "Change...")
        chooseBtn.bezelStyle = .rounded
        chooseBtn.controlSize = .small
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
        dirRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        // Image format & Language row
        let fmtRow = NSStackView()
        fmtRow.orientation = .horizontal
        fmtRow.spacing = 12
        let fmtTitle = NSTextField(labelWithString: L10n.tr("默认图片格式：", "Image Format:"))
        fmtTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        fmtRow.addArrangedSubview(fmtTitle)

        imageFormatPopup = NSPopUpButton()
        imageFormatPopup.controlSize = .small
        for fmt in ImageSaveFormat.allCases {
            imageFormatPopup.addItem(withTitle: fmt.displayName)
        }
        imageFormatPopup.target = self
        imageFormatPopup.action = #selector(imageFormatChanged)
        fmtRow.addArrangedSubview(imageFormatPopup)

        let langSpacer = NSView()
        langSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        fmtRow.addArrangedSubview(langSpacer)

        let langTitle = NSTextField(labelWithString: L10n.tr("界面语言：", "Language:"))
        langTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        fmtRow.addArrangedSubview(langTitle)

        languagePopup = NSPopUpButton()
        languagePopup.controlSize = .small
        for lang in AppLanguage.allCases {
            languagePopup.addItem(withTitle: lang.displayName)
        }
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)
        fmtRow.addArrangedSubview(languagePopup)

        stack.addArrangedSubview(fmtRow)
        fmtRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        // Checkboxes row (sound + auto-save on copy)
        soundCheckbox = NSButton(checkboxWithTitle: L10n.tr("截图复制/保存/录屏时播放提示音", "Play sound effects on capture & recording"), target: self, action: #selector(soundToggled))
        stack.addArrangedSubview(soundCheckbox)

        autoSaveOnCopyCheckbox = NSButton(checkboxWithTitle: L10n.tr("复制截图到剪贴板时，自动静默保存到默认目录（也可按 ⇧⌘S 快速保存）", "Auto-save screenshot to default folder when copying (or press ⇧⌘S)"), target: self, action: #selector(autoSaveToggled))
        stack.addArrangedSubview(autoSaveOnCopyCheckbox)

        previewCheckbox = NSButton(checkboxWithTitle: L10n.tr("复制或保存截图后显示可拖拽的悬浮预览", "Show a draggable preview after copying or saving a screenshot"), target: self, action: #selector(previewToggled))
        stack.addArrangedSubview(previewCheckbox)

        historyCheckbox = NSButton(checkboxWithTitle: L10n.tr("保留最近 20 条截图历史（关闭后保留已有记录）", "Keep the last 20 captures (turning off keeps existing items)"), target: self, action: #selector(historyToggled))
        stack.addArrangedSubview(historyCheckbox)

        return stack
    }

    // MARK: - Section 2: Shortcuts

    private func buildShortcutsSectionContent() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let hintRow = NSStackView()
        hintRow.orientation = .horizontal
        let hint = NSTextField(labelWithString: L10n.tr(
            "点击右侧按钮按下新组合键（需含 ⌘ / ⌥ / ⇧ / ⌃ 之一），按 ESC 取消。",
            "Click a button and press a key combo (with ⌘ / ⌥ / ⇧ / ⌃). Press ESC to cancel."
        ))
        hint.font = NSFont.systemFont(ofSize: 11.5)
        hint.textColor = .secondaryLabelColor
        hintRow.addArrangedSubview(hint)

        let hSpacer = NSView()
        hSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hintRow.addArrangedSubview(hSpacer)

        let resetBtn = ActionButton()
        resetBtn.title = L10n.tr("恢复默认", "Reset Defaults")
        resetBtn.bezelStyle = .rounded
        resetBtn.controlSize = .small
        resetBtn.onClick = { [weak self] in
            self?.cancelShortcutRecording()
            self?.settings.resetShortcutsToDefault()
            self?.refreshShortcutsUI()
        }
        hintRow.addArrangedSubview(resetBtn)
        stack.addArrangedSubview(hintRow)
        hintRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        addSeparator(to: stack)

        for action in ShortcutAction.allCases {
            let rowStack = NSStackView()
            rowStack.orientation = .horizontal
            rowStack.spacing = 10

            let titleLabel = NSTextField(labelWithString: action.title)
            titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            rowStack.addArrangedSubview(titleLabel)

            let conflictLbl = NSTextField(labelWithString: L10n.tr("⚠️ 已被占用", "⚠️ In Use"))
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
            recordBtn.controlSize = .small
            recordBtn.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
            recordBtn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([recordBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 116)])
            recordBtn.onClick = { [weak self] in
                self?.handleShortcutButtonTap(for: action)
            }
            shortcutButtons[action] = recordBtn
            rowStack.addArrangedSubview(recordBtn)

            let clearBtn = ActionButton()
            clearBtn.title = L10n.tr("清除", "Clear")
            clearBtn.bezelStyle = .rounded
            clearBtn.controlSize = .small
            clearBtn.onClick = { [weak self] in
                self?.cancelShortcutRecording()
                self?.settings.setCombo(nil, for: action)
                self?.refreshShortcutsUI()
            }
            rowStack.addArrangedSubview(clearBtn)

            stack.addArrangedSubview(rowStack)
            rowStack.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        }

        return stack
    }

    // MARK: - Section 3: Recording & GIF

    private func buildRecordingSectionContent() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 11
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Format + FPS on one compact row
        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.spacing = 14

        let fmtTitle = NSTextField(labelWithString: L10n.tr("导出格式：", "Format:"))
        fmtTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        topRow.addArrangedSubview(fmtTitle)

        videoFormatPopup = NSPopUpButton()
        videoFormatPopup.controlSize = .small
        for fmt in VideoSaveFormat.allCases {
            videoFormatPopup.addItem(withTitle: fmt.displayName)
        }
        videoFormatPopup.target = self
        videoFormatPopup.action = #selector(videoFormatChanged)
        topRow.addArrangedSubview(videoFormatPopup)

        let fpsTitle = NSTextField(labelWithString: L10n.tr("帧率：", "FPS:"))
        fpsTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        topRow.addArrangedSubview(fpsTitle)

        fpsPopup = NSPopUpButton()
        fpsPopup.controlSize = .small
        fpsPopup.addItems(withTitles: [
            L10n.tr("15 FPS (轻体积)", "15 FPS (Compact)"),
            L10n.tr("30 FPS (推荐)", "30 FPS (Recommended)"),
            L10n.tr("60 FPS (超流畅)", "60 FPS (Ultra Smooth)")
        ])
        fpsPopup.target = self
        fpsPopup.action = #selector(fpsChanged)
        topRow.addArrangedSubview(fpsPopup)

        stack.addArrangedSubview(topRow)

        addSeparator(to: stack)

        countdownCheckbox = NSButton(checkboxWithTitle: L10n.tr("开始录屏前显示 3-2-1 倒计时", "Show 3-2-1 countdown before recording"), target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(countdownCheckbox)

        sysAudioCheckbox = NSButton(checkboxWithTitle: L10n.tr("录制系统内部声音（原生内录，无需虚拟声卡）", "Capture native system audio (no virtual audio driver needed)"), target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(sysAudioCheckbox)

        micCheckbox = NSButton(checkboxWithTitle: L10n.tr("同时录制麦克风声音（需 macOS 15+ 及麦克风权限）", "Also record microphone audio (macOS 15+)"), target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(micCheckbox)

        cursorCheckbox = NSButton(checkboxWithTitle: L10n.tr("在录屏画面中显示鼠标光标", "Show mouse cursor in recordings"), target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(cursorCheckbox)

        clickRippleCheckbox = NSButton(checkboxWithTitle: L10n.tr("录屏时显示鼠标点击高亮涟漪（左键青蓝 / 右键橙色）", "Show mouse click highlight ripples (left cyan / right orange)"), target: self, action: #selector(recordingCheckboxesChanged))
        stack.addArrangedSubview(clickRippleCheckbox)

        keystrokeCheckbox = NSButton(checkboxWithTitle: L10n.tr("录屏时显示快捷键按键提示（如 ⌘C、⌥A，需辅助功能权限）", "Show shortcut keystroke overlay (requires Accessibility permission)"), target: self, action: #selector(keystrokeCheckboxToggled))
        stack.addArrangedSubview(keystrokeCheckbox)

        let gifTip = NSTextField(labelWithString: L10n.tr(
            "提示：MP4 录完后也可在右下角预览浮窗点击「转 GIF」一键导出动图。",
            "Tip: After recording MP4, click 'To GIF' in the floating preview card for instant GIF export."
        ))
        gifTip.font = NSFont.systemFont(ofSize: 11.5)
        gifTip.textColor = .secondaryLabelColor
        stack.addArrangedSubview(gifTip)

        return stack
    }

    // MARK: - Section 4: Permissions & About

    private func buildPermissionsSectionContent() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let (r1, l1, b1) = makePermissionRow(
            title: L10n.tr("屏幕录制与系统录音", "Screen & System Audio Recording"),
            subtitle: L10n.tr("必需：用于区域/窗口截图、滚动长截图与录屏内录", "Required: Screenshots, scrolling capture & native system audio"),
            actionTitle: L10n.tr("前往设置", "Open Settings")
        ) {
            PermissionManager.requestScreenRecordingPermission()
            PermissionManager.openScreenRecordingSettings()
        }
        screenPermLabel = l1; screenPermButton = b1
        stack.addArrangedSubview(r1)
        r1.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        let (r2, l2, b2) = makePermissionRow(
            title: L10n.tr("麦克风", "Microphone"),
            subtitle: L10n.tr("可选：仅在勾选“同时录制麦克风声音”时需要", "Optional: Only needed when recording microphone audio"),
            actionTitle: L10n.tr("请求 / 设置", "Request / Settings")
        ) { [weak self] in
            PermissionManager.requestMicrophonePermission { granted in
                if !granted { PermissionManager.openMicrophoneSettings() }
                self?.refreshPermissionsUI()
            }
        }
        micPermLabel = l2; micPermButton = b2
        stack.addArrangedSubview(r2)
        r2.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        let (r3, l3, b3) = makePermissionRow(
            title: L10n.tr("辅助功能", "Accessibility"),
            subtitle: L10n.tr("可选：仅在长截图“自动滚动”或录屏“按键提示”时需要", "Optional: Only needed for Auto-Scroll or keystroke overlay"),
            actionTitle: L10n.tr("前往设置", "Open Settings")
        ) {
            PermissionManager.requestAccessibilityPermission()
            PermissionManager.openAccessibilitySettings()
        }
        axPermLabel = l3; axPermButton = b3
        stack.addArrangedSubview(r3)
        r3.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        addSeparator(to: stack)

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 10

        let refreshBtn = ActionButton()
        refreshBtn.title = L10n.tr("刷新权限状态", "Refresh Status")
        refreshBtn.bezelStyle = .rounded
        refreshBtn.controlSize = .small
        refreshBtn.onClick = { [weak self] in self?.refreshPermissionsUI() }
        footer.addArrangedSubview(refreshBtn)

        let updateBtn = ActionButton()
        updateBtn.title = L10n.tr("检查更新", "Check for Updates")
        updateBtn.bezelStyle = .rounded
        updateBtn.controlSize = .small
        updateBtn.onClick = { UpdateChecker.shared.checkForUpdates(silentIfLatest: false) }
        footer.addArrangedSubview(updateBtn)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(spacer)

        let about = NSTextField(labelWithString: L10n.tr("LumiShot v\(UpdateChecker.currentVersion) · MIT 免费开源", "LumiShot v\(UpdateChecker.currentVersion) · MIT Open Source"))
        about.font = NSFont.systemFont(ofSize: 11.5)
        about.textColor = .secondaryLabelColor
        footer.addArrangedSubview(about)

        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        return stack
    }

    private func makePermissionRow(title: String, subtitle: String, actionTitle: String, action: @escaping () -> Void) -> (NSView, NSTextField, NSButton) {
        let hStack = NSStackView()
        hStack.orientation = .horizontal
        hStack.spacing = 10
        hStack.alignment = .centerY

        let vStack = NSStackView()
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 2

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
        btn.controlSize = .small
        btn.onClick = action
        hStack.addArrangedSubview(btn)

        return (hStack, statusTitle, btn)
    }

    // MARK: - Actions & Refresh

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
            if event.keyCode == 53 {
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

    @objc private func launchAtLoginToggled() {
        let enable = (launchAtLoginCheckbox.state == .on)
        if let err = LaunchAtLoginManager.setEnabled(enable) {
            let alert = NSAlert()
            alert.messageText = L10n.tr("设置开机自启动失败", "Could not change Launch at Login")
            alert.informativeText = err.localizedDescription
            alert.runModal()
        }
        refreshGeneralUI()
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

    @objc private func autoSaveToggled() {
        settings.autoSaveOnCopy = (autoSaveOnCopyCheckbox.state == .on)
    }

    @objc private func historyToggled() {
        CaptureHistoryManager.shared.isEnabled = historyCheckbox.state == .on
    }

    @objc private func previewToggled() {
        settings.showCapturePreview = previewCheckbox.state == .on
        if !settings.showCapturePreview { CapturePreviewPanel.dismissScreenshot() }
    }

    @objc private func languageChanged() {
        let idx = languagePopup.indexOfSelectedItem
        if idx >= 0 && idx < AppLanguage.allCases.count {
            settings.appLanguage = AppLanguage.allCases[idx]
            buildUI()
            refreshAllUI()
        }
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
        if sysAudioCheckbox.isEnabled { settings.recordSystemAudio = sysAudioCheckbox.state == .on }
        if micCheckbox.isEnabled { settings.recordMicrophone = micCheckbox.state == .on }
        settings.showCursorInRecording = (cursorCheckbox.state == .on)
        settings.showClicksInRecording = (clickRippleCheckbox.state == .on)
    }

    @objc private func keystrokeCheckboxToggled() {
        let enable = (keystrokeCheckbox.state == .on)
        if enable && !PermissionManager.hasAccessibilityPermission {
            let alert = NSAlert()
            alert.messageText = L10n.tr("按键提示需要“辅助功能”权限", "Keystroke display requires Accessibility access")
            alert.informativeText = L10n.tr("为了在录屏时捕获并显示组合快捷键（仅显示组合键与功能键，不记录普通文本输入），请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 LumiShot。", "Allow LumiShot in System Settings → Privacy & Security → Accessibility to display shortcuts and function keys during recording. Ordinary text input is not shown.")
            alert.addButton(withTitle: L10n.tr("打开系统设置", "Open System Settings"))
            alert.addButton(withTitle: L10n.tr("仍然开启", "Enable Anyway"))
            if alert.runModal() == .alertFirstButtonReturn {
                PermissionManager.requestAccessibilityPermission()
                PermissionManager.openAccessibilitySettings()
            }
        }
        settings.showKeystrokesInRecording = enable
    }

    private func refreshAllUI() {
        refreshGeneralUI()
        refreshShortcutsUI()
        refreshRecordingUI()
        refreshPermissionsUI()
    }

    private func refreshGeneralUI() {
        saveDirLabel.stringValue = settings.saveDirectoryPath
        if let idx = ImageSaveFormat.allCases.firstIndex(of: settings.imageFormat) {
            imageFormatPopup.selectItem(at: idx)
        }
        if let langIdx = AppLanguage.allCases.firstIndex(of: settings.appLanguage) {
            languagePopup.selectItem(at: langIdx)
        }
        soundCheckbox.state = settings.playCaptureSound ? .on : .off
        autoSaveOnCopyCheckbox.state = settings.autoSaveOnCopy ? .on : .off
        historyCheckbox.state = settings.keepCaptureHistory ? .on : .off
        previewCheckbox.state = settings.showCapturePreview ? .on : .off
        launchAtLoginCheckbox.state = LaunchAtLoginManager.isEnabled ? .on : .off
        launchStatusLabel.stringValue = "(\(LaunchAtLoginManager.statusDescription))"
    }

    private func refreshShortcutsUI() {
        let failed = GlobalHotkeyManager.shared.failedActions
        for action in ShortcutAction.allCases {
            guard let btn = shortcutButtons[action] else { continue }
            if recordingAction == action {
                btn.title = L10n.tr("请按下快捷键...", "Press shortcut...")
            } else {
                btn.title = settings.combo(for: action)?.displayString ?? L10n.tr("未设置", "None")
            }
            conflictLabels[action]?.isHidden = !failed.contains(action)
        }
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
        micCheckbox.isEnabled = settings.videoFormat.supportsMicrophone

        countdownCheckbox.state = settings.recordingCountdown ? .on : .off
        sysAudioCheckbox.state = sysAudioCheckbox.isEnabled && settings.recordSystemAudio ? .on : .off
        micCheckbox.state = micCheckbox.isEnabled && settings.recordMicrophone ? .on : .off
        cursorCheckbox.state = settings.showCursorInRecording ? .on : .off
        clickRippleCheckbox.state = settings.showClicksInRecording ? .on : .off
        keystrokeCheckbox.state = settings.showKeystrokesInRecording ? .on : .off
    }

    private func refreshPermissionsUI() {
        let screenOK = PermissionManager.hasScreenRecordingPermission
        screenPermLabel.stringValue = (screenOK ? "✅ " : "⚠️ ") + L10n.tr("屏幕录制与系统录音", "Screen & System Audio Recording")
        screenPermButton.title = screenOK ? L10n.tr("已授权", "Granted") : L10n.tr("前往设置", "Open Settings")
        screenPermButton.isEnabled = !screenOK

        let micSupported = VideoSaveFormat.mp4.supportsMicrophone
        let micOK = micSupported && PermissionManager.hasMicrophonePermission
        micPermLabel.stringValue = (micOK ? "✅ " : "⚪️ ") + L10n.tr("麦克风", "Microphone")
        micPermButton.title = micOK ? L10n.tr("已授权", "Granted") : L10n.tr("请求 / 设置", "Request / Settings")
        if !micSupported { micPermButton.title = L10n.tr("需 macOS 15+", "Requires macOS 15+") }
        micPermButton.isEnabled = micSupported && !micOK

        let axOK = PermissionManager.hasAccessibilityPermission
        axPermLabel.stringValue = (axOK ? "✅ " : "⚪️ ") + L10n.tr("辅助功能", "Accessibility")
        axPermButton.title = axOK ? L10n.tr("已授权", "Granted") : L10n.tr("前往设置", "Open Settings")
        axPermButton.isEnabled = !axOK
    }

    // MARK: - Helpers

    private func makeCardContainer() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        v.layer?.cornerRadius = 10
        v.layer?.borderWidth = 0.6
        v.layer?.borderColor = NSColor.separatorColor.cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    private func addSeparator(to stack: NSStackView) {
        let sep = NSBox()
        sep.boxType = .separator
        stack.addArrangedSubview(sep)
        sep.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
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

private final class SettingsFlippedView: NSView {
    override var isFlipped: Bool { true }
}
