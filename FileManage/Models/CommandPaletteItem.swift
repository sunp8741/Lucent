import Foundation

/// 快速跳转面板的分类胶囊与过滤维度。
enum CommandPaletteCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case frequentFolder
    case favorite
    case workspace
    case openTab
    case action

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "全部")
        case .frequentFolder: String(localized: "高频目录")
        case .favorite: String(localized: "收藏")
        case .workspace: String(localized: "工作区")
        case .openTab: String(localized: "commandPalette.category.openTab", defaultValue: "标签")
        case .action: String(localized: "操作")
        }
    }

    var symbolName: String {
        switch self {
        case .all: "magnifyingglass"
        case .frequentFolder: "clock.arrow.circlepath"
        case .favorite: "star.fill"
        case .workspace: "rectangle.stack"
        case .openTab: "macwindow"
        case .action: "bolt.fill"
        }
    }

    /// 对应的快捷查询前缀（可选）。
    var prefixSymbol: String? {
        switch self {
        case .action: ">"
        case .openTab: "@"
        case .workspace: "#"
        case .favorite: "*"
        case .all, .frequentFolder: nil
        }
    }
}

/// 面板条目左侧图标徽章的语义色标识（保持模型层零 SwiftUI 依赖）。
enum CommandPaletteTint: String, Hashable, Sendable {
    case blue
    case amber
    case cyan
    case purple
    case indigo
    case secondary
}

/// 内置高频操作标识。
enum CommandPaletteActionID: String, CaseIterable, Hashable, Sendable {
    case newTab
    case closeTab
    case toggleDualPane
    case toggleHiddenFiles
    case newFolder
    case newTextFile
    case newMarkdownFile
    case viewModeIcons
    case viewModeList
    case viewModeColumns
    case viewModeGallery
    case focusSearch
    case goToFolder
    case editPathBar
    case openInTerminal
    case saveWorkspace
    case toggleInspector
    case togglePathBar
    case toggleStatusBar
    case refresh
    case openSettings
    case showOnboarding
}

/// 强类型执行载荷。
enum CommandPalettePayload: Hashable, Sendable {
    case switchTab(UUID)
    case openFolder(URL)
    case applyWorkspace(WorkspacePreset)
    case runAction(CommandPaletteActionID)
}

/// 面板中的单行候选条目。
struct CommandPaletteItem: Identifiable, Hashable, Sendable {
    let id: String
    let category: CommandPaletteCategory
    let title: String
    let subtitle: String
    let iconName: String
    let tint: CommandPaletteTint
    let keywords: [String]
    let shortcutHint: String?
    let badge: String?
    let isActive: Bool
    let isAvailable: Bool
    let supportsOpenInNewTab: Bool
    let payload: CommandPalettePayload

    var titleMatchedRanges: [Range<String.Index>] = []
    var subtitleMatchedRanges: [Range<String.Index>] = []
    var sortScore: Double = 0

    init(
        id: String,
        category: CommandPaletteCategory,
        title: String,
        subtitle: String,
        iconName: String,
        tint: CommandPaletteTint,
        keywords: [String],
        shortcutHint: String?,
        badge: String?,
        isActive: Bool = false,
        isAvailable: Bool,
        supportsOpenInNewTab: Bool,
        payload: CommandPalettePayload,
        titleMatchedRanges: [Range<String.Index>] = [],
        subtitleMatchedRanges: [Range<String.Index>] = [],
        sortScore: Double = 0
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.subtitle = subtitle
        self.iconName = iconName
        self.tint = tint
        self.keywords = keywords
        self.shortcutHint = shortcutHint
        self.badge = badge
        self.isActive = isActive
        self.isAvailable = isAvailable
        self.supportsOpenInNewTab = supportsOpenInNewTab
        self.payload = payload
        self.titleMatchedRanges = titleMatchedRanges
        self.subtitleMatchedRanges = subtitleMatchedRanges
        self.sortScore = sortScore
    }
}

/// 面板中的展示分组。
struct CommandPaletteSection: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let category: CommandPaletteCategory
    let items: [CommandPaletteItem]
}

/// 面板打开时一次性采集的纯值快照，确保击键过滤期间零磁盘 I/O。
struct CommandPaletteSnapshot: Sendable {
    struct OpenTabInfo: Identifiable, Hashable, Sendable {
        let id: UUID
        let title: String
        let path: String
        let iconName: String
        let isActive: Bool
        let isDualPane: Bool
        let secondaryTitle: String?

        init(
            id: UUID,
            title: String,
            path: String,
            iconName: String = "folder.fill",
            isActive: Bool = false,
            isDualPane: Bool = false,
            secondaryTitle: String? = nil
        ) {
            self.id = id
            self.title = title
            self.path = URL(fileURLWithPath: path).standardizedFileURL.path
            self.iconName = iconName
            self.isActive = isActive
            self.isDualPane = isDualPane
            self.secondaryTitle = secondaryTitle
        }
    }

    struct EnvironmentState: Hashable, Sendable {
        var isDualPane: Bool = false
        var canCloseActiveTab: Bool = false
        var showHiddenFiles: Bool = false
        var showInspector: Bool = false
        var showPathBar: Bool = true
        var showStatusBar: Bool = true
        var currentViewMode: ViewMode = .list
    }

    let openTabs: [OpenTabInfo]
    let directoryVisits: [DirectoryVisitRecord]
    let favorites: [FavoriteLocation]
    let workspaces: [WorkspacePreset]
    let environment: EnvironmentState
    let existingPaths: [String: Bool]
    let homePath: String

    init(
        openTabs: [OpenTabInfo] = [],
        directoryVisits: [DirectoryVisitRecord] = [],
        favorites: [FavoriteLocation] = [],
        workspaces: [WorkspacePreset] = [],
        environment: EnvironmentState = EnvironmentState(),
        existingPaths: [String: Bool] = [:],
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    ) {
        self.openTabs = openTabs
        self.directoryVisits = directoryVisits
        self.favorites = favorites
        self.workspaces = workspaces
        self.environment = environment
        self.existingPaths = existingPaths
        self.homePath = URL(fileURLWithPath: homePath).standardizedFileURL.path
    }

    func pathExists(_ path: String) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return existingPaths[standardized] ?? true
    }

    /// 一次性对所有高频目录与收藏路径执行磁盘存在性快照检查。
    static func checkDirectoryExistence(
        for paths: [String],
        fileManager: FileManager = .default
    ) -> [String: Bool] {
        var map: [String: Bool] = [:]
        map.reserveCapacity(paths.count)
        for rawPath in paths {
            let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            guard map[standardized] == nil else { continue }
            var isDir: ObjCBool = false
            let exists = fileManager.fileExists(atPath: standardized, isDirectory: &isDir) && isDir.boolValue
            map[standardized] = exists
        }
        return map
    }
}
