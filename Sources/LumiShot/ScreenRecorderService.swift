import Foundation
import AppKit
import ScreenCaptureKit
import AVFoundation
import CoreMedia
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import LumiShotCore

/// Screen recorder built on ScreenCaptureKit + AVAssetWriter.
/// Supports region & fullscreen recording, native system audio capture, optional microphone audio,
/// pause/resume with seamless PTS adjustment, and MP4 (H.264) or animated GIF export.
@MainActor
public final class ScreenRecorderController: NSObject {
    public static let shared = ScreenRecorderController()

    public var onRecordingStateChanged: ((Bool) -> Void)?
    public var onRecordingTimeUpdated: ((String) -> Void)?
    public private(set) var isRecording = false

    private var stream: SCStream?
    private var outputHandler: RecordingStreamOutput?
    private var borderWindow: RegionBorderWindow?
    private var countdownPanel: RecordingCountdownPanel?
    private var hudPanel: NSPanel?
    private var timerLabel: NSTextField?
    private var systemMeter: NSLevelIndicator?
    private var micMeter: NSLevelIndicator?
    private var pauseButton: NSButton?
    private var durationTimer: Timer?

    private var isStarting = false
    private var pendingCancelStart = false
    private var startTask: Task<Void, Never>?
    private var isPaused = false
    private var elapsedSeconds: TimeInterval = 0
    private var lastTickDate: Date?
    private var finishingTask: Task<Void, Never>?
    public var isFinishing: Bool { finishingTask != nil }
    public var hasActiveSession: Bool { isRecording || isStarting || finishingTask != nil }
    private var currentFormat: VideoSaveFormat = .mp4

    private override init() {
        super.init()
    }

    private enum Target: Equatable {
        case region(CGDirectDisplayID)
        case fullscreen(CGDirectDisplayID)
        case window(CGWindowID, pid_t)

        var isRegion: Bool {
            if case .region = self { return true }
            return false
        }

        var supportsOverlayEffects: Bool {
            switch self {
            case .region, .fullscreen: return true
            case .window: return false
            }
        }
    }

    func chooseWindow() {
        if isRecording {
            hudPanel?.orderFrontRegardless()
            FloatingHUDToast.show(L10n.tr("正在录屏中，请先停止当前录屏", "Recording is already in progress"), icon: "record.circle.fill")
            return
        }
        guard !isStarting, !isFinishing else {
            FloatingHUDToast.show(L10n.tr("正在准备或保存录屏，请稍候", "Preparing or saving recording…"), icon: "hourglass")
            return
        }
        guard PermissionManager.ensureScreenRecordingPermissionWithAlert() else { return }
        isStarting = true
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                let windows = content.windows.filter { window in
                    guard let app = window.owningApplication else { return false }
                    return window.windowLayer == 0 && app.processID != ProcessInfo.processInfo.processIdentifier
                        && window.frame.width >= 16 && window.frame.height >= 16
                }
                guard !windows.isEmpty else {
                    isStarting = false
                    FloatingHUDToast.show(L10n.tr("没有可录制的窗口", "No available windows"), icon: "macwindow")
                    return
                }
                let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
                for (index, window) in windows.enumerated() {
                    let name = window.owningApplication?.applicationName ?? ""
                    let title = window.title ?? ""
                    menu.addItem(withTitle: "\(index + 1). \(name)  \(title)  (\(Int(window.frame.width))×\(Int(window.frame.height)))")
                }
                let alert = NSAlert()
                alert.messageText = L10n.tr("选择录制窗口", "Choose a Window")
                alert.informativeText = L10n.tr("画面会跟随窗口，不显示点击和按键提示。录音沿用录屏设置。", "Video follows the window without click or key overlays. Audio uses recording settings.")
                alert.accessoryView = menu
                alert.addButton(withTitle: L10n.tr("开始录制", "Record"))
                alert.addButton(withTitle: L10n.tr("取消", "Cancel"))
                alert.window.level = .floating
                NSApp.activate(ignoringOtherApps: true)
                let choice = alert.runModal()
                isStarting = false
                guard choice == .alertFirstButtonReturn, windows.indices.contains(menu.indexOfSelectedItem) else { return }
                let window = windows[menu.indexOfSelectedItem]
                guard let pid = window.owningApplication?.processID else { return }
                startRecording(regionAppKitRect: ScreenCoordinateConverter.cgToAppKit(window.frame), target: .window(window.windowID, pid))
            } catch {
                isStarting = false
                NSLog("LumiShot chooseWindow error: %@", String(describing: error))
                let alert = NSAlert(error: error)
                alert.window.level = .floating
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    public func startRegionRecording(appKitRect: CGRect) {
        let center = CGPoint(x: appKitRect.midX, y: appKitRect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else { return }
        startRecording(regionAppKitRect: appKitRect, target: .region(ScreenCoordinateConverter.displayID(for: screen)))
    }

    public func startFullscreenRecording() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        guard let s = screen else { return }
        startRecording(regionAppKitRect: s.frame, target: .fullscreen(ScreenCoordinateConverter.displayID(for: s)))
    }

    private func startRecording(regionAppKitRect: CGRect, target: Target) {
        guard !isFinishing else {
            FloatingHUDToast.show(L10n.tr("正在保存上一段录屏", "Saving the previous recording"), icon: "hourglass")
            return
        }
        if isRecording {
            hudPanel?.orderFrontRegardless()
            FloatingHUDToast.show(L10n.tr("正在录屏中，请点击悬浮条或菜单栏停止", "Recording is already in progress"), icon: "record.circle.fill")
            return
        }
        guard !isStarting else {
            FloatingHUDToast.show(L10n.tr("正在准备录屏…", "Starting recording…"), icon: "hourglass")
            return
        }
        guard PermissionManager.ensureScreenRecordingPermissionWithAlert() else { return }

        CapturePreviewPanel.dismissScreenshot()
        isStarting = true
        pendingCancelStart = false
        let settings = AppSettingsStore.shared
        currentFormat = settings.videoFormat
        let ext = currentFormat.rawValue
        let outURL = settings.defaultFileURL(prefix: "LumiShot_Rec", ext: ext)

        let proceed: (Bool) -> Void = { [weak self] enableMic in
            guard let self else { return }
            if self.pendingCancelStart {
                self.isStarting = false
                self.pendingCancelStart = false
                self.cleanupUI()
                return
            }
            self.startCountdownIfNeeded(regionAppKitRect: regionAppKitRect, target: target,
                                        outputURL: outURL, enableMic: enableMic)
        }
        if settings.recordMicrophone && currentFormat.supportsMicrophone {
            PermissionManager.requestMicrophonePermission { [weak self] granted in
                guard let self else { return }
                if self.pendingCancelStart {
                    self.isStarting = false
                    self.pendingCancelStart = false
                    return
                }
                guard granted || PermissionManager.confirmRecordingWithoutMicrophone() else {
                    self.isStarting = false
                    return
                }
                proceed(granted)
            }
        } else {
            proceed(false)
        }
    }

    private func startCountdownIfNeeded(regionAppKitRect: CGRect, target: Target, outputURL: URL, enableMic: Bool) {
        let proceedToCapture = { [weak self] in
            self?.beginStreamSetup(regionAppKitRect: regionAppKitRect, target: target,
                                   outputURL: outputURL, enableMic: enableMic)
        }

        if AppSettingsStore.shared.recordingCountdown {
            if target.isRegion {
                let border = RegionBorderWindow(targetAppKitRect: regionAppKitRect, borderColor: .systemRed)
                border.orderFrontRegardless()
                borderWindow = border
            }
            let countdown = RecordingCountdownPanel(centerIn: regionAppKitRect)
            countdownPanel = countdown
            countdown.runCountdown(from: 3) { [weak self] completed in
                guard let self else { return }
                self.countdownPanel = nil
                if completed && !self.pendingCancelStart {
                    proceedToCapture()
                } else {
                    let wasQuitting = self.pendingCancelStart
                    self.isStarting = false
                    self.pendingCancelStart = false
                    self.cleanupUI()
                    if !wasQuitting {
                        FloatingHUDToast.show(L10n.tr("已取消录屏", "Recording canceled"), icon: "xmark.circle")
                    }
                }
            }
        } else {
            proceedToCapture()
        }
    }

    private func beginStreamSetup(
        regionAppKitRect: CGRect,
        target: Target,
        outputURL: URL,
        enableMic: Bool
    ) {
        let settings = AppSettingsStore.shared
        let expectedDisplayID: CGDirectDisplayID?
        let screen: NSScreen?
        switch target {
        case .region(let id), .fullscreen(let id):
            expectedDisplayID = id
            screen = NSScreen.screens.first(where: { ScreenCoordinateConverter.displayID(for: $0) == id })
        case .window:
            expectedDisplayID = nil
            let targetCenter = CGPoint(x: regionAppKitRect.midX, y: regionAppKitRect.midY)
            screen = NSScreen.screens.first(where: { $0.frame.contains(targetCenter) }) ?? NSScreen.main
        }
        if expectedDisplayID != nil, screen == nil {
            isStarting = false
            pendingCancelStart = false
            cleanupUI()
            let alert = NSAlert()
            alert.messageText = L10n.tr("启动录屏失败", "Could not start recording")
            alert.informativeText = L10n.tr("目标显示器已断开，请重新选择录屏区域。", "The target display was disconnected. Please select a recording area again.")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        guard let screen else {
            isStarting = false
            pendingCancelStart = false
            cleanupUI()
            return
        }
        let displayID = expectedDisplayID ?? ScreenCoordinateConverter.displayID(for: screen)
        let screenFrame = screen.frame

        // Show border & HUD before building SCContentFilter so we can cleanly exclude ONLY our control chrome
        // (leaving RecordingOverlayEffects click ripples & keystroke pills visible in the recording!)
        if target.isRegion && borderWindow == nil {
            let border = RegionBorderWindow(targetAppKitRect: regionAppKitRect, borderColor: .systemRed)
            border.orderFrontRegardless()
            borderWindow = border
        }
        buildAndShowHUD(near: regionAppKitRect, format: currentFormat, fps: settings.recordingFPS, hasAudio: settings.recordSystemAudio, hasMic: enableMic)

        var chromeWindowIDs = Set<CGWindowID>()
        if let wid = borderWindow?.windowNumber, wid > 0 { chromeWindowIDs.insert(CGWindowID(wid)) }
        if let wid = hudPanel?.windowNumber, wid > 0 { chromeWindowIDs.insert(CGWindowID(wid)) }
        let excludedIDsSnapshot = chromeWindowIDs

        startTask = Task {
            defer { self.startTask = nil }
            var startedStream: SCStream?
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !self.pendingCancelStart else { throw CancellationError() }
                let config = SCStreamConfiguration()
                let filter: SCContentFilter
                let cropW: CGFloat
                let cropH: CGFloat
                let scale: CGFloat
                switch target {
                case .window(let id, let pid):
                    // 倒计时期间窗口可能已关闭，绝不回退为整屏录制。
                    guard let window = content.windows.first(where: {
                        $0.windowID == id && $0.owningApplication?.processID == pid && $0.windowLayer == 0
                    }), window.frame.width >= 16, window.frame.height >= 16 else {
                        throw NSError(domain: "LumiShot", code: -7, userInfo: [NSLocalizedDescriptionKey: L10n.tr("目标窗口已关闭或不可见", "The selected window is no longer available")])
                    }
                    filter = SCContentFilter(desktopIndependentWindow: window)
                    config.ignoreShadowsSingleWindow = true
                    config.scalesToFit = true
                    config.preservesAspectRatio = true
                    cropW = window.frame.width
                    cropH = window.frame.height
                    scale = max(1, CGFloat(filter.pointPixelScale))
                case .region, .fullscreen:
                    guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                        throw NSError(domain: "LumiShot", code: -1, userInfo: [NSLocalizedDescriptionKey: L10n.tr("未找到目标显示器", "Display not found")])
                    }
                    let excluded = content.windows.filter { excludedIDsSnapshot.contains($0.windowID) }
                    filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)
                    let localX = max(0, regionAppKitRect.minX - screenFrame.minX)
                    let localTopY = max(0, screenFrame.maxY - regionAppKitRect.maxY)
                    cropW = min(regionAppKitRect.width, screenFrame.width - localX)
                    cropH = min(regionAppKitRect.height, screenFrame.height - localTopY)
                    guard cropW >= 8, cropH >= 8 else {
                        throw NSError(domain: "LumiShot", code: -1, userInfo: [NSLocalizedDescriptionKey: L10n.tr("录屏区域无效或已超出显示器范围", "Recording area is outside the display bounds")])
                    }
                    scale = screen.backingScaleFactor
                    config.sourceRect = CGRect(x: localX, y: localTopY, width: cropW, height: cropH)
                }

                let targetFPS: Int
                let pixelW: Int
                let pixelH: Int

                if currentFormat == .gif {
                    targetFPS = min(settings.recordingFPS, 12)
                    // Cap GIF width around 1080px so output files stay fast and reasonable
                    let rawW = cropW * scale
                    let rawH = cropH * scale
                    let downscale = min(1.0, 1080.0 / max(1, rawW))
                    pixelW = max(16, (Int((rawW * downscale).rounded()) & ~1))
                    pixelH = max(16, (Int((rawH * downscale).rounded()) & ~1))
                    config.capturesAudio = false
                } else {
                    targetFPS = settings.recordingFPS
                    // H.264 requires even dimensions
                    pixelW = max(16, (Int((cropW * scale).rounded()) & ~1))
                    pixelH = max(16, (Int((cropH * scale).rounded()) & ~1))
                    config.capturesAudio = settings.recordSystemAudio
                    config.sampleRate = 48_000
                    config.channelCount = 2
                    if #available(macOS 15.0, *), enableMic {
                        config.captureMicrophone = true
                    }
                }

                config.width = pixelW
                config.height = pixelH
                config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
                config.showsCursor = settings.showCursorInRecording
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.queueDepth = 6

                @MainActor
                func makeAndStartStream(captureSystemAudio: Bool) async throws -> (SCStream, RecordingStreamOutput) {
                    config.capturesAudio = captureSystemAudio
                    let handler = try RecordingStreamOutput(
                        outputURL: outputURL,
                        format: currentFormat,
                        width: pixelW,
                        height: pixelH,
                        fps: targetFPS,
                        recordSystemAudio: captureSystemAudio,
                        recordMicrophone: enableMic && currentFormat == .mp4
                    )
                    handler.onStreamStoppedWithError = { [weak controller = self] err in
                        Task { @MainActor in
                            controller?.handleExternalStreamStop(error: err)
                        }
                    }
                    handler.onGIFFrameLimitReached = { [weak controller = self] in
                        Task { @MainActor in
                            guard let controller, controller.isRecording else { return }
                            FloatingHUDToast.show(L10n.tr("已达 GIF 最长录制上限，正在自动保存...", "GIF frame limit reached, saving automatically..."), icon: "hourglass", duration: 2.5)
                            controller.stopRecording(discard: false)
                        }
                    }

                    let scStream = SCStream(filter: filter, configuration: config, delegate: handler)
                    let videoQueue = DispatchQueue(label: "com.lumishot.recorder.video", qos: .userInitiated)
                    try scStream.addStreamOutput(handler, type: .screen, sampleHandlerQueue: videoQueue)

                    if captureSystemAudio {
                        let audioQueue = DispatchQueue(label: "com.lumishot.recorder.audio", qos: .userInitiated)
                        try scStream.addStreamOutput(handler, type: .audio, sampleHandlerQueue: audioQueue)
                    }
                    if #available(macOS 15.0, *), enableMic && currentFormat == .mp4 {
                        let micQueue = DispatchQueue(label: "com.lumishot.recorder.mic", qos: .userInitiated)
                        try scStream.addStreamOutput(handler, type: .microphone, sampleHandlerQueue: micQueue)
                    }

                    guard !self.pendingCancelStart else {
                        _ = await handler.finish(discard: true)
                        throw CancellationError()
                    }
                    do {
                        try await scStream.startCapture()
                    } catch {
                        _ = await handler.finish(discard: true)
                        throw error
                    }
                    return (scStream, handler)
                }

                let scStream: SCStream
                let handler: RecordingStreamOutput
                let wantsSystemAudio = config.capturesAudio
                do {
                    (scStream, handler) = try await makeAndStartStream(captureSystemAudio: wantsSystemAudio)
                } catch {
                    // On macOS 15+, if system audio capture fails while screen capture is permitted,
                    // fall back cleanly to video-only recording instead of silently aborting.
                    guard wantsSystemAudio, !self.pendingCancelStart, !(error is CancellationError) else {
                        throw error
                    }
                    NSLog("LumiShot recorder: startCapture with system audio failed (%@); retrying without system audio", String(describing: error))
                    (scStream, handler) = try await makeAndStartStream(captureSystemAudio: false)
                    systemMeter?.isHidden = true
                    FloatingHUDToast.show(
                        L10n.tr("系统内录暂不可用，已切换为不含系统声音录屏", "System audio unavailable; recording without system audio"),
                        icon: "exclamationmark.triangle",
                        duration: 3.0
                    )
                }

                self.outputHandler = handler
                startedStream = scStream
                guard !self.pendingCancelStart else { throw CancellationError() }

                self.stream = scStream
                self.isStarting = false
                self.isRecording = true
                self.isPaused = false
                self.elapsedSeconds = 0
                self.lastTickDate = Date()
                self.onRecordingStateChanged?(true)
                self.onRecordingTimeUpdated?("00:00")
                self.startDurationTimer()
                if settings.playCaptureSound {
                    NSSound(named: NSSound.Name("Pop"))?.play()
                }
                if target.supportsOverlayEffects && (settings.showClicksInRecording || settings.showKeystrokesInRecording) {
                    RecordingOverlayEffects.shared.start(
                        in: regionAppKitRect,
                        showClicks: settings.showClicksInRecording,
                        showKeystrokes: settings.showKeystrokesInRecording
                    )
                }
            } catch {
                if let startedStream {
                    try? await startedStream.stopCapture()
                }
                _ = await outputHandler?.finish(discard: true)
                outputHandler = nil
                let wasCanceled = self.pendingCancelStart || error is CancellationError
                self.isStarting = false
                self.pendingCancelStart = false
                self.cleanupUI()
                if !wasCanceled {
                    NSLog("LumiShot startRecording failed: %@", String(describing: error))
                    let alert = NSAlert()
                    alert.messageText = L10n.tr("启动录屏失败", "Could not start recording")
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.window.level = .floating
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
            }
        }
    }

    private func buildAndShowHUD(near rect: CGRect, format: VideoSaveFormat, fps: Int, hasAudio: Bool, hasMic: Bool) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 46),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView()
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.88).cgColor
        bg.layer?.cornerRadius = 23
        bg.layer?.masksToBounds = true
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let recDot = NSView()
        recDot.wantsLayer = true
        recDot.layer?.backgroundColor = NSColor.systemRed.cgColor
        recDot.layer?.cornerRadius = 5
        recDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            recDot.widthAnchor.constraint(equalToConstant: 10),
            recDot.heightAnchor.constraint(equalToConstant: 10)
        ])
        stack.addArrangedSubview(recDot)

        let tLabel = NSTextField(labelWithString: "00:00")
        tLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .bold)
        tLabel.textColor = .white
        timerLabel = tLabel
        stack.addArrangedSubview(tLabel)

        var badgeText = "GIF"
        if format == .mp4 {
            badgeText = "MP4 \(fps)fps"
        }
        let meta = NSTextField(labelWithString: badgeText)
        meta.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        meta.textColor = NSColor.white.withAlphaComponent(0.75)
        stack.addArrangedSubview(meta)

        func addMeter(_ title: String, symbol: String) -> NSLevelIndicator {
            let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage())
            icon.contentTintColor = .white
            icon.toolTip = title
            stack.addArrangedSubview(icon)
            let meter = NSLevelIndicator()
            meter.levelIndicatorStyle = .continuousCapacity
            meter.minValue = 0
            meter.maxValue = 1
            meter.warningValue = 0.85
            meter.criticalValue = 0.98
            meter.isEditable = false
            meter.toolTip = title
            meter.setAccessibilityLabel(title)
            meter.widthAnchor.constraint(equalToConstant: 48).isActive = true
            stack.addArrangedSubview(meter)
            return meter
        }
        if format == .mp4, hasAudio {
            systemMeter = addMeter(L10n.tr("系统声音电平", "System audio level"), symbol: "speaker.wave.2.fill")
        }
        if format == .mp4, hasMic {
            micMeter = addMeter(L10n.tr("麦克风电平", "Microphone level"), symbol: "mic.fill")
        }

        let pBtn = makeHUDButton(title: L10n.tr("暂停", "Pause"), tint: .systemOrange) { [weak self] in
            self?.togglePause()
        }
        pauseButton = pBtn
        stack.addArrangedSubview(pBtn)

        let stopBtn = makeHUDButton(title: L10n.tr("停止保存", "Stop & Save"), tint: .systemRed) { [weak self] in
            self?.stopRecording(discard: false)
        }
        stack.addArrangedSubview(stopBtn)

        let cancelBtn = makeHUDButton(title: L10n.tr("放弃", "Discard"), tint: NSColor(white: 0.35, alpha: 1)) { [weak self] in
            self?.stopRecording(discard: true)
        }
        stack.addArrangedSubview(cancelBtn)

        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bg.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor)
        ])

        let size = bg.fittingSize

        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }) ?? NSScreen.main
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var hx = rect.midX - size.width / 2
        hx = min(max(sf.minX + 12, hx), sf.maxX - size.width - 12)
        var hy = rect.minY - size.height - 16
        if hy < sf.minY + 12 {
            hy = sf.maxY - size.height - 16
        }

        bg.frame = NSRect(origin: .zero, size: size)
        panel.setFrame(NSRect(x: hx, y: hy, width: size.width, height: size.height), display: true)
        panel.contentView = bg
        bg.layoutSubtreeIfNeeded()
        panel.orderFrontRegardless()
        hudPanel = panel
    }

    private func makeHUDButton(title: String, tint: NSColor, action: @escaping () -> Void) -> NSButton {
        let btn = ActionButton()
        btn.title = title
        btn.isBordered = false
        btn.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        btn.contentTintColor = .white
        btn.wantsLayer = true
        btn.layer?.backgroundColor = tint.withAlphaComponent(0.9).cgColor
        btn.layer?.cornerRadius = 12
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.heightAnchor.constraint(equalToConstant: 26),
            btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 56)
        ])
        btn.onClick = action
        return btn
    }

    private func startDurationTimer() {
        durationTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, !self.isPaused else { return }
                if self.systemMeter != nil || self.micMeter != nil, let levels = self.outputHandler?.readLevels() {
                    self.systemMeter?.doubleValue = levels.system
                    self.micMeter?.doubleValue = levels.mic
                }
                let now = Date()
                if let last = self.lastTickDate {
                    self.elapsedSeconds += now.timeIntervalSince(last)
                }
                self.lastTickDate = now
                let total = Int(self.elapsedSeconds)
                let formatted = String(format: "%02d:%02d", total / 60, total % 60)
                self.timerLabel?.stringValue = formatted
                self.onRecordingTimeUpdated?(formatted)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        durationTimer = timer
    }

    public func togglePause() {
        guard isRecording else { return }
        isPaused.toggle()
        outputHandler?.setPaused(isPaused)
        RecordingOverlayEffects.shared.setPaused(isPaused)
        if isPaused {
            systemMeter?.doubleValue = 0
            micMeter?.doubleValue = 0
            pauseButton?.title = L10n.tr("继续", "Resume")
            pauseButton?.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.9).cgColor
            lastTickDate = nil
        } else {
            pauseButton?.title = L10n.tr("暂停", "Pause")
            pauseButton?.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.9).cgColor
            lastTickDate = Date()
        }
    }

    public func stopRecording(discard: Bool = false, presentPreview: Bool = true) {
        if isStarting && !isRecording {
            pendingCancelStart = true
            countdownPanel?.cancel()
            countdownPanel = nil
            if startTask == nil {
                isStarting = false
                pendingCancelStart = false
                cleanupUI()
                if discard {
                    FloatingHUDToast.show(L10n.tr("已取消录屏", "Recording canceled"), icon: "xmark.circle")
                }
            }
            return
        }
        guard isRecording, finishingTask == nil else { return }
        finishingTask = Task {
            defer { finishingTask = nil }
            await finishRecording(discard: discard, presentPreview: presentPreview)
        }
    }

    public func stopRecordingAndWait(discard: Bool = false, presentPreview: Bool = true) async {
        if isStarting && !isRecording {
            pendingCancelStart = true
            countdownPanel?.cancel()
            countdownPanel = nil
            await startTask?.value
        }
        stopRecording(discard: discard, presentPreview: presentPreview)
        await finishingTask?.value
    }

    private func finishRecording(discard: Bool, presentPreview: Bool = true) async {
        isRecording = false
        onRecordingStateChanged?(false)
        durationTimer?.invalidate()
        durationTimer = nil

        let activeStream = stream
        let activeHandler = outputHandler
        let format = currentFormat
        stream = nil
        outputHandler = nil

        cleanupUI()

        if !discard && format == .gif {
            activeHandler?.setPaused(true)
            FloatingHUDToast.show(L10n.tr("正在生成 GIF 动图...", "Generating GIF..."), icon: "hourglass", duration: 3.0)
        }

        if let s = activeStream {
            try? await s.stopCapture()
        }
        if let handler = activeHandler {
            let savedURL = await handler.finish(discard: discard)
            guard presentPreview else { return }
            if discard {
                FloatingHUDToast.show(L10n.tr("已取消录屏", "Recording discarded"), icon: "xmark.circle")
            } else if let url = savedURL {
                if AppSettingsStore.shared.playCaptureSound {
                    NSSound(named: NSSound.Name("Glass"))?.play()
                }
                CapturePreviewPanel.present(.recording(url))
            } else {
                FloatingHUDToast.show(L10n.tr("录屏保存失败", "Failed to save recording"), icon: "exclamationmark.triangle")
            }
        }
    }

    private func handleExternalStreamStop(error: Error) {
        guard isRecording else { return }
        let nsErr = error as NSError
        let msg = nsErr.domain == "LumiShot.Writer"
            ? L10n.tr("录屏写入失败，请检查磁盘空间：\(error.localizedDescription)", "Recording write failed (check disk space): \(error.localizedDescription)")
            : L10n.tr("系统停止了屏幕共享，正在保存已录内容...", "Screen sharing stopped by system, saving...")
        FloatingHUDToast.show(msg, icon: "exclamationmark.triangle", duration: 3.0)
        stopRecording(discard: nsErr.domain == "LumiShot.Writer")
    }

    private func cleanupUI() {
        RecordingOverlayEffects.shared.stop()
        countdownPanel?.cancel()
        countdownPanel = nil
        borderWindow?.orderOut(nil)
        borderWindow = nil
        hudPanel?.orderOut(nil)
        hudPanel = nil
        timerLabel = nil
        systemMeter = nil
        micMeter = nil
        pauseButton = nil
    }
}

/// 3-2-1 circular glass countdown overlay shown before recording begins.
@MainActor
private final class RecordingCountdownPanel: NSPanel {
    private let numberLabel = NSTextField(labelWithString: "3")
    private var timer: Timer?
    private var completion: ((Bool) -> Void)?
    private var remaining = 3

    init(centerIn rect: CGRect) {
        let size: CGFloat = 136
        let frame = NSRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size)
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.level = .screenSaver
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.88).cgColor
        bg.layer?.cornerRadius = size / 2
        bg.layer?.masksToBounds = true
        bg.layer?.borderWidth = 2.0
        bg.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor

        numberLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 56, weight: .bold)
        numberLabel.textColor = .white
        numberLabel.alignment = .center
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(numberLabel)

        let cancelBtn = ActionButton()
        cancelBtn.title = L10n.tr("点击取消", "Cancel")
        cancelBtn.isBordered = false
        cancelBtn.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        cancelBtn.contentTintColor = NSColor.white.withAlphaComponent(0.75)
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        cancelBtn.onClick = { [weak self] in
            self?.finish(completed: false)
        }
        bg.addSubview(cancelBtn)

        NSLayoutConstraint.activate([
            numberLabel.centerXAnchor.constraint(equalTo: bg.centerXAnchor),
            numberLabel.centerYAnchor.constraint(equalTo: bg.centerYAnchor, constant: -8),
            cancelBtn.centerXAnchor.constraint(equalTo: bg.centerXAnchor),
            cancelBtn.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -14)
        ])

        self.contentView = bg
    }

    func runCountdown(from seconds: Int, completion: @escaping (Bool) -> Void) {
        self.remaining = seconds
        self.completion = completion
        self.numberLabel.stringValue = "\(seconds)"
        self.orderFrontRegardless()
        if AppSettingsStore.shared.playCaptureSound {
            NSSound(named: NSSound.Name("Tink"))?.play()
        }

        let countdownTimer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.remaining -= 1
                if self.remaining <= 0 {
                    self.finish(completed: true)
                } else {
                    self.numberLabel.stringValue = "\(self.remaining)"
                    if AppSettingsStore.shared.playCaptureSound {
                        NSSound(named: NSSound.Name("Tink"))?.play()
                    }
                }
            }
        }
        RunLoop.main.add(countdownTimer, forMode: .common)
        timer = countdownTimer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        orderOut(nil)
    }

    private func finish(completed: Bool) {
        timer?.invalidate()
        timer = nil
        orderOut(nil)
        let cb = completion
        completion = nil
        cb?(completed)
    }
}

/// Thread-safe SCStreamOutput + SCStreamDelegate handling MP4 AVAssetWriter encoding and variable-delay streaming GIF capture.
private final class RecordingStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    var onStreamStoppedWithError: ((Error) -> Void)?
    var onGIFFrameLimitReached: (() -> Void)?

    private let output: CaptureOutput
    private let format: VideoSaveFormat
    private let lock = NSLock()

    // MP4 Writer
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemLevel = AudioLevel()
    private var micLevel = AudioLevel()
    private var audioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var timeline = RecordingTimeline()
    private var isFinished = false
    private var didNotifyFailure = false
    private let shouldMixDualAudio: Bool

    // Streaming GIF writer (writes frames directly to CGImageDestination with accurate variable PTS delays + autoreleasepool)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var gifWriter: GIFRecordingWriter?

    init(
        outputURL: URL,
        format: VideoSaveFormat,
        width: Int,
        height: Int,
        fps: Int,
        recordSystemAudio: Bool,
        recordMicrophone: Bool
    ) throws {
        self.output = try CaptureOutput(to: outputURL)
        self.format = format
        self.shouldMixDualAudio = (format == .mp4 && recordSystemAudio && recordMicrophone)
        super.init()

        if format == .mp4 {
            let writer = try AVAssetWriter(outputURL: output.workingURL, fileType: .mp4)
            let bitrate = max(2_500_000, width * height * fps / 5)
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoExpectedSourceFrameRateKey: fps,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true
            guard writer.canAdd(vInput) else { throw CocoaError(.fileWriteUnknown) }
            writer.add(vInput)
            self.videoInput = vInput

            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000
            ]

            if recordSystemAudio {
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = true
                guard writer.canAdd(aInput) else { throw CocoaError(.fileWriteUnknown) }
                writer.add(aInput)
                self.audioInput = aInput
            }

            if recordMicrophone {
                let mInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                mInput.expectsMediaDataInRealTime = true
                guard writer.canAdd(mInput) else {
                    throw NSError(domain: "LumiShot", code: -6, userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法添加麦克风音轨", "Could not add the microphone track")])
                }
                writer.add(mInput)
                self.micInput = mInput
            }

            guard writer.startWriting() else {
                throw writer.error ?? NSError(domain: "LumiShot", code: -5, userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法初始化 MP4 写入器", "Failed to initialize MP4 writer")])
            }
            self.assetWriter = writer
        } else {
            // Initialize streaming GIF destination immediately so frames don't accumulate in RAM
            guard let dest = CGImageDestinationCreateWithURL(output.workingURL as CFURL, UTType.gif.identifier as CFString, 0, nil) else {
                throw NSError(domain: "LumiShot", code: -4, userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法创建 GIF 文件", "Failed to create GIF file")])
            }
            let fileProps: [String: Any] = [
                kCGImagePropertyGIFDictionary as String: [
                    kCGImagePropertyGIFLoopCount as String: 0
                ]
            ]
            CGImageDestinationSetProperties(dest, fileProps as CFDictionary)
            self.gifWriter = GIFRecordingWriter(destination: dest, fps: fps)
        }
    }

    func readLevels() -> (system: Double, mic: Double) {
        lock.withLock { (systemLevel.readAndReset(), micLevel.readAndReset()) }
    }

    func setPaused(_ paused: Bool) {
        let hostTime = CMClockGetTime(CMClockGetHostTimeClock())
        lock.withLock {
            timeline.setPaused(paused, at: hostTime)
            systemLevel = AudioLevel()
            micLevel = AudioLevel()
            gifWriter?.setPaused(paused)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let alreadyFinished = lock.withLock { isFinished }
        guard !alreadyFinished else { return }
        onStreamStoppedWithError?(error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        var shouldNotifyGIFLimit = false
        var writerFailureError: Error?
        lock.lock()
        defer {
            lock.unlock()
            if let err = writerFailureError {
                onStreamStoppedWithError?(err)
            } else if shouldNotifyGIFLimit {
                onGIFFrameLimitReached?()
            }
        }
        guard !isFinished else { return }

        if format == .gif {
            guard type == .screen, !timeline.isPaused, let gifWriter, !gifWriter.isFull,
                  let statusRaw = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first?[.status] as? Int,
                  SCFrameStatus(rawValue: statusRaw) == .complete,
                  let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            autoreleasepool {
                let image = CIImage(cvPixelBuffer: pixels)
                if let frame = ciContext.createCGImage(image, from: image.extent) {
                    gifWriter.append(frame, pts: pts)
                    shouldNotifyGIFLimit = gifWriter.isFull
                }
            }
            return
        }

        // MP4 Pipeline
        guard let writer = assetWriter else { return }
        if writer.status == .failed {
            if !didNotifyFailure {
                didNotifyFailure = true
                writerFailureError = NSError(
                    domain: "LumiShot.Writer",
                    code: -10,
                    userInfo: [NSLocalizedDescriptionKey: writer.error?.localizedDescription ?? L10n.tr("视频编码写入异常", "Video writer failed")]
                )
            }
            return
        }
        guard writer.status == .writing else { return }

        // Check video frame status
        if type == .screen {
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
               let statusRaw = attachments.first?[.status] as? Int,
               let status = SCFrameStatus(rawValue: statusRaw),
               status != .complete {
                return
            }
        }

        let track: RecordingTimeline.Track
        if type == .screen {
            track = .video
        } else if type == .audio {
            track = .systemAudio
        } else if #available(macOS 15.0, *), type == .microphone {
            track = .microphone
        } else {
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard let next = timeline.nextPTS(for: track, samplePTS: pts) else { return }
        if next.startsSession {
            writer.startSession(atSourceTime: .zero)
        }
        let adjustedPTS = next.pts

        var appendSucceeded = true
        switch track {
        case .video:
            guard let vIn = videoInput, vIn.isReadyForMoreMediaData,
                  let retimed = retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }
            appendSucceeded = vIn.append(retimed)
            if appendSucceeded {
                timeline.recordAppended(track: .video, adjustedPTS: adjustedPTS)
            }
        case .systemAudio:
            guard let aIn = audioInput, aIn.isReadyForMoreMediaData,
                  let retimed = retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }
            appendSucceeded = aIn.append(retimed)
            if appendSucceeded {
                systemLevel.append(sampleBuffer)
                timeline.recordAppended(track: .systemAudio, adjustedPTS: adjustedPTS)
            }
        case .microphone:
            guard let mIn = micInput, mIn.isReadyForMoreMediaData,
                  let retimed = retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }
            appendSucceeded = mIn.append(retimed)
            if appendSucceeded {
                micLevel.append(sampleBuffer)
                timeline.recordAppended(track: .microphone, adjustedPTS: adjustedPTS)
            }
        }

        if !appendSucceeded && writer.status == .failed && !didNotifyFailure {
            didNotifyFailure = true
            writerFailureError = NSError(
                domain: "LumiShot.Writer",
                code: -10,
                userInfo: [NSLocalizedDescriptionKey: writer.error?.localizedDescription ?? L10n.tr("视频编码写入异常", "Video writer failed")]
            )
        }
    }

    private func snapshotFinishState() -> (gif: GIFRecordingWriter?, writer: AVAssetWriter?, started: Bool) {
        lock.withLock {
            isFinished = true
            let gif = gifWriter
            gifWriter = nil
            return (gif, assetWriter, timeline.sessionStarted)
        }
    }

    func finish(discard: Bool) async -> URL? {
        let state = snapshotFinishState()
        let writer = state.writer
        let started = state.started

        if discard {
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: output.workingURL)
            return nil
        }

        if format == .gif {
            guard let gif = state.gif, gif.finish() else {
                try? FileManager.default.removeItem(at: output.workingURL)
                return nil
            }
        } else {
            guard let writer, started else {
                writer?.cancelWriting()
                try? FileManager.default.removeItem(at: output.workingURL)
                return nil
            }
            videoInput?.markAsFinished()
            audioInput?.markAsFinished()
            micInput?.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else {
                try? FileManager.default.removeItem(at: output.workingURL)
                return nil
            }
            if shouldMixDualAudio {
                // Fast video-passthrough + audio mixdown so players always play system + mic audio together.
                // On any error, safely keep the original recorded MP4 rather than losing the recording.
                _ = try? await AudioTrackMixer.mixDualAudioTracksIfNeeded(at: output.workingURL)
            }
        }
        // 编码已成功，改名失败时仍保留可播放的文件。
        do {
            return try output.finish()
        } catch {
            return FileManager.default.fileExists(atPath: output.workingURL.path) ? output.workingURL : nil
        }
    }

    private func retimeSampleBuffer(_ sample: CMSampleBuffer, newPTS: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return nil }

        var timingInfos = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        let status1 = CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timingInfos, entriesNeededOut: &count)
        guard status1 == noErr else { return nil }

        let origPTS = CMSampleBufferGetPresentationTimeStamp(sample)
        let shift = CMTimeSubtract(origPTS, newPTS)

        for i in 0..<count {
            timingInfos[i].presentationTimeStamp = CMTimeSubtract(timingInfos[i].presentationTimeStamp, shift)
            if timingInfos[i].decodeTimeStamp.isValid {
                timingInfos[i].decodeTimeStamp = CMTimeSubtract(timingInfos[i].decodeTimeStamp, shift)
            }
        }

        var outBuffer: CMSampleBuffer?
        let status2 = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sample,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timingInfos,
            sampleBufferOut: &outBuffer
        )
        return status2 == noErr ? outBuffer : nil
    }
}
