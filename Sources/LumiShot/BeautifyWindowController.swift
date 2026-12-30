import Foundation
import AppKit
import LumiShotCore

/// Interactive pure-AppKit Screenshot Beautification Studio:
/// Gradient background presets, padding, corner radius, shadow intensity, and macOS window chrome.
@MainActor
public final class BeautifyWindowController: NSWindowController {
    private static var openControllers: [BeautifyWindowController] = []

    private let sourceImage: CGImage
    private let previewSourceImage: CGImage
    private let isPreviewDownscaled: Bool
    private var config = BeautifyConfig()
    private var renderedImage: CGImage?
    private var renderedConfig: BeautifyConfig?
    private var renderTask: Task<Void, Never>?
    private var pendingPreviewConfig: BeautifyConfig?
    private var closeObserver: NSObjectProtocol?

    private let previewImageView = NSImageView()
    private let presetNameLabel = NSTextField(labelWithString: "")
    private let dimensionLabel = NSTextField(labelWithString: "")
    private let paddingSlider = NSSlider(value: 64, minValue: 16, maxValue: 140, target: nil, action: nil)
    private let cornerSlider = NSSlider(value: 18, minValue: 0, maxValue: 40, target: nil, action: nil)
    private let shadowSlider = NSSlider(value: 0.65, minValue: 0, maxValue: 1.0, target: nil, action: nil)
    private let paddingValueLabel = NSTextField(labelWithString: "64")
    private let cornerValueLabel = NSTextField(labelWithString: "18")
    private let shadowValueLabel = NSTextField(labelWithString: "65%")
    private let chromeCheckbox = NSButton(checkboxWithTitle: L10n.tr("macOS 窗口标题栏", "macOS Title Bar"), target: nil, action: nil)
    private let darkChromeCheckbox = NSButton(checkboxWithTitle: L10n.tr("深色标题栏", "Dark Title Bar"), target: nil, action: nil)
    private var presetSwatches: [GradientSwatchView] = []

    public static func present(cgImage: CGImage) {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let controller = BeautifyWindowController(cgImage: cgImage, screen: screen)
        openControllers.append(controller)
        controller.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: controller.window,
            queue: .main
        ) { _ in
            Task { @MainActor in
                controller.renderTask?.cancel()
                controller.renderTask = nil
                if let obs = controller.closeObserver {
                    NotificationCenter.default.removeObserver(obs)
                    controller.closeObserver = nil
                }
                openControllers.removeAll(where: { $0 === controller })
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    deinit {
        renderTask?.cancel()
        if let obs = closeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    init(cgImage: CGImage, screen: NSScreen? = NSScreen.main) {
        self.sourceImage = cgImage
        if let downscaled = Self.makePreviewSource(from: cgImage, maxSide: 1400) {
            self.previewSourceImage = downscaled
            self.isPreviewDownscaled = true
        } else {
            self.previewSourceImage = cgImage
            self.isPreviewDownscaled = false
        }
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let winW = min(max(720, visible.width * 0.62), min(920, visible.width * 0.9))
        let winH = min(max(540, visible.height * 0.72), min(680, visible.height * 0.88))
        let origin = NSPoint(x: visible.midX - winW / 2, y: visible.midY - winH / 2)

        let win = BeautifyPanelWindow(
            contentRect: NSRect(origin: origin, size: NSSize(width: winW, height: winH)),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.tr("LumiShot 一键截图美化", "LumiShot Beautify")
        win.minSize = NSSize(width: 680, height: 500)
        win.isReleasedWhenClosed = false
        super.init(window: win)

        win.onCopyShortcut = { [weak self] in self?.copyRendered() }
        win.onSaveShortcut = { [weak self] in self?.saveRendered() }

        buildUI()
        // Render first preview frame synchronously from the capped preview source so the window
        // opens instantaneously even for 4K/5K captures, while exports use full-resolution sourceImage.
        let initialPreview = BeautifyRenderer.render(image: previewSourceImage, config: config)
        applyPreviewImage(initialPreview, for: config, isFullResolution: !isPreviewDownscaled)
    }

    private static func makePreviewSource(from image: CGImage, maxSide: Int) -> CGImage? {
        let maxDim = max(image.width, image.height)
        guard maxDim > maxSide, maxSide > 0 else { return nil }
        let ratio = CGFloat(maxSide) / CGFloat(maxDim)
        let targetW = max(1, Int((CGFloat(image.width) * ratio).rounded()))
        let targetH = max(1, Int((CGFloat(image.height) * ratio).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        // 1. Preview canvas area (absorbs all extra vertical/horizontal space without letting NSImageView resize the window)
        let previewHost = NSView()
        previewHost.wantsLayer = true
        previewHost.layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
        previewHost.translatesAutoresizingMaskIntoConstraints = false
        previewHost.setContentHuggingPriority(.defaultLow, for: .vertical)
        previewHost.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewHost.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        previewImageView.imageScaling = .scaleProportionallyDown
        previewImageView.imageAlignment = .alignCenter
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewImageView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        previewImageView.setContentHuggingPriority(.defaultLow, for: .vertical)
        previewImageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewImageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        previewHost.addSubview(previewImageView)
        NSLayoutConstraint.activate([
            previewImageView.leadingAnchor.constraint(equalTo: previewHost.leadingAnchor, constant: 20),
            previewImageView.trailingAnchor.constraint(equalTo: previewHost.trailingAnchor, constant: -20),
            previewImageView.topAnchor.constraint(equalTo: previewHost.topAnchor, constant: 20),
            previewImageView.bottomAnchor.constraint(equalTo: previewHost.bottomAnchor, constant: -20)
        ])

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false

        // 2. Bottom controls container (fixed intrinsic height, full width)
        let controlsHost = NSView()
        controlsHost.translatesAutoresizingMaskIntoConstraints = false

        let controls = NSStackView()
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 12
        controls.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 14, right: 18)
        controls.translatesAutoresizingMaskIntoConstraints = false
        controlsHost.addSubview(controls)
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: controlsHost.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: controlsHost.trailingAnchor),
            controls.topAnchor.constraint(equalTo: controlsHost.topAnchor),
            controls.bottomAnchor.constraint(equalTo: controlsHost.bottomAnchor)
        ])

        // Row 1: Gradient swatches + active preset name + output size
        let presetRow = NSStackView()
        presetRow.orientation = .horizontal
        presetRow.alignment = .centerY
        presetRow.spacing = 8
        let bgLabel = NSTextField(labelWithString: L10n.tr("渐变背景", "Gradient"))
        bgLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        presetRow.addArrangedSubview(bgLabel)

        for preset in BeautifyGradientPreset.presets {
            let swatch = GradientSwatchView(preset: preset)
            swatch.toolTip = L10n.tr(preset.name, preset.id.capitalized)
            swatch.onClick = { [weak self] in
                guard let self else { return }
                self.config.preset = preset
                self.refreshPresetSelection()
                self.scheduleRerender()
            }
            presetSwatches.append(swatch)
            presetRow.addArrangedSubview(swatch)
        }

        presetNameLabel.font = NSFont.systemFont(ofSize: 11.5)
        presetNameLabel.textColor = .secondaryLabelColor
        presetRow.addArrangedSubview(presetNameLabel)

        let presetSpacer = NSView()
        presetSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        presetRow.addArrangedSubview(presetSpacer)

        dimensionLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        dimensionLabel.textColor = .secondaryLabelColor
        presetRow.addArrangedSubview(dimensionLabel)

        controls.addArrangedSubview(presetRow)
        presetRow.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -36).isActive = true

        // Row 2: Sliders with live numeric readouts
        let sliderRow = NSStackView()
        sliderRow.orientation = .horizontal
        sliderRow.alignment = .centerY
        sliderRow.spacing = 18

        paddingSlider.target = self; paddingSlider.action = #selector(controlChanged)
        cornerSlider.target = self; cornerSlider.action = #selector(controlChanged)
        shadowSlider.target = self; shadowSlider.action = #selector(controlChanged)

        sliderRow.addArrangedSubview(makeLabeledSlider(L10n.tr("边距", "Padding"), slider: paddingSlider, valueLabel: paddingValueLabel))
        sliderRow.addArrangedSubview(makeLabeledSlider(L10n.tr("圆角", "Radius"), slider: cornerSlider, valueLabel: cornerValueLabel))
        sliderRow.addArrangedSubview(makeLabeledSlider(L10n.tr("阴影", "Shadow"), slider: shadowSlider, valueLabel: shadowValueLabel))

        let sliderSpacer = NSView()
        sliderSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sliderRow.addArrangedSubview(sliderSpacer)

        controls.addArrangedSubview(sliderRow)
        sliderRow.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -36).isActive = true

        // Row 3: Window chrome checkboxes + Export actions
        let actionRow = NSStackView()
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 12

        chromeCheckbox.state = .on
        chromeCheckbox.target = self
        chromeCheckbox.action = #selector(controlChanged)
        actionRow.addArrangedSubview(chromeCheckbox)

        darkChromeCheckbox.state = .on
        darkChromeCheckbox.target = self
        darkChromeCheckbox.action = #selector(controlChanged)
        actionRow.addArrangedSubview(darkChromeCheckbox)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        actionRow.addArrangedSubview(spacer)

        let pinBtn = ActionButton()
        pinBtn.title = L10n.tr("桌面贴图", "Pin")
        pinBtn.bezelStyle = .rounded
        pinBtn.onClick = { [weak self] in self?.pinRendered() }
        actionRow.addArrangedSubview(pinBtn)

        let saveBtn = ActionButton()
        saveBtn.title = L10n.tr("保存美化图...", "Save Image…")
        saveBtn.bezelStyle = .rounded
        saveBtn.onClick = { [weak self] in self?.saveRendered() }
        actionRow.addArrangedSubview(saveBtn)

        let copyBtn = ActionButton()
        copyBtn.title = L10n.tr("复制到剪贴板", "Copy to Clipboard")
        copyBtn.bezelStyle = .rounded
        copyBtn.keyEquivalent = "\r"
        copyBtn.onClick = { [weak self] in self?.copyRendered() }
        actionRow.addArrangedSubview(copyBtn)

        controls.addArrangedSubview(actionRow)
        actionRow.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -36).isActive = true

        contentView.addSubview(previewHost)
        contentView.addSubview(sep)
        contentView.addSubview(controlsHost)

        NSLayoutConstraint.activate([
            previewHost.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            previewHost.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            previewHost.topAnchor.constraint(equalTo: contentView.topAnchor),
            previewHost.bottomAnchor.constraint(equalTo: sep.topAnchor),
            previewHost.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),

            sep.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: controlsHost.topAnchor),

            controlsHost.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            controlsHost.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            controlsHost.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        refreshPresetSelection()
        refreshSliderValueLabels()
    }

    private func makeLabeledSlider(_ title: String, slider: NSSlider, valueLabel: NSTextField) -> NSView {
        let s = NSStackView()
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = 6
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 12)
        s.addArrangedSubview(label)
        slider.controlSize = .small
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 108).isActive = true
        s.addArrangedSubview(slider)
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.widthAnchor.constraint(equalToConstant: 34).isActive = true
        s.addArrangedSubview(valueLabel)
        return s
    }

    private func refreshPresetSelection() {
        for swatch in presetSwatches {
            swatch.isSelected = (swatch.preset == config.preset)
        }
        presetNameLabel.stringValue = L10n.tr(config.preset.name, config.preset.id.capitalized)
    }

    private func refreshSliderValueLabels() {
        paddingValueLabel.stringValue = "\(Int(config.padding.rounded()))"
        cornerValueLabel.stringValue = "\(Int(config.cornerRadius.rounded()))"
        shadowValueLabel.stringValue = "\(Int((config.shadowIntensity * 100).rounded()))%"
    }

    @objc private func controlChanged() {
        config.padding = CGFloat(paddingSlider.doubleValue)
        config.cornerRadius = CGFloat(cornerSlider.doubleValue)
        config.shadowIntensity = CGFloat(shadowSlider.doubleValue)
        config.showWindowChrome = (chromeCheckbox.state == .on)
        config.darkWindowChrome = (darkChromeCheckbox.state == .on)
        darkChromeCheckbox.isEnabled = config.showWindowChrome
        refreshSliderValueLabels()
        scheduleRerender()
    }

    private func scheduleRerender() {
        pendingPreviewConfig = config
        let outSize = BeautifyRenderer.outputPixelSize(imageWidth: sourceImage.width, imageHeight: sourceImage.height, config: config)
        dimensionLabel.stringValue = "\(outSize.width) × \(outSize.height) px"

        // Coalesce rapid slider drags onto a single in-flight render task so only the latest config renders.
        guard renderTask == nil else { return }
        let previewSrc = previewSourceImage
        let fullRes = !isPreviewDownscaled
        renderTask = Task { @MainActor [weak self] in
            defer { self?.renderTask = nil }
            while let self, !Task.isCancelled, let nextConfig = self.pendingPreviewConfig {
                self.pendingPreviewConfig = nil
                let out = await Task.detached(priority: .userInitiated) {
                    BeautifyRenderer.render(image: previewSrc, config: nextConfig)
                }.value
                guard !Task.isCancelled else { return }
                self.applyPreviewImage(out, for: nextConfig, isFullResolution: fullRes)
            }
        }
    }

    private func applyPreviewImage(_ out: CGImage?, for appliedConfig: BeautifyConfig, isFullResolution: Bool) {
        guard let out else { return }
        if isFullResolution {
            renderedImage = out
            renderedConfig = appliedConfig
        }
        let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        previewImageView.image = NSImage(
            cgImage: out,
            size: NSSize(width: CGFloat(out.width) / scale, height: CGFloat(out.height) / scale)
        )
        let outSize = BeautifyRenderer.outputPixelSize(imageWidth: sourceImage.width, imageHeight: sourceImage.height, config: appliedConfig)
        dimensionLabel.stringValue = "\(outSize.width) × \(outSize.height) px"
    }

    private func ensureLatestRenderedImage() -> CGImage? {
        if let img = renderedImage, renderedConfig == config {
            return img
        }
        let fresh = BeautifyRenderer.render(image: sourceImage, config: config)
        if let fresh {
            renderedImage = fresh
            renderedConfig = config
        }
        return fresh
    }

    private func copyRendered() {
        guard let img = ensureLatestRenderedImage() else { return }
        let pngData = ImageIOHelper.copyToPasteboard(cgImage: img)
        CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: L10n.tr("美化截图", "Beautified Capture"), pngData: pngData)
        FloatingHUDToast.show(L10n.tr("已复制美化截图到剪贴板", "Beautified image copied to clipboard"))
    }

    private func saveRendered() {
        guard let img = ensureLatestRenderedImage() else { return }
        if let url = ImageIOHelper.saveWithDialog(cgImage: img, prefix: "LumiShot_Beautify") {
            CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: L10n.tr("美化截图", "Beautified Capture"))
            FloatingHUDToast.show(L10n.tr("已保存：\(url.lastPathComponent)", "Saved: \(url.lastPathComponent)"))
        }
    }

    private func pinRendered() {
        guard let img = ensureLatestRenderedImage() else { return }
        let screen = window?.screen ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2.0
        let natW = CGFloat(img.width) / scale
        let natH = CGFloat(img.height) / scale
        let ratio = min(1.0, min(680 / max(1, natW), 560 / max(1, natH)))
        let sz = NSSize(width: max(120, natW * ratio), height: max(120, natH * ratio))
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        PinWindowManager.shared.pin(cgImage: img, at: CGRect(x: sf.midX - sz.width / 2, y: sf.midY - sz.height / 2, width: sz.width, height: sz.height))
        CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: L10n.tr("美化贴图", "Beautified Pin"))
    }
}

/// Custom window supporting standard ESC / Cmd+C / Cmd+S / Cmd+W shortcuts inside the beautify studio.
private final class BeautifyPanelWindow: NSWindow {
    var onCopyShortcut: (() -> Void)?
    var onSaveShortcut: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                onCopyShortcut?()
                return true
            case "s":
                onSaveShortcut?()
                return true
            case "w":
                close()
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            close()
            return
        }
        if performKeyEquivalent(with: event) {
            return
        }
        super.keyDown(with: event)
    }
}

/// Crisp custom-drawn gradient swatch with high-contrast selection ring in both Light and Dark Mode.
private final class GradientSwatchView: NSView {
    let preset: BeautifyGradientPreset
    var onClick: (() -> Void)?
    var isSelected = false {
        didSet { needsDisplay = true }
    }
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(preset: BeautifyGradientPreset) {
        self.preset = preset
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 26))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 34),
            heightAnchor.constraint(equalToConstant: 26)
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
        NSCursor.pointingHand.set()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let innerRect = bounds.insetBy(dx: 3, dy: 3)
        let innerPath = CGPath(roundedRect: innerRect, cornerWidth: 5, cornerHeight: 5, transform: nil)

        // Fill diagonal gradient
        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.clip()
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var colors: [CGColor] = [preset.startColor.cgColor]
        var locs: [CGFloat] = [0.0]
        if let mid = preset.midColor {
            colors.append(mid.cgColor)
            locs.append(0.52)
        }
        colors.append(preset.endColor.cgColor)
        locs.append(1.0)
        if let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: innerRect.minX, y: innerRect.maxY),
                end: CGPoint(x: innerRect.maxX, y: innerRect.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Subtle inner border
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(0.8)
        ctx.addPath(innerPath)
        ctx.strokePath()
        ctx.restoreGState()

        // Selection or hover focus ring
        if isSelected || isHovered {
            let ringRect = bounds.insetBy(dx: 1.2, dy: 1.2)
            let ringPath = CGPath(roundedRect: ringRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.saveGState()
            ctx.setStrokeColor(isSelected ? NSColor.controlAccentColor.cgColor : NSColor.secondaryLabelColor.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(isSelected ? 2.2 : 1.2)
            ctx.addPath(ringPath)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}
