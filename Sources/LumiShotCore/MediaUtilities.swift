import Foundation
import CoreGraphics
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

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
        maxDurationSeconds: Double = 30.0
    ) async throws -> ConversionResult {
        let asset = AVURLAsset(url: mp4URL)
        let durationTime = try await asset.load(.duration)
        let rawSeconds = max(0.2, CMTimeGetSeconds(durationTime))
        let wasTruncated = rawSeconds > maxDurationSeconds + 0.1
        let totalSeconds = min(rawSeconds, maxDurationSeconds)
        let targetFPS = max(4, min(fps, 15))
        let frameCount = max(2, Int((totalSeconds * Double(targetFPS)).rounded()))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)

        let outURL = mp4URL.deletingPathExtension().appendingPathExtension("gif")
        if FileManager.default.fileExists(atPath: outURL.path) {
            try? FileManager.default.removeItem(at: outURL)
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

        let delay = 1.0 / Double(targetFPS)
        let frameProps: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFUnclampedDelayTime as String: delay,
                kCGImagePropertyGIFDelayTime as String: delay
            ]
        ]

        var writtenFrames = 0
        for i in 0..<frameCount {
            let t = CMTime(seconds: Double(i) / Double(targetFPS), preferredTimescale: 600)
            if let cg = try? await generator.image(at: t).image {
                CGImageDestinationAddImage(dest, cg, frameProps as CFDictionary)
                writtenFrames += 1
            }
        }

        guard writtenFrames > 0, CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: outURL)
            throw NSError(domain: "LumiShot", code: -2, userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法从视频提取画面帧或写入 GIF 失败", "Failed to extract video frames or finalize GIF")])
        }
        return ConversionResult(url: outURL, wasTruncated: wasTruncated, exportedSeconds: totalSeconds)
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
