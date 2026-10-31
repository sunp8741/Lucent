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

    init(initialURL: URL) {
        let firstTab = TabItem(url: initialURL)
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
    func newTab(url: URL, selectImmediately: Bool = true) -> TabItem {
        let newTab = TabItem(url: url)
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
}
