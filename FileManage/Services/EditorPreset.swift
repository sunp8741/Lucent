import AppKit
import Foundation

/// 自动探测本机已安装的常用编辑器与 IDE，供设置页一键添加为「用命令打开」预设。
struct EditorPreset: Identifiable, Hashable, Sendable {
    let bundleID: String
    let name: String
    let command: String
    let appURL: URL

    var id: String { bundleID }

    struct Candidate: Sendable {
        let name: String
        let bundleIDs: [String]
        let command: String
    }

    /// 优先使用 `open -a`（通过 Bundle ID `-b` 最稳妥，无需额外安装 PATH CLI 也能稳定打开目录）。
    static let supportedCandidates: [Candidate] = [
        Candidate(name: "VS Code", bundleIDs: ["com.microsoft.VSCode"], command: "open -b com.microsoft.VSCode ."),
        Candidate(name: "Cursor", bundleIDs: ["com.todesktop.230313mzl4w4u92"], command: "open -b com.todesktop.230313mzl4w4u92 ."),
        Candidate(name: "Zed", bundleIDs: ["dev.zed.Zed"], command: "open -b dev.zed.Zed ."),
        Candidate(name: "Xcode", bundleIDs: ["com.apple.dt.Xcode"], command: "open -b com.apple.dt.Xcode ."),
        Candidate(name: "Windsurf", bundleIDs: ["com.exafunction.windsurf"], command: "open -b com.exafunction.windsurf ."),
        Candidate(name: "Sublime Text", bundleIDs: ["com.sublimetext.4", "com.sublimetext.3"], command: "open -a \"Sublime Text\" ."),
        Candidate(name: "Antigravity", bundleIDs: ["com.google.antigravity"], command: "open -b com.google.antigravity ."),
        Candidate(name: "WebStorm", bundleIDs: ["com.jetbrains.WebStorm"], command: "open -b com.jetbrains.WebStorm ."),
        Candidate(name: "IntelliJ IDEA", bundleIDs: ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"], command: "open -a \"IntelliJ IDEA\" ."),
        Candidate(name: "PyCharm", bundleIDs: ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"], command: "open -a \"PyCharm\" .")
    ]

    static func installedPresets(
        resolver: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> [EditorPreset] {
        var seen = Set<String>()
        var result: [EditorPreset] = []

        for candidate in supportedCandidates {
            for bundleID in candidate.bundleIDs {
                guard let url = resolver(bundleID), seen.insert(candidate.name).inserted else { continue }
                let command = candidate.bundleIDs.count == 1
                    ? candidate.command
                    : "open -b \(bundleID) ."
                result.append(EditorPreset(
                    bundleID: bundleID,
                    name: candidate.name,
                    command: command,
                    appURL: url
                ))
                break
            }
        }
        return result
    }

    func makeOpenCommand() -> OpenCommand {
        OpenCommand(name: name, command: command)
    }
}
