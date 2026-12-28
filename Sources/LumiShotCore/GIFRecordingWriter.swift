import Foundation
import CoreGraphics
import ImageIO

/// 调用方串行访问。只保留最后一帧，等下一帧或停止时再写入实际显示时长。
public final class GIFRecordingWriter {
    private let destination: CGImageDestination
    private let defaultDelay: Double
    private var pending: (frame: CGImage, pts: Double, time: TimeInterval)?
    private var pauseStart: TimeInterval?
    private var pausedDuration: TimeInterval = 0
    private var roundingError: TimeInterval = 0
    public private(set) var frameCount = 0
    public var isFull: Bool { frameCount >= 360 }

    public init(destination: CGImageDestination, fps: Int) {
        self.destination = destination
        defaultDelay = 1.0 / Double(max(1, fps))
    }

    public func setPaused(_ paused: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if paused {
            pauseStart = pauseStart ?? now
        } else if let start = pauseStart {
            pausedDuration += max(0, now - start)
            pauseStart = nil
        }
    }

    public func append(_ frame: CGImage, pts: Double, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard pauseStart == nil, !isFull else { return }
        if let pending {
            let delta = pts - pending.pts - pausedDuration
            flush(delay: delta.isFinite && delta > 0 ? delta : now - pending.time - pausedDuration)
        }
        guard !isFull else { return }
        pending = (frame, pts, now)
        pausedDuration = 0
    }

    public func finish(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if let pending {
            flush(delay: (pauseStart ?? now) - pending.time - pausedDuration)
        }
        return frameCount > 0 && CGImageDestinationFinalize(destination)
    }

    private func flush(delay: Double) {
        guard let pending else { return }
        // GIF 按百分之一秒计时，将不足一格的误差留给下一帧。
        let seconds = delay.isFinite && delay > 0.01 ? delay : defaultDelay
        let ticks = max(0.04, seconds) * 100 + roundingError
        var remaining = ticks.rounded()
        roundingError = ticks - remaining
        while remaining > 0 && !isFull {
            let chunk = min(remaining, Double(UInt16.max))
            let duration = chunk / 100
            let properties = [
                kCGImagePropertyGIFUnclampedDelayTime: duration,
                kCGImagePropertyGIFDelayTime: duration
            ]
            CGImageDestinationAddImage(destination, pending.frame, [kCGImagePropertyGIFDictionary: properties] as CFDictionary)
            remaining -= chunk
            frameCount += 1
        }
        self.pending = nil
    }
}
