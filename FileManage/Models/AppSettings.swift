import Foundation
import Observation

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "跟随系统")
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }
}

enum IconSize: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: String(localized: "小")
        case .medium: String(localized: "中")
        case .large: String(localized: "大")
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
    case icloud
    case applications
    case volumes
    case trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: String(localized: "主目录")
        case .desktop: String(localized: "桌面")
        case .downloads: String(localized: "下载")
        case .documents: String(localized: "文稿")
        case .icloud: String(localized: "iCloud 云盘")
        case .applications: String(localized: "应用程序")
        case .volumes: String(localized: "磁盘")
        case .trash: String(localized: "废纸篓")
        }
    }

    var symbolName: String {
        switch self {
        case .home: "house"
        case .desktop: "desktopcomputer"
        case .downloads: "arrow.down.circle"
        case .documents: "doc.text"
        case .icloud: "icloud"
        case .applications: "square.grid.2x2"
        case .volumes: "internaldrive"
        case .trash: "trash"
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
        case .home: String(localized: "个人主目录")
        case .documents: String(localized: "文稿")
        case .downloads: String(localized: "下载")
        case .desktop: String(localized: "桌面")
        case .custom: String(localized: "自定义位置…")
        }
    }
}

enum ReturnKeyAction: String, CaseIterable, Identifiable, Sendable {
    case open
    case rename

    var id: String { rawValue }

    var title: String {
        switch self {
        case .open: String(localized: "打开")
        case .rename: String(localized: "重新命名（访达习惯）")
        }
    }
}

enum DateFormatStyle: String, CaseIterable, Identifiable, Sendable {
    case relative
    case absolute

    var id: String { rawValue }

    var title: String {
        switch self {
        case .relative: String(localized: "相对日期（今天 / 昨天）")
        case .absolute: String(localized: "完整日期（YYYY/MM/DD）")
        }
    }
}

/// 侧边栏「个人收藏」中的用户自定义目录。
struct FavoriteLocation: Codable, Identifiable, Hashable, Sendable {
    var path: String
    var name: String

    var id: String { path }

    var url: URL {
        URL(fileURLWithPath: path, isDirectory: true)
    }
}

/// 「连接服务器」弹窗中的个人收藏服务器（仅保存脱敏后的规范化地址，绝不含密码）。
struct ServerBookmark: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var address: String
    var addedAt: Date
}

/// 「连接服务器」弹窗中的最近成功连接记录（仅保存脱敏后的规范化地址，绝不含密码）。
struct RecentServer: Codable, Identifiable, Hashable, Sendable {
    var id: String { address }
    let address: String
    let lastConnectedAt: Date
}

/// 可配置的外部打开命令，例如名称「VS Code」、命令「code .」。
struct OpenCommand: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var command: String

    init(id: UUID = UUID(), name: String = "", command: String = "") {
        self.id = id
        self.name = name
        self.command = command
    }

    var isRunnable: Bool {
        !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

@MainActor
@Observable
final class AppSettings {

    static let shared = AppSettings()
    static let statusBarSettingsDidChangeNotification = Notification.Name("AppSettings.statusBarSettingsDidChange")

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
        static let favoriteLocations = "settings.favoriteLocations"
        static let openCommands = "settings.openCommands"
        static let directoryViewStates = "settings.directoryViewStates"
        static let returnKeyAction = "settings.returnKeyAction"
        static let defaultTerminalBundleID = "settings.defaultTerminalBundleID"
        static let recentPaths = "settings.recentPaths"
        static let alwaysShowTabBar = "settings.alwaysShowTabBar"
        static let showAlternatingRows = "settings.showAlternatingRows"
        static let dateFormatStyle = "settings.dateFormatStyle"
        static let showPathBar = "settings.showPathBar"
        static let showStatusBar = "settings.showStatusBar"
        static let showInspector = "settings.showInspector"
        static let showSidebarTags = "settings.showSidebarTags"
        static let workspaces = "settings.workspaces"
        static let directoryVisits = "settings.directoryVisits"
        static let commandPaletteShortcut = "settings.commandPaletteShortcut"
        static let favoriteServers = "settings.favoriteServers"
        static let recentServers = "settings.recentServers"
        static let showStatusBarIcon = "settings.showStatusBarIcon"
        static let statusBarMonitoredPaths = "settings.statusBarMonitoredPaths"
        static let appLanguage = "settings.appLanguage"
        static let hasCompletedOnboarding = "settings.hasCompletedOnboarding"
        static let appleLanguages = "AppleLanguages"
    }

    static let maxDirectoryStates = 500
    static let maxRecentPaths = 15
    static let maxDirectoryVisits = 120
    static let maxRecentServers = 20

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let initialAppLanguage: AppLanguage

    var appLanguage: AppLanguage {
        didSet {
            defaults.set(appLanguage.rawValue, forKey: Keys.appLanguage)
            guard appLanguage != oldValue else { return }
            Self.syncAppleLanguages(for: appLanguage, in: defaults)
        }
    }

    var requiresRelaunchForLanguageChange: Bool {
        appLanguage != initialAppLanguage
    }

    private static func syncAppleLanguages(for language: AppLanguage, in defaults: UserDefaults) {
        switch language {
        case .system:
            defaults.removeObject(forKey: Keys.appleLanguages)
        case .zhHans:
            defaults.set(["zh-Hans"], forKey: Keys.appleLanguages)
        case .en:
            defaults.set(["en"], forKey: Keys.appleLanguages)
        }
    }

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

    var favoriteLocations: [FavoriteLocation] {
        didSet { saveJSON(favoriteLocations, forKey: Keys.favoriteLocations) }
    }

    var favoriteServers: [ServerBookmark] {
        didSet { saveJSON(favoriteServers, forKey: Keys.favoriteServers) }
    }

    var recentServers: [RecentServer] {
        didSet { saveJSON(recentServers, forKey: Keys.recentServers) }
    }

    var openCommands: [OpenCommand] {
        didSet { saveJSON(openCommands, forKey: Keys.openCommands) }
    }

    var returnKeyAction: ReturnKeyAction {
        didSet { defaults.set(returnKeyAction.rawValue, forKey: Keys.returnKeyAction) }
    }

    var defaultTerminalBundleID: String {
        didSet { defaults.set(defaultTerminalBundleID, forKey: Keys.defaultTerminalBundleID) }
    }

    var recentPaths: [String] {
        didSet { defaults.set(recentPaths, forKey: Keys.recentPaths) }
    }

    var alwaysShowTabBar: Bool {
        didSet { defaults.set(alwaysShowTabBar, forKey: Keys.alwaysShowTabBar) }
    }

    var showAlternatingRows: Bool {
        didSet { defaults.set(showAlternatingRows, forKey: Keys.showAlternatingRows) }
    }

    var dateFormatStyle: DateFormatStyle {
        didSet { defaults.set(dateFormatStyle.rawValue, forKey: Keys.dateFormatStyle) }
    }

    var showPathBar: Bool {
        didSet { defaults.set(showPathBar, forKey: Keys.showPathBar) }
    }

    var showStatusBar: Bool {
        didSet { defaults.set(showStatusBar, forKey: Keys.showStatusBar) }
    }

    var showInspector: Bool {
        didSet { defaults.set(showInspector, forKey: Keys.showInspector) }
    }

    var showSidebarTags: Bool {
        didSet { defaults.set(showSidebarTags, forKey: Keys.showSidebarTags) }
    }

    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    var showStatusBarIcon: Bool {
        didSet {
            defaults.set(showStatusBarIcon, forKey: Keys.showStatusBarIcon)
            if oldValue != showStatusBarIcon {
                postStatusBarSettingsDidChange()
            }
        }
    }

    var statusBarMonitoredPaths: [String] {
        didSet {
            let normalized = StatusBarRecentFilesLogic.normalizedUniquePaths(statusBarMonitoredPaths)
            if statusBarMonitoredPaths != normalized {
                statusBarMonitoredPaths = normalized
                return
            }
            defaults.set(normalized, forKey: Keys.statusBarMonitoredPaths)
            if normalized != lastPersistedStatusBarPaths {
                lastPersistedStatusBarPaths = normalized
                postStatusBarSettingsDidChange()
            }
        }
    }

    @ObservationIgnored private var lastPersistedStatusBarPaths: [String] = []

    var workspaces: [WorkspacePreset] {
        didSet { saveJSON(workspaces, forKey: Keys.workspaces) }
    }

    var directoryVisits: [DirectoryVisitRecord] {
        didSet { saveJSON(directoryVisits, forKey: Keys.directoryVisits) }
    }

    var commandPaletteShortcut: KeyboardShortcutBinding {
        didSet { saveJSON(commandPaletteShortcut, forKey: Keys.commandPaletteShortcut) }
    }

    /// 仅内存运行时状态：设置页正在录制快捷键时置为 true，防止触发全局快速跳转面板。
    var isRecordingShortcut: Bool = false

    /// 每个目录记住的视图与排序。刻意不加观察：读写由 BrowserModel 主动触发，
    /// 否则另一栏或另一窗口的写入会连带重绘本栏。
    @ObservationIgnored private var directoryStates: [String: DirectoryViewState]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loadedLanguage = AppLanguage(rawValue: defaults.string(forKey: Keys.appLanguage) ?? "") ?? .system
        self.initialAppLanguage = loadedLanguage
        self.appLanguage = loadedLanguage
        self.showHiddenFiles = defaults.object(forKey: Keys.showHiddenFiles) as? Bool ?? false
        self.showFileExtensions = defaults.object(forKey: Keys.showFileExtensions) as? Bool ?? true
        self.iconSize = IconSize(rawValue: defaults.string(forKey: Keys.iconSize) ?? "") ?? .medium
        self.restoreLastLocation = defaults.object(forKey: Keys.restoreLastLocation) as? Bool ?? true
        self.lastFolderPath = defaults.string(forKey: Keys.lastFolderPath) ?? ""
        self.newTabLocation = NewTabDefaultLocation(rawValue: defaults.string(forKey: Keys.newTabLocation) ?? "") ?? .home
        self.newTabCustomPath = defaults.string(forKey: Keys.newTabCustomPath) ?? ""
        self.hiddenSidebarItemIDs = Set(defaults.stringArray(forKey: Keys.hiddenSidebarItems) ?? [])
        self.contextMenuItems = Self.loadContextMenuItems(from: defaults)
        self.favoriteLocations = Self.loadJSON([FavoriteLocation].self, from: defaults, forKey: Keys.favoriteLocations) ?? []
        let rawFavoriteServers = Self.loadJSON([ServerBookmark].self, from: defaults, forKey: Keys.favoriteServers) ?? []
        let sanitizedFavoriteServers = Self.sanitizeFavoriteServers(rawFavoriteServers)
        self.favoriteServers = sanitizedFavoriteServers
        if sanitizedFavoriteServers != rawFavoriteServers,
           let data = try? JSONEncoder().encode(sanitizedFavoriteServers) {
            defaults.set(data, forKey: Keys.favoriteServers)
        }
        let rawRecentServers = Self.loadJSON([RecentServer].self, from: defaults, forKey: Keys.recentServers) ?? []
        let sanitizedRecentServers = Self.sanitizeRecentServers(rawRecentServers)
        self.recentServers = sanitizedRecentServers
        if sanitizedRecentServers != rawRecentServers,
           let data = try? JSONEncoder().encode(sanitizedRecentServers) {
            defaults.set(data, forKey: Keys.recentServers)
        }
        self.openCommands = Self.loadJSON([OpenCommand].self, from: defaults, forKey: Keys.openCommands) ?? []
        self.returnKeyAction = ReturnKeyAction(rawValue: defaults.string(forKey: Keys.returnKeyAction) ?? "") ?? .open
        self.defaultTerminalBundleID = defaults.string(forKey: Keys.defaultTerminalBundleID) ?? ""
        let loadedRecentPaths = defaults.stringArray(forKey: Keys.recentPaths) ?? []
        self.recentPaths = loadedRecentPaths
        self.alwaysShowTabBar = defaults.object(forKey: Keys.alwaysShowTabBar) as? Bool ?? false
        self.showAlternatingRows = defaults.object(forKey: Keys.showAlternatingRows) as? Bool ?? false
        self.dateFormatStyle = DateFormatStyle(rawValue: defaults.string(forKey: Keys.dateFormatStyle) ?? "") ?? .relative
        self.showPathBar = defaults.object(forKey: Keys.showPathBar) as? Bool ?? true
        self.showStatusBar = defaults.object(forKey: Keys.showStatusBar) as? Bool ?? true
        self.showInspector = defaults.object(forKey: Keys.showInspector) as? Bool ?? false
        self.showSidebarTags = defaults.object(forKey: Keys.showSidebarTags) as? Bool ?? true
        self.hasCompletedOnboarding = defaults.object(forKey: Keys.hasCompletedOnboarding) as? Bool ?? false
        self.showStatusBarIcon = defaults.object(forKey: Keys.showStatusBarIcon) as? Bool ?? true
        let initialStatusBarPaths: [String]
        if let stored = defaults.stringArray(forKey: Keys.statusBarMonitoredPaths) {
            initialStatusBarPaths = StatusBarRecentFilesLogic.normalizedUniquePaths(stored)
        } else {
            initialStatusBarPaths = StatusBarRecentFilesLogic.defaultMonitoredPaths()
        }
        self.statusBarMonitoredPaths = initialStatusBarPaths
        self.lastPersistedStatusBarPaths = initialStatusBarPaths
        self.workspaces = Self.loadJSON([WorkspacePreset].self, from: defaults, forKey: Keys.workspaces) ?? []

        if let storedVisits = Self.loadJSON([DirectoryVisitRecord].self, from: defaults, forKey: Keys.directoryVisits) {
            self.directoryVisits = storedVisits
        } else if defaults.object(forKey: Keys.directoryVisits) == nil, !loadedRecentPaths.isEmpty {
            let migrated = Self.migrateRecentPathsToDirectoryVisits(loadedRecentPaths, now: .now)
            self.directoryVisits = migrated
            if let data = try? JSONEncoder().encode(migrated) {
                defaults.set(data, forKey: Keys.directoryVisits)
            }
        } else {
            self.directoryVisits = []
        }

        if let storedShortcut = Self.loadJSON(
            KeyboardShortcutBinding.self,
            from: defaults,
            forKey: Keys.commandPaletteShortcut
        ), storedShortcut.isValid {
            self.commandPaletteShortcut = storedShortcut
        } else {
            self.commandPaletteShortcut = .defaultCommandPalette
        }

        self.directoryStates = Self.loadJSON(
            [String: DirectoryViewState].self,
            from: defaults,
            forKey: Keys.directoryViewStates
        ) ?? [:]
    }

    // MARK: - Per-directory view state

    func viewState(for url: URL) -> DirectoryViewState {
        directoryStates[url.standardizedFileURL.path] ?? DirectoryViewState()
    }

    func updateViewState(for url: URL, _ mutate: (inout DirectoryViewState) -> Void) {
        let key = url.standardizedFileURL.path
        var state = directoryStates[key] ?? DirectoryViewState()
        mutate(&state)
        state.lastUsed = .now
        directoryStates[key] = state
        trimDirectoryStatesIfNeeded()
        saveJSON(directoryStates, forKey: Keys.directoryViewStates)
    }

    private func trimDirectoryStatesIfNeeded() {
        guard directoryStates.count > Self.maxDirectoryStates else { return }
        let overflow = directoryStates.count - Self.maxDirectoryStates
        let oldest = directoryStates
            .sorted { $0.value.lastUsed < $1.value.lastUsed }
            .prefix(overflow)
            .map(\.key)
        for key in oldest { directoryStates.removeValue(forKey: key) }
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

    // MARK: - Favorites

    func isFavorite(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return favoriteLocations.contains { $0.path == path }
    }

    func addFavorite(_ url: URL) {
        let standardized = url.standardizedFileURL
        guard !favoriteLocations.contains(where: { $0.path == standardized.path }) else { return }
        let name = FileManager.default.displayName(atPath: standardized.path)
        favoriteLocations.append(FavoriteLocation(path: standardized.path, name: name))
    }

    func removeFavorite(_ url: URL) {
        let path = url.standardizedFileURL.path
        favoriteLocations.removeAll { $0.path == path }
    }

    func moveFavorite(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !source.isEmpty else { return }
        let items = source.sorted().map { favoriteLocations[$0] }
        let removedBeforeDestination = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) {
            favoriteLocations.remove(at: index)
        }
        let targetIndex = max(0, min(destination - removedBeforeDestination, favoriteLocations.count))
        favoriteLocations.insert(contentsOf: items, at: targetIndex)
    }

    func moveFavorite(draggedPath: String, beforePath: String) {
        guard draggedPath != beforePath,
              let fromIndex = favoriteLocations.firstIndex(where: { $0.path == draggedPath }),
              let toIndex = favoriteLocations.firstIndex(where: { $0.path == beforePath })
        else { return }
        let item = favoriteLocations.remove(at: fromIndex)
        favoriteLocations.insert(item, at: toIndex)
    }

    // MARK: - Favorite & Recent Servers

    @discardableResult
    func addFavoriteServer(_ rawAddress: String) -> ServerBookmark? {
        guard case .success(let parsed) = ServerAddress.parse(rawAddress) else { return nil }
        if let existing = favoriteServers.first(where: {
            ServerAddress.canonicalKey(for: $0.address) == parsed.canonicalKey
        }) {
            return existing
        }
        let bookmark = ServerBookmark(id: UUID(), address: parsed.sanitizedDisplayAddress, addedAt: .now)
        favoriteServers.append(bookmark)
        return bookmark
    }

    func removeFavoriteServer(id: UUID) {
        favoriteServers.removeAll { $0.id == id }
    }

    func clearFavoriteServers() {
        favoriteServers = []
    }

    func isFavoriteServer(_ rawAddress: String) -> Bool {
        guard let key = ServerAddress.canonicalKey(for: rawAddress) else { return false }
        return favoriteServers.contains { ServerAddress.canonicalKey(for: $0.address) == key }
    }

    func recordRecentServer(_ rawAddress: String) {
        guard case .success(let parsed) = ServerAddress.parse(rawAddress) else { return }
        var updated = recentServers.filter {
            ServerAddress.canonicalKey(for: $0.address) != parsed.canonicalKey
        }
        updated.insert(RecentServer(address: parsed.sanitizedDisplayAddress, lastConnectedAt: .now), at: 0)
        if updated.count > Self.maxRecentServers {
            updated.removeLast(updated.count - Self.maxRecentServers)
        }
        recentServers = updated
    }

    func clearRecentServers() {
        recentServers = []
    }

    private static func sanitizeFavoriteServers(_ items: [ServerBookmark]) -> [ServerBookmark] {
        var seen = Set<String>()
        var result: [ServerBookmark] = []
        for item in items {
            guard case .success(let parsed) = ServerAddress.parse(item.address) else { continue }
            guard seen.insert(parsed.canonicalKey).inserted else { continue }
            result.append(ServerBookmark(id: item.id, address: parsed.sanitizedDisplayAddress, addedAt: item.addedAt))
        }
        return result
    }

    private static func sanitizeRecentServers(_ items: [RecentServer]) -> [RecentServer] {
        let sorted = items.sorted { $0.lastConnectedAt > $1.lastConnectedAt }
        var seen = Set<String>()
        var result: [RecentServer] = []
        for item in sorted {
            guard case .success(let parsed) = ServerAddress.parse(item.address) else { continue }
            guard seen.insert(parsed.canonicalKey).inserted else { continue }
            result.append(RecentServer(address: parsed.sanitizedDisplayAddress, lastConnectedAt: item.lastConnectedAt))
            if result.count >= maxRecentServers {
                break
            }
        }
        return result
    }

    // MARK: - Recent paths & Frecency visits

    func recordRecentPath(_ path: String) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        recentPaths.removeAll { $0 == standardized }
        recentPaths.insert(standardized, at: 0)
        if recentPaths.count > Self.maxRecentPaths {
            recentPaths.removeLast(recentPaths.count - Self.maxRecentPaths)
        }
    }

    func recordDirectoryVisit(_ path: String, at now: Date = .now) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        var updated = directoryVisits
        if let index = updated.firstIndex(where: { $0.path == standardized }) {
            updated[index].visitCount += 1
            updated[index].lastVisitedAt = now
        } else {
            updated.append(DirectoryVisitRecord(path: standardized, visitCount: 1, lastVisitedAt: now))
        }

        if updated.count > Self.maxDirectoryVisits {
            updated.sort { DirectoryVisitRecord.isHigherRanked($0, $1, at: now) }
            updated = Array(updated.prefix(Self.maxDirectoryVisits))
        }

        directoryVisits = updated
        recordRecentPath(standardized)
    }

    func removeDirectoryVisit(_ path: String) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        directoryVisits.removeAll { $0.path == standardized }
    }

    func resetCommandPaletteShortcut() {
        commandPaletteShortcut = .defaultCommandPalette
    }

    private static func migrateRecentPathsToDirectoryVisits(
        _ paths: [String],
        now: Date
    ) -> [DirectoryVisitRecord] {
        var seen = Set<String>()
        var records: [DirectoryVisitRecord] = []
        for (index, rawPath) in paths.enumerated() {
            let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            guard !standardized.isEmpty, seen.insert(standardized).inserted else { continue }
            let timestamp = now.addingTimeInterval(-Double(index) * 60)
            records.append(DirectoryVisitRecord(path: standardized, visitCount: 1, lastVisitedAt: timestamp))
            if records.count >= maxDirectoryVisits {
                break
            }
        }
        return records
    }

    // MARK: - Workspaces

    func saveWorkspace(_ preset: WorkspacePreset) {
        if let idx = workspaces.firstIndex(where: { $0.id == preset.id }) {
            workspaces[idx] = preset
        } else {
            workspaces.append(preset)
        }
    }

    func removeWorkspace(id: UUID) {
        workspaces.removeAll { $0.id == id }
    }

    // MARK: - Status bar recent files

    func addStatusBarMonitoredPath(_ url: URL) {
        addStatusBarMonitoredPaths([url])
    }

    func addStatusBarMonitoredPaths(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var existingKeys = Set(statusBarMonitoredPaths.map(StatusBarRecentFilesLogic.canonicalPath(for:)))
        var additions: [String] = []
        for url in urls {
            let candidate = url.standardizedFileURL.path
            let candidateKey = StatusBarRecentFilesLogic.canonicalPath(for: candidate)
            guard existingKeys.insert(candidateKey).inserted else { continue }
            additions.append(candidate)
        }
        guard !additions.isEmpty else { return }
        statusBarMonitoredPaths.append(contentsOf: additions)
    }

    func removeStatusBarMonitoredPath(_ path: String) {
        let targetKey = StatusBarRecentFilesLogic.canonicalPath(for: path)
        let updated = statusBarMonitoredPaths.filter {
            StatusBarRecentFilesLogic.canonicalPath(for: $0) != targetKey
        }
        guard updated != statusBarMonitoredPaths else { return }
        statusBarMonitoredPaths = updated
    }

    func resetStatusBarMonitoredPaths() {
        let defaults = StatusBarRecentFilesLogic.defaultMonitoredPaths()
        guard statusBarMonitoredPaths != defaults else { return }
        statusBarMonitoredPaths = defaults
    }

    private func postStatusBarSettingsDidChange() {
        NotificationCenter.default.post(
            name: Self.statusBarSettingsDidChangeNotification,
            object: self
        )
    }

    // MARK: - Context menu

    func resetContextMenu() {
        contextMenuItems = ContextMenuEntry.defaults
    }

    private func saveContextMenuItems() {
        saveJSON(contextMenuItems, forKey: Keys.contextMenuItems)
    }

    private func saveJSON<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func loadJSON<T: Decodable>(
        _ type: T.Type,
        from defaults: UserDefaults,
        forKey key: String
    ) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func loadContextMenuItems(from defaults: UserDefaults) -> [ContextMenuEntry] {
        guard
            let data = defaults.data(forKey: Keys.contextMenuItems),
            let decoded = try? JSONDecoder().decode([ContextMenuEntry].self, from: data)
        else {
            return ContextMenuEntry.defaults
        }

        return ContextMenuEntry.mergedWithDefaults(decoded)
    }
}
