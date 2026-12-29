import Foundation
import AppKit
import AVFoundation
import ApplicationServices
import LumiShotCore

public enum PermissionManager {
    /// Checks if screen recording permission is granted without prompting.
    public static var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Requests screen recording permission (triggers macOS system prompt once).
    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// Checks accessibility permission (optional: only needed for auto-scrolling during long screenshots).
    public static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    public static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    /// Checks microphone permission status.
    public static var hasMicrophonePermission: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    @MainActor
    public static func requestMicrophonePermission(completion: @escaping (Bool) -> Void) {
        guard VideoSaveFormat.mp4.supportsMicrophone else {
            completion(false)
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        default:
            completion(false)
        }
    }

    public static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func confirmRecordingWithoutMicrophone() -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.tr("未获麦克风权限", "Microphone access denied")
        alert.informativeText = L10n.tr(
            "继续录屏将不会录入麦克风声音。也可以先打开系统设置授权，再重新开始录屏。",
            "Continue without microphone audio, or allow access in System Settings and start a new recording."
        )
        alert.addButton(withTitle: L10n.tr("不使用麦克风继续", "Continue Without Mic"))
        alert.addButton(withTitle: L10n.tr("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.tr("取消", "Cancel")).keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        let choice = alert.runModal()
        if choice == .alertSecondButtonReturn { openMicrophoneSettings() }
        return choice == .alertFirstButtonReturn
    }

    @MainActor
    public static func ensureScreenRecordingPermissionWithAlert() -> Bool {
        if hasScreenRecordingPermission { return true }
        _ = requestScreenRecordingPermission()
        if hasScreenRecordingPermission { return true }

        let alert = NSAlert()
        alert.messageText = L10n.tr("需要“屏幕录制”权限", "Screen recording access required")
        alert.informativeText = L10n.tr("LumiShot 需要屏幕录制权限才能截取屏幕、滚动长截图和录屏。\n\n请在“系统设置 → 隐私与安全性 → 录屏与系统录音”中勾选 LumiShot，然后重新触发截图（如刚勾选，可能需要重启应用）。", "Allow LumiShot in System Settings → Privacy & Security → Screen & System Audio Recording to capture screenshots and recordings.\n\nTry again after granting access. You may need to restart LumiShot.")
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.tr("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.tr("取消", "Cancel"))
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            openScreenRecordingSettings()
        }
        return false
    }
}
