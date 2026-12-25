import Foundation
import UniformTypeIdentifiers

/// 搜索范围，对应「全局 / 当前路径 / 当前工作区 / 选择文件夹」。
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

/// 检索引擎模式：智能（优先 Spotlight 毫秒检索，正则或内容扫描切目录遍历）、仅 Spotlight、仅实时扫描。
enum SearchEngineMode: String, CaseIterable, Identifiable, Sendable {
    case auto
    case spotlight
    case filesystem

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: String(localized: "智能")
        case .spotlight: String(localized: "Spotlight 索引")
        case .filesystem: String(localized: "实时扫描")
        }
    }
}

enum SearchSizeFilter: String, CaseIterable, Identifiable, Sendable {
    case any
    case under1MB
    case between1And100MB
    case over100MB

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: String(localized: "不限大小")
        case .under1MB: "< 1 MB"
        case .between1And100MB: "1 ~ 100 MB"
        case .over100MB: "> 100 MB"
        }
    }

    func matches(fileSize: Int64?, isDirectory: Bool) -> Bool {
        switch self {
        case .any: return true
        case .under1MB:
            guard !isDirectory, let size = fileSize else { return false }
            return size < 1_048_576
        case .between1And100MB:
            guard !isDirectory, let size = fileSize else { return false }
            return size >= 1_048_576 && size <= 104_857_600
        case .over100MB:
            guard !isDirectory, let size = fileSize else { return false }
            return size > 104_857_600
        }
    }
}

enum SearchDateFilter: String, CaseIterable, Identifiable, Sendable {
    case any
    case today
    case last7Days
    case last30Days
    case lastYear

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: String(localized: "不限时间")
        case .today: String(localized: "今天")
        case .last7Days: String(localized: "近 7 天")
        case .last30Days: String(localized: "近 30 天")
        case .lastYear: String(localized: "近 1 年")
        }
    }

    func matches(date: Date?, now: Date = .now) -> Bool {
        switch self {
        case .any: return true
        case .today:
            guard let date else { return false }
            return Calendar.current.isDate(date, inSameDayAs: now)
        case .last7Days:
            guard let date, let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: now) else { return false }
            return date >= cutoff
        case .last30Days:
            guard let date, let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: now) else { return false }
            return date >= cutoff
        case .lastYear:
            guard let date, let cutoff = Calendar.current.date(byAdding: .year, value: -1, to: now) else { return false }
            return date >= cutoff
        }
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
        case .all: String(localized: "全部")
        case .folders: String(localized: "search.kind.folders", defaultValue: "文件夹")
        case .images: String(localized: "图片")
        case .documents: String(localized: "文档")
        case .audio: String(localized: "音频")
        case .video: String(localized: "视频")
        case .archives: String(localized: "压缩包")
        case .code: String(localized: "代码")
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
    let path: String
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let fileSize: Int64?
    let modificationDate: Date?
    let contentType: UTType?

    init(
        url: URL,
        name: String,
        isDirectory: Bool,
        isPackage: Bool,
        fileSize: Int64?,
        modificationDate: Date?,
        contentType: UTType?,
        path: String? = nil
    ) {
        self.url = url
        self.path = path ?? url.path
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.contentType = contentType
    }

    var id: URL { url }

    var parentPath: String {
        (path as NSString).deletingLastPathComponent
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
    var engineMode: SearchEngineMode = .filesystem
    var useRegex: Bool = false
    var ignoreDevFolders: Bool = true
    var sizeFilter: SearchSizeFilter = .any
    var dateFilter: SearchDateFilter = .any
    var tagFilter: String? = nil
    var isGlobalScope: Bool = false
}

/// 搜索过程中向界面增量回报的事件。
enum SearchEvent: Sendable {
    case batch([SearchHit])
    case finished(scanned: Int, truncated: Bool)
}
