import Foundation
import AppKit
import LumiShotCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let captureCoordinator = CaptureSessionCoordinator()
    private var isRecording = false

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep LumiShot as a clean menu-bar accessory app
        NSApp.setActivationPolicy(.accessory)

        setupStatusBar()
        setupHotkeys()

        ScreenRecorderController.shared.onRecordingStateChanged = { [weak self] recording in
            self?.isRecording = recording
            self?.updateStatusBarIcon()
            self?.rebuildMenu()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShortcutsChanged),
            name: AppSettingsStore.shortcutsDidChangeNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleHistoryChanged),
            name: CaptureHistoryManager.historyDidChangeNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLaunchAtLoginChanged),
            name: LaunchAtLoginManager.statusDidChangeNotification,
            object: nil
        )

        let failed = GlobalHotkeyManager.shared.failedActions
        if !failed.isEmpty {
            let names = failed.compactMap { AppSettingsStore.shared.combo(for: $0)?.displayString }.sorted().joined(separator: "、")
            FloatingHUDToast.show("快捷键 \(names) 已被其他应用占用，请在设置中修改", icon: "exclamationmark.triangle.fill", duration: 4.0)
        } else {
            let shortcutStr = AppSettingsStore.shared.combo(for: .capture)?.displayString ?? "⌥A"
            FloatingHUDToast.show("LumiShot v\(UpdateChecker.currentVersion) 已就绪（快捷键 \(shortcutStr)）", icon: "camera.viewfinder", duration: 2.2)
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarIcon()
        rebuildMenu()
    }

    private func updateStatusBarIcon() {
        guard let button = statusItem.button else { return }
        if isRecording {
            let img = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "录屏中")
            img?.isTemplate = false
            button.image = img?.withSymbolConfiguration(.init(paletteColors: [.systemRed])) ?? img
            button.title = " REC"
        } else {
            let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "LumiShot")
            img?.isTemplate = true
            button.image = img
            button.title = ""
        }
    }

    @objc private func handleShortcutsChanged() {
        rebuildMenu()
    }

    @objc private func handleHistoryChanged() {
        rebuildMenu()
    }

    @objc private func handleLaunchAtLoginChanged() {
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let store = AppSettingsStore.shared

        if isRecording {
            let stopItem = NSMenuItem(title: "停止录屏并保存", action: #selector(stopRecordingAction), keyEquivalent: "")
            stopItem.target = self
            stopItem.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
            menu.addItem(stopItem)

            let pauseItem = NSMenuItem(title: "暂停 / 继续录屏", action: #selector(togglePauseRecordingAction), keyEquivalent: "")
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

        let capItem = NSMenuItem(title: label("区域 / 窗口截图", for: .capture), action: #selector(startScreenshot), keyEquivalent: "")
        capItem.target = self
        capItem.image = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
        menu.addItem(capItem)

        let delay3Item = NSMenuItem(title: "延时 3 秒截图", action: #selector(startDelayedScreenshot3s), keyEquivalent: "")
        delay3Item.target = self
        delay3Item.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        menu.addItem(delay3Item)

        let delay5Item = NSMenuItem(title: "延时 5 秒截图", action: #selector(startDelayedScreenshot5s), keyEquivalent: "")
        delay5Item.target = self
        delay5Item.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        menu.addItem(delay5Item)

        let scrollItem = NSMenuItem(title: label("滚动长截图", for: .scrollingCapture), action: #selector(startScrollingCapture), keyEquivalent: "")
        scrollItem.target = self
        scrollItem.image = NSImage(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: nil)
        menu.addItem(scrollItem)

        let recRegionItem = NSMenuItem(title: label("区域录屏", for: .recordScreen), action: #selector(startRegionRecording), keyEquivalent: "")
        recRegionItem.target = self
        recRegionItem.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
        menu.addItem(recRegionItem)

        let recFullItem = NSMenuItem(title: "全屏录屏", action: #selector(startFullscreenRecording), keyEquivalent: "")
        recFullItem.target = self
        recFullItem.image = NSImage(systemSymbolName: "display", accessibilityDescription: nil)
        menu.addItem(recFullItem)

        menu.addItem(.separator())

        let ocrItem = NSMenuItem(title: label("截图 OCR 文字识别", for: .quickOCR), action: #selector(startQuickOCR), keyEquivalent: "")
        ocrItem.target = self
        ocrItem.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil)
        menu.addItem(ocrItem)

        let pinClipItem = NSMenuItem(title: label("从剪贴板贴图", for: .pinClipboard), action: #selector(pinFromClipboard), keyEquivalent: "")
        pinClipItem.target = self
        pinClipItem.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
        menu.addItem(pinClipItem)

        let beautifyClipItem = NSMenuItem(title: "美化剪贴板图片...", action: #selector(beautifyFromClipboard), keyEquivalent: "")
        beautifyClipItem.target = self
        beautifyClipItem.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        menu.addItem(beautifyClipItem)

        let closePinsItem = NSMenuItem(title: "关闭所有贴图", action: #selector(closeAllPins), keyEquivalent: "")
        closePinsItem.target = self
        menu.addItem(closePinsItem)

        menu.addItem(.separator())

        // Recent Captures History Submenu
        let historyEntries = CaptureHistoryManager.shared.entries
        let historyMenuItem = NSMenuItem(title: "最近截图历史 (\(historyEntries.count))", action: nil, keyEquivalent: "")
        historyMenuItem.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        let historySubmenu = NSMenu()
        let openHistWindow = NSMenuItem(title: "打开截图历史管理窗口...", action: #selector(openHistoryWindow), keyEquivalent: "h")
        openHistWindow.target = self
        historySubmenu.addItem(openHistWindow)
        if !historyEntries.isEmpty {
            historySubmenu.addItem(.separator())
            let df = DateFormatter()
            df.dateFormat = "HH:mm:ss"
            for (idx, entry) in historyEntries.prefix(8).enumerated() {
                let item = NSMenuItem(
                    title: "\(df.string(from: entry.createdAt))  \(entry.sourceLabel) (\(entry.width)×\(entry.height))",
                    action: #selector(copyHistoryEntry(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.tag = idx
                item.image = CaptureHistoryManager.shared.loadThumbnail(for: entry, maxSide: 32)
                historySubmenu.addItem(item)
            }
        }
        historyMenuItem.submenu = historySubmenu
        menu.addItem(historyMenuItem)

        menu.addItem(.separator())

        let launchItem = NSMenuItem(title: "开机自动启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchItem.target = self
        launchItem.state = LaunchAtLoginManager.isEnabled ? .on : .off
        menu.addItem(launchItem)

        let settingsItem = NSMenuItem(title: "设置与快捷键...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settingsItem)

        let openSaveDirItem = NSMenuItem(title: "打开默认保存目录", action: #selector(openSaveDirectory), keyEquivalent: "")
        openSaveDirItem.target = self
        menu.addItem(openSaveDirItem)

        let updateItem = NSMenuItem(title: "检查更新...", action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = self
        updateItem.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        menu.addItem(updateItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 LumiShot", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func setupHotkeys() {
        GlobalHotkeyManager.shared.onActionTriggered = { [weak self] action in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch action {
                case .capture:
                    self.startScreenshot()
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
            FloatingHUDToast.show("剪贴板中没有图片", icon: "exclamationmark.circle")
            return
        }
        BeautifyWindowController.present(cgImage: img)
    }

    @objc public func openHistoryWindow() {
        CaptureHistoryWindowController.shared.show()
    }

    @objc private func copyHistoryEntry(_ sender: NSMenuItem) {
        let entries = CaptureHistoryManager.shared.entries
        guard sender.tag >= 0 && sender.tag < entries.count else { return }
        if let img = CaptureHistoryManager.shared.loadCGImage(for: entries[sender.tag]) {
            ImageIOHelper.copyToPasteboard(cgImage: img)
            FloatingHUDToast.show("已重新复制到剪贴板")
        }
    }

    @objc public func checkForUpdates() {
        UpdateChecker.shared.checkForUpdates(silentIfLatest: false)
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

    @objc public func toggleLaunchAtLogin() {
        let nextState = !LaunchAtLoginManager.isEnabled
        if let err = LaunchAtLoginManager.setEnabled(nextState) {
            FloatingHUDToast.show("设置开机自启动失败：\(err.localizedDescription)", icon: "xmark.circle")
        } else {
            FloatingHUDToast.show(nextState ? "已开启开机自动启动" : "已取消开机自动启动")
        }
    }

    @objc public func openSettings() {
        SettingsWindowController.shared.show()
    }

    @objc public func openSaveDirectory() {
        let url = URL(fileURLWithPath: AppSettingsStore.shared.saveDirectoryPath, isDirectory: true)
        NSWorkspace.shared.open(url)
    }

    @objc public func quitApp() {
        if ScreenRecorderController.shared.isRecording {
            ScreenRecorderController.shared.stopRecording(discard: false)
        }
        NSApp.terminate(nil)
    }

    private func beginOverlay(mode: CaptureOverlayMode) {
        captureCoordinator.begin(mode: mode) { result in
            Task { @MainActor in
                switch result {
                case .copied(let img, let logicalSize):
                    ImageIOHelper.copyToPasteboard(cgImage: img, logicalSize: logicalSize)
                    CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: "区域截图")
                    FloatingHUDToast.show("已复制到剪贴板")

                case .saved(let img, _):
                    if let url = ImageIOHelper.saveWithDialog(cgImage: img) {
                        CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: "已保存截图")
                        FloatingHUDToast.show("已保存：\(url.lastPathComponent)")
                    }

                case .pinned(let img, let globalFrame):
                    CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: "桌面贴图")
                    PinWindowManager.shared.pin(cgImage: img, at: globalFrame)

                case .beautify(let img):
                    CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: "原图")
                    BeautifyWindowController.present(cgImage: img)

                case .ocr(let img):
                    FloatingHUDToast.show("正在识别文字...", icon: "text.viewfinder", duration: 1.5)
                    Task {
                        do {
                            let text = try await OCRService.recognizeText(in: img)
                            await MainActor.run {
                                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    FloatingHUDToast.show("未识别到文字", icon: "exclamationmark.circle")
                                } else {
                                    TextResultWindowController.present(title: "OCR 文字识别结果", text: text, previewImage: img)
                                }
                            }
                        } catch {
                            await MainActor.run {
                                FloatingHUDToast.show("OCR 识别失败", icon: "xmark.circle")
                            }
                        }
                    }

                case .qrCode(let img):
                    Task {
                        do {
                            let codes = try await OCRService.detectBarcodes(in: img)
                            await MainActor.run {
                                if codes.isEmpty {
                                    FloatingHUDToast.show("未检测到二维码或条形码", icon: "exclamationmark.circle")
                                } else {
                                    TextResultWindowController.present(title: "二维码识别结果", text: codes.joined(separator: "\n"), previewImage: img)
                                }
                            }
                        } catch {
                            await MainActor.run {
                                FloatingHUDToast.show("二维码识别失败", icon: "xmark.circle")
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
