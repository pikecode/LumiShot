import Foundation
import AppKit
import LumiShotCore

/// Non-activating top-center countdown pill for delayed screenshots (3s / 5s).
/// Doesn't steal focus so users can open context menus, dropdowns, or hover tooltips freely.
@MainActor
public final class DelayedCaptureController {
    public static let shared = DelayedCaptureController()

    private var panel: NSPanel?
    private var label: NSTextField?
    private var timer: Timer?
    private var remaining = 0
    private var completion: (() -> Void)?

    private init() {}

    public func start(seconds: Int, onFire: @escaping () -> Void) {
        cancel()
        remaining = max(1, seconds)
        completion = onFire

        let win = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 250, height: 42),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.level = .screenSaver
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView()
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 21
        bg.layer?.borderWidth = 1.0
        bg.layer?.borderColor = NSColor.systemBlue.withAlphaComponent(0.6).cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let textLabel = NSTextField(labelWithString: L10n.tr("\(remaining) 秒后开始截图...", "Capture in \(remaining)s…"))
        textLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold)
        textLabel.textColor = .white
        label = textLabel
        stack.addArrangedSubview(textLabel)

        let cancelBtn = ActionButton()
        cancelBtn.title = L10n.tr("取消", "Cancel")
        cancelBtn.isBordered = false
        cancelBtn.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        cancelBtn.contentTintColor = .white
        cancelBtn.wantsLayer = true
        cancelBtn.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
        cancelBtn.layer?.cornerRadius = 10
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            cancelBtn.widthAnchor.constraint(equalToConstant: 44),
            cancelBtn.heightAnchor.constraint(equalToConstant: 22)
        ])
        cancelBtn.onClick = { [weak self] in
            self?.cancel()
            FloatingHUDToast.show(L10n.tr("已取消延时截图", "Delayed capture canceled"), icon: "xmark.circle")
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
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        bg.frame = NSRect(origin: .zero, size: size)
        win.setFrame(NSRect(x: sf.midX - size.width / 2, y: sf.maxY - size.height - 18, width: size.width, height: size.height), display: true)
        win.contentView = bg
        bg.layoutSubtreeIfNeeded()
        win.orderFrontRegardless()
        panel = win

        if AppSettingsStore.shared.playCaptureSound {
            NSSound(named: NSSound.Name("Tink"))?.play()
        }

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.remaining -= 1
                if self.remaining <= 0 {
                    let cb = self.completion
                    self.cancel()
                    // Brief pause so the pill fully vanishes before ScreenCaptureKit snapshots the screen
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        cb?()
                    }
                } else {
                    self.label?.stringValue = L10n.tr("\(self.remaining) 秒后开始截图...", "Capture in \(self.remaining)s…")
                    if AppSettingsStore.shared.playCaptureSound {
                        NSSound(named: NSSound.Name("Tink"))?.play()
                    }
                }
            }
        }
    }

    public func cancel() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        label = nil
        completion = nil
    }
}
