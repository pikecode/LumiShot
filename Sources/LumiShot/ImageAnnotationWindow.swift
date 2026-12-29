import AppKit
import LumiShotCore

@MainActor
final class ImageAnnotationWindow: NSWindow, NSWindowDelegate {
    private static var openWindows: [ImageAnnotationWindow] = []

    static func present(cgImage: CGImage) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let window = ImageAnnotationWindow(cgImage: cgImage, screen: screen)
        openWindows.append(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    init(cgImage: CGImage, screen: NSScreen) {
        let scale = screen.backingScaleFactor
        let size = CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        let visible = screen.visibleFrame
        let header: CGFloat = 104
        let frame = CGRect(x: 0, y: 0, width: min(visible.width * 0.9, max(700, size.width + 24)),
                           height: min(visible.height * 0.85, max(420, size.height + header + 24)))
        super.init(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        delegate = self
        title = L10n.tr("再次标注", "Annotate Image") + "  ·  \(cgImage.width) × \(cgImage.height) px"
        minSize = NSSize(width: 680, height: 320)
        level = .floating
        acceptsMouseMovedEvents = true
        setFrameOrigin(NSPoint(x: visible.midX - self.frame.width / 2, y: visible.midY - self.frame.height / 2))

        // 只使用原图像素，显示器缩放和手势缩放均不改变导出尺寸。
        let snapshot = DisplaySnapshot(screen: screen, displayID: ScreenCoordinateConverter.displayID(for: screen),
                                       cgImage: cgImage, backingScaleFactor: scale)
        let editor = CaptureOverlayView(frame: CGRect(origin: .zero, size: size), snapshot: snapshot,
                                        windows: [], mode: .imageEditor) { [weak self] result in
            self?.handle(result)
        }
        let host = NSView(frame: frame)
        contentView = host
        editor.installEditorToolbars(in: host)
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: frame.width, height: frame.height - header))
        scroll.autoresizingMask = [.width, .height]
        scroll.contentView = CenteredClipView(frame: scroll.bounds)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scroll.documentView = editor
        host.addSubview(scroll)
        let clip = scroll.contentView
        var viewport = clip.bounds
        viewport.origin.y = size.height - viewport.height
        clip.scroll(to: clip.constrainBoundsRect(viewport).origin)
        initialFirstResponder = editor
    }

    func windowWillClose(_ notification: Notification) {
        Self.openWindows.removeAll { $0 === self }
    }

    private func handle(_ result: CaptureOverlayResult) {
        let prefix = "LumiShot_Annotated"
        switch result {
        case .copied(let image, let region):
            ImageIOHelper.copyToPasteboard(cgImage: image, logicalSize: region.rect.size)
            FloatingHUDToast.show(L10n.tr("已复制标注图片", "Annotated image copied"))
        case .saved(let image, _):
            if let url = ImageIOHelper.saveWithDialog(cgImage: image, prefix: prefix) {
                FloatingHUDToast.show(L10n.tr("已保存 \(url.lastPathComponent)", "Saved \(url.lastPathComponent)"))
            }
        case .quickSaved(let image, _):
            ImageIOHelper.captureActions.enter()
            Task { @MainActor in
                defer { ImageIOHelper.captureActions.leave() }
                if let url = await ImageIOHelper.saveDirectly(cgImage: image, prefix: prefix) {
                    FloatingHUDToast.show(L10n.tr("已保存 \(url.lastPathComponent)", "Saved \(url.lastPathComponent)"))
                } else {
                    FloatingHUDToast.show(L10n.tr("保存失败", "Save failed"), icon: "exclamationmark.triangle")
                }
            }
        case .pinned(let image, let rect):
            PinWindowManager.shared.pinCentered(cgImage: image, size: rect.size)
        case .cancelled:
            close()
        default:
            break
        }
    }
}

private final class CenteredClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let size = documentView?.frame.size else { return rect }
        if size.width < rect.width { rect.origin.x = (size.width - rect.width) / 2 }
        if size.height < rect.height { rect.origin.y = (size.height - rect.height) / 2 }
        return rect
    }
}
