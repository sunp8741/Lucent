import Foundation

enum ContextMenuItemID: String, Codable, CaseIterable, Identifiable, Sendable {
    case open
    case openWith
    case openWithCommand
    case addToFavorites
    case quickLook
    case revealInFinder
    case getInfo
    case rename
    case duplicate
    case copyPath
    case showInTerminal
    case compress
    case unzip
    case moveToTrash
    case deleteImmediately

    var id: String { rawValue }

    var title: String {
        switch self {
        case .open: "打开"
        case .openWith: "打开方式"
        case .openWithCommand: "用命令打开"
        case .addToFavorites: "收藏"
        case .quickLook: "快速查看"
        case .revealInFinder: "在访达中显示"
        case .getInfo: "显示简介"
        case .rename: "重新命名"
        case .duplicate: "复制副本"
        case .copyPath: "拷贝路径"
        case .showInTerminal: "在终端中打开"
        case .compress: "压缩"
        case .unzip: "解压缩"
        case .moveToTrash: "移到废纸篓"
        case .deleteImmediately: "立即删除…"
        }
    }

    var symbolName: String {
        switch self {
        case .open: "arrow.up.forward.app"
        case .openWith: "square.grid.2x2"
        case .openWithCommand: "chevron.left.forwardslash.chevron.right"
        case .addToFavorites: "star"
        case .quickLook: "eye"
        case .revealInFinder: "folder"
        case .getInfo: "info.circle"
        case .rename: "pencil"
        case .duplicate: "plus.square.on.square"
        case .copyPath: "doc.on.doc"
        case .showInTerminal: "terminal"
        case .compress: "archivebox"
        case .unzip: "doc.zipper"
        case .moveToTrash: "trash"
        case .deleteImmediately: "trash.slash"
        }
    }
}

struct ContextMenuEntry: Codable, Identifiable, Hashable, Sendable {
    var id: ContextMenuItemID
    var isEnabled: Bool

    static let defaults: [ContextMenuEntry] = [
        .init(id: .open, isEnabled: true),
        .init(id: .openWith, isEnabled: true),
        .init(id: .openWithCommand, isEnabled: true),
        .init(id: .addToFavorites, isEnabled: true),
        .init(id: .quickLook, isEnabled: true),
        .init(id: .revealInFinder, isEnabled: true),
        .init(id: .getInfo, isEnabled: true),
        .init(id: .rename, isEnabled: true),
        .init(id: .duplicate, isEnabled: true),
        .init(id: .copyPath, isEnabled: true),
        .init(id: .showInTerminal, isEnabled: true),
        .init(id: .compress, isEnabled: true),
        .init(id: .unzip, isEnabled: true),
        .init(id: .moveToTrash, isEnabled: true),
        .init(id: .deleteImmediately, isEnabled: true)
    ]
}
