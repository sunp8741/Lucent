import Foundation
import Observation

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

    /// 正在重命名的条目，非空时展示重命名面板。
    var renamingEntry: FileEntry?
    /// 文件操作失败时展示的提示。
    var errorMessage: String?

    init() {
        let settings = AppSettings.shared
        let initialURL = Self.initialURL(settings: settings)
        let tabManager = TabManager(initialURL: initialURL)
        let preview = PreviewManager.shared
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
