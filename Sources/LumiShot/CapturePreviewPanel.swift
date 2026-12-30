import AppKit
import AVFoundation
import LumiShotCore
import UniformTypeIdentifiers

@MainActor
final class CapturePreviewPanel: NSPanel {
    enum Result {
        case screenshot(CGImage, CaptureRegion, Data?, URL?)
        case recording(URL)
    }

    private static var activePanel: CapturePreviewPanel?
    private var recordingURL: URL?
    private var dismissTimer: Timer?
    private var isMouseHovering = false
    private var isDragging = false
    private var infoLabel: NSTextField?
    private var dragThumbView: DraggableFileThumbView?
    private var convertGIFButton: ActionButton?
    private var conversionTask: Task<Void, Never>?

    static func present(_ result: Result) {
        if case .screenshot = result, !AppSettingsStore.shared.showCapturePreview { return }
        activePanel?.closeNow()
        let panel = CapturePreviewPanel(result)
        activePanel = panel
        panel.showAnimated()
    }

    static func dismissScreenshot() {
        if activePanel?.recordingURL == nil { activePanel?.closeNow() }
    }

    private init(_ result: Result) {
        let screen: NSScreen?
        switch result {
        case .screenshot(_, let region, _, _):
            screen = NSScreen.screens.first { ScreenCoordinateConverter.displayID(for: $0) == region.displayID } ?? NSScreen.main
        case .recording(let url):
            recordingURL = url
            screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        }
        let w: CGFloat = 316
        let h: CGFloat = 202
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: sf.maxX - w - 18, y: sf.minY + 18, width: w, height: h)

        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.level = .floating
        self.hidesOnDeactivate = false
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        buildUI(result)
    }

    private func buildUI(_ result: Result) {
        let bg = HoverTrackingEffectView(frame: NSRect(origin: .zero, size: frame.size))
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        bg.onHoverChanged = { [weak self] hovering in
            guard let self else { return }
            self.isMouseHovering = hovering
            if hovering || self.isDragging {
                self.dismissTimer?.invalidate()
            } else {
                self.scheduleDismiss(after: 6.0)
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

        let dragView: DraggableFileThumbView
        let info: String
        switch result {
        case .recording(let url):
            dragView = DraggableFileThumbView(writer: url as NSURL, image: generateThumbnail(for: url))
            info = formattedFileInfo(for: url)
        case .screenshot(let image, let region, let png, let url):
            let thumb = NSImage(cgImage: image, size: region.rect.size)
            let writer: NSPasteboardWriting
            if let url {
                writer = url as NSURL
            } else if let png {
                writer = ScreenshotPromise(png: png)
            } else {
                writer = thumb
            }
            dragView = DraggableFileThumbView(writer: writer, image: thumb)
            info = "\(image.width) × \(image.height) px · " + (url?.lastPathComponent ?? L10n.tr("已复制到剪贴板", "Copied to clipboard"))
        }
        dragView.setAccessibilityLabel(L10n.tr("拖拽分享预览", "Drag preview to share"))
        dragView.onDraggingChanged = { [weak self] dragging in
            guard let self else { return }
            self.isDragging = dragging
            if dragging {
                self.dismissTimer?.invalidate()
            } else if !self.isMouseHovering {
                self.scheduleDismiss(after: self.recordingURL == nil ? 6 : 12)
            }
        }
        dragView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dragView.heightAnchor.constraint(equalToConstant: 112),
            dragView.widthAnchor.constraint(equalToConstant: 296)
        ])
        dragThumbView = dragView
        stack.addArrangedSubview(dragView)

        let lbl = NSTextField(labelWithString: info)
        lbl.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        lbl.textColor = .white
        lbl.lineBreakMode = .byTruncatingMiddle
        infoLabel = lbl
        stack.addArrangedSubview(lbl)

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6

        let dragTip = NSTextField(labelWithString: L10n.tr("可拖走", "Drag to share"))
        dragTip.font = NSFont.systemFont(ofSize: 10.5)
        dragTip.textColor = NSColor.white.withAlphaComponent(0.65)
        row.addArrangedSubview(dragTip)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        switch result {
        case .screenshot(let image, let region, _, let url):
            row.addArrangedSubview(makeMiniBtn(L10n.tr("贴图", "Pin")) { [weak self] in
                self?.closeNow()
                PinWindowManager.shared.pinCentered(cgImage: image, size: region.rect.size)
            })
            row.addArrangedSubview(makeMiniBtn(L10n.tr("美化", "Beautify")) { [weak self] in
                self?.closeNow()
                BeautifyWindowController.present(cgImage: image)
            })
            if let url {
                row.addArrangedSubview(makeMiniBtn("Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                })
            } else {
                row.addArrangedSubview(makeMiniBtn(L10n.tr("保存", "Save"), tint: .systemBlue) { [weak self] in
                    if let saved = ImageIOHelper.saveWithDialog(cgImage: image) {
                        self?.closeNow()
                        FloatingHUDToast.show(L10n.tr("已保存：\(saved.lastPathComponent)", "Saved: \(saved.lastPathComponent)"))
                    }
                })
            }
        case .recording(let url):
            if url.pathExtension.lowercased() == "mp4" {
                let gifBtn = makeMiniBtn(L10n.tr("转 GIF", "To GIF"), tint: .systemBlue) { [weak self] in
                    self?.convertCurrentMP4ToGIF()
                }
                convertGIFButton = gifBtn
                row.addArrangedSubview(gifBtn)
            }
            row.addArrangedSubview(makeMiniBtn(L10n.tr("播放", "Play")) { [weak self] in
                if let url = self?.recordingURL { NSWorkspace.shared.open(url) }
            })
            row.addArrangedSubview(makeMiniBtn("Finder") { [weak self] in
                if let url = self?.recordingURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            })
        }

        let closeBtn = makeMiniBtn("✕") { [weak self] in
            self?.closeNow()
        }
        closeBtn.setAccessibilityLabel(L10n.tr("关闭预览", "Close Preview"))
        row.addArrangedSubview(closeBtn)

        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalToConstant: 296).isActive = true

        contentView = bg
    }

    private func formattedFileInfo(for url: URL) -> String {
        let fileSizeMB = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue ?? 0) / (1024 * 1024)
        return "\(url.lastPathComponent)  (\(String(format: "%.1f", max(0.1, fileSizeMB))) MB)"
    }

    private func chooseClip(duration: Double) -> VideoToGIFConverter.Clip? {
        let alert = NSAlert()
        alert.messageText = L10n.tr("导出 GIF 片段", "Export GIF Clip")
        let total = VideoToGIFConverter.Clip.formattedLimit(duration)
        let defaultEnd = VideoToGIFConverter.Clip.formattedLimit(min(duration, VideoToGIFConverter.maxClipSeconds))
        alert.informativeText = L10n.tr("视频长 \(total) 秒。输入起止秒数，最长 30 秒。", "Duration \(total) s. Enter start and end times, up to 30 seconds.")
        let start = NSTextField(string: "0")
        let end = NSTextField(string: defaultEnd)
        let from = L10n.tr("开始", "Start")
        let to = L10n.tr("结束", "End")
        start.setAccessibilityLabel(from)
        end.setAccessibilityLabel(to)
        let row = NSStackView(views: [NSTextField(labelWithString: from), start, NSTextField(labelWithString: to), end])
        for field in [start, end] { field.widthAnchor.constraint(equalToConstant: 98).isActive = true }
        row.setFrameSize(row.fittingSize)
        alert.accessoryView = row
        alert.addButton(withTitle: L10n.tr("导出", "Export"))
        alert.addButton(withTitle: L10n.tr("取消", "Cancel"))
        alert.window.initialFirstResponder = start
        NSApp.activate(ignoringOtherApps: true)
        func seconds(_ field: NSTextField) -> Double? {
            Double(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        while alert.runModal() == .alertFirstButtonReturn {
            if let a = seconds(start), let b = seconds(end),
               let clip = VideoToGIFConverter.Clip(start: a, end: b, duration: duration) { return clip }
            alert.informativeText = L10n.tr("时间须在 0 至 \(total) 秒内，结束须晚于开始，片段长 0.02 至 30 秒。", "Use 0–\(total) s, end after start, and a length of 0.02–30 s.")
        }
        return nil
    }

    private func convertCurrentMP4ToGIF() {
        guard let srcURL = recordingURL, conversionTask == nil else { return }
        dismissTimer?.invalidate()
        convertGIFButton?.isEnabled = false
        conversionTask = Task {
            defer {
                conversionTask = nil
                convertGIFButton?.title = L10n.tr("转 GIF", "To GIF")
                convertGIFButton?.isEnabled = recordingURL == srcURL
                if Self.activePanel === self {
                    scheduleDismiss(after: 12)
                }
            }
            do {
                let duration = try await AVURLAsset(url: srcURL).load(.duration).seconds
                guard !Task.isCancelled, Self.activePanel === self else { return }
                guard duration.isFinite, duration >= 0.02 else { throw CocoaError(.fileReadCorruptFile) }
                guard let clip = chooseClip(duration: duration), !Task.isCancelled, Self.activePanel === self else { return }
                convertGIFButton?.title = L10n.tr("转换中…", "Converting…")
                ImageIOHelper.captureActions.enter()
                defer { ImageIOHelper.captureActions.leave() }
                let result = try await VideoToGIFConverter.convert(mp4URL: srcURL, clip: clip)
                guard !Task.isCancelled, Self.activePanel === self else { return }
                let url = result.url
                recordingURL = url
                infoLabel?.stringValue = formattedFileInfo(for: url)
                dragThumbView?.updateFile(url: url, image: generateThumbnail(for: url))
                convertGIFButton?.isHidden = true
                FloatingHUDToast.show(L10n.tr("GIF 已生成，可直接拖走：\(url.lastPathComponent)", "GIF ready to drag: \(url.lastPathComponent)"), duration: 2.8)
            } catch is CancellationError {
                return
            } catch {
                guard Self.activePanel === self else { return }
                FloatingHUDToast.show(L10n.tr("转换 GIF 失败：\(error.localizedDescription)", "GIF conversion failed: \(error.localizedDescription)"), icon: "xmark.circle")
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
        scheduleDismiss(after: recordingURL == nil ? 6 : 12)
    }

    private func scheduleDismiss(after seconds: TimeInterval) {
        dismissTimer?.invalidate()
        if isDragging || (convertGIFButton?.isEnabled == false && convertGIFButton?.isHidden == false) { return }
        dismissTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isMouseHovering, !self.isDragging else { return }
                self.closeNow()
            }
        }
    }

    private func closeNow() {
        conversionTask?.cancel()
        conversionTask = nil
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
    private var writer: NSPasteboardWriting
    private var image: NSImage
    var onDraggingChanged: ((Bool) -> Void)?

    init(writer: NSPasteboardWriting, image: NSImage) {
        self.writer = writer
        self.image = image
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
    }

    func updateFile(url: URL, image: NSImage) {
        writer = url as NSURL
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

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(bounds, contents: image)
        onDraggingChanged?(true)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDraggingChanged?(false)
    }
}

/// Finder 通过文件承诺获取 PNG，接受图片的应用可以直接读取同一份数据。
final class ScreenshotPromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private let png: Data
    private let fileName = AppSettingsStore.shared.defaultFileURL(prefix: "LumiShot", ext: "png").lastPathComponent

    init(png: Data) {
        self.png = png
        super.init()
        fileType = UTType.png.identifier
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.png]
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .png { return png }
        return super.pasteboardPropertyList(forType: type)
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        fileName
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        do {
            try png.write(to: url, options: .atomic)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}
