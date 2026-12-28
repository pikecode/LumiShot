import Foundation
import AppKit
import LumiShotCore

/// Always-on-top borderless floating image window ("Pin" / 贴图).
public final class PinWindow: NSPanel {
    public let cgImage: CGImage
    public let originalSize: NSSize
    private let imageView: PinContentView
    private var currentScale: CGFloat = 1.0
    private var currentOpacity: CGFloat = 1.0
    private let onClose: (PinWindow) -> Void

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public init(cgImage: CGImage, frame: CGRect, onClose: @escaping (PinWindow) -> Void) {
        self.cgImage = cgImage
        self.originalSize = frame.size
        self.onClose = onClose
        self.imageView = PinContentView(cgImage: cgImage, frame: CGRect(origin: .zero, size: frame.size))

        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isMovableByWindowBackground = true
        self.hidesOnDeactivate = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.contentView = imageView

        imageView.onDoubleClick = { [weak self] in
            self?.copyImage()
        }
        imageView.onCloseClicked = { [weak self] in
            self?.closePin()
        }
        imageView.onScrollZoom = { [weak self] delta, optionPressed in
            guard let self else { return }
            if optionPressed {
                self.adjustOpacity(delta: delta)
            } else {
                self.adjustScale(delta: delta)
            }
        }
        imageView.contextMenuProvider = { [weak self] in
            self?.buildContextMenu()
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        closePin()
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                copyImage()
                return true
            case "w":
                closePin()
                return true
            case "e":
                annotateImage()
                return true
            case "s":
                saveImage()
                return true
            case "0":
                resetSizeAndOpacity()
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        // ESC -> close pin
        if event.keyCode == 53 {
            closePin()
            return
        }
        if performKeyEquivalent(with: event) {
            return
        }
        super.keyDown(with: event)
    }

    private func adjustScale(delta: CGFloat) {
        let factor = 1.0 + (delta * 0.03)
        let newScale = min(max(0.2, currentScale * factor), 5.0)
        guard abs(newScale - currentScale) > 0.001 else { return }
        currentScale = newScale

        let newW = max(48, originalSize.width * currentScale)
        let newH = max(48, originalSize.height * currentScale)
        let oldFrame = frame
        let newOrigin = NSPoint(
            x: oldFrame.midX - newW / 2,
            y: oldFrame.midY - newH / 2
        )
        setFrame(NSRect(origin: newOrigin, size: NSSize(width: newW, height: newH)), display: true)
    }

    private func adjustOpacity(delta: CGFloat) {
        currentOpacity = min(max(0.25, currentOpacity + delta * 0.04), 1.0)
        alphaValue = currentOpacity
    }

    @objc private func copyImage() {
        ImageIOHelper.copyToPasteboard(cgImage: cgImage, logicalSize: originalSize)
        Task { @MainActor in
            FloatingHUDToast.show(L10n.tr("已复制贴图到剪贴板", "Pinned image copied to clipboard"))
        }
    }

    @objc private func saveImage() {
        Task { @MainActor in
            if let url = ImageIOHelper.saveWithDialog(cgImage: cgImage, prefix: "LumiShot_Pin") {
                FloatingHUDToast.show(L10n.tr("已保存：\(url.lastPathComponent)", "Saved: \(url.lastPathComponent)"))
            }
        }
    }

    @objc private func annotateImage() {
        ImageAnnotationWindow.present(cgImage: cgImage)
    }

    @objc private func beautifyImage() {
        let img = cgImage
        Task { @MainActor in
            BeautifyWindowController.present(cgImage: img)
        }
    }

    @objc private func performOCR() {
        let img = cgImage
        Task {
            do {
                let text = try await OCRService.recognizeText(in: img)
                await MainActor.run {
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        FloatingHUDToast.show(L10n.tr("未识别到文字", "No text detected"), icon: "exclamationmark.circle")
                    } else {
                        TextResultWindowController.present(title: L10n.tr("OCR 文字识别结果", "OCR Result"), text: text, previewImage: img)
                    }
                }
            } catch {
                await MainActor.run {
                    FloatingHUDToast.show(L10n.tr("OCR 识别失败", "OCR failed"), icon: "xmark.circle")
                }
            }
        }
    }

    @objc private func performQRDetect() {
        let img = cgImage
        Task {
            do {
                let codes = try await OCRService.detectBarcodes(in: img)
                await MainActor.run {
                    if codes.isEmpty {
                        FloatingHUDToast.show(L10n.tr("未检测到二维码", "No QR code detected"), icon: "exclamationmark.circle")
                    } else {
                        TextResultWindowController.present(title: L10n.tr("二维码识别结果", "QR Code Result"), text: codes.joined(separator: "\n"), previewImage: img)
                    }
                }
            } catch {
                await MainActor.run {
                    FloatingHUDToast.show(L10n.tr("二维码识别失败", "QR code detection failed"), icon: "xmark.circle")
                }
            }
        }
    }

    @objc private func resetSizeAndOpacity() {
        currentScale = 1.0
        currentOpacity = 1.0
        alphaValue = 1.0
        let old = frame
        let newOrigin = NSPoint(x: old.midX - originalSize.width / 2, y: old.midY - originalSize.height / 2)
        setFrame(NSRect(origin: newOrigin, size: originalSize), display: true)
    }

    @objc private func closePin() {
        orderOut(nil)
        onClose(self)
    }

    @objc private func closeAllPins() {
        Task { @MainActor in
            PinWindowManager.shared.closeAll()
        }
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: L10n.tr("复制图片 (⌘C)", "Copy Image (⌘C)"), action: #selector(copyImage), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        let saveItem = NSMenuItem(title: L10n.tr("保存图片... (⌘S)", "Save Image… (⌘S)"), action: #selector(saveImage), keyEquivalent: "")
        saveItem.target = self
        menu.addItem(saveItem)

        menu.addItem(.separator())

        let editItem = NSMenuItem(title: L10n.tr("再次标注… (⌘E)", "Annotate… (⌘E)"), action: #selector(annotateImage), keyEquivalent: "")
        editItem.target = self
        menu.addItem(editItem)

        let beautifyItem = NSMenuItem(title: L10n.tr("一键美化...", "Beautify…"), action: #selector(beautifyImage), keyEquivalent: "")
        beautifyItem.target = self
        menu.addItem(beautifyItem)

        let ocrItem = NSMenuItem(title: L10n.tr("OCR 文字识别", "Recognize Text (OCR)"), action: #selector(performOCR), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)

        let qrItem = NSMenuItem(title: L10n.tr("识别二维码", "Detect QR Code"), action: #selector(performQRDetect), keyEquivalent: "")
        qrItem.target = self
        menu.addItem(qrItem)

        menu.addItem(.separator())

        let resetItem = NSMenuItem(title: L10n.tr("还原原始尺寸与透明度 (⌘0)", "Reset Size and Opacity (⌘0)"), action: #selector(resetSizeAndOpacity), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        let tipItem = NSMenuItem(title: L10n.tr("提示：滚轮缩放 · ⌥+滚轮调透明度", "Scroll to zoom · ⌥+scroll for opacity"), action: nil, keyEquivalent: "")
        tipItem.isEnabled = false
        menu.addItem(tipItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: L10n.tr("关闭此贴图 (ESC)", "Close Pin (Esc)"), action: #selector(closePin), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        let closeAllItem = NSMenuItem(title: L10n.tr("关闭全部贴图", "Close All Pins"), action: #selector(closeAllPins), keyEquivalent: "")
        closeAllItem.target = self
        menu.addItem(closeAllItem)

        return menu
    }
}

private final class PinCloseButton: NSButton {
    var onClick: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        isBordered = false
        title = ""
        toolTip = L10n.tr("关闭贴图 (ESC / ⌘W)", "Close Pin (Esc / ⌘W)")
        setAccessibilityLabel(L10n.tr("关闭贴图", "Close Pin"))
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
        layer?.cornerRadius = 11
        layer?.borderWidth = 0.8
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        if let sym = NSImage(systemSymbolName: "xmark", accessibilityDescription: L10n.tr("关闭贴图", "Close Pin")) {
            image = sym.withSymbolConfiguration(.init(pointSize: 10, weight: .bold)) ?? sym
        }
        contentTintColor = .white
        target = self
        action = #selector(handleClick)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleClick() {
        onClick?()
    }
}

private final class PinContentView: NSView {
    private let cgImage: CGImage
    private let closeButton = PinCloseButton()
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    var onDoubleClick: (() -> Void)?
    var onCloseClicked: (() -> Void)?
    var onScrollZoom: ((CGFloat, Bool) -> Void)?
    var contextMenuProvider: (() -> NSMenu?)?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(cgImage: CGImage, frame: NSRect) {
        self.cgImage = cgImage
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true

        closeButton.isHidden = true
        closeButton.onClick = { [weak self] in
            self?.onCloseClicked?()
        }
        addSubview(closeButton)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        closeButton.isHidden = false
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        closeButton.isHidden = true
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKey()
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.05 else { return }
        let normalized = event.hasPreciseScrollingDeltas ? (delta / 8.0) : delta
        let optionPressed = event.modifierFlags.contains(.option)
        onScrollZoom?(normalized, optionPressed)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: bounds)

        ctx.setStrokeColor(isHovered ? NSColor.systemBlue.withAlphaComponent(0.85).cgColor : NSColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(isHovered ? 3.0 : 1.2)
        ctx.stroke(bounds.insetBy(dx: 0.6, dy: 0.6))
    }
}

@MainActor
public final class PinWindowManager {
    public static let shared = PinWindowManager()
    private var windows: [PinWindow] = []

    private init() {}

    public var activeCount: Int { windows.count }

    public func pin(cgImage: CGImage, at frame: CGRect) {
        let win = PinWindow(cgImage: cgImage, frame: frame) { [weak self] closed in
            self?.windows.removeAll(where: { $0 === closed })
        }
        windows.append(win)
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        if let content = win.contentView {
            win.makeFirstResponder(content)
        }
    }

    public func pinFromClipboard() {
        guard let (img, size) = ImageIOHelper.readImageFromPasteboard() else {
            FloatingHUDToast.show(L10n.tr("剪贴板中没有图片", "No image on the clipboard"), icon: "exclamationmark.circle")
            return
        }
        pinCentered(cgImage: img, size: size)
    }

    func pinCentered(cgImage: CGImage, size: NSSize) {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Clamp huge images nicely inside screen
        let maxW = sf.width * 0.7
        let maxH = sf.height * 0.7
        let ratio = min(1.0, min(maxW / max(1, size.width), maxH / max(1, size.height)))
        let displaySize = NSSize(width: max(60, size.width * ratio), height: max(60, size.height * ratio))
        let frame = CGRect(
            x: sf.midX - displaySize.width / 2,
            y: sf.midY - displaySize.height / 2,
            width: displaySize.width,
            height: displaySize.height
        )
        pin(cgImage: cgImage, at: frame)
    }

    public func closeAll() {
        for win in windows {
            win.orderOut(nil)
        }
        windows.removeAll()
    }
}
