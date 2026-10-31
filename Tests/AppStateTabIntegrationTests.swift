import Foundation

@main
struct AppStateTabIntegrationTests {
    @MainActor
    static func main() {
        let app = AppState.shared
        let initialBrowser = app.browser
        let preview = app.preview

        // 验证初始状态有 tabManager
        assert(app.tabManager.tabs.count >= 1, "Should have initial tab")

        // 新建并切换到第二个 Tab
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        app.createNewTab(url: docs)

        // 验证 browser 已经自动代理指向新 Tab 的模型
        assert(app.browser !== initialBrowser, "app.browser should now point to new tab's browser")
        assert(app.tabManager.tabs.count == 2, "Tab count should be 2")

        // 验证切标签时预览已关闭
        assert(preview.isOpen == false, "Preview should be closed when tab switches")

        // 关闭新标签，应自动回退到之前的标签
        app.closeCurrentTab()
        assert(app.browser === initialBrowser, "app.browser should revert to initial browser")
        assert(app.tabManager.tabs.count == 1, "Tab count should drop back to 1")

        print("AppStateTabIntegrationTests passed")
    }
}
