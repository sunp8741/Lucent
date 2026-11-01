import SwiftUI

/// 工具栏上的视图切换按钮：显示当前视图，点击展开四种视图。
struct ViewModeMenu: View {
    @Environment(AppState.self) private var app

    private var tab: TabItem { app.tabManager.activeTab }
    private var browser: BrowserModel { app.browser }

    var body: some View {
        Menu {
            ForEach(availableViewModes(isDualPane: tab.isDualPane), id: \.self) { mode in
                Button {
                    browser.setViewMode(mode)
                } label: {
                    Label(mode.title, systemImage: mode.symbolName)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: browser.viewMode.symbolName)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换视图")
    }
}
