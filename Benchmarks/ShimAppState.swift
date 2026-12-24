import Foundation

/// Minimal compile-time stand-in for `AppState` so the real production `SearchSession.swift`
/// can be compiled and benchmarked in a standalone executable without AppKit window graph setup.
/// Only linked into Benchmarks/ComponentBenchmarks (never into the FileManage app target).
@MainActor
final class AppState {
    let settings: AppSettings
    let tabManager: TabManager
    var browser: BrowserModel { tabManager.activeTab.browser }

    init(settings: AppSettings, initialURL: URL) {
        self.settings = settings
        self.tabManager = TabManager(initialURL: initialURL)
    }
}
