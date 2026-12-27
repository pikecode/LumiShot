import Foundation
import AppKit
import ServiceManagement

/// Reliable Launch at Login manager:
/// Uses SMAppService when permitted, and transparently falls back to a standard user LaunchAgent
/// (`~/Library/LaunchAgents/com.pikecode.LumiShot.plist`) for ad-hoc signed open-source builds so
/// enabling/disabling always works cleanly without signature errors.
public enum LaunchAtLoginManager {
    public static let statusDidChangeNotification = Notification.Name("LumiShotLaunchAtLoginDidChange")

    private static let launchAgentLabel = "com.pikecode.LumiShot"

    private static var launchAgentURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    private static var hasLaunchAgentPlist: Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    public static var isEnabled: Bool {
        if SMAppService.mainApp.status == .enabled {
            return true
        }
        return hasLaunchAgentPlist
    }

    public static var statusDescription: String {
        if SMAppService.mainApp.status == .enabled || hasLaunchAgentPlist {
            return "已开启"
        }
        if SMAppService.mainApp.status == .requiresApproval {
            return "需在系统设置“登录项”中允许"
        }
        return "未开启"
    }

    @discardableResult
    public static func setEnabled(_ enabled: Bool) -> Error? {
        defer {
            NotificationCenter.default.post(name: statusDidChangeNotification, object: nil)
        }

        if enabled {
            // Try native SMAppService first
            if (try? SMAppService.mainApp.register()) != nil, SMAppService.mainApp.status == .enabled {
                try? FileManager.default.removeItem(at: launchAgentURL)
                return nil
            }
            // Fallback to user LaunchAgent plist (100% reliable for ad-hoc signed builds)
            return installLaunchAgentPlist()
        } else {
            // Clean both mechanisms so disabling is guaranteed
            try? SMAppService.mainApp.unregister()
            if hasLaunchAgentPlist {
                do {
                    try FileManager.default.removeItem(at: launchAgentURL)
                } catch {
                    return error
                }
            }
            return nil
        }
    }

    public static func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func installLaunchAgentPlist() -> Error? {
        let appPath: String
        if Bundle.main.bundlePath.hasSuffix(".app") {
            appPath = Bundle.main.bundlePath
        } else {
            appPath = "/Applications/LumiShot.app"
        }

        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": ["/usr/bin/open", "-a", appPath],
            "RunAtLoad": true,
            "KeepAlive": false
        ]

        do {
            let dir = launchAgentURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: launchAgentURL, options: .atomic)
            return nil
        } catch {
            return error
        }
    }
}
