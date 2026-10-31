import Foundation

@main
struct E2EVerificationScript {
    @MainActor
    static func main() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let manager = TabManager(initialURL: home)

        // 1. 初始单标签
        assert(manager.tabs.count == 1, "Initial tab count must be 1")
        assert(manager.canCloseActiveTab == false, "Single tab cannot be closed")

        // 2. 连续新建 3 个标签
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        let tempDir = FileManager.default.temporaryDirectory

        let tab2 = manager.newTab(url: docs)
        let tab3 = manager.newTab(url: downloads)
        let tab4 = manager.newTab(url: tempDir)
        assert(manager.tabs.count == 4, "Total tabs should be 4")
        assert(manager.activeTabID == tab4.id, "Last created tab should be active")
        assert(manager.canCloseActiveTab == true, "Can close active tab when tabs > 1")

        // 3. 状态物理隔离：Tab 1 和 Tab 4 各自浏览不同路径
        assert(manager.tabs[0].browser.rootURL == home.standardizedFileURL)
        assert(manager.tabs[3].browser.rootURL == tempDir.standardizedFileURL)

        // 4. ⌘1 直达首个标签
        manager.selectTab(at: 0)
        assert(manager.activeTabID == manager.tabs[0].id, "Index 0 must select first tab")

        // 5. ⌘Shift] 顺向切换
        manager.selectNextTab()
        assert(manager.activeTabID == tab2.id, "selectNextTab should advance to tab 2")

        // 6. ⌘Shift[ 逆向切换
        manager.selectPreviousTab()
        assert(manager.activeTabID == manager.tabs[0].id, "selectPreviousTab should revert to tab 1")

        // 7. 关闭 3 个标签
        manager.closeTab(id: tab4.id)
        manager.closeTab(id: tab3.id)
        manager.closeTab(id: tab2.id)
        assert(manager.tabs.count == 1, "Only 1 tab should remain")

        // 8. 末位保护：尝试关闭仅剩的标签
        manager.closeTab(id: manager.tabs[0].id)
        assert(manager.tabs.count == 1, "Last tab must survive close attempt")
        assert(manager.canCloseActiveTab == false, "canCloseActiveTab must be false")

        // 9. 验证重命名上下文正确绑定发起方的目标 BrowserModel
        let app = AppState.shared
        let dummyEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/file_test_rename.txt"), name: "file_test_rename.txt", isDirectory: false, isPackage: false, isHidden: false)
        let activeBrowser = app.browser
        app.beginRenaming(dummyEntry)
        assert(app.renamingContext?.targetBrowser === activeBrowser, "Renaming context must bind the initiator's browser")

        // 10. 验证活动列记忆：切到新标签后切回，目标 activeColumnID 保持不变
        let colID = UUID()
        activeBrowser.activeColumnID = colID
        _ = app.tabManager.newTab(url: docs)
        assert(app.browser !== activeBrowser)
        app.tabManager.selectTab(id: app.tabManager.tabs[0].id)
        assert(app.browser.activeColumnID == colID, "Browser activeColumnID should be preserved across tab switches")

        print("All E2E Integration Checks Passed!")
    }
}
