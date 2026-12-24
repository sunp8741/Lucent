import AppKit
import Darwin
import Foundation
import SwiftUI

/// Opt-in, headless-friendly benchmark harness compiled into the app.
/// Activates ONLY when launched with `--perf-bench=<scenario>`; normal runs never enter here.
/// Used by Benchmarks/run_benchmarks.py to measure real window/AppState lifetimes and cold-start loading.
@MainActor
enum PerfBenchRunner {

    private static var didStart = false

    static func startIfNeeded() {
        guard !didStart else { return }
        let args = ProcessInfo.processInfo.arguments
        guard let benchArg = args.first(where: { $0.hasPrefix("--perf-bench=") }) else { return }
        didStart = true
        let scenario = String(benchArg.dropFirst("--perf-bench=".count))
        let outPath = argValue(args, prefix: "--perf-out=") ?? "/tmp/filemanage-perf-bench.json"
        let targetPath = argValue(args, prefix: "--perf-target=") ?? FileManager.default.temporaryDirectory.path
        let didFinishUptime = ProcessInfo.processInfo.systemUptime

        switch scenario {
        case "startup-load":
            Task { @MainActor in
                await runStartupLoad(targetPath: targetPath, outPath: outPath, didFinishUptime: didFinishUptime)
            }
        case "window-churn":
            Task { @MainActor in
                await runWindowChurn(targetPath: targetPath, outPath: outPath)
            }
        default:
            writeResult(scenario: scenario, metrics: [:], error: "unknown perf-bench scenario \(scenario)", to: outPath)
            exit(4)
        }

        // Failsafe so a benchmark process never stays resident forever if an external probe dies.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            exit(0)
        }
    }

    private static func argValue(_ args: [String], prefix: String) -> String? {
        args.first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) }
    }

    private static func footprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private static func processStartEpochSeconds() -> Double {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return 0 }
        let tv = info.kp_proc.p_starttime
        return Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000.0
    }

    private static func writeResult(scenario: String, metrics: [String: Double], error: String? = nil, to path: String) {
        var root: [String: Any] = ["scenario": scenario, "metrics": metrics]
        if let error { root["error"] = error }
        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path), options: [.atomic])
        }
    }

    // MARK: - startup-load

    private static func runStartupLoad(targetPath: String, outPath: String, didFinishUptime: Double) async {
        let targetStd = URL(fileURLWithPath: targetPath).standardizedFileURL.path
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var matchedAppState: AppState?
        var windowVisibleMs: Double = -1
        let startEpoch = processStartEpochSeconds()

        while ContinuousClock.now < deadline {
            let windows = NSApp.windows.filter { $0.canBecomeMain && !($0 is NSPanel) && $0.contentView != nil }
            if windowVisibleMs < 0,
               let visibleWin = windows.first(where: { $0.isVisible && $0.frame.width >= 800 && $0.frame.height >= 500 }) {
                windowVisibleMs = (Date().timeIntervalSince1970 - startEpoch) * 1000.0
            }
            for w in windows {
                if let state = AppWindows.shared.appState(for: w) {
                    let rootPath = state.browser.rootURL?.standardizedFileURL.path
                    if rootPath == targetStd {
                        matchedAppState = state
                        break
                    }
                }
            }
            if matchedAppState != nil { break }
            try? await Task.sleep(for: .milliseconds(2))
        }

        guard let appState = matchedAppState else {
            writeResult(scenario: "startup-load", metrics: [:], error: "window AppState for target not found", to: outPath)
            exit(4)
        }

        var guardCount = 0
        while guardCount < 20_000 {
            if appState.browser.rootURL?.standardizedFileURL.path == targetStd,
               let col = appState.browser.activeColumn,
               col.isLoading == false,
               !col.entries.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(2))
            guardCount += 1
        }

        guard let column = appState.browser.activeColumn, !column.isLoading, !column.entries.isEmpty else {
            writeResult(scenario: "startup-load", metrics: [:], error: "directory load timed out", to: outPath)
            exit(4)
        }

        let nowEpoch = Date().timeIntervalSince1970
        let processAgeMs = (nowEpoch - processStartEpochSeconds()) * 1000.0
        let sinceDidFinishMs = (ProcessInfo.processInfo.systemUptime - didFinishUptime) * 1000.0
        writeResult(
            scenario: "startup-load",
            metrics: [
                "process_start_to_dir_loaded_ms": processAgeMs,
                "process_start_to_window_visible_ms": windowVisibleMs,
                "did_finish_launching_to_dir_loaded_ms": sinceDidFinishMs,
                "loaded_entry_count": Double(column.entries.count),
                "main_window_count": Double(NSApp.windows.filter { $0.canBecomeMain && !($0 is NSPanel) }.count)
            ],
            to: outPath
        )
    }

    // MARK: - window-churn

    private final class WeakBox<T: AnyObject> {
        weak var value: T?
        init(_ value: T) { self.value = value }
    }

    private static func openOneWindow(targetDir: URL, index: Int) -> (NSWindow, WeakBox<AppState>, [WeakBox<BrowserModel>]) {
        let appState = AppState()
        let left = appState.tabManager.tabs[0].leftBrowser
        let right = appState.tabManager.tabs[0].rightBrowser
        left.navigate(to: targetDir, recordVisit: false)
        right.navigate(to: targetDir, recordVisit: false)

        let boxes = [WeakBox(left), WeakBox(right)]
        let appBox = WeakBox(appState)

        let window = NSWindow(
            contentRect: NSRect(x: -9000 + CGFloat(index) * 40, y: -9000, width: 1100, height: 720),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(
            rootView: PerfBenchChurnHostView(appState: appState)
        )
        window.orderFront(nil)
        AppWindows.shared.register(window: window, appState: appState)
        window.layoutIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        return (window, appBox, boxes)
    }

    private static func runWindowChurn(targetPath: String, outPath: String) async {
        let targetDir = URL(fileURLWithPath: targetPath, isDirectory: true)

        // Close the launcher's default main windows first so only our churn windows are measured.
        for w in NSApp.windows where w.canBecomeMain && !(w is NSPanel) {
            w.close()
        }
        try? await Task.sleep(for: .milliseconds(1500))
        for _ in 0..<5 {
            autoreleasepool {}
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        let fpBefore = footprintBytes()

        var windows: [NSWindow] = []
        var appBoxes: [WeakBox<AppState>] = []
        var browserBoxes: [WeakBox<BrowserModel>] = []
        for i in 0..<8 {
            let (w, appBox, bBoxes) = openOneWindow(targetDir: targetDir, index: i)
            windows.append(w)
            appBoxes.append(appBox)
            browserBoxes.append(contentsOf: bBoxes)
        }

        // Wait until all 16 browsers finish loading the target directory.
        let loadDeadline = ContinuousClock.now.advanced(by: .seconds(20))
        while ContinuousClock.now < loadDeadline {
            var loaded = 0
            for box in browserBoxes {
                if let b = box.value, b.activeColumn?.isLoading == false, !(b.activeColumn?.entries.isEmpty ?? true) {
                    loaded += 1
                }
            }
            if loaded == 16 { break }
            try? await Task.sleep(for: .milliseconds(20))
        }

        var loadedBefore = 0
        var minEntries = Int.max
        for box in browserBoxes {
            if let b = box.value, b.activeColumn?.isLoading == false, let entries = b.activeColumn?.entries, !entries.isEmpty {
                loadedBefore += 1
                minEntries = min(minEntries, entries.count)
            }
        }
        let visibleBefore = windows.filter(\.isVisible).count
        guard loadedBefore == 16, visibleBefore == 8 else {
            writeResult(
                scenario: "window-churn",
                metrics: ["loaded_browsers_before_close": Double(loadedBefore), "visible_windows_before_close": Double(visibleBefore)],
                error: "churn setup incomplete: loaded=\(loadedBefore)/16 visible=\(visibleBefore)/8",
                to: outPath
            )
            exit(4)
        }

        // Close all 8 windows and drop local strong references (only weak boxes remain).
        for w in windows {
            w.contentView = nil
            w.close()
            w.orderOut(nil)
        }
        windows.removeAll()

        try? await Task.sleep(for: .seconds(3.0))
        for _ in 0..<10 {
            autoreleasepool {}
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        let retainedApps = appBoxes.filter { $0.value != nil }.count
        let retainedBrowsers = browserBoxes.filter { $0.value != nil }.count
        let fpAfter = footprintBytes()

        writeResult(
            scenario: "window-churn",
            metrics: [
                "loaded_browsers_before_close": Double(loadedBefore),
                "min_entries_per_browser": Double(minEntries),
                "visible_windows_before_close": Double(visibleBefore),
                "retained_app_states_after_close": Double(retainedApps),
                "retained_browsers_after_close": Double(retainedBrowsers),
                "footprint_retained_delta_mb": Double(Int64(fpAfter) - Int64(fpBefore)) / 1_048_576.0,
                "post_churn_phys_footprint_mb": Double(fpAfter) / 1_048_576.0
            ],
            to: outPath
        )
    }
}

private struct PerfBenchChurnHostView: View {
    let appState: AppState

    var body: some View {
        ContentView()
            .environment(appState)
            .environment(appState.settings)
            .environment(appState.locations)
            .frame(minWidth: 820, minHeight: 520)
            .background(WindowReader { window in
                guard let window else { return }
                AppWindows.shared.register(window: window, appState: appState)
            })
    }
}
