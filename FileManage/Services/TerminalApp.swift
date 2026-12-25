import AppKit
import Foundation

/// 本机已安装终端应用的检测与选择。
struct TerminalApp: Identifiable, Hashable, Sendable {
    let bundleID: String
    let name: String
    let url: URL

    var id: String { bundleID }

    struct Candidate: Sendable {
        let name: String
        let bundleIDs: [String]
    }

    static let supportedCandidates: [Candidate] = [
        Candidate(name: String(localized: "终端"), bundleIDs: ["com.apple.Terminal"]),
        Candidate(name: "iTerm2", bundleIDs: ["com.googlecode.iterm2"]),
        Candidate(name: "Warp", bundleIDs: ["dev.warp.Warp-Stable"]),
        Candidate(name: "Ghostty", bundleIDs: ["com.mitchellh.ghostty"]),
        Candidate(name: "Kitty", bundleIDs: ["net.kovidgoyal.kitty"]),
        Candidate(name: "WezTerm", bundleIDs: ["com.github.wez.wezterm"]),
        Candidate(name: "Alacritty", bundleIDs: ["org.alacritty", "io.alacritty"])
    ]

    static func installedApps(
        resolver: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> [TerminalApp] {
        var seen = Set<String>()
        var result: [TerminalApp] = []

        for candidate in supportedCandidates {
            for bundleID in candidate.bundleIDs {
                guard let url = resolver(bundleID), seen.insert(bundleID).inserted else { continue }
                let displayName = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? candidate.name
                result.append(TerminalApp(bundleID: bundleID, name: displayName, url: url))
                break
            }
        }
        return result
    }

    /// 按用户偏好返回目标终端；若未设置或已卸载，则回退到已安装的第一个（优先系统终端）。
    static func resolvePreferred(
        bundleID: String,
        installed: [TerminalApp] = installedApps()
    ) -> TerminalApp? {
        if !bundleID.isEmpty, let match = installed.first(where: { $0.bundleID == bundleID }) {
            return match
        }
        if let system = installed.first(where: { $0.bundleID == "com.apple.Terminal" }) {
            return system
        }
        return installed.first
    }
}
