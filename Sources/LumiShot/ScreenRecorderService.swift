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
    private var pauseButton: NSButton?
    private var durationTimer: Timer?

    private var isStarting = false
    private var isPaused = false
    private var elapsedSeconds: TimeInterval = 0
    private var lastTickDate: Date?
    private var currentOutputURL: URL?
    private var currentFormat: VideoSaveFormat = .mp4

    private override init() {
        super.init()
    }

    public func startRegionRecording(appKitRect: CGRect) {
        startRecording(regionAppKitRect: appKitRect)
    }

    public func startFullscreenRecording() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        guard let s = screen else { return }
        startRecording(regionAppKitRect: s.frame, isFullscreen: true)
    }

    private func startRecording(regionAppKitRect: CGRect, isFullscreen: Bool = false) {
        guard !isRecording, !isStarting else { return }
        guard PermissionManager.ensureScreenRecordingPermissionWithAlert() else { return }

        isStarting = true
        let settings = AppSettingsStore.shared
        currentFormat = settings.videoFormat
        let ext = currentFormat.rawValue
        let outURL = settings.defaultFileURL(prefix: "LumiShot_Rec", ext: ext)
        try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        currentOutputURL = outURL

        let proceedToCapture: () -> Void = { [weak self] in
            guard let self else { return }
            if settings.recordMicrophone && self.currentFormat == .mp4 {
                PermissionManager.requestMicrophonePermission { [weak self] granted in
                    self?.beginStreamSetup(
                        regionAppKitRect: regionAppKitRect,
                        isFullscreen: isFullscreen,
                        outputURL: outURL,
                        enableMic: granted
                    )
                }
            } else {
                self.beginStreamSetup(
                    regionAppKitRect: regionAppKitRect,
                    isFullscreen: isFullscreen,
                    outputURL: outURL,
                    enableMic: false
                )
            }
        }

        if settings.recordingCountdown {
            if !isFullscreen {
                let border = RegionBorderWindow(targetAppKitRect: regionAppKitRect, borderColor: .systemRed)
                border.orderFrontRegardless()
                borderWindow = border
            }
            let countdown = RecordingCountdownPanel(centerIn: regionAppKitRect)
            countdownPanel = countdown
            countdown.runCountdown(from: 3) { [weak self] completed in
                guard let self else { return }
                self.countdownPanel = nil
                if completed {
                    proceedToCapture()
                } else {
                    self.isStarting = false
                    self.cleanupUI()
                    FloatingHUDToast.show("已取消录屏", icon: "xmark.circle")
                }
            }
        } else {
            proceedToCapture()
        }
    }

    private func beginStreamSetup(
        regionAppKitRect: CGRect,
        isFullscreen: Bool,
        outputURL: URL,
        enableMic: Bool
    ) {
        let settings = AppSettingsStore.shared
        let targetCenter = CGPoint(x: regionAppKitRect.midX, y: regionAppKitRect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(targetCenter) }) ?? NSScreen.main else {
            isStarting = false
            cleanupUI()
            return
        }
        let displayID = ScreenCoordinateConverter.displayID(for: screen)
        let screenFrame = screen.frame
        let scale = screen.backingScaleFactor

        // Show border & HUD before building SCContentFilter so we can cleanly exclude ONLY our control chrome
        // (leaving RecordingOverlayEffects click ripples & keystroke pills visible in the recording!)
        if !isFullscreen && borderWindow == nil {
            let border = RegionBorderWindow(targetAppKitRect: regionAppKitRect, borderColor: .systemRed)
            border.orderFrontRegardless()
            borderWindow = border
        }
        buildAndShowHUD(near: regionAppKitRect, format: currentFormat, fps: settings.recordingFPS, hasAudio: settings.recordSystemAudio && currentFormat == .mp4)

        var chromeWindowIDs = Set<CGWindowID>()
        if let wid = borderWindow?.windowNumber, wid > 0 { chromeWindowIDs.insert(CGWindowID(wid)) }
        if let wid = hudPanel?.windowNumber, wid > 0 { chromeWindowIDs.insert(CGWindowID(wid)) }
        let excludedIDsSnapshot = chromeWindowIDs

        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw NSError(domain: "LumiShot", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到目标显示器"])
                }

                let excluded = content.windows.filter { excludedIDsSnapshot.contains($0.windowID) }
                let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)

                // Compute display-local sourceRect (top-left origin, in points)
                let localX = max(0, regionAppKitRect.origin.x - screenFrame.origin.x)
                let localBottomY = regionAppKitRect.origin.y - screenFrame.origin.y
                let localTopY = max(0, screenFrame.height - localBottomY - regionAppKitRect.height)
                let cropW = min(regionAppKitRect.width, screenFrame.width - localX)
                let cropH = min(regionAppKitRect.height, screenFrame.height - localTopY)

                let config = SCStreamConfiguration()
                config.sourceRect = CGRect(x: localX, y: localTopY, width: cropW, height: cropH)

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

                let handler = try RecordingStreamOutput(
                    outputURL: outputURL,
                    format: currentFormat,
                    width: pixelW,
                    height: pixelH,
                    fps: targetFPS,
                    recordSystemAudio: config.capturesAudio,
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

                if config.capturesAudio {
                    let audioQueue = DispatchQueue(label: "com.lumishot.recorder.audio", qos: .userInitiated)
                    try scStream.addStreamOutput(handler, type: .audio, sampleHandlerQueue: audioQueue)
                }
                if #available(macOS 15.0, *), enableMic && currentFormat == .mp4 {
                    let micQueue = DispatchQueue(label: "com.lumishot.recorder.mic", qos: .userInitiated)
                    try scStream.addStreamOutput(handler, type: .microphone, sampleHandlerQueue: micQueue)
                }

                try await scStream.startCapture()

                await MainActor.run {
                    self.stream = scStream
                    self.outputHandler = handler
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
                    if settings.showClicksInRecording || settings.showKeystrokesInRecording {
                        RecordingOverlayEffects.shared.start(
                            in: regionAppKitRect,
                            showClicks: settings.showClicksInRecording,
                            showKeystrokes: settings.showKeystrokesInRecording
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    self.isStarting = false
                    self.cleanupUI()
                    let alert = NSAlert()
                    alert.messageText = "启动录屏失败"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }

    private func buildAndShowHUD(near rect: CGRect, format: VideoSaveFormat, fps: Int, hasAudio: Bool) {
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
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 23
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor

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

        let badgeText = format == .gif ? "GIF" : "MP4 \(fps)fps" + (hasAudio ? " · 内录" : "")
        let meta = NSTextField(labelWithString: badgeText)
        meta.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        meta.textColor = NSColor.white.withAlphaComponent(0.75)
        stack.addArrangedSubview(meta)

        let pBtn = makeHUDButton(title: "暂停", tint: .systemOrange) { [weak self] in
            self?.togglePause()
        }
        pauseButton = pBtn
        stack.addArrangedSubview(pBtn)

        let stopBtn = makeHUDButton(title: "停止保存", tint: .systemRed) { [weak self] in
            self?.stopRecording(discard: false)
        }
        stack.addArrangedSubview(stopBtn)

        let cancelBtn = makeHUDButton(title: "放弃", tint: NSColor(white: 0.35, alpha: 1)) { [weak self] in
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

        bg.layoutSubtreeIfNeeded()
        let size = bg.fittingSize

        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }) ?? NSScreen.main
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var hx = rect.midX - size.width / 2
        hx = min(max(sf.minX + 12, hx), sf.maxX - size.width - 12)
        var hy = rect.minY - size.height - 16
        if hy < sf.minY + 12 {
            hy = sf.maxY - size.height - 16
        }

        panel.setFrame(NSRect(x: hx, y: hy, width: size.width, height: size.height), display: true)
        panel.contentView = bg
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
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, !self.isPaused else { return }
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
    }

    public func togglePause() {
        guard isRecording else { return }
        isPaused.toggle()
        outputHandler?.setPaused(isPaused)
        if isPaused {
            pauseButton?.title = "继续"
            pauseButton?.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.9).cgColor
            lastTickDate = nil
        } else {
            pauseButton?.title = "暂停"
            pauseButton?.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.9).cgColor
            lastTickDate = Date()
        }
    }

    public func stopRecording(discard: Bool = false) {
        Task { @MainActor [weak self] in
            await self?.stopRecordingAndWait(discard: discard)
        }
    }

    /// Stops recording and awaits complete MP4/GIF finalization (safe for graceful app termination).
    public func stopRecordingAndWait(discard: Bool = false) async {
        guard isRecording else { return }
        isRecording = false
        onRecordingStateChanged?(false)
        durationTimer?.invalidate()
        durationTimer = nil

        let activeStream = stream
        let activeHandler = outputHandler
        let outURL = currentOutputURL
        let format = currentFormat
        stream = nil
        outputHandler = nil

        cleanupUI()

        if !discard && format == .gif {
            FloatingHUDToast.show(L10n.tr("正在生成 GIF 动图...", "Generating GIF..."), icon: "hourglass", duration: 3.0)
        }

        if let s = activeStream {
            try? await s.stopCapture()
        }
        if let handler = activeHandler {
            let savedURL = await handler.finish(discard: discard)
            if discard {
                if let u = outURL { try? FileManager.default.removeItem(at: u) }
                FloatingHUDToast.show(L10n.tr("已取消录屏", "Recording discarded"), icon: "xmark.circle")
            } else if let url = savedURL {
                if AppSettingsStore.shared.playCaptureSound {
                    NSSound(named: NSSound.Name("Glass"))?.play()
                }
                RecordingResultFloatingPanel.present(fileURL: url)
            } else {
                FloatingHUDToast.show(L10n.tr("录屏保存失败", "Failed to save recording"), icon: "exclamationmark.triangle")
            }
        }
    }

    private func handleExternalStreamStop(error: Error) {
        guard isRecording else { return }
        FloatingHUDToast.show(L10n.tr("系统停止了屏幕共享，正在保存已录内容...", "Screen sharing stopped by system, saving..."), icon: "exclamationmark.triangle", duration: 2.5)
        stopRecording(discard: false)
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
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = size / 2
        bg.layer?.borderWidth = 2.0
        bg.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.75).cgColor

        numberLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 56, weight: .bold)
        numberLabel.textColor = .white
        numberLabel.alignment = .center
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(numberLabel)

        let cancelBtn = ActionButton()
        cancelBtn.title = "点击取消"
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

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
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

/// Bottom-right draggable floating preview card shown after screen recording finishes.
/// Drag directly from the thumbnail into WeChat / Feishu / Notion / Finder!
@MainActor
private final class RecordingResultFloatingPanel: NSPanel {
    private static var activePanel: RecordingResultFloatingPanel?

    private var fileURL: URL
    private var dismissTimer: Timer?
    private var isMouseHovering = false
    private var infoLabel: NSTextField?
    private var dragThumbView: DraggableFileThumbView?
    private var convertGIFButton: ActionButton?

    static func present(fileURL: URL) {
        activePanel?.closeNow()
        let panel = RecordingResultFloatingPanel(fileURL: fileURL)
        activePanel = panel
        panel.showAnimated()
    }

    private init(fileURL: URL) {
        self.fileURL = fileURL
        let w: CGFloat = 316
        let h: CGFloat = 202
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: sf.maxX - w - 18, y: sf.minY + 18, width: w, height: h)

        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        buildUI()
    }

    private func buildUI() {
        let bg = HoverTrackingEffectView(frame: NSRect(origin: .zero, size: frame.size))
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        bg.onHoverChanged = { [weak self] hovering in
            self?.isMouseHovering = hovering
            if hovering {
                self?.dismissTimer?.invalidate()
            } else {
                self?.scheduleDismiss(after: 6.0)
            }
        }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bg.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor)
        ])

        // Draggable thumbnail preview
        let thumb = generateThumbnail(for: fileURL)
        let dragView = DraggableFileThumbView(fileURL: fileURL, image: thumb)
        dragView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dragView.heightAnchor.constraint(equalToConstant: 112),
            dragView.widthAnchor.constraint(equalToConstant: 296)
        ])
        dragThumbView = dragView
        stack.addArrangedSubview(dragView)

        // File info
        let lbl = NSTextField(labelWithString: formattedFileInfo(for: fileURL))
        lbl.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        lbl.textColor = .white
        lbl.lineBreakMode = .byTruncatingMiddle
        infoLabel = lbl
        stack.addArrangedSubview(lbl)

        // Action row
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6

        let dragTip = NSTextField(labelWithString: "可拖走")
        dragTip.font = NSFont.systemFont(ofSize: 10.5)
        dragTip.textColor = NSColor.white.withAlphaComponent(0.65)
        row.addArrangedSubview(dragTip)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        if fileURL.pathExtension.lowercased() == "mp4" {
            let gifBtn = makeMiniBtn("转 GIF", tint: NSColor.systemBlue.withAlphaComponent(0.75)) { [weak self] in
                self?.convertCurrentMP4ToGIF()
            }
            convertGIFButton = gifBtn
            row.addArrangedSubview(gifBtn)
        }

        let playBtn = makeMiniBtn("播放") { [weak self] in
            if let u = self?.fileURL { NSWorkspace.shared.open(u) }
        }
        row.addArrangedSubview(playBtn)

        let finderBtn = makeMiniBtn("Finder") { [weak self] in
            if let u = self?.fileURL { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
        row.addArrangedSubview(finderBtn)

        let closeBtn = makeMiniBtn("✕") { [weak self] in
            self?.closeNow()
        }
        row.addArrangedSubview(closeBtn)

        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalToConstant: 296).isActive = true

        contentView = bg
    }

    private func formattedFileInfo(for url: URL) -> String {
        let fileSizeMB = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue ?? 0) / (1024 * 1024)
        return "\(url.lastPathComponent)  (\(String(format: "%.1f", max(0.1, fileSizeMB))) MB)"
    }

    private func convertCurrentMP4ToGIF() {
        let srcURL = fileURL
        dismissTimer?.invalidate()
        convertGIFButton?.title = "转换中..."
        convertGIFButton?.isEnabled = false

        Task {
            do {
                let result = try await VideoToGIFConverter.convert(mp4URL: srcURL, fps: 10, maxWidth: 960)
                let gifURL = result.url
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.fileURL = gifURL
                    self.infoLabel?.stringValue = self.formattedFileInfo(for: gifURL)
                    self.dragThumbView?.updateFile(url: gifURL, image: self.generateThumbnail(for: gifURL))
                    self.convertGIFButton?.title = L10n.tr("已转 GIF ✓", "GIF Ready ✓")
                    self.convertGIFButton?.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.8).cgColor
                    let msg = result.wasTruncated
                        ? L10n.tr("已导出前 30 秒 GIF（可直接拖走）：\(gifURL.lastPathComponent)", "Exported first 30s as GIF: \(gifURL.lastPathComponent)")
                        : L10n.tr("GIF 已生成，可直接拖走：\(gifURL.lastPathComponent)", "GIF ready to drag: \(gifURL.lastPathComponent)")
                    FloatingHUDToast.show(msg, duration: 2.8)
                    self.scheduleDismiss(after: 12.0)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.convertGIFButton?.title = L10n.tr("转 GIF", "To GIF")
                    self?.convertGIFButton?.isEnabled = true
                    FloatingHUDToast.show(L10n.tr("转换 GIF 失败：\(error.localizedDescription)", "GIF conversion failed: \(error.localizedDescription)"), icon: "xmark.circle")
                }
            }
        }
    }

    private func makeMiniBtn(_ title: String, tint: NSColor? = nil, action: @escaping () -> Void) -> ActionButton {
        let b = ActionButton()
        b.title = title
        b.isBordered = false
        b.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        b.contentTintColor = .white
        b.wantsLayer = true
        b.layer?.backgroundColor = (tint ?? NSColor.white.withAlphaComponent(0.16)).cgColor
        b.layer?.cornerRadius = 5
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            b.heightAnchor.constraint(equalToConstant: 22),
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: title == "✕" ? 24 : 46)
        ])
        b.onClick = action
        return b
    }

    private func generateThumbnail(for url: URL) -> NSImage {
        if url.pathExtension.lowercased() == "gif", let img = NSImage(contentsOf: url) {
            return img
        }
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 540, height: 320)
        if let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private func showAnimated() {
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            self.animator().alphaValue = 1
        }
        scheduleDismiss(after: 12.0)
    }

    private func scheduleDismiss(after seconds: TimeInterval) {
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isMouseHovering else { return }
                self.closeNow()
            }
        }
    }

    private func closeNow() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        orderOut(nil)
        if Self.activePanel === self {
            Self.activePanel = nil
        }
    }
}

private final class HoverTrackingEffectView: NSVisualEffectView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
}

private final class DraggableFileThumbView: NSView, NSDraggingSource {
    private var fileURL: URL
    private var image: NSImage

    init(fileURL: URL, image: NSImage) {
        self.fileURL = fileURL
        self.image = image
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
    }

    func updateFile(url: URL, image: NSImage) {
        self.fileURL = url
        self.image = image
        needsDisplay = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let aspectImg = image.size.width / max(1, image.size.height)
        let aspectBox = bounds.width / max(1, bounds.height)
        var drawRect = bounds
        if aspectImg > aspectBox {
            let h = bounds.width / aspectImg
            drawRect = NSRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
        } else {
            let w = bounds.height * aspectImg
            drawRect = NSRect(x: (bounds.width - w) / 2, y: 0, width: w, height: bounds.height)
        }
        image.draw(in: drawRect)
    }

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// Thread-safe SCStreamOutput + SCStreamDelegate handling MP4 AVAssetWriter encoding and variable-delay streaming GIF capture.
private final class RecordingStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    var onStreamStoppedWithError: ((Error) -> Void)?
    var onGIFFrameLimitReached: (() -> Void)?

    private let outputURL: URL
    private let format: VideoSaveFormat
    private let fps: Int
    private let lock = NSLock()

    // MP4 Writer
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var firstPTS: CMTime = .invalid
    private var isPaused = false
    private var pauseStartPTS: CMTime = .invalid
    private var totalPausedDuration: CMTime = .zero
    private var lastVideoPTS: CMTime = .invalid
    private var lastAudioPTS: CMTime = .invalid
    private var lastMicPTS: CMTime = .invalid
    private var isFinished = false

    // Streaming GIF writer (writes frames directly to CGImageDestination with accurate variable PTS delays + autoreleasepool)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var gifDestination: CGImageDestination?
    private var pendingGIFFrame: CGImage?
    private var pendingGIFPTS: CMTime = .invalid
    private var gifFrameCount: Int = 0
    private var gifLimitNotified = false
    private let maxGIFFrames = 360 // ~30 seconds at 12fps safety limit

    init(
        outputURL: URL,
        format: VideoSaveFormat,
        width: Int,
        height: Int,
        fps: Int,
        recordSystemAudio: Bool,
        recordMicrophone: Bool
    ) throws {
        self.outputURL = outputURL
        self.format = format
        self.fps = fps
        super.init()

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        if format == .mp4 {
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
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
            if writer.canAdd(vInput) { writer.add(vInput) }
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
                if writer.canAdd(aInput) { writer.add(aInput) }
                self.audioInput = aInput
            }

            if recordMicrophone {
                let mInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                mInput.expectsMediaDataInRealTime = true
                if writer.canAdd(mInput) { writer.add(mInput) }
                self.micInput = mInput
            }

            guard writer.startWriting() else {
                throw writer.error ?? NSError(domain: "LumiShot", code: -5, userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法初始化 MP4 写入器", "Failed to initialize MP4 writer")])
            }
            self.assetWriter = writer
        } else {
            // Initialize streaming GIF destination immediately so frames don't accumulate in RAM
            guard let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.gif.identifier as CFString, 0, nil) else {
                throw NSError(domain: "LumiShot", code: -4, userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法创建 GIF 文件", "Failed to create GIF file")])
            }
            let fileProps: [String: Any] = [
                kCGImagePropertyGIFDictionary as String: [
                    kCGImagePropertyGIFLoopCount as String: 0
                ]
            ]
            CGImageDestinationSetProperties(dest, fileProps as CFDictionary)
            self.gifDestination = dest
            self.gifFrameCount = 0
        }
    }

    func setPaused(_ paused: Bool) {
        lock.withLock {
            isPaused = paused
            if paused && format == .gif {
                // Flush pending GIF frame with default frame duration so paused time isn't baked into GIF timing
                flushPendingGIFFrameLocked(delay: 1.0 / Double(max(1, fps)))
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let alreadyFinished = lock.withLock { isFinished }
        guard !alreadyFinished else { return }
        onStreamStoppedWithError?(error)
    }

    private func makeGIFFrameProperties(delay: Double) -> CFDictionary {
        let clamped = min(max(delay, 0.04), 3.0)
        return [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFUnclampedDelayTime as String: clamped,
                kCGImagePropertyGIFDelayTime as String: clamped
            ]
        ] as CFDictionary
    }

    private func flushPendingGIFFrameLocked(delay: Double) {
        guard let dest = gifDestination, let frame = pendingGIFFrame else { return }
        CGImageDestinationAddImage(dest, frame, makeGIFFrameProperties(delay: delay))
        gifFrameCount += 1
        pendingGIFFrame = nil
        pendingGIFPTS = .invalid
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        var shouldNotifyGIFLimit = false
        lock.lock()
        defer {
            lock.unlock()
            if shouldNotifyGIFLimit {
                onGIFFrameLimitReached?()
            }
        }
        guard !isFinished else { return }

        if format == .gif {
            guard type == .screen, !isPaused, let _ = gifDestination else { return }
            guard let statusRaw = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first?[.status] as? Int,
                  SCFrameStatus(rawValue: statusRaw) == .complete else { return }

            if gifFrameCount >= maxGIFFrames {
                if !gifLimitNotified {
                    gifLimitNotified = true
                    shouldNotifyGIFLimit = true
                }
                return
            }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            autoreleasepool {
                if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                    let ciImg = CIImage(cvPixelBuffer: pixelBuffer)
                    if let cgImg = ciContext.createCGImage(ciImg, from: ciImg.extent) {
                        if pendingGIFFrame != nil {
                            let defaultDelay = 1.0 / Double(max(1, fps))
                            let actualDelay: Double
                            if pts.isValid && pendingGIFPTS.isValid {
                                let delta = CMTimeGetSeconds(CMTimeSubtract(pts, pendingGIFPTS))
                                actualDelay = (delta.isFinite && delta > 0.01) ? delta : defaultDelay
                            } else {
                                actualDelay = defaultDelay
                            }
                            flushPendingGIFFrameLocked(delay: actualDelay)
                        }
                        if gifFrameCount >= maxGIFFrames {
                            if !gifLimitNotified {
                                gifLimitNotified = true
                                shouldNotifyGIFLimit = true
                            }
                        } else {
                            pendingGIFFrame = cgImg
                            pendingGIFPTS = pts
                        }
                    }
                }
            }
            return
        }

        // MP4 Pipeline
        guard let writer = assetWriter, writer.status == .writing else { return }

        // Check video frame status
        if type == .screen {
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
               let statusRaw = attachments.first?[.status] as? Int,
               let status = SCFrameStatus(rawValue: statusRaw),
               status != .complete {
                return
            }
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }

        if isPaused {
            if type == .screen, !pauseStartPTS.isValid {
                pauseStartPTS = pts
            }
            return
        } else if pauseStartPTS.isValid {
            // Anchor pause duration strictly to video PTS so audio/video pause offsets stay aligned
            guard type == .screen else { return }
            let delta = CMTimeSubtract(pts, pauseStartPTS)
            if delta.isValid && delta > .zero {
                totalPausedDuration = CMTimeAdd(totalPausedDuration, delta)
            }
            pauseStartPTS = .invalid
        }

        if !sessionStarted {
            // Start session on the first video frame so video begins immediately at t=0
            guard type == .screen else { return }
            firstPTS = pts
            writer.startSession(atSourceTime: .zero)
            sessionStarted = true
        }

        let adjustedPTS = CMTimeSubtract(CMTimeSubtract(pts, firstPTS), totalPausedDuration)
        guard adjustedPTS >= .zero else { return }

        // Enforce strict per-track monotonic PTS to prevent AVAssetWriter from entering .failed state
        if type == .screen {
            if lastVideoPTS.isValid && adjustedPTS <= lastVideoPTS { return }
            guard let vIn = videoInput, vIn.isReadyForMoreMediaData,
                  let retimed = retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }
            if vIn.append(retimed) {
                lastVideoPTS = adjustedPTS
            }
        } else if type == .audio {
            if lastAudioPTS.isValid && adjustedPTS <= lastAudioPTS { return }
            guard let aIn = audioInput, aIn.isReadyForMoreMediaData,
                  let retimed = retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }
            if aIn.append(retimed) {
                lastAudioPTS = adjustedPTS
            }
        } else if #available(macOS 15.0, *), type == .microphone {
            if lastMicPTS.isValid && adjustedPTS <= lastMicPTS { return }
            guard let mIn = micInput, mIn.isReadyForMoreMediaData,
                  let retimed = retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }
            if mIn.append(retimed) {
                lastMicPTS = adjustedPTS
            }
        }
    }

    private func snapshotFinishState() -> (gifDest: CGImageDestination?, gifCount: Int, writer: AVAssetWriter?, started: Bool) {
        lock.withLock {
            isFinished = true
            if format == .gif {
                flushPendingGIFFrameLocked(delay: 1.0 / Double(max(1, fps)))
            }
            let dest = gifDestination
            let count = gifFrameCount
            gifDestination = nil
            pendingGIFFrame = nil
            return (dest, count, assetWriter, sessionStarted)
        }
    }

    func finish(discard: Bool) async -> URL? {
        let state = snapshotFinishState()
        let writer = state.writer
        let started = state.started

        if discard {
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            return nil
        }

        if format == .gif {
            guard let dest = state.gifDest, state.gifCount > 0 else {
                try? FileManager.default.removeItem(at: outputURL)
                return nil
            }
            let outURL = self.outputURL
            return await Task.detached(priority: .userInitiated) {
                CGImageDestinationFinalize(dest) ? outURL : nil
            }.value
        }

        guard let writer = writer, started else {
            writer?.cancelWriting()
            return nil
        }

        videoInput?.markAsFinished()
        audioInput?.markAsFinished()
        micInput?.markAsFinished()

        let outURL = self.outputURL
        await writer.finishWriting()
        return writer.status == .completed ? outURL : nil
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
