import Foundation

/// 直达访达的“在访达中显示”。
///
/// 开启 `NSFileViewer` 接管后，`open -a Finder -R` 会被系统按接管设置路由回本应用，
/// 形成自环（点“在访达中显示”什么也不会发生）。这里改用 AppleScript 直接向访达发送
/// reveal 请求，绕过该路由；QSpace 也是用显式指定 Finder.app 的同类做法。
@MainActor
enum FinderReveal {
    private static var runningProcesses: [Process] = []

    /// 转义为 AppleScript 字符串字面量，避免路径中的引号或反斜杠破坏脚本。
    static func script(for url: URL) -> String {
        let escaped = url.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application "Finder"
            activate
            reveal (POSIX file "\(escaped)")
        end tell
        """
    }

    static func arguments(for url: URL) -> [String] {
        ["-e", script(for: url)]
    }

    static func reveal(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = arguments(for: url)
        process.terminationHandler = { finished in
            Task { @MainActor in
                runningProcesses.removeAll { $0 === finished }
            }
        }
        runningProcesses.append(process)
        try? process.run()
    }
}
