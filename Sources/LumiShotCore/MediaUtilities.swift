import Foundation
import CoreGraphics
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// 屏幕内的逻辑点坐标，重新截图时由新快照决定实际像素倍率。
public struct CaptureRegion: Sendable {
    public let displayID: CGDirectDisplayID
    public let screenSize: CGSize
    public let rect: CGRect

    public init(displayID: CGDirectDisplayID, screenSize: CGSize, rect: CGRect) {
        self.displayID = displayID
        self.screenSize = screenSize
        self.rect = rect
    }

    public func matches(displayID: CGDirectDisplayID, screenSize: CGSize) -> Bool {
        self.displayID == displayID && self.screenSize == screenSize &&
            !rect.isEmpty && CGRect(origin: .zero, size: screenSize).contains(rect)
    }
}

/// Zero-copy pixel reader supporting both BGRA (ScreenCaptureKit little-endian) and RGBA CGImages.
public final class CGImagePixelReader {
    public let width: Int
    public let height: Int
    private let bytesPerRow: Int
    private let bytesPerPixel: Int
    private let data: CFData?
    private let isBGRA: Bool
    private let isAlphaFirst: Bool

    public init(cgImage: CGImage) {
        self.width = cgImage.width
        self.height = cgImage.height
        self.bytesPerRow = cgImage.bytesPerRow
        self.bytesPerPixel = max(4, cgImage.bitsPerPixel / 8)
        self.data = cgImage.dataProvider?.data

        let info = cgImage.bitmapInfo
        let byteOrder = info.intersection(.byteOrderMask)
        let alphaInfo = CGImageAlphaInfo(rawValue: info.rawValue & CGBitmapInfo.alphaInfoMask.rawValue)
        let alphaFirst = (alphaInfo == .premultipliedFirst || alphaInfo == .first || alphaInfo == .noneSkipFirst)

        if byteOrder == .byteOrder32Little {
            // Little-endian ARGB32 in memory is [B, G, R, A]; RGBA32 little-endian is [A, B, G, R]
            self.isBGRA = true
            self.isAlphaFirst = !alphaFirst
        } else {
            // Big-endian / default: ARGB is [A, R, G, B]; RGBA is [R, G, B, A]
            self.isBGRA = false
            self.isAlphaFirst = alphaFirst
        }
    }

    /// Reads (R, G, B) at top-left pixel coordinate (px, py) with zero heap allocation.
    @inline(__always)
    public func rgb(atX px: Int, y py: Int) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard px >= 0, px < width, py >= 0, py < height, let cfData = data else { return nil }
        let offset = py * bytesPerRow + px * bytesPerPixel
        let totalLen = CFDataGetLength(cfData)
        guard offset >= 0, offset + 3 < totalLen, let ptr = CFDataGetBytePtr(cfData) else { return nil }

        let c0 = ptr[offset]
        let c1 = ptr[offset + 1]
        let c2 = ptr[offset + 2]
        let c3 = ptr[offset + 3]

        if isBGRA {
            if isAlphaFirst {
                // [A, B, G, R]
                return (c3, c2, c1)
            } else {
                // [B, G, R, A] — standard macOS ScreenCaptureKit format
                return (c2, c1, c0)
            }
        } else {
            if isAlphaFirst {
                // [A, R, G, B]
                return (c1, c2, c3)
            } else {
                // [R, G, B, A]
                return (c0, c1, c2)
            }
        }
    }
}

public enum ImageCropper {
    /// Crops top and bottom portions of a CGImage by ratio (0.0 ... 0.45 each).
    public static func cropVertical(image: CGImage, trimTopRatio: CGFloat, trimBottomRatio: CGFloat) -> CGImage? {
        let top = min(max(0, trimTopRatio), 0.45)
        let bottom = min(max(0, trimBottomRatio), 0.45)
        guard top + bottom < 0.92 else { return image }
        if top < 0.001 && bottom < 0.001 { return image }

        let h = CGFloat(image.height)
        let cropY = (h * top).rounded()
        let cropH = max(8, (h * (1.0 - top - bottom)).rounded())
        let rect = CGRect(x: 0, y: cropY, width: CGFloat(image.width), height: min(cropH, h - cropY))
        return image.cropping(to: rect)
    }
}

public enum VideoToGIFConverter {
    public static let maxClipSeconds = 30.0

    public struct Clip: Sendable {
        public let start: Double
        public let end: Double

        public init?(start: Double, end: Double, duration: Double) {
            guard duration.isFinite, start.isFinite, end.isFinite, start >= 0,
                  end <= duration, end - start >= 0.02, end - start <= maxClipSeconds + 1e-9 else { return nil }
            self.start = start
            self.end = end
        }

        /// Formats a duration bound by truncating down to milliseconds so the displayed value never exceeds `duration`.
        public static func formattedLimit(_ seconds: Double) -> String {
            guard seconds.isFinite, seconds > 0 else { return "0" }
            let truncated = floor(seconds * 1000) / 1000
            var text = String(format: "%.3f", truncated)
            while text.contains(".") && (text.hasSuffix("0") || text.hasSuffix(".")) {
                text.removeLast()
            }
            return text
        }
    }

    public struct ConversionResult: Sendable {
        public let url: URL
        public let wasTruncated: Bool
        public let exportedSeconds: Double
    }

    /// Converts a local MP4/MOV video file into an optimized looping animated GIF using streaming writes + autoreleasepool.
    public static func convert(
        mp4URL: URL,
        fps: Int = 10,
        maxWidth: CGFloat = 960,
        maxDurationSeconds: Double = maxClipSeconds,
        clip: Clip? = nil
    ) async throws -> ConversionResult {
        let asset = AVURLAsset(url: mp4URL)
        let durationTime = try await asset.load(.duration)
        let rawSeconds = durationTime.seconds
        let start = clip?.start ?? 0
        let end = clip?.end ?? min(rawSeconds, min(maxDurationSeconds, maxClipSeconds))
        guard maxDurationSeconds.isFinite, maxDurationSeconds > 0, maxWidth.isFinite, maxWidth > 0,
              Clip(start: start, end: end, duration: rawSeconds) != nil else {
            throw NSError(domain: "LumiShot", code: -8, userInfo: [NSLocalizedDescriptionKey: L10n.tr("GIF 导出区间无效", "Invalid GIF export range")])
        }
        let wasTruncated = clip == nil && end < rawSeconds
        let totalSeconds = end - start
        let targetFPS = max(4, min(fps, 15))
        let frameCount = max(1, Int((totalSeconds * Double(targetFPS)).rounded()))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)

        let output = try CaptureOutput(to: mp4URL.deletingPathExtension().appendingPathExtension("gif"))
        let outURL = output.workingURL
        var completed = false
        defer {
            if !completed { try? FileManager.default.removeItem(at: outURL) }
        }

        guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.gif.identifier as CFString, frameCount, nil) else {
            throw NSError(domain: "LumiShot", code: -3, userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法创建 GIF 输出文件", "Failed to create GIF output file")])
        }
        let fileProps: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFLoopCount as String: 0
            ]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        // 按累计时间取整到 GIF 的百分之一秒，避免逐帧舍入造成总时长漂移。
        let maxTimestamp = max(0, rawSeconds - 0.001)
        var elapsed = 0
        for i in 0..<frameCount {
            try Task.checkCancellation()
            let seconds = min(start + totalSeconds * Double(i) / Double(frameCount), maxTimestamp)
            let t = CMTime(seconds: seconds, preferredTimescale: 60000)
            let image = try await generator.image(at: t).image
            let next = Int((totalSeconds * 100 * Double(i + 1) / Double(frameCount)).rounded())
            let delay = Double(next - elapsed) / 100
            elapsed = next
            appendGIFFrame(image, delay: delay, to: dest)
        }

        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "LumiShot", code: -2, userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法从视频提取画面帧或写入 GIF 失败", "Failed to extract video frames or finalize GIF")])
        }
        let savedURL = try output.finish()
        completed = true
        return ConversionResult(url: savedURL, wasTruncated: wasTruncated, exportedSeconds: totalSeconds)
    }

    private static func appendGIFFrame(_ image: CGImage, delay: Double, to dest: CGImageDestination) {
        autoreleasepool {
            let properties: [String: Any] = [
                kCGImagePropertyGIFDictionary as String: [
                    kCGImagePropertyGIFUnclampedDelayTime as String: delay,
                    kCGImagePropertyGIFDelayTime as String: delay
                ]
            ]
            CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        }
    }

    public static func writeGIF(frames: [CGImage], fps: Int, to url: URL) -> Bool {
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
            autoreleasepool {
                CGImageDestinationAddImage(dest, img, frameProps as CFDictionary)
            }
        }
        return CGImageDestinationFinalize(dest)
    }
}
