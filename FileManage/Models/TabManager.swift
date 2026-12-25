import Foundation
import Observation

@MainActor
@Observable
final class TabManager {

    private(set) var tabs: [TabItem] = []
    var activeTabID: UUID {
        didSet {
            if oldValue != activeTabID, let current = tabs.first(where: { $0.id == activeTabID }) {
                onActiveTabChanged?(current)
            }
        }
    }

    /// 当活动标签发生变化时的回调通知（用于清理预览等全局状态）。
    @ObservationIgnored var onActiveTabChanged: ((TabItem) -> Void)?
    @ObservationIgnored private let settings: AppSettings

    init(initialURL: URL, settings: AppSettings? = nil) {
        let resolvedSettings = settings ?? .shared
        self.settings = resolvedSettings
        let firstTab = TabItem(url: initialURL, settings: resolvedSettings)
        self.tabs = [firstTab]
        self.activeTabID = firstTab.id
    }

    var activeTab: TabItem {
        tabs.first(where: { $0.id == activeTabID }) ?? tabs[0]
    }

    var canCloseActiveTab: Bool {
        tabs.count > 1
    }

    @discardableResult
    func newTab(url: URL, selectImmediately: Bool = true, recordVisit: Bool = false) -> TabItem {
        let newTab = TabItem(url: url, settings: settings, recordVisit: recordVisit)
        tabs.append(newTab)
        if selectImmediately {
            activeTabID = newTab.id
        }
        return newTab
    }

    func closeTab(id: UUID) {
        // 末位保护：仅剩一个标签时拒绝关闭
        guard tabs.count > 1 else { return }

        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }

        let wasActive = (activeTabID == id)
        tabs.remove(at: index)

        if wasActive {
            // 优先激活右侧邻近项；若已是最后一个，则激活新的末尾项
            let newIndex = min(index, tabs.count - 1)
            activeTabID = tabs[newIndex].id
        }
    }

    func selectTab(id: UUID) {
        if tabs.contains(where: { $0.id == id }) {
            activeTabID = id
        }
    }

    func selectTab(at index: Int) {
        guard index >= 0, index < tabs.count else { return }
        activeTabID = tabs[index].id
    }

    func selectNextTab() {
        guard tabs.count > 1, let currentIndex = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        let nextIndex = (currentIndex + 1) % tabs.count
        activeTabID = tabs[nextIndex].id
    }

    func selectPreviousTab() {
        guard tabs.count > 1, let currentIndex = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        let prevIndex = (currentIndex - 1 + tabs.count) % tabs.count
        activeTabID = tabs[prevIndex].id
    }

    // MARK: - Workspaces

    /// 为当前所有标签页与双栏状态生成可持久化快照。
    func makeWorkspaceSnapshot(name: String, id: UUID = UUID()) -> WorkspacePreset {
        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let snapshots: [WorkspaceTabSnapshot] = tabs.map { tab in
            let leftURL = tab.leftBrowser.activeDirectory ?? tab.leftBrowser.rootURL
            let rightURL = tab.rightBrowser.activeDirectory ?? tab.rightBrowser.rootURL
            return WorkspaceTabSnapshot(
                leftPath: leftURL?.standardizedFileURL.path ?? homePath,
                leftViewMode: tab.leftBrowser.viewMode,
                leftSort: tab.leftBrowser.sortDescriptor,
                isDualPane: tab.isDualPane,
                splitRatio: Double(tab.splitRatio),
                activePane: tab.activePane,
                rightPath: tab.isDualPane ? rightURL?.standardizedFileURL.path : nil,
                rightViewMode: tab.isDualPane ? tab.rightBrowser.viewMode : nil,
                rightSort: tab.isDualPane ? tab.rightBrowser.sortDescriptor : nil
            )
        }
        let activeIndex = tabs.firstIndex(where: { $0.id == activeTabID }) ?? 0
        return WorkspacePreset(
            id: id,
            name: name,
            tabs: snapshots,
            activeTabIndex: activeIndex
        )
    }

    /// 恢复工作区预设：自动重建全部标签页与双栏布局，不存在的目录安全回退至主目录。
    func applyWorkspace(_ preset: WorkspacePreset) {
        guard !preset.tabs.isEmpty else { return }
        let fm = FileManager.default
        let fallback = fm.homeDirectoryForCurrentUser

        func resolveDir(_ path: String?) -> URL {
            guard let path, !path.isEmpty else { return fallback }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            }
            return fallback
        }

        var restored: [TabItem] = []
        for snap in preset.tabs {
            let leftURL = resolveDir(snap.leftPath)
            let tab = TabItem(url: leftURL, settings: settings, recordVisit: false)
            tab.leftBrowser.setSortKey(snap.leftSort.key)
            tab.leftBrowser.setSortAscending(snap.leftSort.ascending)
            if snap.isDualPane {
                tab.splitRatio = CGFloat(min(max(0.2, snap.splitRatio), 0.8))
                tab.isDualPane = true
                let leftMode: ViewMode = snap.leftViewMode == .columns ? .list : snap.leftViewMode
                tab.leftBrowser.setViewMode(leftMode)
                let rightURL = resolveDir(snap.rightPath)
                tab.rightBrowser.navigate(to: rightURL, recordVisit: false)
                if let rSort = snap.rightSort {
                    tab.rightBrowser.setSortKey(rSort.key)
                    tab.rightBrowser.setSortAscending(rSort.ascending)
                }
                if let rMode = snap.rightViewMode {
                    tab.rightBrowser.setViewMode(rMode == .columns ? .list : rMode)
                }
                tab.activePane = snap.activePane
            } else {
                tab.leftBrowser.setViewMode(snap.leftViewMode)
            }
            restored.append(tab)
        }

        tabs = restored
        let safeIndex = min(max(0, preset.activeTabIndex), restored.count - 1)
        activeTabID = restored[safeIndex].id
    }
}
