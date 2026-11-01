import Foundation
import UniformTypeIdentifiers

/// 搜索范围，对应 QSpace 的「全局 / 当前路径 / 当前工作区 / 选择文件夹」。
enum SearchScope: Equatable, Sendable {
    case currentFolder
    case workspace
    case global
    case custom(URL)

    var customURL: URL? {
        if case .custom(let url) = self { return url }
        return nil
    }
}

/// 结果种类过滤。
enum SearchKindFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case folders
    case images
    case documents
    case audio
    case video
    case archives
    case code

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部"
        case .folders: "文件夹"
        case .images: "图片"
        case .documents: "文档"
        case .audio: "音频"
        case .video: "视频"
        case .archives: "压缩包"
        case .code: "代码"
        }
    }

    func matches(contentType: UTType?, isDirectory: Bool) -> Bool {
        switch self {
        case .all:
            return true
        case .folders:
            return isDirectory
        case .images:
            return contentType?.conforms(to: .image) ?? false
        case .audio:
            return contentType?.conforms(to: .audio) ?? false
        case .video:
            guard let contentType else { return false }
            return contentType.conforms(to: .movie) || contentType.conforms(to: .video)
        case .archives:
            guard let contentType else { return false }
            return contentType.conforms(to: .archive) || contentType.conforms(to: .zip)
        case .documents:
            guard let contentType else { return false }
            if contentType.conforms(to: .sourceCode) { return false }
            return contentType.conforms(to: .text)
                || contentType.conforms(to: .pdf)
                || contentType.conforms(to: .rtf)
                || contentType.conforms(to: .spreadsheet)
                || contentType.conforms(to: .presentation)
        case .code:
            return contentType?.conforms(to: .sourceCode) ?? false
        }
    }
}

/// 一条搜索结果。只携带列表渲染需要的轻量元数据。
struct SearchHit: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let fileSize: Int64?
    let modificationDate: Date?
    let contentType: UTType?

    var id: URL { url }

    var parentPath: String {
        url.deletingLastPathComponent().path
    }

    /// 复用主窗口的文件操作与右键菜单。
    var fileEntry: FileEntry {
        FileEntry(
            url: url,
            name: name,
            isDirectory: isDirectory,
            isPackage: isPackage,
            isHidden: false,
            fileSize: fileSize,
            modificationDate: modificationDate,
            contentType: contentType
        )
    }
}

/// 一次搜索的全部输入。
struct SearchRequest: Sendable {
    var query: String
    var roots: [URL]
    var matchesName: Bool
    var matchesContent: Bool
    var kind: SearchKindFilter
    var includeHidden: Bool
    var limit: Int = 20_000
}

/// 搜索过程中向界面增量回报的事件。
enum SearchEvent: Sendable {
    case batch([SearchHit])
    case finished(scanned: Int, truncated: Bool)
}
