import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var app
    @State private var sidebarSelection: String?

    var body: some View {
        @Bindable var app = app

        NavigationSplitView {
            SidebarView(selection: $sidebarSelection) { url in
                app.browser.navigate(to: url)
            }
            .navigationSplitViewColumnWidth(min: 185, ideal: 214, max: 290)
        } detail: {
            DetailView()
        }
        .focusedSceneValue(\.browserActions, commandActions)
        .sheet(item: $app.renamingContext) { context in
            RenameSheet(entry: context.entry) { newName in
                try app.actions.rename(context.entry, to: newName, in: context.targetBrowser)
            }
        }
        .sheet(item: $app.batchRenamingContext) { context in
            BatchRenameSheet(entries: context.entries) { rule in
                try app.actions.renameBatch(context.entries, using: rule, in: context.targetBrowser)
            }
        }
        .onKeyPress(KeyEquivalent("w"), phases: .down) { press in
            guard press.modifiers == .command else { return .ignored }
            if app.tabManager.canCloseActiveTab {
                app.closeCurrentTab()
            }
            return .handled
        }
        .onKeyPress(KeyEquivalent("d"), phases: .down) { press in
            guard press.modifiers == [.command, .option] else { return .ignored }
            app.tabManager.activeTab.toggleDualPane()
            return .handled
        }
        .alert("操作未完成", isPresented: errorPresented) {
            Button("好", role: .cancel) { app.errorMessage = nil }
        } message: {
            Text(app.errorMessage ?? "")
        }
        .onAppear {
            syncSidebarSelection()
            syncPreviewSelection()
        }
        .onChange(of: watchedDirectories, initial: true) { _, directories in
            app.updateWatchedDirectories(directories)
        }
        .onDisappear {
            app.stopWatchingDirectories()
        }
        .onChange(of: app.browser.rootURL) { _, _ in
            syncSidebarSelection()
            saveLastLocation()
        }
        .onChange(of: app.browser.activeSelection?.url) { _, _ in
            syncPreviewSelection()
        }
        .onChange(of: app.tabManager.activeTabID) { _, _ in
            syncSidebarSelection()
            syncPreviewSelection()
            saveLastLocation()
        }
    }

    /// 当前窗口所有标签页、双栏两侧正在显示的目录，以及列表里展开的子目录，交给 FSEvents 监听。
    private var watchedDirectories: Set<String> {
        var paths: Set<String> = []
        for tab in app.tabManager.tabs {
            for browser in [tab.leftBrowser, tab.rightBrowser] {
                for column in browser.columns {
                    paths.insert(column.url.path)
                }
                for directory in browser.expandedDirectories {
                    paths.insert(directory.path)
                }
            }
        }
        return paths
    }

    // MARK: - Menu actions

    private var commandActions: BrowserCommandActions {
        let browser = app.browser
        let actions = app.actions
        let selection = browser.activeSelection
        let directory = browser.activeDirectory ?? FileManager.default.homeDirectoryForCurrentUser

        var result = BrowserCommandActions()
        result.hasSelection = selection != nil
        result.canGoBack = browser.canGoBack
        result.canGoForward = browser.canGoForward
        result.canCloseTab = app.tabManager.canCloseActiveTab
        result.canUndo = app.undoHistory.canUndo
        result.currentViewMode = browser.viewMode
        result.currentSortKey = browser.sortDescriptor.key
        result.currentSortAscending = browser.sortDescriptor.ascending
        result.isDualPane = app.tabManager.activeTab.isDualPane

        result.setViewMode = { mode in
            // 双栏下半屏宽的分栏视图退化成单列，直接忽略。
            guard mode != .columns || !app.tabManager.activeTab.isDualPane else { return }
            app.browser.setViewMode(mode)
        }
        result.setSortKey = { app.browser.setSortKey($0) }
        result.toggleSortDirection = { app.browser.toggleSortDirection() }

        result.copySelection = { app.copySelection(from: browser) }
        result.pasteSelection = { app.pasteIntoCurrentDirectory() }
        result.undoLastAction = { app.actions.undoLastAction() }

        result.newTab = { app.createNewTab() }
        result.closeTab = { app.closeCurrentTab() }
        result.selectTabByIndex = { index in app.tabManager.selectTab(at: index) }
        result.selectNextTab = { app.tabManager.selectNextTab() }
        result.selectPreviousTab = { app.tabManager.selectPreviousTab() }

        result.openSelection = { if let selection { actions.open(selection) } }
        result.previewSelection = { if let selection { actions.preview(selection) } }
        result.revealSelection = { if let selection { actions.revealInFinder(selection) } }
        result.showInfo = { if let selection { actions.showInfo(selection) } }
        result.beginRename = { if let selection { app.beginRenaming(selection, in: browser) } }
        result.duplicateSelection = { if let selection { actions.duplicate(selection, in: browser) } }
        result.moveSelectionToTrash = { if let selection { actions.moveToTrash(selection, in: browser) } }
        result.copySelectionPath = { if let selection { actions.copyPath(selection) } }
        result.openInTerminal = { if let selection { actions.openInTerminal(selection) } }
        result.newFolder = { actions.createFolder(in: directory) }
        result.refresh = { browser.reloadAll() }
        result.search = { SearchWindowManager.shared.show(for: app) }
        result.goBack = { browser.goBack() }
        result.goForward = { browser.goForward() }
        result.goUp = { browser.focusPreviousColumn() }
        result.toggleHiddenFiles = { app.settings.showHiddenFiles.toggle() }
        result.toggleDualPane = { app.tabManager.activeTab.toggleDualPane() }
        return result
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { app.errorMessage != nil },
            set: { if !$0 { app.errorMessage = nil } }
        )
    }

    // MARK: - Sync

    private func syncSidebarSelection() {
        guard let root = app.browser.rootURL?.standardizedFileURL else { return }

        if let location = SidebarLocation.commonLocations().first(where: {
            $0.url.standardizedFileURL == root
        }) {
            sidebarSelection = location.id
            return
        }
        if let volume = app.locations.volumes.first(where: { $0.url.standardizedFileURL == root }) {
            sidebarSelection = volume.id
            return
        }
        if let cloud = app.locations.cloudLocations.first(where: { $0.url.standardizedFileURL == root }) {
            sidebarSelection = cloud.id
            return
        }
        sidebarSelection = nil
    }

    private func syncPreviewSelection() {
        app.preview.selectionChanged(app.browser.activeSelection)
    }

    private func saveLastLocation() {
        guard let root = app.browser.rootURL else { return }
        app.settings.lastFolderPath = root.path
    }
}
