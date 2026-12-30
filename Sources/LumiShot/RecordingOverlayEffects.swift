import Foundation
import AppKit
import LumiShotCore

/// Visual presentation effects recorded directly into screen videos:
/// 1) Animated mouse click ripples (left click = cyan-blue, right click = orange)
/// 2) Floating bottom-center keystroke pill (e.g. "⌘C", "⌥A", "⏎")
@MainActor
public final class RecordingOverlayEffects {
    public static let shared = RecordingOverlayEffects()

    private var recordingRegion: CGRect = .zero
    private var isPaused = false
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var keystrokePanel: NSPanel?
    private var keystrokeLabel: NSTextField?
    private var keystrokeHideTimer: Timer?
    private var activeRipplePanels: [NSPanel] = []

    private init() {}

    public func start(in regionAppKitRect: CGRect, showClicks: Bool, showKeystrokes: Bool) {
        stop()
        isPaused = false
        recordingRegion = regionAppKitRect

        if showClicks {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                let isRight = (event.type == .rightMouseDown)
                let loc = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    guard let self, !self.isPaused else { return }
                    self.spawnClickRipple(at: loc, isRightClick: isRight)
                }
            }
        }

        if showKeystrokes {
            keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let text = Self.formatKeystroke(event: event) else { return }
                Task { @MainActor [weak self] in
                    guard let self, !self.isPaused else { return }
                    self.showKeystroke(text)
                }
            }
        }
    }

    public func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused {
            keystrokeHideTimer?.invalidate()
            keystrokeHideTimer = nil
            keystrokePanel?.orderOut(nil)
        }
    }

    public func stop() {
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        keystrokeHideTimer?.invalidate()
        keystrokeHideTimer = nil
        keystrokePanel?.orderOut(nil)
        keystrokePanel = nil
        keystrokeLabel = nil
        for p in activeRipplePanels { p.orderOut(nil) }
        activeRipplePanels.removeAll()
    }

    private func spawnClickRipple(at screenPoint: NSPoint, isRightClick: Bool) {
        guard recordingRegion.insetBy(dx: -20, dy: -20).contains(screenPoint) else { return }
        let size: CGFloat = 56
        let panel = NSPanel(
            contentRect: NSRect(x: screenPoint.x - size / 2, y: screenPoint.y - size / 2, width: size, height: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = ClickRippleView(frame: NSRect(x: 0, y: 0, width: size, height: size), color: isRightClick ? .systemOrange : .systemCyan)
        panel.contentView = view
        panel.orderFrontRegardless()
        activeRipplePanels.append(panel)

        view.animateRipple { [weak self, weak panel] in
            Task { @MainActor in
                panel?.orderOut(nil)
                self?.activeRipplePanels.removeAll(where: { $0 === panel })
            }
        }
    }

    private func showKeystroke(_ text: String) {
        keystrokeHideTimer?.invalidate()

        if keystrokePanel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 120, height: 48),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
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
            bg.layer?.cornerRadius = 12
            bg.layer?.borderWidth = 1.0
            bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor

            let lbl = NSTextField(labelWithString: "")
            lbl.font = NSFont.monospacedSystemFont(ofSize: 22, weight: .bold)
            lbl.textColor = .white
            lbl.alignment = .center
            lbl.translatesAutoresizingMaskIntoConstraints = false
            bg.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 18),
                lbl.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -18),
                lbl.topAnchor.constraint(equalTo: bg.topAnchor, constant: 8),
                lbl.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -8)
            ])

            panel.contentView = bg
            keystrokePanel = panel
            keystrokeLabel = lbl
        }

        guard let panel = keystrokePanel, let lbl = keystrokeLabel, let bg = panel.contentView else { return }
        lbl.stringValue = text
        let fit = bg.fittingSize
        let x = recordingRegion.midX - fit.width / 2
        let y = recordingRegion.minY + 34
        panel.setFrame(NSRect(x: x, y: y, width: fit.width, height: fit.height), display: true)
        bg.layoutSubtreeIfNeeded()
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        keystrokeHideTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let panel = self?.keystrokePanel else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    panel.animator().alphaValue = 0
                }, completionHandler: {
                    Task { @MainActor in
                        panel.orderOut(nil)
                    }
                })
            }
        }
    }

    private static func formatKeystroke(event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var parts: [String] = []
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option)  { parts.append("⌥") }
        if flags.contains(.shift)   { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }

        let code = UInt32(event.keyCode)
        let specialKeys: [UInt32: String] = [
            36: "⏎", 76: "⏎", 48: "⇥", 49: "Space", 51: "⌫", 53: "ESC", 117: "⌦",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]

        if let sp = specialKeys[code] {
            parts.append(sp)
            return parts.joined()
        }
        // Only display regular character keys when combined with Cmd/Ctrl/Option so typing passwords isn't leaked!
        if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) {
            if let sym = KeyCodeMapper.symbol(for: code) {
                parts.append(sym)
                return parts.joined()
            }
        }
        return nil
    }
}

private final class ClickRippleView: NSView {
    private let ringLayer = CAShapeLayer()
    private let fillLayer = CAShapeLayer()

    init(frame: NSRect, color: NSColor) {
        super.init(frame: frame)
        wantsLayer = true

        let insetRect = bounds.insetBy(dx: 8, dy: 8)
        let circlePath = CGPath(ellipseIn: insetRect, transform: nil)

        fillLayer.frame = bounds
        fillLayer.path = circlePath
        fillLayer.fillColor = color.withAlphaComponent(0.28).cgColor
        layer?.addSublayer(fillLayer)

        ringLayer.frame = bounds
        ringLayer.path = circlePath
        ringLayer.fillColor = NSColor.clear.cgColor
        ringLayer.strokeColor = color.cgColor
        ringLayer.lineWidth = 3.0
        layer?.addSublayer(ringLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func animateRipple(completion: @escaping () -> Void) {
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.35
        scale.toValue = 1.15
        scale.duration = 0.38
        scale.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 1.0
        opacity.toValue = 0.0
        opacity.duration = 0.38
        opacity.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = 0.38
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards

        ringLayer.add(group, forKey: "ripple")
        fillLayer.add(group, forKey: "rippleFill")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) {
            completion()
        }
    }
}
