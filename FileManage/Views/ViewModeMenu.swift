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
            Image(systemName: browser.viewMode.symbolName)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 18, height: 18)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 14)
        .help("切换视图")
    }
}
