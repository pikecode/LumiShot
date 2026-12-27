import Foundation
import AppKit

/// Fullscreen borderless window hosting `CaptureOverlayView` across each connected display.
public final class CaptureOverlayWindow: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public init(snapshot: DisplaySnapshot, windows: [DetectedWindowInfo], mode: CaptureOverlayMode, onComplete: @escaping (CaptureOverlayResult) -> Void) {
        super.init(
            contentRect: snapshot.screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .screenSaver
        self.isOpaque = true
        self.hasShadow = false
        self.backgroundColor = .clear
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.acceptsMouseMovedEvents = true
        self.hidesOnDeactivate = false

        let localBounds = CGRect(origin: .zero, size: snapshot.screen.frame.size)
        let container = NSView(frame: localBounds)
        container.wantsLayer = true

        // GPU-backed frozen background layer (zero CPU redraw when mouse moves!)
        let bgView = NSView(frame: localBounds)
        bgView.wantsLayer = true
        bgView.layer?.contents = snapshot.cgImage
        bgView.layer?.contentsGravity = .resize
        bgView.layer?.contentsScale = snapshot.backingScaleFactor
        container.addSubview(bgView)

        let view = CaptureOverlayView(
            frame: localBounds,
            snapshot: snapshot,
            windows: windows,
            mode: mode,
            onComplete: onComplete
        )
        container.addSubview(view)
        self.contentView = container
        self._overlayView = view
    }

    private weak var _overlayView: CaptureOverlayView?

    public var overlayView: CaptureOverlayView? {
        _overlayView
    }
}

@MainActor
public final class CaptureSessionCoordinator {
    private var overlayWindows: [CaptureOverlayWindow] = []
    private var isActive = false

    public func begin(mode: CaptureOverlayMode, onResult: @escaping (CaptureOverlayResult) -> Void) {
        guard !isActive else { return }
        guard PermissionManager.ensureScreenRecordingPermissionWithAlert() else { return }

        isActive = true

        Task { [weak self] in
            do {
                let (snapshots, detectedWindows) = try await ScreenCaptureService.shared.captureAllDisplaysAndWindows()
                await MainActor.run {
                    guard let self else { return }
                    guard !snapshots.isEmpty else {
                        self.isActive = false
                        onResult(.cancelled)
                        return
                    }

                    let mouseLoc = NSEvent.mouseLocation
                    var focusWindow: CaptureOverlayWindow?

                    for snap in snapshots {
                        let win = CaptureOverlayWindow(
                            snapshot: snap,
                            windows: detectedWindows,
                            mode: mode
                        ) { [weak self] result in
                            self?.closeAllOverlays()
                            onResult(result)
                        }
                        // Multi-display mutual exclusion: starting selection on one display clears others
                        win.overlayView?.onSelectionStarted = { [weak self, weak win] in
                            guard let self, let activeWin = win else { return }
                            for other in self.overlayWindows where other !== activeWin {
                                other.overlayView?.clearSelectionFromSibling()
                            }
                            activeWin.makeKeyAndOrderFront(nil)
                            if let v = activeWin.overlayView {
                                activeWin.makeFirstResponder(v)
                            }
                        }
                        self.overlayWindows.append(win)
                        if snap.screen.frame.contains(mouseLoc) {
                            focusWindow = win
                        }
                    }

                    NSApp.activate(ignoringOtherApps: true)
                    for win in self.overlayWindows {
                        win.orderFrontRegardless()
                    }
                    let primary = focusWindow ?? self.overlayWindows.first
                    primary?.makeKeyAndOrderFront(nil)
                    if let view = primary?.overlayView {
                        primary?.makeFirstResponder(view)
                    }
                }
            } catch {
                await MainActor.run {
                    self?.isActive = false
                    let alert = NSAlert()
                    alert.messageText = "无法捕获屏幕"
                    alert.informativeText = "屏幕捕获失败：\(error.localizedDescription)\n\n请确认已在系统设置中授予 LumiShot 屏幕录制权限。"
                    alert.addButton(withTitle: "打开系统设置")
                    alert.addButton(withTitle: "好")
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() == .alertFirstButtonReturn {
                        PermissionManager.openScreenRecordingSettings()
                    }
                    onResult(.cancelled)
                }
            }
        }
    }

    public func closeAllOverlays() {
        for win in overlayWindows {
            win.orderOut(nil)
            win.contentView = nil
        }
        overlayWindows.removeAll()
        isActive = false
    }
}
