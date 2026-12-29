import Foundation
import AppKit
import LumiShotCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private let captureCoordinator = CaptureSessionCoordinator()
    private var lastRegion: CaptureRegion?
    private let captureActions = ImageIOHelper.captureActions
    private var isRecording = false
    private var recordingTimeText = "00:00"

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Single-instance guard: prevent duplicate menu bar icons and hotkey conflicts
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                FloatingHUDToast.show(
                    L10n.tr("LumiShot 已在后台运行，请查看顶部菜单栏图标", "LumiShot is already running in the menu bar"),
                    icon: "info.circle.fill",
                    duration: 2.2
                )
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                    NSApp.terminate(nil)
                }
                return
            }
        }

        // Sync language preference on launch
        L10n.currentLanguage = AppSettingsStore.shared.appLanguage

        // Keep LumiShot as a clean menu-bar accessory app
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        setupStatusBar()
        setupHotkeys()

        ScreenRecorderController.shared.onRecordingStateChanged = { [weak self] recording in
            self?.isRecording = recording
            if !recording { self?.recordingTimeText = "00:00" }
            self?.updateStatusBarIcon()
        }
        ScreenRecorderController.shared.onRecordingTimeUpdated = { [weak self] formatted in
            self?.recordingTimeText = formatted
            self?.updateStatusBarIcon()
        }

        let failed = GlobalHotkeyManager.shared.failedActions
        if !failed.isEmpty {
            let names = failed.compactMap { AppSettingsStore.shared.combo(for: $0)?.displayString }.sorted().joined(separator: "、")
            FloatingHUDToast.show(
                L10n.tr("快捷键 \(names) 已被其他应用占用，请在设置中修改", "Shortcut \(names) is in use by another app—change it in Settings"),
                icon: "exclamationmark.triangle.fill",
                duration: 4.0
            )
        } else {
            let shortcutStr = AppSettingsStore.shared.combo(for: .capture)?.displayString ?? "⌥A"
            FloatingHUDToast.show(
                L10n.tr("LumiShot v\(UpdateChecker.currentVersion) 已就绪（快捷键 \(shortcutStr)）", "LumiShot v\(UpdateChecker.currentVersion) Ready (Shortcut \(shortcutStr))"),
                icon: "camera.viewfinder",
                duration: 2.2
            )
        }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let recorder = ScreenRecorderController.shared
        guard recorder.hasActiveSession || captureActions.wait(timeout: .now()) == .timedOut else {
            return .terminateNow
        }
        Task { @MainActor in
            await recorder.stopRecordingAndWait(presentPreview: false)
            captureActions.notify(queue: .main) {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.tr("退出 LumiShot", "Quit LumiShot"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // Edit Menu (enables native ⌘C/V/X/A/Z/⇧⌘Z in NSTextField & NSTextView across all windows)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: L10n.tr("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: L10n.tr("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.tr("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.tr("复制", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.tr("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.tr("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // Window Menu (enables native ⌘W close & ⌘M minimize on titled windows)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: L10n.tr("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: L10n.tr("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarIcon()
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        rebuildMenu()
    }

    public func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func updateStatusBarIcon() {
        guard let button = statusItem.button else { return }
        if isRecording {
            let img = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: L10n.tr("录屏中", "Recording"))
            img?.isTemplate = false
            button.image = img?.withSymbolConfiguration(.init(paletteColors: [.systemRed])) ?? img
            button.title = " \(recordingTimeText)"
        } else {
            let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "LumiShot")
            img?.isTemplate = true
            button.image = img
            button.title = ""
        }
    }

    private func menuIcon(_ symbolName: String, tint: NSColor? = nil) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
        guard let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) else {
            return nil
        }
        if let tint {
            let colored = base.withSymbolConfiguration(.init(paletteColors: [tint])) ?? base
            colored.isTemplate = false
            return colored
        }
        base.isTemplate = true
        return base
    }

    private func makeMenuItem(
        title: String,
        symbol: String? = nil,
        tint: NSColor? = nil,
        action: Selector? = nil,
        shortcut: ShortcutAction? = nil,
        keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        if action != nil { item.target = self }
        if let symbol { item.image = menuIcon(symbol, tint: tint) }
        if let shortcut, let combo = AppSettingsStore.shared.combo(for: shortcut), !combo.menuKeyEquivalent.isEmpty {
            item.keyEquivalent = combo.menuKeyEquivalent
            item.keyEquivalentModifierMask = combo.menuModifierMask
        } else if let modifiers {
            item.keyEquivalentModifierMask = modifiers
        }
        return item
    }

    private func roundedMenuThumbnail(for entry: CaptureHistoryEntry) -> NSImage? {
        guard let raw = CaptureHistoryManager.shared.loadThumbnail(for: entry, maxSide: 36) else { return nil }
        let targetSize = NSSize(width: 28, height: 20)
        let rendered = NSImage(size: targetSize, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            NSColor.black.withAlphaComponent(0.08).setFill()
            rect.fill()
            // Aspect-fill crop so every thumbnail aligns identically in the menu column
            let imgSize = raw.size
            let scale = max(rect.width / max(1, imgSize.width), rect.height / max(1, imgSize.height))
            let drawW = imgSize.width * scale
            let drawH = imgSize.height * scale
            let drawRect = NSRect(
                x: (rect.width - drawW) / 2,
                y: (rect.height - drawH) / 2,
                width: drawW,
                height: drawH
            )
            raw.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()

            NSColor.labelColor.withAlphaComponent(0.16).setStroke()
            path.lineWidth = 0.8
            path.stroke()
            return true
        }
        rendered.isTemplate = false
        return rendered
    }

    private func rebuildMenu() {
        let menu = statusMenu
        menu.removeAllItems()
        menu.minimumWidth = 236

        if isRecording {
            menu.addItem(.sectionHeader(title: L10n.tr("正在录屏 · \(recordingTimeText)", "Recording · \(recordingTimeText)")))
            menu.addItem(makeMenuItem(
                title: L10n.tr("停止录屏并保存", "Stop Recording & Save"),
                symbol: "stop.circle.fill",
                tint: .systemRed,
                action: #selector(stopRecordingAction),
                shortcut: .recordScreen
            ))
            menu.addItem(makeMenuItem(
                title: L10n.tr("暂停 / 继续录屏", "Pause / Resume Recording"),
                symbol: "pause.circle",
                action: #selector(togglePauseRecordingAction)
            ))
            menu.addItem(.separator())
        }

        // Section 1: Capture
        menu.addItem(.sectionHeader(title: L10n.tr("捕获", "Capture")))
        menu.addItem(makeMenuItem(
            title: L10n.tr("区域 / 窗口截图", "Region / Window Capture"),
            symbol: "crop",
            action: #selector(startScreenshot),
            shortcut: .capture
        ))
        menu.addItem(makeMenuItem(
            title: ShortcutAction.repeatCapture.title,
            symbol: "arrow.counterclockwise",
            action: #selector(repeatCapture),
            shortcut: .repeatCapture
        ))

        let delayMenuItem = makeMenuItem(title: L10n.tr("延时截图", "Delayed Capture"), symbol: "timer")
        let delaySub = NSMenu()
        delaySub.addItem(makeMenuItem(title: L10n.tr("3 秒后截图", "Capture in 3 Seconds"), symbol: "3.circle", action: #selector(startDelayedScreenshot3s)))
        delaySub.addItem(makeMenuItem(title: L10n.tr("5 秒后截图", "Capture in 5 Seconds"), symbol: "5.circle", action: #selector(startDelayedScreenshot5s)))
        delayMenuItem.submenu = delaySub
        menu.addItem(delayMenuItem)

        menu.addItem(makeMenuItem(
            title: L10n.tr("滚动长截图", "Scrolling Capture"),
            symbol: "arrow.up.and.down.text.horizontal",
            action: #selector(startScrollingCapture),
            shortcut: .scrollingCapture
        ))

        let recMenuItem = makeMenuItem(title: L10n.tr("屏幕录制", "Screen Recording"), symbol: "record.circle")
        let recSub = NSMenu()
        recSub.addItem(makeMenuItem(
            title: L10n.tr("区域录屏", "Record Region"),
            symbol: "rectangle.dashed",
            action: #selector(startRegionRecording),
            shortcut: .recordScreen
        ))
        recSub.addItem(makeMenuItem(
            title: L10n.tr("窗口录屏…", "Record Window…"),
            symbol: "macwindow",
            action: #selector(startWindowRecording)
        ))
        recSub.addItem(makeMenuItem(
            title: L10n.tr("全屏录屏", "Record Fullscreen"),
            symbol: "display",
            action: #selector(startFullscreenRecording)
        ))
        recMenuItem.submenu = recSub
        menu.addItem(recMenuItem)

        menu.addItem(.separator())

        // Section 2: Quick Tools
        menu.addItem(.sectionHeader(title: L10n.tr("快捷工具", "Tools")))
        menu.addItem(makeMenuItem(
            title: L10n.tr("OCR 文字识别", "Quick OCR"),
            symbol: "text.viewfinder",
            action: #selector(startQuickOCR),
            shortcut: .quickOCR
        ))
        menu.addItem(makeMenuItem(
            title: L10n.tr("剪贴板贴图", "Pin from Clipboard"),
            symbol: "pin",
            action: #selector(pinFromClipboard),
            shortcut: .pinClipboard
        ))
        menu.addItem(makeMenuItem(
            title: L10n.tr("剪贴板美化…", "Beautify Clipboard…"),
            symbol: "sparkles",
            action: #selector(beautifyFromClipboard)
        ))

        let activePins = PinWindowManager.shared.activeCount
        if activePins > 0 {
            menu.addItem(makeMenuItem(
                title: L10n.tr("关闭所有贴图 (\(activePins))", "Close All Pins (\(activePins))"),
                symbol: "pin.slash",
                action: #selector(closeAllPins)
            ))
        }

        // Recent Captures History Submenu
        let historyEntries = CaptureHistoryManager.shared.entries
        let historyTitle = historyEntries.isEmpty
            ? L10n.tr("最近截图", "Recent Captures")
            : L10n.tr("最近截图 (\(historyEntries.count))", "Recent Captures (\(historyEntries.count))")
        let historyMenuItem = makeMenuItem(title: historyTitle, symbol: "clock.arrow.circlepath")
        let historySubmenu = NSMenu()
        historySubmenu.addItem(makeMenuItem(
            title: L10n.tr("打开截图历史管理…", "Open Capture History…"),
            symbol: "rectangle.stack",
            action: #selector(openHistoryWindow),
            keyEquivalent: "h",
            modifiers: [.command]
        ))
        if !historyEntries.isEmpty {
            historySubmenu.addItem(.separator())
            historySubmenu.addItem(.sectionHeader(title: L10n.tr("点击重新复制", "Click to Copy")))
            let df = DateFormatter()
            df.dateFormat = "HH:mm"
            for entry in historyEntries.prefix(8) {
                let item = NSMenuItem(
                    title: "\(entry.sourceLabel)  \(entry.width)×\(entry.height)  ·  \(df.string(from: entry.createdAt))",
                    action: #selector(copyHistoryEntry(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = entry.id
                item.image = roundedMenuThumbnail(for: entry)
                historySubmenu.addItem(item)
            }
        }
        historyMenuItem.submenu = historySubmenu
        menu.addItem(historyMenuItem)

        menu.addItem(.separator())

        // Section 3: App
        menu.addItem(makeMenuItem(
            title: L10n.tr("偏好设置…", "Settings…"),
            symbol: "gearshape",
            action: #selector(openSettings),
            keyEquivalent: ",",
            modifiers: [.command]
        ))
        menu.addItem(makeMenuItem(
            title: L10n.tr("退出 LumiShot", "Quit LumiShot"),
            symbol: "power",
            action: #selector(quitApp),
            keyEquivalent: "q",
            modifiers: [.command]
        ))
    }

    private func setupHotkeys() {
        GlobalHotkeyManager.shared.onActionTriggered = { [weak self] action in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch action {
                case .capture:
                    self.startScreenshot()
                case .repeatCapture:
                    self.repeatCapture()
                case .scrollingCapture:
                    self.startScrollingCapture()
                case .recordScreen:
                    if ScreenRecorderController.shared.isRecording {
                        ScreenRecorderController.shared.stopRecording(discard: false)
                    } else {
                        self.startRegionRecording()
                    }
                case .quickOCR:
                    self.startQuickOCR()
                case .pinClipboard:
                    self.pinFromClipboard()
                }
            }
        }
        GlobalHotkeyManager.shared.reloadFromSettings()
    }

    // MARK: - Actions

    @objc public func startScreenshot() {
        beginOverlay(mode: .screenshot)
    }

    @objc private func repeatCapture() {
        beginOverlay(mode: .screenshot, previousRegion: lastRegion)
    }

    @objc public func startDelayedScreenshot3s() {
        DelayedCaptureController.shared.start(seconds: 3) { [weak self] in
            self?.beginOverlay(mode: .screenshot)
        }
    }

    @objc public func startDelayedScreenshot5s() {
        DelayedCaptureController.shared.start(seconds: 5) { [weak self] in
            self?.beginOverlay(mode: .screenshot)
        }
    }

    @objc public func startScrollingCapture() {
        beginOverlay(mode: .scrolling)
    }

    @objc public func startRegionRecording() {
        beginOverlay(mode: .recording)
    }

    @objc private func startWindowRecording() {
        ScreenRecorderController.shared.chooseWindow()
    }

    @objc public func startFullscreenRecording() {
        ScreenRecorderController.shared.startFullscreenRecording()
    }

    @objc public func startQuickOCR() {
        beginOverlay(mode: .quickOCR)
    }

    @objc public func pinFromClipboard() {
        PinWindowManager.shared.pinFromClipboard()
    }

    @objc public func beautifyFromClipboard() {
        guard let (img, _) = ImageIOHelper.readImageFromPasteboard() else {
            FloatingHUDToast.show(L10n.tr("剪贴板中没有图片", "No image on the clipboard"), icon: "exclamationmark.circle")
            return
        }
        BeautifyWindowController.present(cgImage: img)
    }

    @objc public func openHistoryWindow() {
        CaptureHistoryWindowController.shared.show()
    }

    @objc private func copyHistoryEntry(_ sender: NSMenuItem) {
        let entries = CaptureHistoryManager.shared.entries
        guard let id = sender.representedObject as? UUID, let entry = entries.first(where: { $0.id == id }) else { return }
        if let img = CaptureHistoryManager.shared.loadCGImage(for: entry) {
            ImageIOHelper.copyToPasteboard(cgImage: img)
            FloatingHUDToast.show(L10n.tr("已重新复制到剪贴板", "Copied to clipboard"))
        }
    }

    @objc public func closeAllPins() {
        PinWindowManager.shared.closeAll()
    }

    @objc public func stopRecordingAction() {
        ScreenRecorderController.shared.stopRecording(discard: false)
    }

    @objc public func togglePauseRecordingAction() {
        ScreenRecorderController.shared.togglePause()
    }

    @objc public func openSettings() {
        SettingsWindowController.shared.show()
    }

    @objc public func quitApp() {
        // applicationShouldTerminate safely finalizes active recordings before exiting
        NSApp.terminate(nil)
    }

    private func beginOverlay(mode: CaptureOverlayMode, previousRegion: CaptureRegion? = nil) {
        DelayedCaptureController.shared.cancel()
        captureCoordinator.begin(mode: mode, previousRegion: previousRegion) { [captureActions] result in
            let id = self.captureCoordinator.sessionID
            let request = CaptureHistoryManager.shared.request()
            captureActions.enter()
            Task { @MainActor in
                defer { captureActions.leave() }
                switch result {
                case .copied(let img, let region):
                    self.lastRegion = region
                    let pngData = ImageIOHelper.copyToPasteboard(cgImage: img, logicalSize: region.rect.size)
                    CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: L10n.tr("区域截图", "Screenshot"), pngData: pngData, request: request)
                    var file: URL?
                    if AppSettingsStore.shared.autoSaveOnCopy {
                        file = await ImageIOHelper.saveDirectly(cgImage: img, playSound: false, pngData: pngData)
                        if file != nil {
                            FloatingHUDToast.show(L10n.tr("已复制到剪贴板并自动保存", "Copied & auto-saved"))
                        } else {
                            FloatingHUDToast.show(L10n.tr("自动保存失败，请检查保存目录和剩余空间", "Auto-save failed. Check the folder and free space."), icon: "exclamationmark.triangle")
                        }
                    } else {
                        FloatingHUDToast.show(L10n.tr("已复制到剪贴板", "Copied to clipboard"))
                    }
                    if self.captureCoordinator.sessionID == id {
                        CapturePreviewPanel.present(.screenshot(img, region, pngData, file))
                    }

                case .saved(let img, let region):
                    if let url = ImageIOHelper.saveWithDialog(cgImage: img) {
                        CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: L10n.tr("已保存截图", "Saved Capture"), request: request)
                        FloatingHUDToast.show(L10n.tr("已保存：\(url.lastPathComponent)", "Saved: \(url.lastPathComponent)"))
                        if self.captureCoordinator.sessionID == id {
                            self.lastRegion = region
                            CapturePreviewPanel.present(.screenshot(img, region, nil, url))
                        }
                    }

                case .quickSaved(let img, let region):
                    if let url = await ImageIOHelper.saveDirectly(cgImage: img) {
                        CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: L10n.tr("快速保存", "Quick Save"), request: request)
                        FloatingHUDToast.show(L10n.tr("已快速保存：\(url.lastPathComponent)", "Quick saved: \(url.lastPathComponent)"))
                        if self.captureCoordinator.sessionID == id {
                            self.lastRegion = region
                            CapturePreviewPanel.present(.screenshot(img, region, nil, url))
                        }
                    } else {
                        FloatingHUDToast.show(L10n.tr("快速保存失败", "Quick save failed"), icon: "xmark.circle")
                    }

                case .pinned(let img, let globalFrame):
                    CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: L10n.tr("桌面贴图", "Pin"), request: request)
                    PinWindowManager.shared.pin(cgImage: img, at: globalFrame)

                case .beautify(let img):
                    CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: L10n.tr("原图", "Original"), request: request)
                    BeautifyWindowController.present(cgImage: img)

                case .ocr(let img):
                    FloatingHUDToast.show(L10n.tr("正在识别文字...", "Recognizing text..."), icon: "text.viewfinder", duration: 1.5)
                    Task {
                        do {
                            let text = try await OCRService.recognizeText(in: img)
                            await MainActor.run {
                                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    FloatingHUDToast.show(L10n.tr("未识别到文字", "No text detected"), icon: "exclamationmark.circle")
                                } else {
                                    TextResultWindowController.present(title: L10n.tr("OCR 文字识别结果", "OCR Result"), text: text, previewImage: img)
                                }
                            }
                        } catch {
                            await MainActor.run {
                                FloatingHUDToast.show(L10n.tr("OCR 识别失败", "OCR failed"), icon: "xmark.circle")
                            }
                        }
                    }

                case .qrCode(let img):
                    Task {
                        do {
                            let codes = try await OCRService.detectBarcodes(in: img)
                            await MainActor.run {
                                if codes.isEmpty {
                                    FloatingHUDToast.show(L10n.tr("未检测到二维码或条形码", "No QR code or barcode detected"), icon: "exclamationmark.circle")
                                } else {
                                    TextResultWindowController.present(title: L10n.tr("二维码识别结果", "QR Code Result"), text: codes.joined(separator: "\n"), previewImage: img)
                                }
                            }
                        } catch {
                            await MainActor.run {
                                FloatingHUDToast.show(L10n.tr("二维码识别失败", "QR code scan failed"), icon: "xmark.circle")
                            }
                        }
                    }

                case .startScrolling(let globalRect):
                    ScrollingCaptureController.shared.start(region: globalRect)

                case .startRecording(let globalRect):
                    ScreenRecorderController.shared.startRegionRecording(appKitRect: globalRect)

                case .cancelled:
                    break
                }
            }
        }
    }
}
