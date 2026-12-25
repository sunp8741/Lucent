import Foundation

enum ContextMenuSection: Int, CaseIterable, Sendable {
    /// 打开与查看
    case open = 0
    /// 编辑、剪贴板与整理
    case organize = 1
    /// 快捷操作、归档与共享
    case actions = 2
    /// 危险操作
    case destructive = 3
}

enum ContextMenuItemID: String, Codable, CaseIterable, Identifiable, Sendable {
    case open
    case openWith
    case openWithCommand
    case quickLook
    case getInfo
    case revealInFinder
    case showInTerminal
    case addToFavorites
    case copy
    case cut
    case rename
    case duplicate
    case newFolderWithSelection
    case copyPath
    case finderTags
    case quickActions
    case compress
    case unzip
    case share
    case airDrop
    case moveToTrash
    case deleteImmediately

    var id: String { rawValue }

    var section: ContextMenuSection {
        switch self {
        case .open, .openWith, .openWithCommand, .quickLook, .getInfo, .revealInFinder, .addToFavorites:
            .open
        case .copy, .cut, .rename, .duplicate, .newFolderWithSelection, .copyPath, .finderTags:
            .organize
        case .showInTerminal, .quickActions, .compress, .unzip, .share, .airDrop:
            .actions
        case .moveToTrash, .deleteImmediately:
            .destructive
        }
    }

    var isDestructive: Bool {
        section == .destructive
    }

    var title: String {
        switch self {
        case .open: String(localized: "打开")
        case .openWith: String(localized: "打开方式")
        case .openWithCommand: String(localized: "用命令打开")
        case .quickLook: String(localized: "快速查看")
        case .getInfo: String(localized: "显示简介")
        case .revealInFinder: String(localized: "在访达中显示")
        case .showInTerminal: String(localized: "在终端中打开")
        case .addToFavorites: String(localized: "收藏")
        case .copy: String(localized: "拷贝")
        case .cut: String(localized: "剪切")
        case .rename: String(localized: "重新命名")
        case .duplicate: String(localized: "复制副本")
        case .newFolderWithSelection: String(localized: "用所选项目新建文件夹")
        case .copyPath: String(localized: "拷贝路径")
        case .finderTags: String(localized: "标签")
        case .quickActions: String(localized: "快捷操作")
        case .compress: String(localized: "压缩")
        case .unzip: String(localized: "解压缩")
        case .share: String(localized: "共享…")
        case .airDrop: String(localized: "隔空投送")
        case .moveToTrash: String(localized: "移到废纸篓")
        case .deleteImmediately: String(localized: "立即删除…")
        }
    }

    var symbolName: String {
        switch self {
        case .open: "arrow.up.forward.app"
        case .openWith: "square.grid.2x2"
        case .openWithCommand: "chevron.left.forwardslash.chevron.right"
        case .quickLook: "eye"
        case .getInfo: "info.circle"
        case .revealInFinder: "folder"
        case .showInTerminal: "terminal"
        case .addToFavorites: "star"
        case .copy: "doc.on.doc"
        case .cut: "scissors"
        case .rename: "pencil"
        case .duplicate: "plus.square.on.square"
        case .newFolderWithSelection: "folder.badge.plus"
        case .copyPath: "link"
        case .finderTags: "tag"
        case .quickActions: "wand.and.stars"
        case .compress: "archivebox"
        case .unzip: "doc.zipper"
        case .share: "square.and.arrow.up"
        case .airDrop: "dot.radiowaves.left.and.right"
        case .moveToTrash: "trash"
        case .deleteImmediately: "trash.slash"
        }
    }

    static func needsDivider(before index: Int, in items: [ContextMenuItemID]) -> Bool {
        index > 0 && index < items.count && items[index].section != items[index - 1].section
    }
}

struct ContextMenuEntry: Codable, Identifiable, Hashable, Sendable {
    var id: ContextMenuItemID
    var isEnabled: Bool

    static let defaults: [ContextMenuEntry] = [
        // open
        .init(id: .open, isEnabled: true),
        .init(id: .openWith, isEnabled: true),
        .init(id: .openWithCommand, isEnabled: true),
        .init(id: .quickLook, isEnabled: true),
        .init(id: .getInfo, isEnabled: true),
        .init(id: .revealInFinder, isEnabled: true),
        .init(id: .addToFavorites, isEnabled: true),
        // organize
        .init(id: .copy, isEnabled: true),
        .init(id: .cut, isEnabled: true),
        .init(id: .rename, isEnabled: true),
        .init(id: .duplicate, isEnabled: true),
        .init(id: .newFolderWithSelection, isEnabled: true),
        .init(id: .copyPath, isEnabled: true),
        .init(id: .finderTags, isEnabled: true),
        // actions
        .init(id: .showInTerminal, isEnabled: true),
        .init(id: .quickActions, isEnabled: true),
        .init(id: .compress, isEnabled: true),
        .init(id: .unzip, isEnabled: true),
        .init(id: .share, isEnabled: true),
        .init(id: .airDrop, isEnabled: true),
        // destructive
        .init(id: .moveToTrash, isEnabled: true),
        .init(id: .deleteImmediately, isEnabled: true)
    ]

    /// 将持久化读取到的菜单配置按原序去重，并按分组补齐新增项：
    /// - 空数组回退为默认配置；
    /// - 缺失的破坏性项追加到末尾；
    /// - 缺失的非破坏性项：优先插在最后一个同分组项之后，其次插在首个更大分组项之前，否则追加到末尾。
    static func mergedWithDefaults(_ decoded: [ContextMenuEntry]) -> [ContextMenuEntry] {
        guard !decoded.isEmpty else { return defaults }

        var result: [ContextMenuEntry] = []
        var seen = Set<ContextMenuItemID>()
        for entry in decoded where seen.insert(entry.id).inserted {
            result.append(entry)
        }

        for entry in defaults where seen.insert(entry.id).inserted {
            if entry.id.isDestructive {
                result.append(entry)
            } else if let lastSameSection = result.lastIndex(where: { $0.id.section == entry.id.section }) {
                result.insert(entry, at: lastSameSection + 1)
            } else if let nextSectionIndex = result.firstIndex(where: {
                $0.id.section.rawValue > entry.id.section.rawValue
            }) {
                result.insert(entry, at: nextSectionIndex)
            } else {
                result.append(entry)
            }
        }

        return result
    }
}
