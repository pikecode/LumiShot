import Foundation
import AppKit
import LumiShotCore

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
    private(set) var sessionID = UUID()

    public func begin(mode: CaptureOverlayMode, previousRegion: CaptureRegion? = nil, onResult: @escaping (CaptureOverlayResult) -> Void) {
        guard !isActive else { return }
        guard PermissionManager.ensureScreenRecordingPermissionWithAlert() else { return }

        isActive = true
        sessionID = UUID()
        CapturePreviewPanel.dismissScreenshot()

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
                    if let previousRegion {
                        if let restored = self.overlayWindows.first(where: { $0.overlayView?.restoreSelection(previousRegion) == true }) {
                            focusWindow = restored
                        } else {
                            focusWindow?.overlayView?.showToast(L10n.tr("显示器已变化，请重新框选", "Display changed. Select a new area."))
                        }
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
                    alert.messageText = L10n.tr("无法捕获屏幕", "Screen capture failed")
                    alert.informativeText = L10n.tr("屏幕捕获失败：\(error.localizedDescription)\n\n请确认已在系统设置中授予 LumiShot 屏幕录制权限。", "\(error.localizedDescription)\n\nCheck that LumiShot has screen recording access in System Settings.")
                    alert.addButton(withTitle: L10n.tr("打开系统设置", "Open System Settings"))
                    alert.addButton(withTitle: L10n.tr("好", "OK"))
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
