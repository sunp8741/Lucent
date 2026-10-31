import Foundation

@main
struct TabManagerTests {
    @MainActor
    static func main() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let manager = TabManager(initialURL: home)

        // 1. 初始状态
        assert(manager.tabs.count == 1, "Should have 1 tab initially")
        assert(manager.canCloseActiveTab == false, "Single tab cannot be closed")
        let firstTabID = manager.activeTabID

        // 2. 末位保护：关闭唯一标签应被拦截
        manager.closeTab(id: firstTabID)
        assert(manager.tabs.count == 1, "Last tab must not be removed")
        assert(manager.activeTabID == firstTabID, "Active tab must stay first tab")

        // 3. 新建标签并激活
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let secondTab = manager.newTab(url: docs)
        assert(manager.tabs.count == 2, "Tabs count should be 2")
        assert(manager.activeTabID == secondTab.id, "Second tab should be active")
        assert(manager.canCloseActiveTab == true, "Now active tab can be closed")

        // 4. 快捷键切换：选择上一标签
        manager.selectPreviousTab()
        assert(manager.activeTabID == firstTabID, "Should cycle to first tab")

        // 5. 循环切换：再选上一标签应循环到最后一个
        manager.selectPreviousTab()
        assert(manager.activeTabID == secondTab.id, "Should cycle back to second tab")

        // 6. 按索引切换
        manager.selectTab(at: 0)
        assert(manager.activeTabID == firstTabID, "Index 0 should select first tab")

        // 7. 关闭当前活动标签，激活项应无缝顺延到剩余标签
        manager.closeTab(id: firstTabID)
        assert(manager.tabs.count == 1, "Tabs count should drop to 1")
        assert(manager.activeTabID == secondTab.id, "Active tab should switch to remaining tab")
        assert(manager.canCloseActiveTab == false, "Cannot close the only remaining tab")

        print("TabManagerTests passed")
    }
}
