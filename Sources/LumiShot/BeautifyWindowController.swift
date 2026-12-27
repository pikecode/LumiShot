import Foundation
import AppKit
import LumiShotCore

/// Interactive pure-AppKit Screenshot Beautification Studio:
/// Gradient background presets, padding, corner radius, shadow intensity, and macOS window chrome.
@MainActor
public final class BeautifyWindowController: NSWindowController {
    private static var openControllers: [BeautifyWindowController] = []

    private let sourceImage: CGImage
    private var config = BeautifyConfig()
    private var renderedImage: CGImage?
    private var closeObserver: NSObjectProtocol?

    private let previewImageView = NSImageView()
    private let paddingSlider = NSSlider(value: 64, minValue: 16, maxValue: 140, target: nil, action: nil)
    private let cornerSlider = NSSlider(value: 18, minValue: 0, maxValue: 40, target: nil, action: nil)
    private let shadowSlider = NSSlider(value: 0.65, minValue: 0, maxValue: 1.0, target: nil, action: nil)
    private let chromeCheckbox = NSButton(checkboxWithTitle: "macOS 窗口标题栏", target: nil, action: nil)
    private let darkChromeCheckbox = NSButton(checkboxWithTitle: "深色标题栏", target: nil, action: nil)
    private var presetButtons: [NSButton] = []

    public static func present(cgImage: CGImage) {
        let controller = BeautifyWindowController(cgImage: cgImage)
        openControllers.append(controller)
        controller.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: controller.window,
            queue: .main
        ) { _ in
            Task { @MainActor in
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
        if let obs = closeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private init(cgImage: CGImage) {
        self.sourceImage = cgImage
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 620),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "LumiShot 一键截图美化"
        win.minSize = NSSize(width: 660, height: 500)
        win.center()
        win.isReleasedWhenClosed = false
        super.init(window: win)

        buildUI()
        rerender()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        // Preview canvas area
        let previewHost = NSView()
        previewHost.wantsLayer = true
        previewHost.layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
        previewHost.translatesAutoresizingMaskIntoConstraints = false

        previewImageView.imageScaling = .scaleProportionallyDown
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewHost.addSubview(previewImageView)
        NSLayoutConstraint.activate([
            previewImageView.leadingAnchor.constraint(equalTo: previewHost.leadingAnchor, constant: 18),
            previewImageView.trailingAnchor.constraint(equalTo: previewHost.trailingAnchor, constant: -18),
            previewImageView.topAnchor.constraint(equalTo: previewHost.topAnchor, constant: 18),
            previewImageView.bottomAnchor.constraint(equalTo: previewHost.bottomAnchor, constant: -18)
        ])
        root.addArrangedSubview(previewHost)

        let sep = NSBox()
        sep.boxType = .separator
        root.addArrangedSubview(sep)

        // Bottom controls panel
        let controls = NSStackView()
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 12
        controls.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 14, right: 16)

        // Row 1: Gradient swatches
        let presetRow = NSStackView()
        presetRow.orientation = .horizontal
        presetRow.spacing = 8
        let bgLabel = NSTextField(labelWithString: "渐变背景：")
        bgLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        presetRow.addArrangedSubview(bgLabel)

        for (idx, preset) in BeautifyGradientPreset.presets.enumerated() {
            let btn = ActionButton(frame: NSRect(x: 0, y: 0, width: 32, height: 24))
            btn.isBordered = false
            btn.title = ""
            btn.toolTip = preset.name
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 6
            btn.layer?.masksToBounds = true

            let grad = CAGradientLayer()
            grad.frame = CGRect(x: 0, y: 0, width: 32, height: 24)
            grad.colors = preset.midColor != nil
                ? [preset.startColor.cgColor, preset.midColor!.cgColor, preset.endColor.cgColor]
                : [preset.startColor.cgColor, preset.endColor.cgColor]
            grad.startPoint = CGPoint(x: 0, y: 1)
            grad.endPoint = CGPoint(x: 1, y: 0)
            btn.layer?.addSublayer(grad)

            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 32),
                btn.heightAnchor.constraint(equalToConstant: 24)
            ])
            btn.tag = idx
            btn.onClick = { [weak self] in
                self?.config.preset = preset
                self?.refreshPresetSelection()
                self?.rerender()
            }
            presetButtons.append(btn)
            presetRow.addArrangedSubview(btn)
        }
        controls.addArrangedSubview(presetRow)

        // Row 2: Sliders & checkboxes
        let sliderRow = NSStackView()
        sliderRow.orientation = .horizontal
        sliderRow.spacing = 14

        paddingSlider.target = self; paddingSlider.action = #selector(controlChanged)
        cornerSlider.target = self; cornerSlider.action = #selector(controlChanged)
        shadowSlider.target = self; shadowSlider.action = #selector(controlChanged)

        sliderRow.addArrangedSubview(makeLabeledSlider("边距", slider: paddingSlider))
        sliderRow.addArrangedSubview(makeLabeledSlider("圆角", slider: cornerSlider))
        sliderRow.addArrangedSubview(makeLabeledSlider("阴影", slider: shadowSlider))

        chromeCheckbox.state = .on
        chromeCheckbox.target = self
        chromeCheckbox.action = #selector(controlChanged)
        sliderRow.addArrangedSubview(chromeCheckbox)

        darkChromeCheckbox.state = .on
        darkChromeCheckbox.target = self
        darkChromeCheckbox.action = #selector(controlChanged)
        sliderRow.addArrangedSubview(darkChromeCheckbox)

        controls.addArrangedSubview(sliderRow)

        // Row 3: Export actions
        let actionRow = NSStackView()
        actionRow.orientation = .horizontal
        actionRow.spacing = 10

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        actionRow.addArrangedSubview(spacer)

        let pinBtn = ActionButton()
        pinBtn.title = "桌面贴图"
        pinBtn.bezelStyle = .rounded
        pinBtn.onClick = { [weak self] in self?.pinRendered() }
        actionRow.addArrangedSubview(pinBtn)

        let saveBtn = ActionButton()
        saveBtn.title = "保存美化图..."
        saveBtn.bezelStyle = .rounded
        saveBtn.onClick = { [weak self] in self?.saveRendered() }
        actionRow.addArrangedSubview(saveBtn)

        let copyBtn = ActionButton()
        copyBtn.title = "复制到剪贴板"
        copyBtn.bezelStyle = .rounded
        copyBtn.keyEquivalent = "\r"
        copyBtn.onClick = { [weak self] in self?.copyRendered() }
        actionRow.addArrangedSubview(copyBtn)

        controls.addArrangedSubview(actionRow)
        actionRow.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -32).isActive = true

        root.addArrangedSubview(controls)
        refreshPresetSelection()
    }

    private func makeLabeledSlider(_ title: String, slider: NSSlider) -> NSView {
        let s = NSStackView()
        s.orientation = .horizontal
        s.spacing = 6
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 12)
        s.addArrangedSubview(label)
        slider.controlSize = .small
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 88).isActive = true
        s.addArrangedSubview(slider)
        return s
    }

    private func refreshPresetSelection() {
        for (idx, btn) in presetButtons.enumerated() {
            let selected = BeautifyGradientPreset.presets[idx] == config.preset
            btn.layer?.borderWidth = selected ? 2.5 : 0.8
            btn.layer?.borderColor = selected ? NSColor.white.cgColor : NSColor.black.withAlphaComponent(0.25).cgColor
        }
    }

    @objc private func controlChanged() {
        config.padding = CGFloat(paddingSlider.doubleValue)
        config.cornerRadius = CGFloat(cornerSlider.doubleValue)
        config.shadowIntensity = CGFloat(shadowSlider.doubleValue)
        config.showWindowChrome = (chromeCheckbox.state == .on)
        config.darkWindowChrome = (darkChromeCheckbox.state == .on)
        darkChromeCheckbox.isEnabled = config.showWindowChrome
        rerender()
    }

    private func rerender() {
        guard let out = BeautifyRenderer.render(image: sourceImage, config: config) else { return }
        renderedImage = out
        previewImageView.image = NSImage(cgImage: out, size: NSSize(width: out.width, height: out.height))
    }

    private func copyRendered() {
        guard let img = renderedImage else { return }
        ImageIOHelper.copyToPasteboard(cgImage: img)
        CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: "美化截图")
        FloatingHUDToast.show("已复制美化截图到剪贴板")
    }

    private func saveRendered() {
        guard let img = renderedImage else { return }
        if let url = ImageIOHelper.saveWithDialog(cgImage: img, prefix: "LumiShot_Beautify") {
            CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: "美化截图")
            FloatingHUDToast.show("已保存：\(url.lastPathComponent)")
        }
    }

    private func pinRendered() {
        guard let img = renderedImage else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let natW = CGFloat(img.width) / scale
        let natH = CGFloat(img.height) / scale
        let ratio = min(1.0, min(680 / max(1, natW), 560 / max(1, natH)))
        let sz = NSSize(width: max(120, natW * ratio), height: max(120, natH * ratio))
        let sf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        PinWindowManager.shared.pin(cgImage: img, at: CGRect(x: sf.midX - sz.width / 2, y: sf.midY - sz.height / 2, width: sz.width, height: sz.height))
        CaptureHistoryManager.shared.record(cgImage: img, sourceLabel: "美化贴图")
    }
}
