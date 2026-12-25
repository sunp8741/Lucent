import SwiftUI

struct DetailView: View {
    @Environment(AppState.self) private var app
    @State private var showTransfers = false

    private var directory: URL {
        app.browser.activeDirectory
            ?? app.browser.rootURL
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private var isReleaseSpaceActive: Bool {
        app.activeSpecialView == .releaseSpace
    }

    private var windowTitle: String {
        if isReleaseSpaceActive {
            if let categoryID = app.releaseSpace.activeCategoryID {
                return String(localized: "智能清理 · \(categoryID.title)")
            }
            return String(localized: "智能清理")
        }
        let root = app.browser.rootURL ?? directory
        return FileManager.default.displayName(atPath: root.path)
    }

    private var isDualPane: Bool {
        app.tabManager.activeTab.isDualPane
    }

    var body: some View {
        HStack(spacing: 0) {
            if isReleaseSpaceActive {
                ReleaseSpaceView(session: app.releaseSpace)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    TabBarView()

                    ZStack(alignment: .bottom) {
                        if isDualPane {
                            DualPaneBrowserView(tab: app.tabManager.activeTab)
                        } else {
                            DirectoryContentView(browser: app.tabManager.activeTab.leftBrowser)
                        }
                        QuickActionBar()
                            .animation(.snappy(duration: 0.2), value: app.browser.activeSelectionEntries.count)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    bottomBars
                }

                if app.settings.showInspector {
                    Divider()
                    InspectorPanelView(isCompactWidth: isDualPane)
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .animation(.snappy(duration: 0.18), value: app.settings.showInspector)
        .toolbar { toolbarContent }
        .navigationTitle(windowTitle)
    }

    @ViewBuilder
    private var bottomBars: some View {
        let showPath = app.settings.showPathBar && !isDualPane
        let showStatus = app.settings.showStatusBar

        if showPath || showStatus {
            VStack(spacing: 0) {
                if showPath {
                    Divider()
                    PathBar(url: directory, editRequestToken: app.pathBarEditRequestToken) { url in
                        app.navigateToFolder(url)
                    }
                }
                if showStatus {
                    Divider()
                    StatusBarView()
                }
            }
        }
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
        if isReleaseSpaceActive {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    if app.releaseSpace.activeCategoryID != nil {
                        app.releaseSpace.closeCategory()
                    } else {
                        app.closeSpecialView()
                    }
                } label: {
                    Image(systemName: "chevron.left")
                }
                .help(app.releaseSpace.activeCategoryID != nil ? String(localized: "返回智能清理") : String(localized: "返回文件浏览"))
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    SearchWindowManager.shared.show(for: app)
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .help("搜索 (⌘F)")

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

                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .help("设置 (⌘,)")
            }
        } else {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    app.browser.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!app.browser.canGoBack)
                .help("后退 (⌘[)")

                Button {
                    app.browser.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!app.browser.canGoForward)
                .help("前进 (⌘])")
            }

            // 视图切换独立成组，简洁清晰。
            ToolbarItemGroup(placement: .primaryAction) {
                ViewModeMenu()
            }

            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    app.tabManager.activeTab.toggleDualPane()
                } label: {
                    Image(systemName: isDualPane ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                }
                .help(isDualPane ? String(localized: "关闭双栏模式 (⌥⌘D)") : String(localized: "开启双栏模式 (⌥⌘D)"))

                Button {
                    SearchWindowManager.shared.show(for: app)
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .help("搜索 (⌘F)")

                if app.clipboard.hasCopiedFiles {
                    Button {
                        app.pasteIntoCurrentDirectory()
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .help("粘贴到当前目录 (⌘V)")
                }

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
                Button {
                    app.toggleInspector()
                } label: {
                    Image(systemName: app.settings.showInspector ? "info.circle.fill" : "info.circle")
                }
                .help(app.settings.showInspector ? String(localized: "隐藏检查器 (⌘I)") : String(localized: "显示检查器 (⌘I)"))

                MoreActionsMenu()

                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .help("设置 (⌘,)")
            }
        }
    }
}
