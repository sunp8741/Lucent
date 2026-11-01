import AppKit
import Foundation
import Observation

struct RenamingContext: Identifiable {
    let entry: FileEntry
    let targetBrowser: BrowserModel
    var id: URL { entry.id }
}

@MainActor
@Observable
final class AppState {

    static let shared = AppState()

    let settings: AppSettings
    let locations: LocationsProvider
    let tabManager: TabManager
    let actions: FileActions
    let preview: PreviewManager

    var browser: BrowserModel {
        tabManager.activeTab.browser
    }

    /// 正在重命名的上下文，记录条目与发起操作的特定 BrowserModel。
    var renamingContext: RenamingContext?
    var renamingEntry: FileEntry? {
        get { renamingContext?.entry }
        set {
            if let newValue {
                renamingContext = RenamingContext(entry: newValue, targetBrowser: browser)
            } else {
                renamingContext = nil
            }
        }
    }

    /// 文件操作失败时展示的提示。
    var errorMessage: String?

    init() {
        let settings = AppSettings.shared
        let initialURL = Self.initialURL(settings: settings)
        let tabManager = TabManager(initialURL: initialURL)
        let preview = PreviewManager()
        let actions = FileActions(
            browserProvider: { [weak tabManager] in
                tabManager?.activeTab.browser ?? BrowserModel()
            },
            preview: preview
        )

        self.settings = settings
        self.locations = LocationsProvider()
        self.tabManager = tabManager
        self.preview = preview
        self.actions = actions

        actions.presentError = { [weak self] message in
            self?.errorMessage = message
        }

        preview.onClose = { [weak self] in
            self?.browser.requestFocusForActiveColumn()
        }

        tabManager.onActiveTabChanged = { [weak self] tab in
            self?.preview.close()
            tab.browser.requestFocusForActiveColumn()
        }
    }

    func createNewTab(url: URL? = nil) {
        let target = url ?? settings.resolvedNewTabURL
        tabManager.newTab(url: target)
    }

    func closeCurrentTab() {
        tabManager.closeTab(id: tabManager.activeTabID)
    }

    /// 外部应用“在访达中显示/打开文件夹”时调用。
    func handleExternalOpen(_ urls: [URL], in window: NSWindow? = nil) {
        guard let url = urls.first else { return }
        browser.reveal(url)

        // 接管后窗口可能已关闭或不在前台，主动带出来，否则看起来“没有反应”。
        NSApp.activate(ignoringOtherApps: true)
        let target = window ?? NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) }
        target?.makeKeyAndOrderFront(nil)
    }

    func beginRenaming(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        self.renamingContext = RenamingContext(entry: entry, targetBrowser: targetBrowser ?? browser)
    }

    private static func initialURL(settings: AppSettings) -> URL {
        let fileManager = FileManager.default
        if settings.restoreLastLocation, !settings.lastFolderPath.isEmpty {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: settings.lastFolderPath, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return URL(fileURLWithPath: settings.lastFolderPath, isDirectory: true)
            }
        }
        return settings.resolvedNewTabURL
    }
}
