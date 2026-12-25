import Darwin
import Foundation

/// 删除前 TOCTOU 身份绑定快照（基于 `lstat`，不跟随符号链接）。
struct PathIdentitySnapshot: Hashable, Sendable {
    let parentDevice: dev_t
    let parentInode: ino_t
    let targetDevice: dev_t
    let targetInode: ino_t
    let targetUID: uid_t
    let isSymlink: Bool
}

/// 侧边栏触发的非目录特殊视图。
enum SpecialView: String, Hashable, Sendable {
    case releaseSpace

    var sidebarSelectionID: String {
        "special:\(rawValue)"
    }
}

/// 清理项安全等级（参考 Mole 的 safe / review 分层）。
enum CleanupSafetyTier: String, CaseIterable, Identifiable, Sendable {
    case safe
    case review

    var id: String { rawValue }

    var title: String {
        switch self {
        case .safe: String(localized: "可放心清除")
        case .review: String(localized: "由你决定")
        }
    }

    var badgeSymbolName: String {
        switch self {
        case .safe: "checkmark.circle"
        case .review: "exclamationmark.triangle"
        }
    }
}

/// 卡片视觉强调色标识（Model 层不依赖 SwiftUI）。
enum CleanupCategoryAccent: String, Hashable, Sendable {
    case teal
    case blue
    case cyan
    case indigo
    case pink
    case gray
    case purple
    case orange
}

/// 清理扫描分类定义。
enum CleanupCategoryID: String, CaseIterable, Identifiable, Sendable {
    // 可放心清除
    case developerCaches
    case appCaches
    case browserCaches
    case logsAndReports
    case installers
    case duplicates

    // 由你决定
    case appLeftovers
    case unusedApps
    case oldDownloads
    case mailAttachments
    case projectArtifacts
    case largeReviewItems

    var id: String { rawValue }

    var tier: CleanupSafetyTier {
        switch self {
        case .developerCaches, .appCaches, .browserCaches, .logsAndReports, .installers, .duplicates:
            return .safe
        case .appLeftovers, .unusedApps, .oldDownloads, .mailAttachments, .projectArtifacts, .largeReviewItems:
            return .review
        }
    }

    var title: String {
        switch self {
        case .developerCaches: String(localized: "开发者缓存")
        case .appCaches: String(localized: "用户与应用缓存")
        case .browserCaches: String(localized: "浏览器缓存")
        case .logsAndReports: String(localized: "日志与诊断报告")
        case .installers: String(localized: "安装包")
        case .duplicates: String(localized: "重复项")
        case .appLeftovers: String(localized: "App 残留文件")
        case .unusedApps: String(localized: "未使用的 App")
        case .oldDownloads: String(localized: "旧下载项")
        case .mailAttachments: String(localized: "邮件附件")
        case .projectArtifacts: String(localized: "项目构建产物")
        case .largeReviewItems: String(localized: "大文件与镜像数据")
        }
    }

    var defaultSubtitle: String {
        switch self {
        case .developerCaches: String(localized: "npm、Homebrew 与构建缓存")
        case .appCaches: String(localized: "应用运行产生的可重建缓存")
        case .browserCaches: String(localized: "网页与 GPU 临时缓存")
        case .logsAndReports: String(localized: "应用日志与崩溃诊断记录")
        case .installers: String(localized: "对应的 App 已安装或可重新下载")
        case .duplicates: String(localized: "内容完全相同的重复文件副本")
        case .appLeftovers: String(localized: "来自你已删除的 App")
        case .unusedApps: String(localized: "数月未打开")
        case .oldDownloads: String(localized: "90 天未动过")
        case .mailAttachments: String(localized: "你打开过的附件的副本")
        case .projectArtifacts: String(localized: "长期未改动的依赖与构建目录")
        case .largeReviewItems: String(localized: "体积较大的归档、备份与模型数据")
        }
    }

    var symbolName: String {
        switch self {
        case .developerCaches: "chevron.left.forwardslash.chevron.right"
        case .appCaches: "tray.2"
        case .browserCaches: "globe"
        case .logsAndReports: "doc.text"
        case .installers: "shippingbox"
        case .duplicates: "doc.on.doc"
        case .appLeftovers: "puzzlepiece.extension"
        case .unusedApps: "square.grid.2x2"
        case .oldDownloads: "arrow.down.circle"
        case .mailAttachments: "envelope.open"
        case .projectArtifacts: "hammer"
        case .largeReviewItems: "externaldrive"
        }
    }

    var accent: CleanupCategoryAccent {
        switch self {
        case .developerCaches: .teal
        case .appCaches: .blue
        case .browserCaches: .cyan
        case .logsAndReports: .indigo
        case .installers: .blue
        case .duplicates: .pink
        case .appLeftovers: .gray
        case .unusedApps: .purple
        case .oldDownloads: .blue
        case .mailAttachments: .blue
        case .projectArtifacts: .orange
        case .largeReviewItems: .orange
        }
    }

    var sortOrder: Int {
        switch self {
        case .developerCaches: 0
        case .installers: 1
        case .duplicates: 2
        case .appCaches: 3
        case .browserCaches: 4
        case .logsAndReports: 5
        case .appLeftovers: 6
        case .unusedApps: 7
        case .oldDownloads: 8
        case .mailAttachments: 9
        case .projectArtifacts: 10
        case .largeReviewItems: 11
        }
    }

    static var safeCategories: [CleanupCategoryID] {
        allCases.filter { $0.tier == .safe }.sorted { $0.sortOrder < $1.sortOrder }
    }

    static var reviewCategories: [CleanupCategoryID] {
        allCases.filter { $0.tier == .review }.sorted { $0.sortOrder < $1.sortOrder }
    }
}

/// 单个可清理条目。
struct CleanupItem: Identifiable, Hashable, Sendable {
    let id: String
    let url: URL
    let name: String
    let detail: String
    let categoryID: CleanupCategoryID
    let sizeBytes: Int64
    let lastModifiedDate: Date?
    let lastUsedDate: Date?
    let isDirectory: Bool
    let groupTag: String?
    let usesGroupTagAsSafetyIdentifier: Bool
    let isInstalledApp: Bool
    let allowsApplicationBundleTrash: Bool
    let autoSelectWhenSafe: Bool
    let identitySnapshot: PathIdentitySnapshot?

    init(
        url: URL,
        name: String? = nil,
        detail: String,
        categoryID: CleanupCategoryID,
        sizeBytes: Int64,
        lastModifiedDate: Date? = nil,
        lastUsedDate: Date? = nil,
        isDirectory: Bool = false,
        groupTag: String? = nil,
        usesGroupTagAsSafetyIdentifier: Bool = true,
        isInstalledApp: Bool = false,
        allowsApplicationBundleTrash: Bool = false,
        autoSelectWhenSafe: Bool = true,
        identitySnapshot: PathIdentitySnapshot? = nil
    ) {
        let standardized = url.standardizedFileURL
        self.id = standardized.path
        self.url = standardized
        self.name = name ?? standardized.lastPathComponent
        self.detail = detail
        self.categoryID = categoryID
        self.sizeBytes = max(0, sizeBytes)
        self.lastModifiedDate = lastModifiedDate
        self.lastUsedDate = lastUsedDate
        self.isDirectory = isDirectory
        self.groupTag = groupTag
        self.usesGroupTagAsSafetyIdentifier = usesGroupTagAsSafetyIdentifier
        self.isInstalledApp = isInstalledApp
        self.allowsApplicationBundleTrash = allowsApplicationBundleTrash
        self.autoSelectWhenSafe = autoSelectWhenSafe
        self.identitySnapshot = identitySnapshot
    }
}

/// 因进程活跃、权限不足或受保护而被跳过的条目说明。
struct SkippedActiveItem: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    let reason: String
    let categoryID: CleanupCategoryID

    init(name: String, path: String, reason: String, categoryID: CleanupCategoryID) {
        self.id = "\(categoryID.rawValue)::\(path)"
        self.name = name
        self.path = path
        self.reason = reason
        self.categoryID = categoryID
    }
}

/// 单个清理分类的扫描汇总结果。
struct CleanupCategoryResult: Identifiable, Hashable, Sendable {
    var id: CleanupCategoryID { categoryID }
    let categoryID: CleanupCategoryID
    var items: [CleanupItem]
    var skippedItems: [SkippedActiveItem]
    var isPartial: Bool

    init(
        categoryID: CleanupCategoryID,
        items: [CleanupItem] = [],
        skippedItems: [SkippedActiveItem] = [],
        isPartial: Bool = false
    ) {
        self.categoryID = categoryID
        self.items = items
        self.skippedItems = skippedItems
        self.isPartial = isPartial
    }

    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.sizeBytes }
    }

    var isEmpty: Bool {
        items.isEmpty
    }

    /// 生成贴近卡片语义的动态副标题（例如「npm 和 Homebrew」「你已有文件的 12 个副本」）。
    var dynamicSubtitle: String {
        guard !items.isEmpty else { return categoryID.defaultSubtitle }

        switch categoryID {
        case .developerCaches, .browserCaches:
            let tags = topGroupTags(limit: 3)
            if tags.count == 1 {
                return tags[0]
            } else if tags.count == 2 {
                return ListFormatter.localizedString(byJoining: tags)
            } else if tags.count >= 3 {
                return String(localized: "\(tags[0])、\(tags[1]) 等")
            }
            return categoryID.defaultSubtitle

        case .duplicates:
            return String(localized: "你已有文件的 \(items.count) 个副本")

        case .installers:
            let installedCount = items.filter(\.isInstalledApp).count
            if installedCount == items.count {
                return String(localized: "对应的 App 已安装")
            } else if installedCount > 0 {
                return String(localized: "含 \(installedCount) 个已安装 App 的安装包")
            }
            return String(localized: "\(items.count) 个磁盘映像或安装包")

        case .appCaches:
            return String(localized: "\(items.count) 个可重建缓存位置")

        case .logsAndReports:
            return String(localized: "\(items.count) 个日志与诊断文件")

        case .appLeftovers:
            return String(localized: "来自 \(items.count) 个已卸载或停用的 App")

        case .unusedApps:
            return String(localized: "\(items.count) 个长期未打开的应用")

        case .oldDownloads:
            return String(localized: "90 天未动过的 \(items.count) 个项目")

        case .mailAttachments:
            return String(localized: "\(items.count) 处已打开的附件副本")

        case .projectArtifacts:
            let tags = topGroupTags(limit: 2)
            if !tags.isEmpty {
                let joinedTags = ListFormatter.localizedString(byJoining: tags)
                return String(localized: "\(joinedTags) 等 \(items.count) 处产物")
            }
            return String(localized: "\(items.count) 个长期未改动的构建目录")

        case .largeReviewItems:
            return String(localized: "\(items.count) 个大体积项目，建议确认后处理")
        }
    }

    private func topGroupTags(limit: Int) -> [String] {
        var totalsByTag: [String: Int64] = [:]
        for item in items {
            guard let tag = item.groupTag, !tag.isEmpty else { continue }
            totalsByTag[tag, default: 0] += item.sizeBytes
        }
        return totalsByTag
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(limit)
            .map(\.key)
    }
}

/// 磁盘占用分段类别。
enum StorageSegmentKind: String, CaseIterable, Identifiable, Sendable {
    case userFiles
    case apps
    case macOSSystem
    case snapshotsAndSystemData
    case trash
    case available

    var id: String { rawValue }

    var title: String {
        switch self {
        case .userFiles: String(localized: "你的文件")
        case .apps: String(localized: "App")
        case .macOSSystem: String(localized: "macOS 与系统文件")
        case .snapshotsAndSystemData: String(localized: "快照与系统数据")
        case .trash: String(localized: "废纸篓中")
        case .available: String(localized: "可用")
        }
    }
}

/// 磁盘占用分布单项。
struct StorageSegment: Identifiable, Hashable, Sendable {
    var id: StorageSegmentKind { kind }
    let kind: StorageSegmentKind
    let bytes: Int64
    let isApproximate: Bool

    init(kind: StorageSegmentKind, bytes: Int64, isApproximate: Bool = false) {
        self.kind = kind
        self.bytes = max(0, bytes)
        self.isApproximate = isApproximate
    }
}

/// 主卷磁盘空间概览。
struct DiskStorageOverview: Equatable, Sendable {
    let volumeName: String
    let totalBytes: Int64
    let availableBytes: Int64
    let usedBytes: Int64
    let purgeableBytes: Int64
    let trashBytes: Int64
    let trashIsApproximate: Bool
    let hasFullDiskAccess: Bool
    let segments: [StorageSegment]

    static let empty = DiskStorageOverview(
        volumeName: "Macintosh HD",
        totalBytes: 0,
        availableBytes: 0,
        usedBytes: 0,
        purgeableBytes: 0,
        trashBytes: 0,
        trashIsApproximate: false,
        hasFullDiskAccess: true,
        segments: []
    )
}

/// 扫描实时进度快照。
struct CleanupScanProgress: Equatable, Sendable {
    let completedLocations: Int
    let totalLocations: Int
    let currentLocationTitle: String
    let elapsedSeconds: TimeInterval
    let wasCancelled: Bool

    init(
        completedLocations: Int,
        totalLocations: Int,
        currentLocationTitle: String,
        elapsedSeconds: TimeInterval,
        wasCancelled: Bool = false
    ) {
        self.completedLocations = completedLocations
        self.totalLocations = totalLocations
        self.currentLocationTitle = currentLocationTitle
        self.elapsedSeconds = elapsedSeconds
        self.wasCancelled = wasCancelled
    }

    var fractionCompleted: Double {
        guard totalLocations > 0 else { return 0 }
        return min(1, max(0, Double(completedLocations) / Double(totalLocations)))
    }
}

/// 成功移入废纸篓的单条记录（供撤销恢复）。
struct TrashedItemRecord: Equatable, Sendable {
    let item: CleanupItem
    let originalURL: URL
    let trashedURL: URL
}

/// 一次清理执行的汇总报告。
struct CleanupExecutionReport: Equatable, Sendable {
    let trashedRecords: [TrashedItemRecord]
    let skippedReasons: [String]
    let failures: [String]

    var freedBytes: Int64 {
        trashedRecords.reduce(0) { $0 + $1.item.sizeBytes }
    }
}

/// 清理结果反馈提示。
struct CleanupFeedbackNotice: Identifiable, Equatable, Sendable {
    let id: UUID
    let message: String
    let freedBytes: Int64
    let canUndo: Bool
    let isError: Bool
    let undoToken: UUID?

    init(
        id: UUID = UUID(),
        message: String,
        freedBytes: Int64 = 0,
        canUndo: Bool = false,
        isError: Bool = false,
        undoToken: UUID? = nil
    ) {
        self.id = id
        self.message = message
        self.freedBytes = freedBytes
        self.canUndo = canUndo
        self.isError = isError
        self.undoToken = undoToken
    }
}
