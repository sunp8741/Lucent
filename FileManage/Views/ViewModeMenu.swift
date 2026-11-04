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
            HStack(spacing: 4) {
                Image(systemName: browser.viewMode.symbolName)
                    .font(.system(size: 14, weight: .regular))
                    .frame(width: 18, height: 18)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换视图")
    }
}
