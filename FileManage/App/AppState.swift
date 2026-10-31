import Foundation
import Observation

@MainActor
@Observable
final class AppState {

    static let shared = AppState()

    let settings: AppSettings
    let locations: LocationsProvider
    let browser: BrowserModel
    let actions: FileActions
    let preview: PreviewManager

    /// 正在重命名的条目，非空时展示重命名面板。
    var renamingEntry: FileEntry?
    /// 文件操作失败时展示的提示。
    var errorMessage: String?

    init() {
        let settings = AppSettings.shared
        let browser = BrowserModel()
        let preview = PreviewManager.shared
        let actions = FileActions(browser: browser, preview: preview)

        self.settings = settings
        self.locations = LocationsProvider()
        self.browser = browser
        self.preview = preview
        self.actions = actions

        actions.presentError = { [weak self] message in
            self?.errorMessage = message
        }

        preview.onClose = { [weak self] in
            self?.browser.requestFocusForActiveColumn()
        }

        browser.navigate(to: Self.initialURL(settings: settings))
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
        return fileManager.homeDirectoryForCurrentUser
    }
}
