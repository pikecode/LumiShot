import Foundation
import AppKit
import LumiShotCore

/// Reusable click-through dashed border window drawn around an active capture/recording region.
public final class RegionBorderWindow: NSPanel {
    public init(targetAppKitRect: CGRect, borderColor: NSColor) {
        let padding: CGFloat = 4
        let frame = targetAppKitRect.insetBy(dx: -padding, dy: -padding)
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.level = .statusBar
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.contentView = DashedBorderView(frame: CGRect(origin: .zero, size: frame.size), borderColor: borderColor, inset: 2)
    }
}

private final class DashedBorderView: NSView {
    private let borderColor: NSColor
    private let inset: CGFloat

    init(frame: NSRect, borderColor: NSColor, inset: CGFloat) {
        self.borderColor = borderColor
        self.inset = inset
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let rect = bounds.insetBy(dx: inset, dy: inset)
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(2.5)
        ctx.setLineDash(phase: 0, lengths: [8, 5])
        ctx.stroke(rect)
    }
}

/// Manages an interactive vertical scrolling capture session (supports manual scrolling & optional auto-scroll).
@MainActor
public final class ScrollingCaptureController {
    public static let shared = ScrollingCaptureController()

    private var targetRect: CGRect = .zero
    private var stitcher: ImageStitcher?
    private var sessionID = UUID()
    private var screenChangeObserver: NSObjectProtocol?
    private var captureSession: ScreenCaptureService.ScrollingRegionCaptureSession?
    private var inFlightCaptureTask: Task<Void, Never>?
    private var borderWindow: RegionBorderWindow?
    private var hudPanel: NSPanel?
    private var sidebarPreviewPanel: ScrollingSidebarPreviewPanel?
    private var statusLabel: NSTextField?
    private var autoScrollButton: NSButton?
    private var pauseButton: NSButton?

    private var captureTimer: Timer?
    private var autoScrollTimer: Timer?
    private var isCapturingFrame = false
    private var isPaused = false
    private var isAutoScrolling = false
    private var consecutiveDuplicateCount = 0
    private var isActive = false

    private init() {}

    public func start(region appKitRect: CGRect) {
        guard !isActive else { return }
        isActive = true
        let currentSessionID = UUID()
        sessionID = currentSessionID
        targetRect = appKitRect
        captureSession = nil
        stitcher = ImageStitcher()
        isPaused = false
        isAutoScrolling = false
        consecutiveDuplicateCount = 0
        startObservingScreenChanges()

        // Show border around region
        let border = RegionBorderWindow(targetAppKitRect: appKitRect, borderColor: .systemGreen)
        border.orderFrontRegardless()
        borderWindow = border

        // Show live side preview thumbnail bar next to selection
        let previewBar = ScrollingSidebarPreviewPanel(near: appKitRect)
        previewBar.orderFrontRegardless()
        sidebarPreviewPanel = previewBar

        // Show floating control HUD
        buildAndShowHUD(near: appKitRect)

        // Prepare cached SCContentFilter once for the whole scrolling session, then poll every 160ms
        Task { @MainActor [weak self] in
            guard let self, self.isActive, self.sessionID == currentSessionID else { return }
            let session = try? await ScreenCaptureService.shared.makeScrollingRegionSession(appKitRect: appKitRect)
            guard self.isActive, self.sessionID == currentSessionID else { return }
            guard let session else {
                self.cleanup()
                FloatingHUDToast.show(L10n.tr("无法启动滚动长截图，请检查显示器或录屏权限", "Could not start scrolling capture"), icon: "exclamationmark.triangle")
                return
            }
            self.captureSession = session
            self.captureNextFrame()
            self.captureTimer = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.captureNextFrame()
                }
            }
        }
    }

    private func startObservingScreenChanges() {
        stopObservingScreenChanges()
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                let hasFrames = (self.stitcher?.acceptedFrameCount ?? 0) > 0
                if hasFrames {
                    FloatingHUDToast.show(L10n.tr("显示器已变化，已保存当前已拼接内容", "Displays changed; finishing current scrolling capture"), icon: "display.trianglebadge.exclamationmark")
                    self.finishCapture()
                } else {
                    self.cancelCapture()
                    FloatingHUDToast.show(L10n.tr("显示器已变化，已取消滚动长截图", "Displays changed; scrolling capture canceled"), icon: "display.trianglebadge.exclamationmark")
                }
            }
        }
    }

    private func stopObservingScreenChanges() {
        if let obs = screenChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            screenChangeObserver = nil
        }
    }

    private func buildAndShowHUD(near rect: CGRect) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView()
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        dot.layer?.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 9),
            dot.heightAnchor.constraint(equalToConstant: 9)
        ])
        stack.addArrangedSubview(dot)

        let label = NSTextField(labelWithString: L10n.tr("请匀速向下滚动页面...", "Scroll down steadily…"))
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        label.textColor = .white
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel = label
        stack.addArrangedSubview(label)

        let autoBtn = makePillButton(title: L10n.tr("自动滚动", "Auto-Scroll"), tint: .systemBlue) { [weak self] in
            self?.toggleAutoScroll()
        }
        autoScrollButton = autoBtn
        stack.addArrangedSubview(autoBtn)

        let pBtn = makePillButton(title: L10n.tr("暂停", "Pause"), tint: .systemOrange) { [weak self] in
            self?.togglePause()
        }
        pauseButton = pBtn
        stack.addArrangedSubview(pBtn)

        let finishBtn = makePillButton(title: L10n.tr("完成", "Done"), tint: .systemGreen) { [weak self] in
            self?.finishCapture()
        }
        stack.addArrangedSubview(finishBtn)

        let cancelBtn = makePillButton(title: L10n.tr("取消", "Cancel"), tint: .systemRed) { [weak self] in
            self?.cancelCapture()
        }
        stack.addArrangedSubview(cancelBtn)

        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bg.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor)
        ])

        let size = bg.fittingSize

        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }) ?? NSScreen.main
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var hx = rect.midX - size.width / 2
        hx = min(max(sf.minX + 12, hx), sf.maxX - size.width - 12)
        var hy = rect.minY - size.height - 14
        if hy < sf.minY + 10 {
            hy = min(rect.maxY + 14, sf.maxY - size.height - 12)
        }

        bg.frame = NSRect(origin: .zero, size: size)
        panel.setFrame(NSRect(x: hx, y: hy, width: size.width, height: size.height), display: true)
        panel.contentView = bg
        bg.layoutSubtreeIfNeeded()
        panel.orderFrontRegardless()
        hudPanel = panel
    }

    private func makePillButton(title: String, tint: NSColor, action: @escaping () -> Void) -> NSButton {
        let btn = ActionButton()
        btn.title = title
        btn.isBordered = false
        btn.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        btn.contentTintColor = .white
        btn.wantsLayer = true
        btn.layer?.backgroundColor = tint.withAlphaComponent(0.85).cgColor
        btn.layer?.cornerRadius = 6
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.heightAnchor.constraint(equalToConstant: 26),
            btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 54)
        ])
        btn.onClick = action
        return btn
    }

    private func captureNextFrame() {
        guard isActive, !isPaused, !isCapturingFrame, let sessionStitcher = stitcher, let cachedSession = captureSession else { return }
        isCapturingFrame = true
        let currentSessionID = sessionID

        inFlightCaptureTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    if self?.sessionID == currentSessionID {
                        self?.isCapturingFrame = false
                    }
                }
            }
            guard !Task.isCancelled else { return }

            guard let cgImg = try? await cachedSession.captureFrame(), !Task.isCancelled else { return }

            // Perform thread-safe stitching off main actor to keep scrolling buttery smooth
            let result: (ImageStitcher.StitchUpdate, CGImage?)? = await Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil }
                let upd = sessionStitcher.appendFrame(cgImg)
                guard !Task.isCancelled else { return nil }
                let thumb = upd.appendedPixels > 0 ? sessionStitcher.makePreviewThumbnail(maxWidth: 260) : nil
                return (upd, thumb)
            }.value

            guard let (update, previewThumb) = result else { return }

            await MainActor.run { [weak self] in
                guard let self, self.isActive, self.sessionID == currentSessionID, !Task.isCancelled else { return }
                if let thumb = previewThumb {
                    self.sidebarPreviewPanel?.update(thumbnail: thumb, totalHeight: update.totalHeight, frameCount: update.frameCount)
                }
                if update.heightLimitReached {
                    self.stopAutoScroll()
                    self.captureTimer?.invalidate()
                    self.isPaused = true
                    self.pauseButton?.isEnabled = false
                    self.autoScrollButton?.isEnabled = false
                    self.statusLabel?.textColor = .systemOrange
                    self.statusLabel?.stringValue = update.frameCount > 0
                        ? L10n.tr("已达高度上限，点击完成", "Height limit. Click Done")
                        : L10n.tr("选区过高，请取消重选", "Too tall. Cancel and retry")
                } else if update.matchFailed {
                    self.statusLabel?.textColor = .systemOrange
                    self.statusLabel?.stringValue = L10n.tr("滚动过快或遇空白区，请放慢或略微回滚", "Scrolling too fast or blank area—slow down slightly")
                } else if update.wasDuplicate {
                    self.consecutiveDuplicateCount += 1
                    if self.isAutoScrolling && self.consecutiveDuplicateCount >= 8 {
                        // Reached bottom during auto-scroll
                        self.stopAutoScroll()
                        self.statusLabel?.textColor = .systemGreen
                        self.statusLabel?.stringValue = L10n.tr("已到达底部 · 高度 \(update.totalHeight)px（点击完成）", "Reached bottom · Height \(update.totalHeight)px (Click Done)")
                    }
                } else {
                    self.consecutiveDuplicateCount = 0
                    self.statusLabel?.textColor = .white
                    self.statusLabel?.stringValue = L10n.tr("已拼接 \(update.frameCount) 帧 · 高度 \(update.totalHeight)px", "Stitched \(update.frameCount) frames · \(update.totalHeight)px")
                }
            }
        }
    }

    private func togglePause() {
        isPaused.toggle()
        if isPaused {
            stopAutoScroll()
            pauseButton?.title = L10n.tr("继续", "Resume")
            statusLabel?.stringValue = L10n.tr("已暂停 · 高度 \(Int(stitcher?.currentSize.height ?? 0))px", "Paused · \(Int(stitcher?.currentSize.height ?? 0))px")
        } else {
            pauseButton?.title = L10n.tr("暂停", "Pause")
            statusLabel?.stringValue = L10n.tr("继续向下滚动页面...", "Keep scrolling down…")
        }
    }

    private func toggleAutoScroll() {
        if isAutoScrolling {
            stopAutoScroll()
            return
        }
        guard PermissionManager.hasAccessibilityPermission else {
            let alert = NSAlert()
            alert.messageText = L10n.tr("自动滚动需要“辅助功能”权限", "Auto-scroll requires Accessibility access")
            alert.informativeText = L10n.tr("手动滚动页面无需此权限，可直接用触控板或鼠标滚轮向下滚动。\n\n如需一键自动滚动，请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 LumiShot。", "You can scroll manually with your trackpad or mouse without this permission.\n\nFor auto-scroll, allow LumiShot in System Settings → Privacy & Security → Accessibility.")
            alert.addButton(withTitle: L10n.tr("打开系统设置", "Open System Settings"))
            alert.addButton(withTitle: L10n.tr("改为手动滚动", "Scroll Manually"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                PermissionManager.requestAccessibilityPermission()
                PermissionManager.openAccessibilitySettings()
            }
            return
        }

        isPaused = false
        pauseButton?.title = L10n.tr("暂停", "Pause")
        isAutoScrolling = true
        consecutiveDuplicateCount = 0
        autoScrollButton?.title = L10n.tr("停止自动", "Stop Auto")
        autoScrollButton?.layer?.backgroundColor = NSColor.systemPurple.cgColor

        // Move pointer to center of region so scroll events target the scrollable view
        let cgRect = ScreenCoordinateConverter.appKitToCG(targetRect)
        let centerCG = CGPoint(x: cgRect.midX, y: cgRect.midY)
        CGWarpMouseCursorPosition(centerCG)

        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isAutoScrolling, !self.isPaused else { return }
                if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -140, wheel2: 0, wheel3: 0) {
                    ev.post(tap: .cghidEventTap)
                }
            }
        }
    }

    private func stopAutoScroll() {
        isAutoScrolling = false
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        autoScrollButton?.title = L10n.tr("自动滚动", "Auto-Scroll")
        autoScrollButton?.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.85).cgColor
    }

    private func finishCapture() {
        inFlightCaptureTask?.cancel()
        inFlightCaptureTask = nil
        let finalImage = stitcher?.takeStitchedImage()
        cleanup()
        guard let img = finalImage else {
            FloatingHUDToast.show(L10n.tr("未捕获到长截图内容", "No scrolling screenshot captured"), icon: "exclamationmark.circle")
            return
        }
        LongImagePreviewController.present(cgImage: img)
    }

    public func cancelCapture() {
        cleanup()
    }

    private func cleanup() {
        sessionID = UUID()
        stopObservingScreenChanges()
        stopAutoScroll()
        captureTimer?.invalidate()
        captureTimer = nil
        inFlightCaptureTask?.cancel()
        inFlightCaptureTask = nil
        captureSession = nil
        borderWindow?.orderOut(nil)
        borderWindow = nil
        sidebarPreviewPanel?.orderOut(nil)
        sidebarPreviewPanel = nil
        hudPanel?.orderOut(nil)
        hudPanel = nil
        statusLabel = nil
        autoScrollButton = nil
        pauseButton = nil
        isActive = false
        isCapturingFrame = false
        // Immediately release large stitched RGBA buffers and detach per-session stitcher
        stitcher?.reset()
        stitcher = nil
    }
}

/// Narrow floating live-preview sidebar anchored beside the scrolling region.
@MainActor
private final class ScrollingSidebarPreviewPanel: NSPanel {
    private let scrollView = NSScrollView()
    private let imageView = NSImageView()
    private let footerLabel = NSTextField(labelWithString: L10n.tr("实时预览", "Live Preview"))

    init(near targetRect: CGRect) {
        let panelW: CGFloat = 148
        let panelH: CGFloat = min(max(240, targetRect.height), 480)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: targetRect.midX, y: targetRect.midY)) }) ?? NSScreen.main
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var px = targetRect.maxX + 14
        if px + panelW > sf.maxX - 8 {
            px = max(sf.minX + 8, targetRect.minX - panelW - 14)
        }
        var py = targetRect.maxY - panelH
        py = min(max(sf.minY + 12, py), sf.maxY - panelH - 12)

        super.init(
            contentRect: NSRect(x: px, y: py, width: panelW, height: panelH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.level = .statusBar
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.ignoresMouseEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        buildUI()
    }

    private func buildUI() {
        let bg = NSVisualEffectView()
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 10
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bg.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor)
        ])

        let title = NSTextField(labelWithString: L10n.tr("长图实时预览", "Live Preview"))
        title.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        title.textColor = NSColor.white.withAlphaComponent(0.85)
        title.alignment = .center
        stack.addArrangedSubview(title)

        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor.black.withAlphaComponent(0.25)
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 6
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        imageView.imageScaling = .scaleProportionallyUpOrDown
        scrollView.documentView = imageView
        stack.addArrangedSubview(scrollView)

        footerLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        footerLabel.textColor = NSColor.systemGreen
        footerLabel.alignment = .center
        stack.addArrangedSubview(footerLabel)

        contentView = bg
    }

    func update(thumbnail: CGImage, totalHeight: Int, frameCount: Int) {
        let displayW = max(100, scrollView.contentView.bounds.width)
        let aspect = CGFloat(thumbnail.height) / max(1, CGFloat(thumbnail.width))
        let displayH = displayW * aspect
        imageView.image = NSImage(cgImage: thumbnail, size: NSSize(width: displayW, height: displayH))
        imageView.frame = NSRect(x: 0, y: 0, width: displayW, height: displayH)
        // Auto scroll to bottom so user always sees the newly stitched section
        imageView.scroll(NSPoint(x: 0, y: 0))
        footerLabel.stringValue = L10n.tr("\(frameCount) 帧 · \(totalHeight)px", "\(frameCount) frames · \(totalHeight)px")
    }
}

/// Pure AppKit interactive preview window for completed scrolling screenshots.
@MainActor
final class LongImagePreviewController: NSWindowController {
    private static var openControllers: [LongImagePreviewController] = []

    private let originalImage: CGImage
    private var croppedImage: CGImage
    private var recordedCrop = false
    private var closeObserver: NSObjectProtocol?
    private let scrollView = NSScrollView()
    private let imageView = NSImageView()
    private let dimLabel = NSTextField(labelWithString: "")
    private let fitCheckbox = NSButton(checkboxWithTitle: L10n.tr("适应窗口宽度", "Fit Width"), target: nil, action: nil)
    private let trimTopSlider = NSSlider(value: 0, minValue: 0, maxValue: 0.35, target: nil, action: nil)
    private let trimBottomSlider = NSSlider(value: 0, minValue: 0, maxValue: 0.35, target: nil, action: nil)

    static func present(cgImage: CGImage) {
        let controller = LongImagePreviewController(cgImage: cgImage)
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
        NotificationCenter.default.removeObserver(self)
        if let obs = closeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    init(cgImage: CGImage) {
        self.originalImage = cgImage
        self.croppedImage = cgImage
        let screenH = NSScreen.main?.visibleFrame.height ?? 850
        let winH = min(screenH * 0.85, 780)
        let winW: CGFloat = min(max(620, CGFloat(cgImage.width) / 2.0 + 48), 960)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: winW, height: winH),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("长截图预览 (\(cgImage.width) × \(cgImage.height)px)", "Scrolling Capture (\(cgImage.width) × \(cgImage.height)px)")
        window.minSize = NSSize(width: 540, height: 360)
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)

        buildUI()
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

        // Top toolbar
        let topBar = NSStackView()
        topBar.orientation = .horizontal
        topBar.spacing = 10
        topBar.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 8, right: 14)

        dimLabel.stringValue = "\(croppedImage.width) × \(croppedImage.height) px"
        dimLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        dimLabel.textColor = .secondaryLabelColor
        topBar.addArrangedSubview(dimLabel)

        fitCheckbox.state = .on
        fitCheckbox.controlSize = .small
        fitCheckbox.target = self
        fitCheckbox.action = #selector(toggleFit)
        topBar.addArrangedSubview(fitCheckbox)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topBar.addArrangedSubview(spacer)

        let beautifyBtn = NSButton(title: L10n.tr("一键美化", "Beautify"), target: self, action: #selector(beautifyImage))
        beautifyBtn.bezelStyle = .rounded
        beautifyBtn.controlSize = .small
        topBar.addArrangedSubview(beautifyBtn)

        let ocrBtn = NSButton(title: L10n.tr("OCR 文字", "OCR"), target: self, action: #selector(runOCR))
        ocrBtn.bezelStyle = .rounded
        ocrBtn.controlSize = .small
        topBar.addArrangedSubview(ocrBtn)

        let pinBtn = NSButton(title: L10n.tr("贴图", "Pin"), target: self, action: #selector(pinImage))
        pinBtn.bezelStyle = .rounded
        pinBtn.controlSize = .small
        topBar.addArrangedSubview(pinBtn)

        let saveBtn = NSButton(title: L10n.tr("保存", "Save"), target: self, action: #selector(saveImage))
        saveBtn.bezelStyle = .rounded
        saveBtn.controlSize = .small
        topBar.addArrangedSubview(saveBtn)

        let copyBtn = NSButton(title: L10n.tr("复制", "Copy"), target: self, action: #selector(copyImage))
        copyBtn.bezelStyle = .rounded
        copyBtn.controlSize = .small
        copyBtn.keyEquivalent = "\r"
        topBar.addArrangedSubview(copyBtn)

        root.addArrangedSubview(topBar)

        // Quick Top/Bottom Trim Bar
        let trimBar = NSStackView()
        trimBar.orientation = .horizontal
        trimBar.spacing = 10
        trimBar.edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 8, right: 14)

        let topLbl = NSTextField(labelWithString: L10n.tr("裁掉顶部：", "Trim Top"))
        topLbl.font = NSFont.systemFont(ofSize: 11.5)
        topLbl.textColor = .secondaryLabelColor
        trimBar.addArrangedSubview(topLbl)

        trimTopSlider.controlSize = .small
        trimTopSlider.target = self
        trimTopSlider.action = #selector(trimSliderChanged)
        trimTopSlider.translatesAutoresizingMaskIntoConstraints = false
        trimTopSlider.widthAnchor.constraint(equalToConstant: 120).isActive = true
        trimBar.addArrangedSubview(trimTopSlider)

        let botLbl = NSTextField(labelWithString: L10n.tr("裁掉底部：", "Trim Bottom"))
        botLbl.font = NSFont.systemFont(ofSize: 11.5)
        botLbl.textColor = .secondaryLabelColor
        trimBar.addArrangedSubview(botLbl)

        trimBottomSlider.controlSize = .small
        trimBottomSlider.target = self
        trimBottomSlider.action = #selector(trimSliderChanged)
        trimBottomSlider.translatesAutoresizingMaskIntoConstraints = false
        trimBottomSlider.widthAnchor.constraint(equalToConstant: 120).isActive = true
        trimBar.addArrangedSubview(trimBottomSlider)

        let resetTrimBtn = NSButton(title: L10n.tr("重置裁边", "Reset"), target: self, action: #selector(resetTrim))
        resetTrimBtn.bezelStyle = .rounded
        resetTrimBtn.controlSize = .mini
        trimBar.addArrangedSubview(resetTrimBtn)

        let trimSpacer = NSView()
        trimSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        trimBar.addArrangedSubview(trimSpacer)

        root.addArrangedSubview(trimBar)

        let divider = NSBox()
        divider.boxType = .separator
        root.addArrangedSubview(divider)

        // Scrollable image preview
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.backgroundColor = .underPageBackgroundColor
        scrollView.drawsBackground = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let nsImg = NSImage(cgImage: croppedImage, size: NSSize(width: croppedImage.width, height: croppedImage.height))
        imageView.image = nsImg
        imageView.imageScaling = .scaleProportionallyUpOrDown
        scrollView.documentView = imageView
        root.addArrangedSubview(scrollView)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidResize),
            name: NSWindow.didResizeNotification,
            object: window
        )

        updateImageLayout()
    }

    @objc private func windowDidResize() {
        if fitCheckbox.state == .on {
            updateImageLayout()
        }
    }

    @objc private func toggleFit() {
        updateImageLayout()
    }

    @objc private func trimSliderChanged() {
        let top = CGFloat(trimTopSlider.doubleValue)
        let bot = CGFloat(trimBottomSlider.doubleValue)
        applyTrim(top: top, bottom: bot)
    }

    func applyTrim(top: CGFloat, bottom: CGFloat) {
        guard let trimmed = ImageCropper.cropVertical(image: originalImage, trimTopRatio: top, trimBottomRatio: bottom) else { return }
        recordedCrop = false
        croppedImage = trimmed
        dimLabel.stringValue = "\(croppedImage.width) × \(croppedImage.height) px"
        window?.title = L10n.tr("长截图预览 (\(croppedImage.width) × \(croppedImage.height)px)", "Scrolling Capture (\(croppedImage.width) × \(croppedImage.height)px)")
        imageView.image = NSImage(cgImage: croppedImage, size: NSSize(width: croppedImage.width, height: croppedImage.height))
        updateImageLayout()
    }

    @objc private func resetTrim() {
        trimTopSlider.doubleValue = 0
        trimBottomSlider.doubleValue = 0
        trimSliderChanged()
    }

    private func updateImageLayout() {
        let imgW = CGFloat(croppedImage.width)
        let imgH = CGFloat(croppedImage.height)
        guard imgW > 0, imgH > 0 else { return }

        if fitCheckbox.state == .on {
            let availW = max(200, (window?.contentView?.bounds.width ?? 600) - 24)
            let displayW = min(availW, imgW)
            let displayH = displayW * (imgH / imgW)
            imageView.frame = NSRect(x: 0, y: 0, width: displayW, height: displayH)
        } else {
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            imageView.frame = NSRect(x: 0, y: 0, width: imgW / scale, height: imgH / scale)
        }
        // Scroll to top of long image
        if let doc = scrollView.documentView {
            doc.scroll(NSPoint(x: 0, y: max(0, doc.bounds.height - scrollView.contentView.bounds.height)))
        }
    }

    @objc private func beautifyImage() {
        BeautifyWindowController.present(cgImage: croppedImage)
    }

    @objc private func runOCR() {
        let img = croppedImage
        Task {
            do {
                let text = try await OCRService.recognizeText(in: img)
                await MainActor.run {
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        FloatingHUDToast.show(L10n.tr("未识别到文字", "No text detected"), icon: "exclamationmark.circle")
                    } else {
                        TextResultWindowController.present(title: L10n.tr("长截图 OCR 识别结果", "Scrolling Capture OCR Result"), text: text, previewImage: img)
                    }
                }
            } catch {
                await MainActor.run {
                    FloatingHUDToast.show(L10n.tr("OCR 识别失败", "OCR failed"), icon: "xmark.circle")
                }
            }
        }
    }

    @discardableResult
    func recordCrop(pngData: Data? = nil, history: CaptureHistoryManager? = nil) -> Task<Void, Never>? {
        guard !recordedCrop else { return nil }
        let task = (history ?? .shared).record(cgImage: croppedImage, sourceLabel: L10n.tr("滚动长截图", "Scrolling Capture"), pngData: pngData)
        recordedCrop = task != nil
        return task
    }

    @objc private func pinImage() {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let naturalW = CGFloat(croppedImage.width) / scale
        let naturalH = CGFloat(croppedImage.height) / scale
        let ratio = min(1.0, min(520 / max(1, naturalW), 680 / max(1, naturalH)))
        let size = NSSize(width: max(80, naturalW * ratio), height: max(80, naturalH * ratio))
        let sf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = CGRect(x: sf.midX - size.width / 2, y: sf.midY - size.height / 2, width: size.width, height: size.height)
        PinWindowManager.shared.pin(cgImage: croppedImage, at: frame)
        recordCrop()
    }

    @objc private func saveImage() {
        if let url = ImageIOHelper.saveWithDialog(cgImage: croppedImage, prefix: "LumiShot_Long") {
            recordCrop()
            FloatingHUDToast.show(L10n.tr("已保存：\(url.lastPathComponent)", "Saved: \(url.lastPathComponent)"))
        }
    }

    @objc private func copyImage() {
        recordCrop(pngData: ImageIOHelper.copyToPasteboard(cgImage: croppedImage))
        FloatingHUDToast.show(L10n.tr("已复制长截图到剪贴板", "Scrolling capture copied to clipboard"))
    }
}
