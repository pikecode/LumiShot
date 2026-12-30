import Foundation
import AppKit
import CoreImage
import ImageIO
import QuartzCore
import UniformTypeIdentifiers
import LumiShotCore

public enum ImageIOHelper {
    // 退出前等待截图和再次标注的异步保存完成。
    static let captureActions = DispatchGroup()

    /// Copies a CGImage to the general pasteboard as a single pasteboard item containing PNG + TIFF representations.
    /// Returns the encoded PNG data so callers (e.g. CaptureHistoryManager) can reuse it without double-encoding.
    @discardableResult
    public static func copyToPasteboard(cgImage: CGImage, logicalSize: NSSize? = nil) -> Data? {
        let size = logicalSize ?? NSSize(
            width: CGFloat(cgImage.width) / (NSScreen.main?.backingScaleFactor ?? 2.0),
            height: CGFloat(cgImage.height) / (NSScreen.main?.backingScaleFactor ?? 2.0)
        )
        let nsImage = NSImage(cgImage: cgImage, size: size)
        let pngData = encodeImage(cgImage: cgImage, format: .png)

        let pb = NSPasteboard.general
        pb.clearContents()

        let item = NSPasteboardItem()
        if let pngData = pngData {
            item.setData(pngData, forType: .png)
        }
        if let tiffData = nsImage.tiffRepresentation {
            item.setData(tiffData, forType: .tiff)
        }
        if !pb.writeObjects([item]) {
            pb.writeObjects([nsImage])
        }

        if AppSettingsStore.shared.playCaptureSound {
            NSSound(named: NSSound.Name("Pop"))?.play()
        }
        return pngData
    }

    /// Reads an image from the general pasteboard (for Pin/Beautify from Clipboard).
    /// Handles both raw image data and image files copied in Finder (avoiding Finder icon thumbnails).
    public static func readImageFromPasteboard() -> (CGImage, NSSize)? {
        let pb = NSPasteboard.general

        // 1. If user copied an image file in Finder, decode the actual file losslessly via ImageIO
        //    (avoiding Finder icon thumbnails and 1x-display downsampling from NSImage.cgImage)
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
                   let cgImage = loadOriginalCGImage(from: url) {
                    let scale = NSScreen.main?.backingScaleFactor ?? 2.0
                    let logical = NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
                    return (cgImage, logical)
                }
            }
        }

        // 2. Otherwise read image data directly from pasteboard
        guard let nsImage = NSImage(pasteboard: pb) else { return nil }
        var rect = CGRect(origin: .zero, size: nsImage.size)
        guard let cgImage = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let logical = nsImage.size.width > 0 ? nsImage.size : NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        return (cgImage, logical)
    }

    /// Loads full-resolution pixels from an image file URL via ImageIO, applying EXIF orientation if present.
    public static func loadOriginalCGImage(from url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let orientationRaw = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        if orientationRaw != 1,
           let ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            if let oriented = ctx.createCGImage(ci, from: ci.extent) {
                return oriented
            }
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    public static func encodeImage(cgImage: CGImage, format: ImageSaveFormat, jpegQuality: CGFloat = 0.92) -> Data? {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        switch format {
        case .png:
            return rep.representation(using: .png, properties: [:])
        case .jpeg:
            return rep.representation(using: .jpeg, properties: [.compressionFactor: jpegQuality])
        }
    }

    @MainActor
    public static func saveWithDialog(cgImage: CGImage, prefix: String = "LumiShot") -> URL? {
        let settings = AppSettingsStore.shared
        let panel = NSSavePanel()
        panel.directoryURL = URL(fileURLWithPath: settings.saveDirectoryPath, isDirectory: true)
        let ext = settings.imageFormat.rawValue
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        panel.nameFieldStringValue = "\(prefix)_\(formatter.string(from: Date())).\(ext)"
        panel.allowedContentTypes = settings.imageFormat == .png ? [.png, .jpeg] : [.jpeg, .png]
        panel.canCreateDirectories = true

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let chosenFormat: ImageSaveFormat = url.pathExtension.lowercased() == "jpg" || url.pathExtension.lowercased() == "jpeg" ? .jpeg : .png
        guard let data = encodeImage(cgImage: cgImage, format: chosenFormat) else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            if settings.playCaptureSound {
                NSSound(named: NSSound.Name("Glass"))?.play()
            }
            return url
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
            return nil
        }
    }

    @MainActor
    public static func saveDirectly(cgImage: CGImage, prefix: String = "LumiShot", playSound: Bool = true, pngData: Data? = nil) async -> URL? {
        let settings = AppSettingsStore.shared
        let format = settings.imageFormat
        let url = settings.defaultFileURL(prefix: prefix, ext: format.rawValue)
        let result = await Task.detached(priority: .userInitiated) { () -> URL? in
            let cached = format == .png ? pngData : nil
            guard let data = cached ?? encodeImage(cgImage: cgImage, format: format) else { return nil }
            return try? CaptureOutput.write(data, to: url)
        }.value
        if result != nil && playSound && settings.playCaptureSound {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        return result
    }
}

/// Lightweight, non-intrusive floating toast HUD shown near the bottom of the active screen.
@MainActor
public final class FloatingHUDToast {
    private static var currentWindow: NSPanel?
    private static var dismissTimer: Timer?

    public static func show(_ message: String, icon: String = "checkmark.circle.fill", duration: TimeInterval = 1.8) {
        dismissTimer?.invalidate()
        currentWindow?.orderOut(nil)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 42),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView()
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 21
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        if let sym = NSImage(systemSymbolName: icon, accessibilityDescription: nil) {
            let iv = NSImageView(image: sym.withSymbolConfiguration(.init(pointSize: 15, weight: .semibold)) ?? sym)
            iv.contentTintColor = iconTint(for: icon)
            stack.addArrangedSubview(iv)
        }

        let label = NSTextField(labelWithString: message)
        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        stack.addArrangedSubview(label)

        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bg.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor)
        ])

        let fit = bg.fittingSize
        bg.frame = NSRect(origin: .zero, size: fit)
        bg.layer?.cornerRadius = fit.height / 2
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let finalFrame = NSRect(
            x: (screenFrame.midX - fit.width / 2).rounded(),
            y: (screenFrame.minY + 64).rounded(),
            width: fit.width,
            height: fit.height
        )
        panel.contentView = bg
        bg.layoutSubtreeIfNeeded()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.setFrame(finalFrame, display: true)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            var startFrame = finalFrame
            startFrame.origin.y -= 6
            panel.setFrame(startFrame, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(finalFrame, display: true)
            }
        }

        currentWindow = panel
        dismissTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { _ in
            Task { @MainActor in
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = reduceMotion ? 0.01 : 0.22
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    panel.animator().alphaValue = 0
                }, completionHandler: {
                    Task { @MainActor in
                        panel.orderOut(nil)
                        if currentWindow === panel {
                            currentWindow = nil
                        }
                    }
                })
            }
        }
    }

    private static func iconTint(for symbol: String) -> NSColor {
        if symbol.contains("xmark") {
            return .systemRed
        }
        if symbol.contains("triangle") || symbol.contains("exclamation") || symbol.contains("hourglass") {
            return .systemOrange
        }
        if symbol.contains("checkmark") {
            return .systemGreen
        }
        return .systemCyan
    }
}
