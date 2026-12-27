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
    public private(set) var isRecording = false

    private var stream: SCStream?
    private var outputHandler: RecordingStreamOutput?
    private var borderWindow: RegionBorderWindow?
    private var hudPanel: NSPanel?
    private var timerLabel: NSTextField?
    private var pauseButton: NSButton?
    private var durationTimer: Timer?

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
        guard !isRecording else { return }
        guard PermissionManager.ensureScreenRecordingPermissionWithAlert() else { return }

        let settings = AppSettingsStore.shared
        currentFormat = settings.videoFormat
        let ext = currentFormat.rawValue
        let outURL = settings.defaultFileURL(prefix: "LumiShot_Rec", ext: ext)
        try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        currentOutputURL = outURL

        // If mic requested, request permission gracefully
        if settings.recordMicrophone && currentFormat == .mp4 {
            PermissionManager.requestMicrophonePermission { [weak self] granted in
                self?.beginStreamSetup(
                    regionAppKitRect: regionAppKitRect,
                    isFullscreen: isFullscreen,
                    outputURL: outURL,
                    enableMic: granted
                )
            }
        } else {
            beginStreamSetup(
                regionAppKitRect: regionAppKitRect,
                isFullscreen: isFullscreen,
                outputURL: outURL,
                enableMic: false
            )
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
            return
        }
        let displayID = ScreenCoordinateConverter.displayID(for: screen)
        let screenFrame = screen.frame
        let scale = screen.backingScaleFactor

        // Show border & HUD before building SCContentFilter so we can cleanly exclude our own windows
        if !isFullscreen {
            let border = RegionBorderWindow(targetAppKitRect: regionAppKitRect, borderColor: .systemRed)
            border.orderFrontRegardless()
            borderWindow = border
        }
        buildAndShowHUD(near: regionAppKitRect, format: currentFormat, fps: settings.recordingFPS, hasAudio: settings.recordSystemAudio && currentFormat == .mp4)

        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw NSError(domain: "LumiShot", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到目标显示器"])
                }

                let ownPID = ProcessInfo.processInfo.processIdentifier
                let excluded = content.windows.filter { $0.owningApplication?.processID == ownPID }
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

                let scStream = SCStream(filter: filter, configuration: config, delegate: nil)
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
                    self.isRecording = true
                    self.isPaused = false
                    self.elapsedSeconds = 0
                    self.lastTickDate = Date()
                    self.onRecordingStateChanged?(true)
                    self.startDurationTimer()
                }
            } catch {
                await MainActor.run {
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
                self.timerLabel?.stringValue = String(format: "%02d:%02d", total / 60, total % 60)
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
        guard isRecording else { return }
        isRecording = false
        onRecordingStateChanged?(false)
        durationTimer?.invalidate()
        durationTimer = nil

        let activeStream = stream
        let activeHandler = outputHandler
        let outURL = currentOutputURL
        stream = nil
        outputHandler = nil

        cleanupUI()

        if !discard && currentFormat == .gif {
            FloatingHUDToast.show("正在生成 GIF 动图...", icon: "hourglass", duration: 3.0)
        }

        Task {
            if let s = activeStream {
                try? await s.stopCapture()
            }
            if let handler = activeHandler {
                let savedURL = await handler.finish(discard: discard)
                await MainActor.run {
                    if discard {
                        if let u = outURL { try? FileManager.default.removeItem(at: u) }
                        FloatingHUDToast.show("已取消录屏", icon: "xmark.circle")
                    } else if let url = savedURL {
                        FloatingHUDToast.show("录屏已保存：\(url.lastPathComponent)", icon: "checkmark.circle.fill", duration: 2.5)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else {
                        FloatingHUDToast.show("录屏保存失败", icon: "exclamationmark.triangle")
                    }
                }
            }
        }
    }

    private func cleanupUI() {
        borderWindow?.orderOut(nil)
        borderWindow = nil
        hudPanel?.orderOut(nil)
        hudPanel = nil
        timerLabel = nil
        pauseButton = nil
    }
}

/// Thread-safe SCStreamOutput implementation handling MP4 AVAssetWriter encoding and GIF frame capture.
private final class RecordingStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {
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
    private var isFinished = false

    // GIF capture
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var gifFrames: [CGImage] = []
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

            writer.startWriting()
            self.assetWriter = writer
        }
    }

    func setPaused(_ paused: Bool) {
        lock.lock()
        isPaused = paused
        if !paused {
            // Reset pauseStartPTS on next sample
        }
        lock.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return }

        if format == .gif {
            guard type == .screen, !isPaused, gifFrames.count < maxGIFFrames else { return }
            guard let statusRaw = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first?[.status] as? Int,
                  SCFrameStatus(rawValue: statusRaw) == .complete else { return }
            if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                let ciImg = CIImage(cvPixelBuffer: pixelBuffer)
                if let cgImg = ciContext.createCGImage(ciImg, from: ciImg.extent) {
                    gifFrames.append(cgImg)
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
            if !pauseStartPTS.isValid {
                pauseStartPTS = pts
            }
            return
        } else if pauseStartPTS.isValid {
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

        guard let retimed = retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }

        switch type {
        case .screen:
            if let vIn = videoInput, vIn.isReadyForMoreMediaData {
                vIn.append(retimed)
            }
        case .audio:
            if let aIn = audioInput, aIn.isReadyForMoreMediaData {
                aIn.append(retimed)
            }
        case .microphone:
            if let mIn = micInput, mIn.isReadyForMoreMediaData {
                mIn.append(retimed)
            }
        @unknown default:
            break
        }
    }

    private func snapshotFinishState() -> (frames: [CGImage], writer: AVAssetWriter?, started: Bool) {
        lock.withLock {
            isFinished = true
            let framesCopy = gifFrames
            gifFrames.removeAll()
            return (framesCopy, assetWriter, sessionStarted)
        }
    }

    func finish(discard: Bool) async -> URL? {
        let state = snapshotFinishState()
        let framesCopy = state.frames
        let writer = state.writer
        let started = state.started

        if discard {
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            return nil
        }

        if format == .gif {
            return await Task.detached(priority: .userInitiated) { [outputURL, fps] in
                Self.encodeGIF(frames: framesCopy, fps: fps, to: outputURL) ? outputURL : nil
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

    private static func encodeGIF(frames: [CGImage], fps: Int, to url: URL) -> Bool {
        guard !frames.isEmpty else { return false }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else {
            return false
        }
        let fileProps: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFLoopCount as String: 0
            ]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        let delay = 1.0 / Double(max(1, fps))
        let frameProps: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFUnclampedDelayTime as String: delay,
                kCGImagePropertyGIFDelayTime as String: delay
            ]
        ]

        for img in frames {
            CGImageDestinationAddImage(dest, img, frameProps as CFDictionary)
        }
        return CGImageDestinationFinalize(dest)
    }
}
