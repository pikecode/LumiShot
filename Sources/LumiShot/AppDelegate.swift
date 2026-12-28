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

    private func rebuildMenu() {
        let menu = statusMenu
        menu.removeAllItems()
        let store = AppSettingsStore.shared

        if isRecording {
            let stopItem = NSMenuItem(title: L10n.tr("停止录屏并保存", "Stop Recording & Save"), action: #selector(stopRecordingAction), keyEquivalent: "")
            stopItem.target = self
            stopItem.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
            menu.addItem(stopItem)

            let pauseItem = NSMenuItem(title: L10n.tr("暂停 / 继续录屏", "Pause / Resume Recording"), action: #selector(togglePauseRecordingAction), keyEquivalent: "")
            pauseItem.target = self
            menu.addItem(pauseItem)

            menu.addItem(.separator())
        }

        func label(_ title: String, for action: ShortcutAction) -> String {
            if let combo = store.combo(for: action) {
                return "\(title)    \(combo.displayString)"
            }
            return title
        }

        // Core Capture Actions
        let capItem = NSMenuItem(title: label(L10n.tr("区域 / 窗口截图", "Region / Window Capture"), for: .capture), action: #selector(startScreenshot), keyEquivalent: "")
        capItem.target = self
        capItem.image = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
        menu.addItem(capItem)

        let repeatItem = NSMenuItem(title: label(ShortcutAction.repeatCapture.title, for: .repeatCapture), action: #selector(repeatCapture), keyEquivalent: "")
        repeatItem.target = self
        repeatItem.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
        menu.addItem(repeatItem)

        let delayMenuItem = NSMenuItem(title: L10n.tr("延时截图", "Delayed Capture"), action: nil, keyEquivalent: "")
        delayMenuItem.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let delaySub = NSMenu()
        let delay3 = NSMenuItem(title: L10n.tr("3 秒后截图", "Capture in 3 Seconds"), action: #selector(startDelayedScreenshot3s), keyEquivalent: "")
        delay3.target = self
        delaySub.addItem(delay3)
        let delay5 = NSMenuItem(title: L10n.tr("5 秒后截图", "Capture in 5 Seconds"), action: #selector(startDelayedScreenshot5s), keyEquivalent: "")
        delay5.target = self
        delaySub.addItem(delay5)
        delayMenuItem.submenu = delaySub
        menu.addItem(delayMenuItem)

        let scrollItem = NSMenuItem(title: label(L10n.tr("滚动长截图", "Scrolling Capture"), for: .scrollingCapture), action: #selector(startScrollingCapture), keyEquivalent: "")
        scrollItem.target = self
        scrollItem.image = NSImage(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: nil)
        menu.addItem(scrollItem)

        let recMenuItem = NSMenuItem(title: L10n.tr("屏幕录制", "Screen Recording"), action: nil, keyEquivalent: "")
        recMenuItem.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
        let recSub = NSMenu()
        let recRegion = NSMenuItem(title: label(L10n.tr("区域录屏", "Record Region"), for: .recordScreen), action: #selector(startRegionRecording), keyEquivalent: "")
        recRegion.target = self
        recSub.addItem(recRegion)
        let recWindow = NSMenuItem(title: L10n.tr("窗口录屏…", "Record Window…"), action: #selector(startWindowRecording), keyEquivalent: "")
        recWindow.target = self
        recSub.addItem(recWindow)
        let recFull = NSMenuItem(title: L10n.tr("全屏录屏", "Record Fullscreen"), action: #selector(startFullscreenRecording), keyEquivalent: "")
        recFull.target = self
        recSub.addItem(recFull)
        recMenuItem.submenu = recSub
        menu.addItem(recMenuItem)

        menu.addItem(.separator())

        // Quick Tools
        let ocrItem = NSMenuItem(title: label(L10n.tr("OCR 文字识别", "Quick OCR"), for: .quickOCR), action: #selector(startQuickOCR), keyEquivalent: "")
        ocrItem.target = self
        ocrItem.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil)
        menu.addItem(ocrItem)

        let pinClipItem = NSMenuItem(title: label(L10n.tr("剪贴板贴图", "Pin from Clipboard"), for: .pinClipboard), action: #selector(pinFromClipboard), keyEquivalent: "")
        pinClipItem.target = self
        pinClipItem.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
        menu.addItem(pinClipItem)

        let beautifyClipItem = NSMenuItem(title: L10n.tr("剪贴板美化...", "Beautify Clipboard..."), action: #selector(beautifyFromClipboard), keyEquivalent: "")
        beautifyClipItem.target = self
        beautifyClipItem.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        menu.addItem(beautifyClipItem)

        let activePins = PinWindowManager.shared.activeCount
        if activePins > 0 {
            let closePinsItem = NSMenuItem(title: L10n.tr("关闭所有贴图 (\(activePins))", "Close All Pins (\(activePins))"), action: #selector(closeAllPins), keyEquivalent: "")
            closePinsItem.target = self
            menu.addItem(closePinsItem)
        }

        // Recent Captures History Submenu
        let historyEntries = CaptureHistoryManager.shared.entries
        let historyMenuItem = NSMenuItem(title: L10n.tr("最近截图 (\(historyEntries.count))", "Recent Captures (\(historyEntries.count))"), action: nil, keyEquivalent: "")
        historyMenuItem.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        let historySubmenu = NSMenu()
        let openHistWindow = NSMenuItem(title: L10n.tr("打开截图历史管理...", "Open Capture History..."), action: #selector(openHistoryWindow), keyEquivalent: "h")
        openHistWindow.target = self
        historySubmenu.addItem(openHistWindow)
        if !historyEntries.isEmpty {
            historySubmenu.addItem(.separator())
            let df = DateFormatter()
            df.dateFormat = "HH:mm:ss"
            for entry in historyEntries.prefix(8) {
                let item = NSMenuItem(
                    title: "\(df.string(from: entry.createdAt))  \(entry.sourceLabel) (\(entry.width)×\(entry.height))",
                    action: #selector(copyHistoryEntry(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = entry.id
                item.image = CaptureHistoryManager.shared.loadThumbnail(for: entry, maxSide: 32)
                historySubmenu.addItem(item)
            }
        }
        historyMenuItem.submenu = historySubmenu
        menu.addItem(historyMenuItem)

        menu.addItem(.separator())

        // Unified Settings (Launch at Login, Save Dir, Shortcuts, Recording, Permissions, Updates)
        let settingsItem = NSMenuItem(title: L10n.tr("偏好设置...", "Preferences..."), action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: L10n.tr("退出 LumiShot", "Quit LumiShot"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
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
