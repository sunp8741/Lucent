import SwiftUI

struct DetailView: View {
    @Environment(AppState.self) private var app
    @State private var showTransfers = false

    private var directory: URL {
        app.browser.activeDirectory
            ?? app.browser.rootURL
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private var windowTitle: String {
        let root = app.browser.rootURL ?? directory
        return FileManager.default.displayName(atPath: root.path)
    }

    var body: some View {
        VStack(spacing: 0) {
            TabBarView()

            ZStack(alignment: .bottom) {
                if app.tabManager.activeTab.isDualPane {
                    DualPaneBrowserView(tab: app.tabManager.activeTab)
                } else {
                    DirectoryContentView(browser: app.tabManager.activeTab.leftBrowser)
                }
                QuickActionBar()
                    .animation(.snappy(duration: 0.2), value: app.browser.activeSelection?.url)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                PathBar(url: directory, editRequestToken: app.pathBarEditRequestToken) { url in
                    app.navigateToFolder(url)
                }
                Divider()
                StatusBarView()
            }
        }
        .toolbar { toolbarContent }
        .navigationTitle(windowTitle)
    }

    @ViewBuilder
    private var transferProgressIcon: some View {
        let manager = app.transferManager
        if manager.hasActiveTasks {
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.28), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: max(0.05, manager.aggregateProgress))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 15, height: 15)
        } else {
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                app.browser.goBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!app.browser.canGoBack)
            .help("后退")

            Button {
                app.browser.goForward()
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!app.browser.canGoForward)
            .help("前进")
        }

        // 视图切换单独成组，避免和普通操作图标挤在一起。
        ToolbarItemGroup(placement: .primaryAction) {
            ViewModeMenu()
        }

        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                SearchWindowManager.shared.show(for: app)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .help("搜索 (⌘F)")

            // 剪贴板中有文件时才出现，点击把文件粘贴到当前目录。
            if app.clipboard.hasCopiedFiles {
                Button {
                    app.pasteIntoCurrentDirectory()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                }
                .help("粘贴到当前目录 (⌘V)")
            }

            Button {
                app.tabManager.activeTab.toggleDualPane()
            } label: {
                Image(systemName: app.tabManager.activeTab.isDualPane ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
            }
            .help(app.tabManager.activeTab.isDualPane ? "关闭双栏模式 (⌥⌘D)" : "开启双栏模式 (⌥⌘D)")

            Button {
                if let selection = app.browser.activeSelection {
                    app.actions.preview(selection)
                }
            } label: {
                Image(systemName: "eye")
            }
            .disabled(app.browser.activeSelection == nil)
            .help("快速查看（空格）")

            Button {
                app.browser.reloadAll()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("刷新")

            if app.transferManager.hasTasks {
                Button {
                    showTransfers.toggle()
                } label: {
                    transferProgressIcon
                }
                .help("查看文件传输进度")
                .popover(isPresented: $showTransfers, arrowEdge: .bottom) {
                    TransferProgressPopover(transferManager: app.transferManager)
                }
            }
        }

        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            MoreActionsMenu()

            SettingsLink {
                Image(systemName: "gearshape")
            }
            .help("设置")
        }
    }
}
