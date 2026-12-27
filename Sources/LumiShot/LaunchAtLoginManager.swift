import Foundation
import ServiceManagement

/// Native macOS Launch at Login controller using SMAppService (macOS 13+).
public enum LaunchAtLoginManager {
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public static var statusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "已开启"
        case .requiresApproval: return "需在“系统设置 → 登录项”中批准"
        case .notRegistered: return "未开启"
        case .notFound: return "请将 LumiShot.app 放到 /Applications 后开启"
        @unknown default: return "未知状态"
        }
    }

    @discardableResult
    public static func setEnabled(_ enabled: Bool) -> Error? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error
        }
    }
}
