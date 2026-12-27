import Foundation
import CoreGraphics
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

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
    /// Converts a local MP4/MOV video file into an optimized looping animated GIF beside the source file.
    public static func convert(
        mp4URL: URL,
        fps: Int = 10,
        maxWidth: CGFloat = 960,
        maxDurationSeconds: Double = 30.0
    ) async throws -> URL {
        let asset = AVURLAsset(url: mp4URL)
        let durationTime = try await asset.load(.duration)
        let totalSeconds = min(max(0.2, CMTimeGetSeconds(durationTime)), maxDurationSeconds)
        let targetFPS = max(4, min(fps, 15))
        let frameCount = max(2, Int((totalSeconds * Double(targetFPS)).rounded()))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)

        var frames: [CGImage] = []
        frames.reserveCapacity(frameCount)

        for i in 0..<frameCount {
            let t = CMTime(seconds: Double(i) / Double(targetFPS), preferredTimescale: 600)
            if let cg = try? generator.copyCGImage(at: t, actualTime: nil) {
                frames.append(cg)
            }
        }

        guard !frames.isEmpty else {
            throw NSError(domain: "LumiShot", code: -2, userInfo: [NSLocalizedDescriptionKey: "无法从视频提取画面帧"])
        }

        let outURL = mp4URL.deletingPathExtension().appendingPathExtension("gif")
        if FileManager.default.fileExists(atPath: outURL.path) {
            try? FileManager.default.removeItem(at: outURL)
        }

        guard writeGIF(frames: frames, fps: targetFPS, to: outURL) else {
            throw NSError(domain: "LumiShot", code: -3, userInfo: [NSLocalizedDescriptionKey: "写入 GIF 文件失败"])
        }
        return outURL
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
            CGImageDestinationAddImage(dest, img, frameProps as CFDictionary)
        }
        return CGImageDestinationFinalize(dest)
    }
}
