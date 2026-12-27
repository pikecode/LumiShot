import Foundation
import AppKit
import UniformTypeIdentifiers
import LumiShotCore

public enum ImageIOHelper {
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

        // 1. If user copied an image file in Finder, load the actual file rather than its Finder icon
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
                   let fileImg = NSImage(contentsOf: url) {
                    var rect = CGRect(origin: .zero, size: fileImg.size)
                    if let cgImage = fileImg.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
                        let logical = NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
                        return (cgImage, logical)
                    }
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
    public static func saveDirectly(cgImage: CGImage, prefix: String = "LumiShot", playSound: Bool = true) -> URL? {
        let settings = AppSettingsStore.shared
        let url = settings.defaultFileURL(prefix: prefix, ext: settings.imageFormat.rawValue)
        guard let data = encodeImage(cgImage: cgImage, format: settings.imageFormat) else { return nil }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            if playSound && settings.playCaptureSound {
                NSSound(named: NSSound.Name("Glass"))?.play()
            }
            return url
        } catch {
            return nil
        }
    }

    /// Saves a CGImage directly to the default save directory on a background queue (non-blocking).
    public static func saveDirectlyInBackground(cgImage: CGImage, prefix: String = "LumiShot", pngData: Data? = nil) {
        let settings = AppSettingsStore.shared
        let format = settings.imageFormat
        let url = settings.defaultFileURL(prefix: prefix, ext: format.rawValue)
        Task.detached(priority: .utility) {
            let data: Data?
            if format == .png, let existing = pngData {
                data = existing
            } else {
                data = encodeImage(cgImage: cgImage, format: format)
            }
            guard let data else { return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                // Ignore background auto-save failure silently
            }
        }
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
            iv.contentTintColor = .systemGreen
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

        bg.layoutSubtreeIfNeeded()
        let fit = bg.fittingSize
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: screenFrame.midX - fit.width / 2,
            y: screenFrame.minY + 64
        )
        panel.setFrame(NSRect(origin: origin, size: fit), display: true)
        panel.contentView = bg
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1
        }

        currentWindow = panel
        dismissTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { _ in
            Task { @MainActor in
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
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
}
