import Foundation
import AppKit
import ScreenCaptureKit

public struct DetectedWindowInfo {
    public let windowID: CGWindowID
    public let ownerName: String
    public let title: String
    /// Frame in AppKit global screen coordinates (origin bottom-left of primary screen).
    public let appKitFrame: CGRect
}

public struct DisplaySnapshot {
    public let screen: NSScreen
    public let displayID: CGDirectDisplayID
    public let cgImage: CGImage
    public let backingScaleFactor: CGFloat
}

public enum ScreenCoordinateConverter {
    /// Height of the primary display (the one with origin (0, 0) in AppKit).
    public static var primaryScreenHeight: CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        return NSScreen.screens.first?.frame.height ?? 0
    }

    /// Converts Quartz/CG global coordinates (top-left origin, Y downward) to AppKit global coordinates (bottom-left origin, Y upward).
    public static func cgToAppKit(_ cgRect: CGRect) -> CGRect {
        let h = primaryScreenHeight
        return CGRect(
            x: cgRect.origin.x,
            y: h - cgRect.origin.y - cgRect.size.height,
            width: cgRect.size.width,
            height: cgRect.size.height
        )
    }

    /// Converts AppKit global coordinates to Quartz/CG global coordinates.
    public static func appKitToCG(_ appKitRect: CGRect) -> CGRect {
        let h = primaryScreenHeight
        return CGRect(
            x: appKitRect.origin.x,
            y: h - appKitRect.origin.y - appKitRect.size.height,
            width: appKitRect.size.width,
            height: appKitRect.size.height
        )
    }

    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        if let num = screen.deviceDescription[key] as? NSNumber {
            return CGDirectDisplayID(num.uint32Value)
        }
        return CGMainDisplayID()
    }
}

public final class ScreenCaptureService {
    public static let shared = ScreenCaptureService()

    private init() {}

    /// Captures all connected displays and collects visible application windows using ScreenCaptureKit.
    public func captureAllDisplaysAndWindows() async throws -> (snapshots: [DisplaySnapshot], windows: [DetectedWindowInfo]) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        // Collect only transient HUD/overlay window IDs of our own app (never exclude Settings/History/Pin/Preview windows!)
        let transientOwnWindowIDs: Set<CGWindowID> = await MainActor.run {
            var ids = Set<CGWindowID>()
            for win in NSApp.windows where win.windowNumber > 0 {
                let isTransientHUD = (win is CaptureOverlayWindow)
                    || (win is RegionBorderWindow)
                    || (win.ignoresMouseEvents && win.level.rawValue >= NSWindow.Level.statusBar.rawValue)
                if isTransientHUD {
                    ids.insert(CGWindowID(win.windowNumber))
                }
            }
            return ids
        }

        // Build visible window list (front-to-back order preserved by SCShareableContent / CGWindowList)
        var detectedWindows: [DetectedWindowInfo] = []
        let scWindowByID = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })

        // Use CGWindowListCopyWindowInfo for exact Z-order (front-to-back)
        if let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in rawList {
                guard let wid = info[kCGWindowNumber as String] as? CGWindowID,
                      !transientOwnWindowIDs.contains(wid),
                      let layer = info[kCGWindowLayer as String] as? Int,
                      layer == 0,
                      let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                      let cgBounds = CGRect(dictionaryRepresentation: boundsDict),
                      cgBounds.width >= 30, cgBounds.height >= 30
                else { continue }

                let owner = (info[kCGWindowOwnerName as String] as? String) ?? ""
                let title = (info[kCGWindowName as String] as? String) ?? scWindowByID[wid]?.title ?? ""
                if owner == "Window Server" || owner == "Dock" { continue }

                let appKitFrame = ScreenCoordinateConverter.cgToAppKit(cgBounds)
                detectedWindows.append(DetectedWindowInfo(
                    windowID: wid,
                    ownerName: owner,
                    title: title,
                    appKitFrame: appKitFrame
                ))
            }
        }

        // Capture all connected displays in parallel to minimize multi-monitor latency and frame skew
        let displayMetas: [(displayID: CGDirectDisplayID, scale: CGFloat)] = await MainActor.run {
            NSScreen.screens.map { (ScreenCoordinateConverter.displayID(for: $0), $0.backingScaleFactor) }
        }
        let excludedWindows = content.windows.filter { transientOwnWindowIDs.contains($0.windowID) }
        var jobs: [(displayID: CGDirectDisplayID, scale: CGFloat, filter: SCContentFilter, config: SCStreamConfiguration)] = []
        for meta in displayMetas {
            guard let scDisplay = content.displays.first(where: { $0.displayID == meta.displayID }) else { continue }
            // Exclude only transient HUD/overlay windows so user-visible Settings/Pin/History windows stay visible & capturable
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
            let config = SCStreamConfiguration()
            config.width = Int(CGFloat(scDisplay.width) * meta.scale)
            config.height = Int(CGFloat(scDisplay.height) * meta.scale)
            config.showsCursor = false
            config.capturesAudio = false
            config.scalesToFit = false
            jobs.append((meta.displayID, meta.scale, filter, config))
        }

        let rawCaptures: [(displayID: CGDirectDisplayID, cgImage: CGImage, scale: CGFloat)] = try await withThrowingTaskGroup(
            of: (CGDirectDisplayID, CGImage, CGFloat).self
        ) { group in
            for job in jobs {
                group.addTask {
                    let cgImg = try await SCScreenshotManager.captureImage(contentFilter: job.filter, configuration: job.config)
                    return (job.displayID, cgImg, job.scale)
                }
            }
            var collected: [(CGDirectDisplayID, CGImage, CGFloat)] = []
            collected.reserveCapacity(jobs.count)
            for try await item in group {
                collected.append(item)
            }
            return collected
        }

        let captured = rawCaptures
        let snapshots: [DisplaySnapshot] = await MainActor.run {
            captured.compactMap { item in
                guard let screen = NSScreen.screens.first(where: { ScreenCoordinateConverter.displayID(for: $0) == item.displayID }) else {
                    return nil
                }
                return DisplaySnapshot(
                    screen: screen,
                    displayID: item.displayID,
                    cgImage: item.cgImage,
                    backingScaleFactor: item.scale
                )
            }
        }

        return (snapshots, detectedWindows)
    }

    /// Cached region capture session for scrolling screenshots so SCShareableContent is queried once instead of 6x/sec.
    public final class ScrollingRegionCaptureSession: @unchecked Sendable {
        private let filter: SCContentFilter
        private let config: SCStreamConfiguration

        fileprivate init(filter: SCContentFilter, config: SCStreamConfiguration) {
            self.filter = filter
            self.config = config
        }

        public func captureFrame() async throws -> CGImage {
            try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }

    public func makeScrollingRegionSession(
        appKitRect: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) async throws -> ScrollingRegionCaptureSession? {
        guard appKitRect.width >= 8, appKitRect.height >= 8 else { return nil }

        let targetCenter = CGPoint(x: appKitRect.midX, y: appKitRect.midY)
        let screenInfo: (displayID: CGDirectDisplayID, screenFrame: CGRect, scale: CGFloat)? = await MainActor.run {
            let matched = NSScreen.screens.first(where: { $0.frame.contains(targetCenter) }) ?? NSScreen.main
            guard let s = matched else { return nil }
            return (ScreenCoordinateConverter.displayID(for: s), s.frame, s.backingScaleFactor)
        }
        guard let info = screenInfo else { return nil }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == info.displayID }) else { return nil }

        let excluded = content.windows.filter { $0.owningApplication?.processID == excludingPID }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)

        // Convert AppKit global rect to display-local top-left coordinates (points)
        let localX = appKitRect.origin.x - info.screenFrame.origin.x
        let localBottomY = appKitRect.origin.y - info.screenFrame.origin.y
        let localTopY = info.screenFrame.height - localBottomY - appKitRect.height

        let sourceRect = CGRect(
            x: max(0, localX),
            y: max(0, localTopY),
            width: min(appKitRect.width, info.screenFrame.width - max(0, localX)),
            height: min(appKitRect.height, info.screenFrame.height - max(0, localTopY))
        )

        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = max(1, Int((sourceRect.width * info.scale).rounded()))
        config.height = max(1, Int((sourceRect.height * info.scale).rounded()))
        config.showsCursor = false
        config.capturesAudio = false
        config.scalesToFit = false

        return ScrollingRegionCaptureSession(filter: filter, config: config)
    }

    /// Captures a single region in AppKit global coordinates.
    public func captureRegion(appKitRect: CGRect, excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier) async throws -> CGImage? {
        guard let session = try await makeScrollingRegionSession(appKitRect: appKitRect, excludingPID: excludingPID) else {
            return nil
        }
        return try await session.captureFrame()
    }

    /// Crops a CGImage corresponding to a screen's full snapshot given a local rect in AppKit view coordinates (origin bottom-left of screen).
    public static func cropSnapshot(_ snapshot: DisplaySnapshot, localAppKitRect: CGRect) -> CGImage? {
        let screenSize = snapshot.screen.frame.size
        guard screenSize.width > 0, screenSize.height > 0 else { return nil }

        let scaleX = CGFloat(snapshot.cgImage.width) / screenSize.width
        let scaleY = CGFloat(snapshot.cgImage.height) / screenSize.height

        // CGImage.cropping uses top-left origin in pixel coordinates
        let pixelX = (localAppKitRect.origin.x * scaleX).rounded()
        let pixelY = ((screenSize.height - localAppKitRect.maxY) * scaleY).rounded()
        let pixelW = (localAppKitRect.width * scaleX).rounded()
        let pixelH = (localAppKitRect.height * scaleY).rounded()

        let cropRect = CGRect(x: pixelX, y: pixelY, width: pixelW, height: pixelH)
            .intersection(CGRect(x: 0, y: 0, width: snapshot.cgImage.width, height: snapshot.cgImage.height))
        guard cropRect.width >= 1, cropRect.height >= 1 else { return nil }
        return snapshot.cgImage.cropping(to: cropRect)
    }
}
