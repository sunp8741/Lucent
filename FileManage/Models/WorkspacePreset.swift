import Foundation

/// 单个标签页的完整布局快照（含左右栏路径、双栏状态、分割比例、视图与排序）。
struct WorkspaceTabSnapshot: Codable, Hashable, Sendable {
    var leftPath: String
    var leftViewMode: ViewMode
    var leftSort: FileSortDescriptor
    var isDualPane: Bool
    var splitRatio: Double
    var activePane: TabItem.Pane
    var rightPath: String?
    var rightViewMode: ViewMode?
    var rightSort: FileSortDescriptor?
}

/// 可保存与一键恢复的工作区预设（例如「开发」「摄影」「日常整理」）。
struct WorkspacePreset: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var tabs: [WorkspaceTabSnapshot]
    var activeTabIndex: Int
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        tabs: [WorkspaceTabSnapshot],
        activeTabIndex: Int,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.tabs = tabs
        self.activeTabIndex = activeTabIndex
        self.updatedAt = updatedAt
    }

    var summaryText: String {
        let dualCount = tabs.filter(\.isDualPane).count
        if dualCount > 0 {
            return String(localized: "\(tabs.count) 个标签页 · \(dualCount) 个双栏")
        }
        return String(localized: "\(tabs.count) 个标签页")
    }
}
