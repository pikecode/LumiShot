import Foundation
import AppKit
import LumiShotCore

/// Checks GitHub Releases (pikecode/LumiShot) for newer versions and lets users jump straight to download.
@MainActor
public final class UpdateChecker {
    public static let shared = UpdateChecker()

    public static let currentVersion: String = {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.2.1"
    }()

    private let releasesAPIURL = URL(string: "https://api.github.com/repos/pikecode/LumiShot/releases/latest")!
    private let releasesWebURL = URL(string: "https://github.com/pikecode/LumiShot/releases")!

    private init() {}

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        let tag_name: String
        let name: String?
        let html_url: String
        let body: String?
        let assets: [Asset]?
    }

    public func checkForUpdates(silentIfLatest: Bool = false) {
        if !silentIfLatest {
            FloatingHUDToast.show("正在检查更新...", icon: "arrow.triangle.2.circlepath", duration: 1.4)
        }

        var request = URLRequest(url: releasesAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LumiShot/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10

        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard statusCode == 200 else {
                    await MainActor.run {
                        if !silentIfLatest {
                            self.showCheckFailedAlert(reason: statusCode == 404 ? "尚未发布正式 Release（HTTP 404）" : "GitHub 接口返回状态码 \(statusCode)")
                        }
                    }
                    return
                }

                let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
                let remoteVer = release.tag_name
                let hasUpdate = SemanticVersionComparator.isNewer(remote: remoteVer, than: Self.currentVersion)

                await MainActor.run {
                    if hasUpdate {
                        self.showUpdateAvailableAlert(release: release)
                    } else if !silentIfLatest {
                        let alert = NSAlert()
                        alert.messageText = "当前已是最新版本"
                        alert.informativeText = "LumiShot v\(Self.currentVersion) 已是最新版本（GitHub 最新版：\(remoteVer)）。"
                        alert.alertStyle = .informational
                        alert.addButton(withTitle: "好")
                        NSApp.activate(ignoringOtherApps: true)
                        alert.runModal()
                    }
                }
            } catch {
                await MainActor.run {
                    if !silentIfLatest {
                        self.showCheckFailedAlert(reason: error.localizedDescription)
                    }
                }
            }
        }
    }

    private func showUpdateAvailableAlert(release: GitHubRelease) {
        let alert = NSAlert()
        alert.messageText = "发现新版本 \(release.tag_name)"
        let summary = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = summary.count > 360 ? String(summary.prefix(360)) + "..." : summary
        alert.informativeText = "当前版本：v\(Self.currentVersion)\n最新版本：\(release.tag_name)\n\n" + (clipped.isEmpty ? "包含新功能与优化改进。" : clipped)
        alert.alertStyle = .informational
        alert.addButton(withTitle: "前往下载")
        alert.addButton(withTitle: "稍后提醒")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            if let dmgAsset = release.assets?.first(where: { $0.name.hasSuffix(".dmg") }),
               let url = URL(string: dmgAsset.browser_download_url) {
                NSWorkspace.shared.open(url)
            } else if let url = URL(string: release.html_url) {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.open(releasesWebURL)
            }
        }
    }

    private func showCheckFailedAlert(reason: String) {
        let alert = NSAlert()
        alert.messageText = "检查更新失败"
        alert.informativeText = "无法连接 GitHub Releases：\(reason)\n\n你也可以直接访问 Releases 页面手动查看。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "打开 Releases 页面")
        alert.addButton(withTitle: "关闭")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(releasesWebURL)
        }
    }
}
