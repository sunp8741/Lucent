import Foundation

/// 固定的“在访达中显示”：显式指定 Finder，避免开启 NSFileViewer 接管后回环到本应用。
@MainActor
enum FinderReveal {
    private static var runningProcesses: [Process] = []

    static func arguments(for url: URL) -> [String] {
        ["-a", "Finder", "-R", url.path]
    }

    static func reveal(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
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
