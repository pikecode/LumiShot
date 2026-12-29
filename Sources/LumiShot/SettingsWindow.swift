import Foundation
import AppKit
import LumiShotCore

/// Native macOS Sonoma/Sequoia-style Settings window with translucent sidebar navigation,
/// Apple grouped inset form rows, native NSSwitch/NSSegmentedControl controls, aligned
/// keycap shortcut recorders, and live Light/Dark mode appearance adaptation.
@MainActor
public final class SettingsWindowController: NSWindowController {
    public static let shared = SettingsWindowController()

    enum Pane: Int, CaseIterable {
        case general = 0
        case shortcuts = 1
        case recording = 2
        case permissions = 3

        var title: String {
            switch self {
            case .general:     return L10n.tr("通用", "General")
            case .shortcuts:   return L10n.tr("快捷键", "Shortcuts")
            case .recording:   return L10n.tr("录屏与动图", "Recording")
            case .permissions: return L10n.tr("权限与关于", "Privacy & About")
            }
        }

        var headerTitle: String {
            switch self {
            case .general:     return L10n.tr("通用与启动", "General & Startup")
            case .shortcuts:   return L10n.tr("全局快捷键", "Global Shortcuts")
            case .recording:   return L10n.tr("录屏与动图", "Recording & GIF")
            case .permissions: return L10n.tr("系统权限与关于", "Permissions & About")
            }
        }

        var symbolName: String {
            switch self {
            case .general:     return "gearshape.fill"
            case .shortcuts:   return "command"
            case .recording:   return "record.circle.fill"
            case .permissions: return "hand.raised.fill"
            }
        }

        var badgeColor: NSColor {
            switch self {
            case .general:     return NSColor(srgbRed: 0.50, green: 0.52, blue: 0.57, alpha: 1)
            case .shortcuts:   return .systemIndigo
            case .recording:   return .systemRed
            case .permissions: return .systemBlue
            }
        }
    }

    private let settings = AppSettingsStore.shared
    private(set) var selectedPane: Pane = .general

    // Chrome & navigation views
    private var sidebarRows: [Pane: SidebarTabRowView] = [:]
    private var paneTitleLabel: NSTextField?
    private var headerActionHost: NSStackView?
    private var detailScrollView: NSScrollView?
    private var detailDocumentHost: NSView?

    // Shortcuts UI state
    private var recordingAction: ShortcutAction?
    private var keyMonitor: Any?
    private var shortcutButtons: [ShortcutAction: KeycapRecorderButton] = [:]
    private var shortcutClearButtons: [ShortcutAction: NSButton] = [:]
    private var conflictBadges: [ShortcutAction: NSView] = [:]

    // General UI controls
    private var saveDirLabel: NSTextField?
    private var imageFormatSegmented: NSSegmentedControl?
    private var languagePopup: NSPopUpButton?
    private var soundSwitch: NSSwitch?
    private var autoSaveOnCopySwitch: NSSwitch?
    private var historySwitch: NSSwitch?
    private var previewSwitch: NSSwitch?
    private var launchAtLoginSwitch: NSSwitch?
    private var launchSubtitleLabel: NSTextField?

    // Recording UI controls
    private var videoFormatSegmented: NSSegmentedControl?
    private var fpsSegmented: NSSegmentedControl?
    private var countdownSwitch: NSSwitch?
    private var sysAudioSwitch: NSSwitch?
    private var micSwitch: NSSwitch?
    private var cursorSwitch: NSSwitch?
    private var clickRippleSwitch: NSSwitch?
    private var keystrokeSwitch: NSSwitch?

    // Permissions UI controls
    private var screenPermPill: PermissionStatusPill?
    private var screenPermButton: NSButton?
    private var micPermPill: PermissionStatusPill?
    private var micPermButton: NSButton?
    private var axPermPill: PermissionStatusPill?
    private var axPermButton: NSButton?

    private init() {
        let win = SettingsPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 604),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.minSize = NSSize(width: 720, height: 520)
        win.maxSize = NSSize(width: 920, height: 780)
        win.isReleasedWhenClosed = false
        win.backgroundColor = .windowBackgroundColor
        super.init(window: win)

        win.onSelectPaneIndex = { [weak self] idx in
            if let pane = Pane(rawValue: idx) {
                self?.selectPane(pane, animated: false)
            }
        }
        win.onEscapePressed = { [weak self] in
            guard let self else { return false }
            if self.recordingAction != nil {
                self.cancelShortcutRecording()
                return true
            }
            return false
        }

        buildShellUI()
        selectPane(.general, animated: false)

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
        guard let win = window else { return }

        if !win.isVisible {
            positionOnActiveScreen(win)
            win.contentView?.layoutSubtreeIfNeeded()
        }

        // Let macOS WindowServer perform its native crisp window presentation without fighting Auto Layout
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        win.makeKeyAndOrderFront(nil)
    }

    func selectPane(_ pane: Pane, animated: Bool = false) {
        cancelShortcutRecording()
        selectedPane = pane

        for (p, row) in sidebarRows {
            row.isSelected = (p == pane)
        }
        paneTitleLabel?.stringValue = pane.headerTitle
        window?.title = "LumiShot — \(pane.title)"

        rebuildHeaderActions(for: pane)
        renderDetailPane(pane, animated: animated)
        refreshAllUI()
    }

    private func positionOnActiveScreen(_ win: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = win.frame.width
        let h = win.frame.height
        let x = vf.midX - w / 2
        let y = min(max(vf.minY + 24, vf.midY - h / 2 + 20), vf.maxY - h - 20)
        win.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    @objc private func windowWillClose() {
        cancelShortcutRecording()
    }

    @objc private func handleHotkeyStatusChanged() {
        refreshSidebarAlertDots()
        refreshShortcutsUI()
    }

    @objc private func handleLaunchAtLoginChanged() {
        refreshGeneralUI()
    }

    // MARK: - Window Shell (Sidebar + Detail Split)

    private func buildShellUI() {
        guard let contentView = window?.contentView else { return }
        for sub in contentView.subviews { sub.removeFromSuperview() }
        sidebarRows.removeAll()

        // Left translucent vibrancy sidebar (macOS System Settings chrome)
        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .followsWindowActiveState
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(sidebar)

        // Vertical hairline divider
        let divider = DynamicSurfaceView(background: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor.labelColor.withAlphaComponent(isDark ? 0.14 : 0.10)
        })
        divider.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(divider)

        // Right detail container
        let detailBg = DynamicSurfaceView(background: { _ in .windowBackgroundColor })
        detailBg.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(detailBg)

        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: contentView.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 192),

            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: contentView.topAnchor),
            divider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            detailBg.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            detailBg.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            detailBg.topAnchor.constraint(equalTo: contentView.topAnchor),
            detailBg.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        // Sidebar content
        let sideStack = NSStackView()
        sideStack.orientation = .vertical
        sideStack.alignment = .leading
        sideStack.spacing = 3
        sideStack.edgeInsets = NSEdgeInsets(top: 40, left: 10, bottom: 14, right: 10)
        sideStack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sideStack)
        NSLayoutConstraint.activate([
            sideStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sideStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sideStack.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sideStack.bottomAnchor.constraint(lessThanOrEqualTo: sidebar.bottomAnchor)
        ])

        // App identity header in sidebar
        let brandRow = NSStackView()
        brandRow.orientation = .horizontal
        brandRow.alignment = .centerY
        brandRow.spacing = 9
        brandRow.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 14, right: 6)

        let appIconView = NSImageView()
        appIconView.image = NSApp.applicationIconImage
        appIconView.imageScaling = .scaleProportionallyUpOrDown
        appIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            appIconView.widthAnchor.constraint(equalToConstant: 28),
            appIconView.heightAnchor.constraint(equalToConstant: 28)
        ])
        brandRow.addArrangedSubview(appIconView)

        let brandText = NSStackView()
        brandText.orientation = .vertical
        brandText.alignment = .leading
        brandText.spacing = 0

        let appName = NSTextField(labelWithString: "LumiShot")
        appName.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        appName.textColor = .labelColor
        brandText.addArrangedSubview(appName)

        let appVer = NSTextField(labelWithString: "v\(UpdateChecker.currentVersion)")
        appVer.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        appVer.textColor = .secondaryLabelColor
        brandText.addArrangedSubview(appVer)

        brandRow.addArrangedSubview(brandText)
        sideStack.addArrangedSubview(brandRow)

        // Navigation rows
        for pane in Pane.allCases {
            let row = SidebarTabRowView(
                title: pane.title,
                symbolName: pane.symbolName,
                badgeColor: pane.badgeColor
            )
            row.onClick = { [weak self] in
                self?.selectPane(pane, animated: false)
            }
            sidebarRows[pane] = row
            sideStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: sideStack.widthAnchor, constant: -20).isActive = true
        }

        // Right detail pane header
        let headerBar = NSView()
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        detailBg.addSubview(headerBar)

        let titleLbl = NSTextField(labelWithString: "")
        titleLbl.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        titleLbl.textColor = .labelColor
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        paneTitleLabel = titleLbl
        headerBar.addSubview(titleLbl)

        let actionHost = NSStackView()
        actionHost.orientation = .horizontal
        actionHost.alignment = .centerY
        actionHost.spacing = 8
        actionHost.translatesAutoresizingMaskIntoConstraints = false
        headerActionHost = actionHost
        headerBar.addSubview(actionHost)

        let headerSep = DynamicSurfaceView(background: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor.labelColor.withAlphaComponent(isDark ? 0.12 : 0.08)
        })
        headerSep.translatesAutoresizingMaskIntoConstraints = false
        detailBg.addSubview(headerSep)

        // Scrollable detail body
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        detailBg.addSubview(scroll)
        detailScrollView = scroll

        let docHost = SettingsFlippedView()
        docHost.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = docHost
        detailDocumentHost = docHost

        NSLayoutConstraint.activate([
            headerBar.leadingAnchor.constraint(equalTo: detailBg.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: detailBg.trailingAnchor),
            headerBar.topAnchor.constraint(equalTo: detailBg.topAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 52),

            titleLbl.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 22),
            titleLbl.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor, constant: 1),

            actionHost.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -22),
            actionHost.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),

            headerSep.leadingAnchor.constraint(equalTo: detailBg.leadingAnchor),
            headerSep.trailingAnchor.constraint(equalTo: detailBg.trailingAnchor),
            headerSep.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerSep.heightAnchor.constraint(equalToConstant: 1),

            scroll.leadingAnchor.constraint(equalTo: detailBg.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: detailBg.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: headerSep.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: detailBg.bottomAnchor),

            docHost.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])

        refreshSidebarAlertDots()
    }

    private func rebuildHeaderActions(for pane: Pane) {
        guard let host = headerActionHost else { return }
        for v in host.arrangedSubviews {
            host.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        switch pane {
        case .shortcuts:
            let resetBtn = makeCompactButton(title: L10n.tr("恢复默认", "Reset Defaults")) { [weak self] in
                self?.cancelShortcutRecording()
                self?.settings.resetShortcutsToDefault()
                self?.refreshShortcutsUI()
            }
            host.addArrangedSubview(resetBtn)
        case .permissions:
            let refreshBtn = makeCompactButton(title: L10n.tr("刷新状态", "Refresh")) { [weak self] in
                self?.refreshPermissionsUI()
            }
            host.addArrangedSubview(refreshBtn)
        case .general, .recording:
            break
        }
    }

    private func renderDetailPane(_ pane: Pane, animated: Bool) {
        guard let docHost = detailDocumentHost else { return }
        for sub in docHost.subviews { sub.removeFromSuperview() }
        clearControlReferences()

        let paneContent: NSView
        switch pane {
        case .general:     paneContent = buildGeneralPane()
        case .shortcuts:   paneContent = buildShortcutsPane()
        case .recording:   paneContent = buildRecordingPane()
        case .permissions: paneContent = buildPermissionsPane()
        }

        paneContent.translatesAutoresizingMaskIntoConstraints = false
        docHost.addSubview(paneContent)
        NSLayoutConstraint.activate([
            paneContent.leadingAnchor.constraint(equalTo: docHost.leadingAnchor),
            paneContent.trailingAnchor.constraint(equalTo: docHost.trailingAnchor),
            paneContent.topAnchor.constraint(equalTo: docHost.topAnchor),
            paneContent.bottomAnchor.constraint(equalTo: docHost.bottomAnchor)
        ])

        docHost.layoutSubtreeIfNeeded()
        detailScrollView?.contentView.scroll(to: .zero)
        detailScrollView?.reflectScrolledClipView(detailScrollView!.contentView)

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            paneContent.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                paneContent.animator().alphaValue = 1
            }
        }
    }

    private func clearControlReferences() {
        shortcutButtons.removeAll()
        shortcutClearButtons.removeAll()
        conflictBadges.removeAll()
        saveDirLabel = nil
        imageFormatSegmented = nil
        languagePopup = nil
        soundSwitch = nil
        autoSaveOnCopySwitch = nil
        historySwitch = nil
        previewSwitch = nil
        launchAtLoginSwitch = nil
        launchSubtitleLabel = nil
        videoFormatSegmented = nil
        fpsSegmented = nil
        countdownSwitch = nil
        sysAudioSwitch = nil
        micSwitch = nil
        cursorSwitch = nil
        clickRippleSwitch = nil
        keystrokeSwitch = nil
        screenPermPill = nil
        screenPermButton = nil
        micPermPill = nil
        micPermButton = nil
        axPermPill = nil
        axPermButton = nil
    }

    // MARK: - Pane 1: General & Startup

    private func buildGeneralPane() -> NSView {
        let stack = makePaneStack()

        // Group 1: Startup & Experience
        let launchSwitch = makeSwitch(action: #selector(launchAtLoginToggled))
        launchAtLoginSwitch = launchSwitch
        let loginBtn = makeCompactButton(title: L10n.tr("系统登录项…", "Login Items…")) {
            LaunchAtLoginManager.openLoginItemsSettings()
        }
        let launchTrailing = makeHorizontalPair([loginBtn, launchSwitch], spacing: 10)
        let (launchRow, launchSubLbl) = makeSettingRowWithSubtitleRef(
            title: L10n.tr("开机登录时自动启动", "Launch at Login"),
            subtitle: "",
            trailing: launchTrailing
        )
        launchSubtitleLabel = launchSubLbl

        let langPopup = NSPopUpButton()
        langPopup.controlSize = .regular
        for lang in AppLanguage.allCases { langPopup.addItem(withTitle: lang.displayName) }
        langPopup.target = self
        langPopup.action = #selector(languageChanged)
        langPopup.translatesAutoresizingMaskIntoConstraints = false
        langPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        languagePopup = langPopup

        let sSwitch = makeSwitch(action: #selector(soundToggled))
        soundSwitch = sSwitch

        addGroup(
            to: stack,
            title: L10n.tr("启动与体验", "Startup & Experience"),
            rows: [
                launchRow,
                makeSettingRow(
                    title: L10n.tr("界面语言", "Language"),
                    trailing: langPopup
                ),
                makeSettingRow(
                    title: L10n.tr("操作提示音", "Sound Effects"),
                    subtitle: L10n.tr("截图复制、保存与录屏开始/完成时播放提示音", "Play subtle audio feedback on capture and recording"),
                    trailing: sSwitch
                )
            ]
        )

        // Group 2: Capture & Saving
        let dirLbl = NSTextField(labelWithString: "")
        dirLbl.font = NSFont.systemFont(ofSize: 11.5)
        dirLbl.textColor = .secondaryLabelColor
        dirLbl.lineBreakMode = .byTruncatingMiddle
        dirLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        saveDirLabel = dirLbl

        let openDirBtn = makeCompactButton(title: L10n.tr("打开", "Open")) { [weak self] in
            guard let path = self?.settings.saveDirectoryPath else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
        }
        let chooseBtn = makeCompactButton(title: L10n.tr("更改…", "Change…")) { [weak self] in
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
        let dirActions = makeHorizontalPair([openDirBtn, chooseBtn], spacing: 6)

        let fmtSeg = makeEqualSegmentedControl(
            labels: ["PNG", "JPEG"],
            segmentWidth: 68,
            action: #selector(imageFormatChanged)
        )
        imageFormatSegmented = fmtSeg

        let autoSaveSw = makeSwitch(action: #selector(autoSaveToggled))
        autoSaveOnCopySwitch = autoSaveSw

        let prevSw = makeSwitch(action: #selector(previewToggled))
        previewSwitch = prevSw

        let histSw = makeSwitch(action: #selector(historyToggled))
        historySwitch = histSw

        addGroup(
            to: stack,
            title: L10n.tr("截图与保存", "Capture & Saving"),
            rows: [
                makeDirectoryRow(title: L10n.tr("默认保存目录", "Save Folder"), pathLabel: dirLbl, trailing: dirActions),
                makeSettingRow(
                    title: L10n.tr("默认图片格式", "Image Format"),
                    subtitle: L10n.tr("PNG 无损清晰，JPEG 文件体积更小", "PNG is lossless; JPEG creates smaller files"),
                    trailing: fmtSeg
                ),
                makeSettingRow(
                    title: L10n.tr("复制时自动静默保存", "Auto-Save on Copy"),
                    subtitle: L10n.tr("也可随时按 ⇧⌘S 快速保存到默认目录", "You can also press ⇧⌘S to quick-save anytime"),
                    trailing: autoSaveSw
                ),
                makeSettingRow(
                    title: L10n.tr("显示悬浮预览卡片", "Floating Capture Preview"),
                    subtitle: L10n.tr("复制或保存后在右下角弹出，支持拖拽分享", "Draggable preview card after copying or saving"),
                    trailing: prevSw
                ),
                makeSettingRow(
                    title: L10n.tr("保留最近 20 条截图历史", "Keep Capture History"),
                    subtitle: L10n.tr("关闭后暂停新增，已有记录仍可查看", "Turning off pauses recording while keeping older captures"),
                    trailing: histSw
                )
            ]
        )

        return stack
    }

    // MARK: - Pane 2: Shortcuts

    private func buildShortcutsPane() -> NSView {
        let stack = makePaneStack()

        let hint = NSTextField(wrappingLabelWithString: L10n.tr(
            "点击右侧按键胶囊后按下新组合键（需包含 ⌘ / ⌥ / ⇧ / ⌃ 之一），按 ESC 取消录制。",
            "Click a shortcut pill and press a new key combo (with ⌘ / ⌥ / ⇧ / ⌃). Press Esc to cancel."
        ))
        hint.font = NSFont.systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(hint)
        hint.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44).isActive = true

        var rows: [NSView] = []
        for action in ShortcutAction.allCases {
            let iconName: String
            switch action {
            case .capture:          iconName = "crop"
            case .repeatCapture:    iconName = "arrow.counterclockwise"
            case .scrollingCapture: iconName = "arrow.up.and.down.text.horizontal"
            case .recordScreen:     iconName = "record.circle"
            case .quickOCR:         iconName = "text.viewfinder"
            case .pinClipboard:     iconName = "pin"
            }

            let conflictBadge = makeConflictBadge()
            conflictBadge.isHidden = true
            conflictBadges[action] = conflictBadge

            let recorder = KeycapRecorderButton()
            recorder.onClick = { [weak self] in
                self?.handleShortcutButtonTap(for: action)
            }
            shortcutButtons[action] = recorder

            let clearBtn = makeIconClearButton(tooltip: L10n.tr("清除快捷键", "Clear Shortcut")) { [weak self] in
                self?.cancelShortcutRecording()
                self?.settings.setCombo(nil, for: action)
                self?.refreshShortcutsUI()
            }
            shortcutClearButtons[action] = clearBtn

            let trailing = makeHorizontalPair([conflictBadge, recorder, clearBtn], spacing: 8)
            rows.append(makeIconSettingRow(symbol: iconName, title: action.title, trailing: trailing))
        }

        addGroup(to: stack, title: nil, rows: rows)
        return stack
    }

    // MARK: - Pane 3: Recording & GIF

    private func buildRecordingPane() -> NSView {
        let stack = makePaneStack()

        // Group 1: Video & Format
        let vFmtSeg = makeEqualSegmentedControl(
            labels: ["MP4", "GIF"],
            segmentWidth: 68,
            action: #selector(videoFormatChanged)
        )
        videoFormatSegmented = vFmtSeg

        let fSeg = makeEqualSegmentedControl(
            labels: ["15 FPS", "30 FPS", "60 FPS"],
            segmentWidth: 62,
            action: #selector(fpsChanged)
        )
        fpsSegmented = fSeg

        let cdSwitch = makeSwitch(action: #selector(recordingSwitchesChanged))
        countdownSwitch = cdSwitch

        addGroup(
            to: stack,
            title: L10n.tr("视频与格式", "Video & Format"),
            rows: [
                makeSettingRow(
                    title: L10n.tr("导出格式", "Format"),
                    subtitle: L10n.tr("MP4 为 H.264 硬件编码，GIF 适合轻量演示", "H.264 hardware-encoded MP4 or lightweight GIF"),
                    trailing: vFmtSeg
                ),
                makeSettingRow(
                    title: L10n.tr("录制帧率", "Frame Rate"),
                    subtitle: L10n.tr("GIF 模式自动以最高 12 FPS 录制", "GIF recordings cap at 12 FPS automatically"),
                    trailing: fSeg
                ),
                makeSettingRow(
                    title: L10n.tr("录前 3-2-1 倒计时", "3-2-1 Countdown"),
                    subtitle: L10n.tr("开始录制前在选区中央显示倒计时浮窗", "Show a brief countdown before capture begins"),
                    trailing: cdSwitch
                )
            ]
        )

        // Group 2: Audio Capture
        let sysSw = makeSwitch(action: #selector(recordingSwitchesChanged))
        sysAudioSwitch = sysSw
        let micSw = makeSwitch(action: #selector(recordingSwitchesChanged))
        micSwitch = micSw

        addGroup(
            to: stack,
            title: L10n.tr("声音采集", "Audio"),
            rows: [
                makeSettingRow(
                    title: L10n.tr("录制系统内部声音", "System Audio"),
                    subtitle: L10n.tr("macOS 原生内录，无需安装虚拟声卡", "Native capture with no virtual audio driver"),
                    trailing: sysSw
                ),
                makeSettingRow(
                    title: L10n.tr("同步录制麦克风", "Microphone"),
                    subtitle: L10n.tr("需 macOS 15+，自动与系统声音混音为单轨", "Requires macOS 15+; mixed into a single audio track"),
                    trailing: micSw
                )
            ]
        )

        // Group 3: Presentation Effects
        let curSw = makeSwitch(action: #selector(recordingSwitchesChanged))
        cursorSwitch = curSw
        let clickSw = makeSwitch(action: #selector(recordingSwitchesChanged))
        clickRippleSwitch = clickSw
        let keySw = makeSwitch(action: #selector(keystrokeSwitchToggled))
        keystrokeSwitch = keySw

        addGroup(
            to: stack,
            title: L10n.tr("画面与演示特效", "Cursor & Overlays"),
            rows: [
                makeSettingRow(
                    title: L10n.tr("显示鼠标光标", "Show Mouse Cursor"),
                    trailing: curSw
                ),
                makeSettingRow(
                    title: L10n.tr("鼠标点击高亮涟漪", "Mouse Click Ripples"),
                    subtitle: L10n.tr("左键青蓝、右键橙色波纹提示", "Cyan ripple on left click, orange on right click"),
                    trailing: clickSw
                ),
                makeSettingRow(
                    title: L10n.tr("快捷键按键提示", "Shortcut Keystroke Overlay"),
                    subtitle: L10n.tr("仅显示组合键与功能键，不记录普通文本（需辅助功能）", "Shows shortcuts and function keys only (requires Accessibility)"),
                    trailing: keySw
                )
            ]
        )

        let tip = NSTextField(wrappingLabelWithString: L10n.tr(
            "提示：录制 MP4 后可在右下角悬浮预览中点击「转 GIF」截取任意 ≤30 秒片段导出。",
            "Tip: After recording MP4, click \"To GIF\" in the floating preview card to export any clip up to 30 seconds."
        ))
        tip.font = NSFont.systemFont(ofSize: 11.5)
        tip.textColor = .secondaryLabelColor
        stack.addArrangedSubview(tip)
        tip.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44).isActive = true

        return stack
    }

    // MARK: - Pane 4: Permissions & About

    private func buildPermissionsPane() -> NSView {
        let stack = makePaneStack()

        let sPill = PermissionStatusPill()
        let sBtn = makeCompactButton(title: L10n.tr("前往设置", "Open Settings")) {
            PermissionManager.requestScreenRecordingPermission()
            PermissionManager.openScreenRecordingSettings()
        }
        screenPermPill = sPill
        screenPermButton = sBtn

        let mPill = PermissionStatusPill()
        let mBtn = makeCompactButton(title: L10n.tr("请求授权", "Authorize")) { [weak self] in
            PermissionManager.requestMicrophonePermission { granted in
                if !granted { PermissionManager.openMicrophoneSettings() }
                self?.refreshPermissionsUI()
            }
        }
        micPermPill = mPill
        micPermButton = mBtn

        let aPill = PermissionStatusPill()
        let aBtn = makeCompactButton(title: L10n.tr("前往设置", "Open Settings")) {
            PermissionManager.requestAccessibilityPermission()
            PermissionManager.openAccessibilitySettings()
        }
        axPermPill = aPill
        axPermButton = aBtn

        addGroup(
            to: stack,
            title: L10n.tr("系统隐私权限", "System Permissions"),
            rows: [
                makeSettingRow(
                    title: L10n.tr("屏幕录制与系统录音", "Screen & System Audio"),
                    subtitle: L10n.tr("必需：用于截图、滚动长截图与录屏内录", "Required for screenshots, scrolling capture, and system audio"),
                    trailing: makeHorizontalPair([sPill, sBtn], spacing: 8)
                ),
                makeSettingRow(
                    title: L10n.tr("麦克风", "Microphone"),
                    subtitle: L10n.tr("可选：仅在开启「同步录制麦克风」时需要", "Optional: needed only when recording microphone audio"),
                    trailing: makeHorizontalPair([mPill, mBtn], spacing: 8)
                ),
                makeSettingRow(
                    title: L10n.tr("辅助功能", "Accessibility"),
                    subtitle: L10n.tr("可选：仅在长截图「自动滚动」或「按键提示」时需要", "Optional: needed only for Auto-Scroll and keystroke overlays"),
                    trailing: makeHorizontalPair([aPill, aBtn], spacing: 8)
                )
            ]
        )

        // About card
        let aboutRow = NSView()
        aboutRow.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false

        let metaStack = NSStackView()
        metaStack.orientation = .vertical
        metaStack.alignment = .leading
        metaStack.spacing = 3
        metaStack.translatesAutoresizingMaskIntoConstraints = false

        let nameLbl = NSTextField(labelWithString: "LumiShot  v\(UpdateChecker.currentVersion)")
        nameLbl.font = NSFont.systemFont(ofSize: 14.5, weight: .semibold)
        nameLbl.textColor = .labelColor
        metaStack.addArrangedSubview(nameLbl)

        let subLbl = NSTextField(labelWithString: L10n.tr("MIT 免费开源 · 100% 本地离线原生 macOS 工具", "MIT Open Source · 100% Offline Native macOS Utility"))
        subLbl.font = NSFont.systemFont(ofSize: 11.5)
        subLbl.textColor = .secondaryLabelColor
        metaStack.addArrangedSubview(subLbl)

        let updateBtn = makeCompactButton(title: L10n.tr("检查更新", "Check for Updates")) {
            UpdateChecker.shared.checkForUpdates(silentIfLatest: false)
        }
        updateBtn.translatesAutoresizingMaskIntoConstraints = false
        updateBtn.setContentHuggingPriority(.required, for: .horizontal)
        updateBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        aboutRow.addSubview(icon)
        aboutRow.addSubview(metaStack)
        aboutRow.addSubview(updateBtn)

        NSLayoutConstraint.activate([
            aboutRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),

            icon.leadingAnchor.constraint(equalTo: aboutRow.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: aboutRow.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 44),
            icon.heightAnchor.constraint(equalToConstant: 44),

            metaStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            metaStack.centerYAnchor.constraint(equalTo: aboutRow.centerYAnchor),
            metaStack.trailingAnchor.constraint(lessThanOrEqualTo: updateBtn.leadingAnchor, constant: -14),

            updateBtn.trailingAnchor.constraint(equalTo: aboutRow.trailingAnchor, constant: -16),
            updateBtn.centerYAnchor.constraint(equalTo: aboutRow.centerYAnchor)
        ])

        addGroup(to: stack, title: L10n.tr("关于", "About"), rows: [aboutRow])

        return stack
    }

    // MARK: - Actions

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
        guard let sw = launchAtLoginSwitch else { return }
        let enable = (sw.state == .on)
        if let err = LaunchAtLoginManager.setEnabled(enable) {
            let alert = NSAlert()
            alert.messageText = L10n.tr("设置开机自启动失败", "Could not change Launch at Login")
            alert.informativeText = err.localizedDescription
            alert.runModal()
        }
        refreshGeneralUI()
    }

    @objc private func imageFormatChanged() {
        guard let seg = imageFormatSegmented else { return }
        let idx = seg.selectedSegment
        if idx >= 0 && idx < ImageSaveFormat.allCases.count {
            settings.imageFormat = ImageSaveFormat.allCases[idx]
        }
    }

    @objc private func soundToggled() {
        if let sw = soundSwitch { settings.playCaptureSound = (sw.state == .on) }
    }

    @objc private func autoSaveToggled() {
        if let sw = autoSaveOnCopySwitch { settings.autoSaveOnCopy = (sw.state == .on) }
    }

    @objc private func historyToggled() {
        if let sw = historySwitch { CaptureHistoryManager.shared.isEnabled = (sw.state == .on) }
    }

    @objc private func previewToggled() {
        guard let sw = previewSwitch else { return }
        settings.showCapturePreview = (sw.state == .on)
        if !settings.showCapturePreview { CapturePreviewPanel.dismissScreenshot() }
    }

    @objc private func languageChanged() {
        guard let popup = languagePopup else { return }
        let idx = popup.indexOfSelectedItem
        if idx >= 0 && idx < AppLanguage.allCases.count {
            settings.appLanguage = AppLanguage.allCases[idx]
            let current = selectedPane
            buildShellUI()
            selectPane(current, animated: false)
        }
    }

    @objc private func videoFormatChanged() {
        guard let seg = videoFormatSegmented else { return }
        let idx = seg.selectedSegment
        if idx >= 0 && idx < VideoSaveFormat.allCases.count {
            settings.videoFormat = VideoSaveFormat.allCases[idx]
            refreshRecordingUI()
        }
    }

    @objc private func fpsChanged() {
        guard let seg = fpsSegmented else { return }
        let values = [15, 30, 60]
        let idx = seg.selectedSegment
        if idx >= 0 && idx < values.count {
            settings.recordingFPS = values[idx]
        }
    }

    @objc private func recordingSwitchesChanged() {
        if let sw = countdownSwitch { settings.recordingCountdown = (sw.state == .on) }
        if let sw = sysAudioSwitch, sw.isEnabled { settings.recordSystemAudio = (sw.state == .on) }
        if let sw = micSwitch, sw.isEnabled { settings.recordMicrophone = (sw.state == .on) }
        if let sw = cursorSwitch { settings.showCursorInRecording = (sw.state == .on) }
        if let sw = clickRippleSwitch { settings.showClicksInRecording = (sw.state == .on) }
    }

    @objc private func keystrokeSwitchToggled() {
        guard let sw = keystrokeSwitch else { return }
        let enable = (sw.state == .on)
        if enable && !PermissionManager.hasAccessibilityPermission {
            let alert = NSAlert()
            alert.messageText = L10n.tr("按键提示需要“辅助功能”权限", "Keystroke display requires Accessibility access")
            alert.informativeText = L10n.tr(
                "为了在录屏时捕获并显示组合快捷键（仅显示组合键与功能键，不记录普通文本输入），请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 LumiShot。",
                "Allow LumiShot in System Settings → Privacy & Security → Accessibility to display shortcuts and function keys during recording. Ordinary text input is not shown."
            )
            alert.addButton(withTitle: L10n.tr("打开系统设置", "Open System Settings"))
            alert.addButton(withTitle: L10n.tr("仍然开启", "Enable Anyway"))
            if alert.runModal() == .alertFirstButtonReturn {
                PermissionManager.requestAccessibilityPermission()
                PermissionManager.openAccessibilitySettings()
            }
        }
        settings.showKeystrokesInRecording = enable
    }

    // MARK: - Refresh State

    private func refreshAllUI() {
        refreshSidebarAlertDots()
        refreshGeneralUI()
        refreshShortcutsUI()
        refreshRecordingUI()
        refreshPermissionsUI()
    }

    private func refreshSidebarAlertDots() {
        sidebarRows[.shortcuts]?.alertColor = GlobalHotkeyManager.shared.failedActions.isEmpty ? nil : .systemRed
        sidebarRows[.permissions]?.alertColor = PermissionManager.hasScreenRecordingPermission ? nil : .systemOrange
    }

    private func refreshGeneralUI() {
        saveDirLabel?.stringValue = settings.saveDirectoryPath
        if let idx = ImageSaveFormat.allCases.firstIndex(of: settings.imageFormat) {
            imageFormatSegmented?.selectedSegment = idx
        }
        if let langIdx = AppLanguage.allCases.firstIndex(of: settings.appLanguage) {
            languagePopup?.selectItem(at: langIdx)
        }
        soundSwitch?.state = settings.playCaptureSound ? .on : .off
        autoSaveOnCopySwitch?.state = settings.autoSaveOnCopy ? .on : .off
        historySwitch?.state = settings.keepCaptureHistory ? .on : .off
        previewSwitch?.state = settings.showCapturePreview ? .on : .off
        launchAtLoginSwitch?.state = LaunchAtLoginManager.isEnabled ? .on : .off
        launchSubtitleLabel?.stringValue = L10n.tr(
            "当前状态：\(LaunchAtLoginManager.statusDescription)",
            "Status: \(LaunchAtLoginManager.statusDescription)"
        )
    }

    private func refreshShortcutsUI() {
        let failed = GlobalHotkeyManager.shared.failedActions
        for action in ShortcutAction.allCases {
            guard let btn = shortcutButtons[action] else { continue }
            let combo = settings.combo(for: action)
            if recordingAction == action {
                btn.configure(text: L10n.tr("请按下快捷键…", "Press shortcut…"), isRecording: true, isEmpty: false)
            } else if let combo {
                btn.configure(text: combo.displayString, isRecording: false, isEmpty: false)
            } else {
                btn.configure(text: L10n.tr("点击设置", "Record"), isRecording: false, isEmpty: true)
            }
            // Keep clear button's slot reserved so all keycap pills align vertically in one crisp column
            let canClear = (combo != nil || recordingAction == action)
            shortcutClearButtons[action]?.alphaValue = canClear ? 1.0 : 0.0
            shortcutClearButtons[action]?.isEnabled = canClear
            conflictBadges[action]?.isHidden = !failed.contains(action)
        }
    }

    private func refreshRecordingUI() {
        if let idx = VideoSaveFormat.allCases.firstIndex(of: settings.videoFormat) {
            videoFormatSegmented?.selectedSegment = idx
        }
        let fpsIdx = [15, 30, 60].firstIndex(of: settings.recordingFPS) ?? 1
        fpsSegmented?.selectedSegment = fpsIdx

        let isGIF = (settings.videoFormat == .gif)
        fpsSegmented?.isEnabled = !isGIF
        sysAudioSwitch?.isEnabled = !isGIF
        micSwitch?.isEnabled = settings.videoFormat.supportsMicrophone

        countdownSwitch?.state = settings.recordingCountdown ? .on : .off
        sysAudioSwitch?.state = (sysAudioSwitch?.isEnabled == true && settings.recordSystemAudio) ? .on : .off
        micSwitch?.state = (micSwitch?.isEnabled == true && settings.recordMicrophone) ? .on : .off
        cursorSwitch?.state = settings.showCursorInRecording ? .on : .off
        clickRippleSwitch?.state = settings.showClicksInRecording ? .on : .off
        keystrokeSwitch?.state = settings.showKeystrokesInRecording ? .on : .off
    }

    private func refreshPermissionsUI() {
        refreshSidebarAlertDots()

        let screenOK = PermissionManager.hasScreenRecordingPermission
        screenPermPill?.update(
            state: screenOK ? .granted : .required,
            text: screenOK ? L10n.tr("已授权", "Granted") : L10n.tr("未授权", "Required")
        )
        screenPermButton?.isHidden = screenOK

        let micSupported = VideoSaveFormat.mp4.supportsMicrophone
        let micOK = micSupported && PermissionManager.hasMicrophonePermission
        if !micSupported {
            micPermPill?.update(state: .optional, text: L10n.tr("需 macOS 15+", "macOS 15+"))
            micPermButton?.isHidden = true
        } else {
            micPermPill?.update(
                state: micOK ? .granted : .optional,
                text: micOK ? L10n.tr("已授权", "Granted") : L10n.tr("未开启", "Not Set")
            )
            micPermButton?.isHidden = micOK
        }

        let axOK = PermissionManager.hasAccessibilityPermission
        axPermPill?.update(
            state: axOK ? .granted : .optional,
            text: axOK ? L10n.tr("已授权", "Granted") : L10n.tr("未开启", "Optional")
        )
        axPermButton?.isHidden = axOK
    }

    // MARK: - Apple Grouped Form Builders

    private func makePaneStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 22, bottom: 22, right: 22)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func addGroup(to parent: NSStackView, title: String?, rows: [NSView]) {
        let section = NSStackView()
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 6
        section.translatesAutoresizingMaskIntoConstraints = false

        if let title {
            let lbl = NSTextField(labelWithString: title)
            lbl.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            lbl.textColor = .secondaryLabelColor
            let headerWrap = NSView()
            headerWrap.translatesAutoresizingMaskIntoConstraints = false
            lbl.translatesAutoresizingMaskIntoConstraints = false
            headerWrap.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor, constant: 4),
                lbl.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor),
                lbl.topAnchor.constraint(equalTo: headerWrap.topAnchor),
                lbl.bottomAnchor.constraint(equalTo: headerWrap.bottomAnchor)
            ])
            section.addArrangedSubview(headerWrap)
        }

        let card = DynamicSurfaceView(
            background: { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark ? NSColor.white.withAlphaComponent(0.055) : NSColor.controlBackgroundColor
            },
            border: { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return NSColor.labelColor.withAlphaComponent(isDark ? 0.12 : 0.08)
            },
            borderWidth: 0.6,
            cornerRadius: 10
        )
        card.translatesAutoresizingMaskIntoConstraints = false

        let rowsStack = NSStackView()
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(rowsStack)
        pinEdges(rowsStack, to: card)

        for (index, row) in rows.enumerated() {
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true

            if index < rows.count - 1 {
                let sepWrap = NSView()
                sepWrap.translatesAutoresizingMaskIntoConstraints = false
                let sep = DynamicSurfaceView(background: { appearance in
                    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    return NSColor.labelColor.withAlphaComponent(isDark ? 0.09 : 0.07)
                })
                sep.translatesAutoresizingMaskIntoConstraints = false
                sepWrap.addSubview(sep)
                NSLayoutConstraint.activate([
                    sepWrap.heightAnchor.constraint(equalToConstant: 1),
                    sep.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor, constant: 14),
                    sep.trailingAnchor.constraint(equalTo: sepWrap.trailingAnchor, constant: -14),
                    sep.topAnchor.constraint(equalTo: sepWrap.topAnchor),
                    sep.bottomAnchor.constraint(equalTo: sepWrap.bottomAnchor)
                ])
                rowsStack.addArrangedSubview(sepWrap)
                sepWrap.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            }
        }

        section.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true

        parent.addArrangedSubview(section)
        section.widthAnchor.constraint(equalTo: parent.widthAnchor, constant: -44).isActive = true
    }

    private func makeSettingRow(title: String, subtitle: String? = nil, trailing: NSView) -> NSView {
        makeSettingRowWithSubtitleRef(title: title, subtitle: subtitle, trailing: trailing).0
    }

    private func makeSettingRowWithSubtitleRef(
        title: String,
        subtitle: String?,
        trailing: NSView
    ) -> (NSView, NSTextField?) {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let tLbl = NSTextField(labelWithString: title)
        tLbl.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        tLbl.textColor = .labelColor
        tLbl.lineBreakMode = .byTruncatingTail
        tLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.addArrangedSubview(tLbl)

        var subRef: NSTextField?
        if let subtitle {
            let sLbl = NSTextField(labelWithString: subtitle)
            sLbl.font = NSFont.systemFont(ofSize: 11)
            sLbl.textColor = .secondaryLabelColor
            sLbl.lineBreakMode = .byTruncatingTail
            sLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            textStack.addArrangedSubview(sLbl)
            subRef = sLbl
        }

        trailing.translatesAutoresizingMaskIntoConstraints = false
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addSubview(textStack)
        row.addSubview(trailing)

        let minH: CGFloat = (subtitle == nil) ? 42 : 52
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: minH),

            textStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 9),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -9),
            textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            trailing.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            trailing.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        return (row, subRef)
    }

    private func makeDirectoryRow(title: String, pathLabel: NSTextField, trailing: NSView) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let tLbl = NSTextField(labelWithString: title)
        tLbl.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        tLbl.textColor = .labelColor
        textStack.addArrangedSubview(tLbl)
        textStack.addArrangedSubview(pathLabel)

        trailing.translatesAutoresizingMaskIntoConstraints = false
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addSubview(textStack)
        row.addSubview(trailing)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),

            textStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 9),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -9),
            textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            trailing.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            trailing.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        return row
    }

    private func makeIconSettingRow(symbol: String, title: String, trailing: NSView) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium)) {
            iconView.image = sym
        }
        iconView.contentTintColor = .secondaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let tLbl = NSTextField(labelWithString: title)
        tLbl.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        tLbl.textColor = .labelColor
        tLbl.lineBreakMode = .byTruncatingTail
        tLbl.translatesAutoresizingMaskIntoConstraints = false
        tLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        trailing.translatesAutoresizingMaskIntoConstraints = false
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addSubview(iconView)
        row.addSubview(tLbl)
        row.addSubview(trailing)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 44),

            iconView.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            tLbl.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            tLbl.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -14),
            tLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            trailing.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            trailing.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        return row
    }

    private func makeEqualSegmentedControl(labels: [String], segmentWidth: CGFloat, action: Selector) -> NSSegmentedControl {
        let seg = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: self, action: action)
        seg.segmentStyle = .rounded
        seg.controlSize = .regular
        for i in 0..<labels.count {
            seg.setWidth(segmentWidth, forSegment: i)
        }
        return seg
    }

    private func makeSwitch(action: Selector) -> NSSwitch {
        let sw = NSSwitch()
        sw.controlSize = .small
        sw.target = self
        sw.action = action
        return sw
    }

    private func makeCompactButton(title: String, action: @escaping () -> Void) -> ActionButton {
        let btn = ActionButton()
        btn.title = title
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.onClick = action
        return btn
    }

    private func makeIconClearButton(tooltip: String, action: @escaping () -> Void) -> ActionButton {
        let btn = ActionButton()
        btn.isBordered = false
        btn.title = ""
        btn.toolTip = tooltip
        btn.setAccessibilityLabel(tooltip)
        if let img = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) {
            btn.image = img
        }
        btn.contentTintColor = .tertiaryLabelColor
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 18),
            btn.heightAnchor.constraint(equalToConstant: 18)
        ])
        btn.onClick = action
        return btn
    }

    private func makeConflictBadge() -> NSView {
        let pill = DynamicSurfaceView(
            background: { _ in NSColor.systemRed.withAlphaComponent(0.14) },
            border: { _ in NSColor.systemRed.withAlphaComponent(0.32) },
            borderWidth: 0.6,
            cornerRadius: 9
        )
        pill.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)
        stack.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(stack)
        pinEdges(stack, to: pill)

        if let sym = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)) {
            let iv = NSImageView(image: sym)
            iv.contentTintColor = .systemRed
            stack.addArrangedSubview(iv)
        }
        let lbl = NSTextField(labelWithString: L10n.tr("已被占用", "In Use"))
        lbl.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        lbl.textColor = .systemRed
        stack.addArrangedSubview(lbl)
        return pill
    }

    private func makeHorizontalPair(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = spacing
        return s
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

// MARK: - Custom Apple HIG Support Views

private final class SettingsPanelWindow: NSWindow {
    var onSelectPaneIndex: ((Int) -> Void)?
    var onEscapePressed: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let ch = event.charactersIgnoringModifiers, let digit = Int(ch), digit >= 1 && digit <= 4 {
            onSelectPaneIndex?(digit - 1)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if onEscapePressed?() == true { return }
        close()
    }
}

/// Layer-backed NSView that re-evaluates dynamic NSColors automatically when macOS switches Light/Dark mode.
private final class DynamicSurfaceView: NSView {
    private let backgroundProvider: (NSAppearance) -> NSColor
    private let borderProvider: ((NSAppearance) -> NSColor)?
    private let borderWidthValue: CGFloat
    private let cornerRadiusValue: CGFloat

    override var wantsUpdateLayer: Bool { true }

    init(
        background: @escaping (NSAppearance) -> NSColor,
        border: ((NSAppearance) -> NSColor)? = nil,
        borderWidth: CGFloat = 0,
        cornerRadius: CGFloat = 0
    ) {
        self.backgroundProvider = background
        self.borderProvider = border
        self.borderWidthValue = borderWidth
        self.cornerRadiusValue = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        let appearance = effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = backgroundProvider(appearance).cgColor
            layer?.cornerRadius = cornerRadiusValue
            if let borderProvider {
                layer?.borderColor = borderProvider(appearance).cgColor
                layer?.borderWidth = borderWidthValue
            }
        }
    }
}

/// Apple System Settings-style sidebar navigation row:
/// colored rounded-square SF Symbol badge, native accent selection pill with white text,
/// subtle hover highlight, and optional status indicator dot.
private final class SidebarTabRowView: NSView {
    var onClick: (() -> Void)?
    var isSelected = false {
        didSet { updateVisualState() }
    }
    var alertColor: NSColor? {
        didSet { updateAlertDot() }
    }

    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private let badgeView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let alertDot = NSView()

    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(title: String, symbolName: String, badgeColor: NSColor) {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        badgeView.wantsLayer = true
        badgeView.layer?.backgroundColor = badgeColor.cgColor
        badgeView.layer?.cornerRadius = 5.5
        badgeView.translatesAutoresizingMaskIntoConstraints = false

        if let sym = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .semibold)) {
            let iv = NSImageView(image: sym)
            iv.contentTintColor = .white
            iv.translatesAutoresizingMaskIntoConstraints = false
            badgeView.addSubview(iv)
            NSLayoutConstraint.activate([
                iv.centerXAnchor.constraint(equalTo: badgeView.centerXAnchor),
                iv.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor)
            ])
        }

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        alertDot.wantsLayer = true
        alertDot.layer?.cornerRadius = 3.5
        alertDot.isHidden = true
        alertDot.translatesAutoresizingMaskIntoConstraints = false

        addSubview(badgeView)
        addSubview(titleLabel)
        addSubview(alertDot)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),

            badgeView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            badgeView.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeView.widthAnchor.constraint(equalToConstant: 22),
            badgeView.heightAnchor.constraint(equalToConstant: 22),

            titleLabel.leadingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: 9),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: alertDot.leadingAnchor, constant: -6),

            alertDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            alertDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            alertDot.widthAnchor.constraint(equalToConstant: 7),
            alertDot.heightAnchor.constraint(equalToConstant: 7)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateVisualState()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateVisualState()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 7
            if isSelected {
                layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                badgeView.layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
                badgeView.layer?.borderWidth = 0.6
            } else if isHovered {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
                badgeView.layer?.borderWidth = 0
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                badgeView.layer?.borderWidth = 0
            }
            if let c = alertColor {
                alertDot.layer?.backgroundColor = (isSelected ? NSColor.white : c).cgColor
            }
        }
    }

    private func updateVisualState() {
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: isSelected ? .medium : .regular)
        titleLabel.textColor = isSelected ? .white : .labelColor
        needsDisplay = true
    }

    private func updateAlertDot() {
        alertDot.isHidden = (alertColor == nil)
        needsDisplay = true
    }
}

/// Fixed-width tactile macOS keycap-styled shortcut recorder button with hover & active recording ring.
private final class KeycapRecorderButton: NSView {
    var onClick: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private var isRecordingState = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        label.alignment = .center
        label.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            widthAnchor.constraint(equalToConstant: 118),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(text: String, isRecording: Bool, isEmpty: Bool) {
        self.isRecordingState = isRecording
        label.stringValue = text
        label.font = isRecording
            ? NSFont.systemFont(ofSize: 11.5, weight: .medium)
            : (isEmpty ? NSFont.systemFont(ofSize: 11.5, weight: .regular) : NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold))
        label.textColor = isRecording ? .controlAccentColor : (isEmpty ? .tertiaryLabelColor : .labelColor)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 6
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isRecordingState {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
                layer?.borderColor = NSColor.controlAccentColor.cgColor
                layer?.borderWidth = 1.5
            } else {
                let baseBg = isDark
                    ? NSColor.white.withAlphaComponent(isHovered ? 0.12 : 0.075)
                    : (isHovered ? NSColor.white : NSColor.controlBackgroundColor)
                layer?.backgroundColor = baseBg.cgColor
                layer?.borderColor = NSColor.labelColor.withAlphaComponent(
                    isDark ? (isHovered ? 0.28 : 0.16) : (isHovered ? 0.22 : 0.13)
                ).cgColor
                layer?.borderWidth = 0.8
            }
        }
    }
}

/// Crisp SF Symbol permission status pill (replaces raw emoji indicators).
private final class PermissionStatusPill: NSView {
    enum State {
        case granted
        case required
        case optional
    }

    private var currentState: State = .optional
    private let iconView = NSImageView()
    private let textLabel = NSTextField(labelWithString: "")

    override var wantsUpdateLayer: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        iconView.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(iconView)

        textLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        stack.addArrangedSubview(textLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(state: State, text: String) {
        currentState = state
        textLabel.stringValue = text
        let symbol: String
        let tint: NSColor
        switch state {
        case .granted:
            symbol = "checkmark.circle.fill"
            tint = .systemGreen
        case .required:
            symbol = "exclamationmark.circle.fill"
            tint = .systemOrange
        case .optional:
            symbol = "circle.dashed"
            tint = .secondaryLabelColor
        }
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        iconView.contentTintColor = tint
        textLabel.textColor = tint
        needsDisplay = true
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 10
            let bg: NSColor
            switch currentState {
            case .granted:  bg = NSColor.systemGreen.withAlphaComponent(0.14)
            case .required: bg = NSColor.systemOrange.withAlphaComponent(0.16)
            case .optional: bg = NSColor.labelColor.withAlphaComponent(0.06)
            }
            layer?.backgroundColor = bg.cgColor
        }
    }
}

private final class SettingsFlippedView: NSView {
    override var isFlipped: Bool { true }
}
