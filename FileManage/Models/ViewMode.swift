import Foundation

/// 文件浏览区的显示形态。顺序即菜单顺序。
enum ViewMode: String, CaseIterable, Codable, Sendable {
    case icons, list, columns, gallery

    var title: String {
        switch self {
        case .icons: String(localized: "图标视图")
        case .list: String(localized: "列表视图")
        case .columns: String(localized: "分栏视图")
        case .gallery: String(localized: "画廊视图")
        }
    }

    var symbolName: String {
        switch self {
        case .icons: "square.grid.2x2"
        case .list: "list.bullet"
        case .columns: "rectangle.split.3x1"
        case .gallery: "rectangle.on.rectangle"
        }
    }
}

enum FileSortKey: String, CaseIterable, Codable, Sendable {
    case name, modificationDate, size, kind

    var title: String {
        switch self {
        case .name: String(localized: "名称")
        case .modificationDate: String(localized: "修改日期")
        case .size: String(localized: "大小")
        case .kind: String(localized: "种类")
        }
    }
}

struct FileSortDescriptor: Codable, Equatable, Hashable, Sendable {
    var key: FileSortKey = .name
    var ascending: Bool = true
}

/// 单个目录被记住的视图状态：按路径持久化，进入目录时恢复。
struct DirectoryViewState: Codable, Equatable, Sendable {
    var viewMode: ViewMode = .list
    var sortKey: FileSortKey = .name
    var sortAscending: Bool = true
    var lastUsed: Date = .now
}

/// 双栏下每栏只有半屏宽，分栏视图会退化成单列，因此不提供。
func availableViewModes(isDualPane: Bool) -> [ViewMode] {
    isDualPane ? [.icons, .list, .gallery] : ViewMode.allCases
}

/// 快捷键编号与视图一一对应，双栏隐藏分栏时其余编号保持不变。
func modeShortcutIndex(_ mode: ViewMode) -> Int {
    switch mode {
    case .icons: 1
    case .list: 2
    case .columns: 3
    case .gallery: 4
    }
}
