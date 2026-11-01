import SwiftUI

/// 按当前视图模式分发到具体的浏览视图。
struct DirectoryContentView: View {
    let browser: BrowserModel
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil

    var body: some View {
        switch browser.viewMode {
        case .list:
            FileListView(browser: browser, tab: tab, pane: pane)
        case .icons:
            IconGridView(browser: browser, tab: tab, pane: pane)
        case .columns:
            ColumnBrowserView(browser: browser)
        case .gallery:
            GalleryView(browser: browser, tab: tab, pane: pane)
        }
    }
}
