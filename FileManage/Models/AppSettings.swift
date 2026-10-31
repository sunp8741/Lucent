import Foundation
import Observation

enum IconSize: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    var dimension: CGFloat {
        switch self {
        case .small: 16
        case .medium: 20
        case .large: 24
        }
    }

    var rowVerticalPadding: CGFloat {
        switch self {
        case .small: 2
        case .medium: 3
        case .large: 5
        }
    }
}

enum SidebarItemID: String, CaseIterable, Identifiable, Sendable {
    case home
    case desktop
    case downloads
    case documents
    case applications
    case volumes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "主目录"
        case .desktop: "桌面"
        case .downloads: "下载"
        case .documents: "文稿"
        case .applications: "应用程序"
        case .volumes: "磁盘"
        }
    }

    var symbolName: String {
        switch self {
        case .home: "house"
        case .desktop: "desktopcomputer"
        case .downloads: "arrow.down.circle"
        case .documents: "doc.text"
        case .applications: "square.grid.2x2"
        case .volumes: "internaldrive"
        }
    }
}

enum NewTabDefaultLocation: String, CaseIterable, Identifiable, Sendable {
    case home
    case documents
    case downloads
    case desktop
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "个人主目录"
        case .documents: "文稿"
        case .downloads: "下载"
        case .desktop: "桌面"
        case .custom: "自定义位置…"
        }
    }
}

@MainActor
@Observable
final class AppSettings {

    static let shared = AppSettings()

    private enum Keys {
        static let showHiddenFiles = "settings.showHiddenFiles"
        static let showFileExtensions = "settings.showFileExtensions"
        static let iconSize = "settings.iconSize"
        static let restoreLastLocation = "settings.restoreLastLocation"
        static let lastFolderPath = "settings.lastFolderPath"
        static let newTabLocation = "settings.newTabLocation"
        static let newTabCustomPath = "settings.newTabCustomPath"
        static let hiddenSidebarItems = "settings.hiddenSidebarItems"
        static let contextMenuItems = "settings.contextMenuItems"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var showHiddenFiles: Bool {
        didSet { defaults.set(showHiddenFiles, forKey: Keys.showHiddenFiles) }
    }

    var showFileExtensions: Bool {
        didSet { defaults.set(showFileExtensions, forKey: Keys.showFileExtensions) }
    }

    var iconSize: IconSize {
        didSet { defaults.set(iconSize.rawValue, forKey: Keys.iconSize) }
    }

    var restoreLastLocation: Bool {
        didSet { defaults.set(restoreLastLocation, forKey: Keys.restoreLastLocation) }
    }

    var lastFolderPath: String {
        didSet { defaults.set(lastFolderPath, forKey: Keys.lastFolderPath) }
    }

    var newTabLocation: NewTabDefaultLocation {
        didSet { defaults.set(newTabLocation.rawValue, forKey: Keys.newTabLocation) }
    }

    var newTabCustomPath: String {
        didSet { defaults.set(newTabCustomPath, forKey: Keys.newTabCustomPath) }
    }

    var resolvedNewTabURL: URL {
        let fm = FileManager.default
        switch newTabLocation {
        case .home:
            return fm.homeDirectoryForCurrentUser
        case .documents:
            return fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.homeDirectoryForCurrentUser
        case .downloads:
            return fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? fm.homeDirectoryForCurrentUser
        case .desktop:
            return fm.urls(for: .desktopDirectory, in: .userDomainMask).first ?? fm.homeDirectoryForCurrentUser
        case .custom:
            if !newTabCustomPath.isEmpty {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: newTabCustomPath, isDirectory: &isDir), isDir.boolValue {
                    return URL(fileURLWithPath: newTabCustomPath, isDirectory: true).standardizedFileURL
                }
            }
            return fm.homeDirectoryForCurrentUser
        }
    }

    var hiddenSidebarItemIDs: Set<String> {
        didSet { defaults.set(Array(hiddenSidebarItemIDs), forKey: Keys.hiddenSidebarItems) }
    }

    var contextMenuItems: [ContextMenuEntry] {
        didSet { saveContextMenuItems() }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.showHiddenFiles = defaults.object(forKey: Keys.showHiddenFiles) as? Bool ?? false
        self.showFileExtensions = defaults.object(forKey: Keys.showFileExtensions) as? Bool ?? true
        self.iconSize = IconSize(rawValue: defaults.string(forKey: Keys.iconSize) ?? "") ?? .medium
        self.restoreLastLocation = defaults.object(forKey: Keys.restoreLastLocation) as? Bool ?? true
        self.lastFolderPath = defaults.string(forKey: Keys.lastFolderPath) ?? ""
        self.newTabLocation = NewTabDefaultLocation(rawValue: defaults.string(forKey: Keys.newTabLocation) ?? "") ?? .home
        self.newTabCustomPath = defaults.string(forKey: Keys.newTabCustomPath) ?? ""
        self.hiddenSidebarItemIDs = Set(defaults.stringArray(forKey: Keys.hiddenSidebarItems) ?? [])
        self.contextMenuItems = Self.loadContextMenuItems(from: defaults)
    }

    // MARK: - Sidebar

    func isSidebarItemVisible(_ id: String) -> Bool {
        !hiddenSidebarItemIDs.contains(id)
    }

    func setSidebarItem(_ id: String, visible: Bool) {
        if visible {
            hiddenSidebarItemIDs.remove(id)
        } else {
            hiddenSidebarItemIDs.insert(id)
        }
    }

    // MARK: - Context menu

    func resetContextMenu() {
        contextMenuItems = ContextMenuEntry.defaults
    }

    private func saveContextMenuItems() {
        if let data = try? JSONEncoder().encode(contextMenuItems) {
            defaults.set(data, forKey: Keys.contextMenuItems)
        }
    }

    private static func loadContextMenuItems(from defaults: UserDefaults) -> [ContextMenuEntry] {
        guard
            let data = defaults.data(forKey: Keys.contextMenuItems),
            let decoded = try? JSONDecoder().decode([ContextMenuEntry].self, from: data),
            !decoded.isEmpty
        else {
            return ContextMenuEntry.defaults
        }

        // 补齐新版本新增的菜单项，并去重，保证配置始终完整。
        var result: [ContextMenuEntry] = []
        var seen = Set<ContextMenuItemID>()
        for entry in decoded where !seen.contains(entry.id) {
            seen.insert(entry.id)
            result.append(entry)
        }
        for entry in ContextMenuEntry.defaults where !seen.contains(entry.id) {
            result.append(entry)
        }
        return result
    }
}
