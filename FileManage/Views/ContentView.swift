import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var app
    @State private var sidebarSelection: String?

    var body: some View {
        @Bindable var app = app

        NavigationSplitView {
            SidebarView(
                selection: $sidebarSelection,
                onOpen: { url in
                    guard !app.isEjectingVolume(url) else { return }
                    app.closeSpecialView()
                    app.browser.navigate(to: url)
                },
                releaseSpaceBytes: app.releaseSpace.totalReclaimableBytes,
                isReleaseSpaceScanning: app.releaseSpace.isScanning,
                onOpenSpecialView: { view in
                    app.openSpecialView(view)
                },
                onEjectVolume: { volume in
                    app.ejectVolume(volume)
                },
                onEmptyTrash: {
                    app.requestEmptyTrash()
                },
                onApplyWorkspace: { preset in
                    app.applyWorkspace(preset)
                },
                onSaveWorkspace: {
                    app.presentSaveWorkspace()
                },
                onUpdateWorkspace: { preset in
                    app.updateWorkspace(preset)
                },
                onSelectTag: { tagName in
                    SearchWindowManager.shared.show(for: app, tagFilter: tagName)
                }
            )
            .navigationSplitViewColumnWidth(min: 185, ideal: 214, max: 290)
        } detail: {
            DetailView()
        }
        .focusedSceneValue(\.browserActions, app.isOnboardingPresented ? nil : commandActions)
        .background(
            CommandPaletteWindowMonitor(app: app)
                .frame(width: 0, height: 0)
        )
        .overlay {
            CommandPaletteOverlay()
        }
        .overlay {
            OnboardingOverlay()
        }
        .sheet(item: $app.batchRenamingContext) { context in
            BatchRenameSheet(entries: context.entries) { rule in
                try app.actions.renameBatch(context.entries, using: rule, in: context.targetBrowser)
            }
        }
        .sheet(item: conflictBinding) { pending in
            FileConflictSheet(conflict: pending.info) { decision in
                app.transferManager.conflictResolver.respond(decision, for: pending.id)
            }
            .id(pending.id)
        }
        .sheet(isPresented: $app.isGoToFolderPresented) {
            GoToFolderSheet(
                currentDirectory: app.browser.activeDirectory
                    ?? app.browser.rootURL
                    ?? FileManager.default.homeDirectoryForCurrentUser,
                recentPaths: app.settings.recentPaths
            ) { url in
                app.navigateToFolder(url)
            }
        }
        .sheet(
            isPresented: $app.isConnectToServerPresented,
            onDismiss: {
                app.flushPendingConnectNotice()
            }
        ) {
            ConnectToServerSheet(
                settings: app.settings,
                onDidConnect: { outcome in
                    app.handleConnectedServer(outcome)
                },
                onDismiss: {
                    app.isConnectToServerPresented = false
                }
            )
        }
        .sheet(isPresented: $app.isSaveWorkspacePresented) {
            SaveWorkspaceSheet(
                tabCount: app.tabManager.tabs.count,
                dualPaneCount: app.tabManager.tabs.filter(\.isDualPane).count
            ) { name in
                app.saveCurrentWorkspace(named: name)
            }
        }
        .sheet(item: $app.browsingArchiveEntry) { archiveEntry in
            ArchiveBrowserSheet(
                archiveURL: archiveEntry.url,
                onExtractAll: {
                    app.actions.extractArchive(archiveEntry, in: app.browser)
                },
                onPreviewFile: { extractedURL in
                    let previewEntry = FileEntry(
                        url: extractedURL,
                        name: extractedURL.lastPathComponent,
                        isDirectory: false,
                        isPackage: false,
                        isHidden: false
                    )
                    app.actions.preview(previewEntry)
                }
            )
        }
        .onKeyPress(KeyEquivalent("w"), phases: .down) { press in
            guard !hasActiveOverlay, press.modifiers == .command else { return .ignored }
            if app.activeSpecialView == .releaseSpace {
                if app.releaseSpace.activeCategoryID != nil {
                    app.releaseSpace.closeCategory()
                } else {
                    app.closeSpecialView()
                }
                return .handled
            }
            if app.tabManager.canCloseActiveTab {
                app.closeCurrentTab()
            }
            return .handled
        }
        .onKeyPress(KeyEquivalent("d"), phases: .down) { press in
            guard !hasActiveOverlay, press.modifiers == [.command, .option] else { return .ignored }
            app.tabManager.activeTab.toggleDualPane()
            return .handled
        }
        .onKeyPress(.tab, phases: .down) { press in
            guard app.tabManager.activeTab.isDualPane,
                  !hasActiveOverlay,
                  !(NSApp.keyWindow?.firstResponder is NSTextView),
                  press.modifiers.isEmpty || press.modifiers == .control
            else { return .ignored }
            let tab = app.tabManager.activeTab
            tab.activePane = (tab.activePane == .left) ? .right : .left
            tab.browser.requestFocusForActiveColumn()
            return .handled
        }
        .onKeyPress(.escape, phases: .down) { _ in
            guard !hasActiveOverlay,
                  !(NSApp.keyWindow?.firstResponder is NSTextView)
            else { return .ignored }
            if app.activeSpecialView == .releaseSpace {
                if app.releaseSpace.activeCategoryID != nil {
                    app.releaseSpace.closeCategory()
                    return .handled
                }
                return .ignored
            }
            return app.cancelCutIfNeeded() ? .handled : .ignored
        }
        .alert(
            permanentDeleteTitle,
            isPresented: permanentDeletePresented,
            presenting: app.pendingPermanentDelete
        ) { context in
            Button("取消", role: .cancel) {
                app.pendingPermanentDelete = nil
            }
            Button("立即删除", role: .destructive) {
                app.pendingPermanentDelete = nil
                app.actions.deletePermanently(context.entries, in: context.targetBrowser)
            }
        } message: { context in
            Text(permanentDeleteMessage(for: context.entries))
        }
        .alert("确定要清倒废纸篓吗？", isPresented: $app.pendingEmptyTrash) {
            Button("取消", role: .cancel) {}
            Button("清倒废纸篓", role: .destructive) {
                app.confirmEmptyTrash()
            }
        } message: {
            Text("废纸篓中的所有项目都将被永久删除。此操作不可撤销。")
        }
        .alert("操作未完成", isPresented: errorPresented) {
            Button("好", role: .cancel) { app.errorMessage = nil }
        } message: {
            Text(app.errorMessage ?? "")
        }
        .onAppear {
            syncSidebarSelection()
            syncPreviewSelection()
            let targetApp = app
            DispatchQueue.main.async { [weak targetApp] in
                targetApp?.presentOnboardingIfNeeded()
            }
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
        .onChange(of: app.settings.favoriteLocations) { _, _ in
            syncSidebarSelection()
        }
        .onChange(of: app.browser.activeSelection?.url) { _, _ in
            syncPreviewSelection()
        }
        .onChange(of: app.tabManager.activeTabID) { _, _ in
            syncSidebarSelection()
            syncPreviewSelection()
            saveLastLocation()
        }
        .onChange(of: app.activeSpecialView) { _, _ in
            syncSidebarSelection()
        }
    }

    private var hasActiveOverlay: Bool {
        app.isOnboardingPresented
            || app.isCommandPalettePresented
            || app.renamingContext != nil
            || app.batchRenamingContext != nil
            || app.isGoToFolderPresented
            || app.isConnectToServerPresented
            || app.isSaveWorkspacePresented
            || app.browsingArchiveEntry != nil
            || app.pendingPermanentDelete != nil
            || app.pendingEmptyTrash
            || app.transferManager.conflictResolver.currentConflict != nil
            || app.errorMessage != nil
    }

    private var conflictBinding: Binding<FileConflictResolver.PendingConflict?> {
        Binding(
            get: { app.transferManager.conflictResolver.currentConflict },
            set: { newValue in
                if newValue == nil, let current = app.transferManager.conflictResolver.currentConflict {
                    app.transferManager.conflictResolver.respond(
                        FileConflictDecision(resolution: .skip, applyToAll: false),
                        for: current.id
                    )
                }
            }
        )
    }

    private var permanentDeletePresented: Binding<Bool> {
        Binding(
            get: { app.pendingPermanentDelete != nil },
            set: { if !$0 { app.pendingPermanentDelete = nil } }
        )
    }

    private var permanentDeleteTitle: String {
        guard let entries = app.pendingPermanentDelete?.entries, let first = entries.first else {
            return String(localized: "确定要立即删除吗？")
        }
        if entries.count == 1 {
            return String(localized: "确定要立即删除“\(first.name)”吗？")
        }
        return String(localized: "确定要立即删除这 \(entries.count) 个项目吗？")
    }

    private func permanentDeleteMessage(for entries: [FileEntry]) -> String {
        guard let first = entries.first else { return String(localized: "此操作不可撤销。") }
        if entries.count == 1 {
            return String(localized: "“\(first.name)”将被永久删除。此操作不可撤销。")
        }
        return String(localized: "包括“\(first.name)”在内的 \(entries.count) 个项目将被永久删除。此操作不可撤销。")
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
        let isReleaseSpace = app.activeSpecialView == .releaseSpace
        let browser = app.browser
        let actions = app.actions
        let fm = FileManager.default

        if isReleaseSpace {
            var result = BrowserCommandActions()
            result.hasSelection = false
            result.canPaste = false
            result.canGoForward = false
            result.canGoBack = true
            result.canCloseTab = false
            result.isDualPane = false
            result.canUndo = app.undoHistory.canUndo

            result.goBack = {
                if app.releaseSpace.activeCategoryID != nil {
                    app.releaseSpace.closeCategory()
                } else {
                    app.closeSpecialView()
                }
            }
            result.selectAll = {
                if let categoryID = app.releaseSpace.activeCategoryID {
                    app.releaseSpace.selectAll(in: categoryID)
                }
            }
            result.refresh = { app.releaseSpace.rescan() }
            result.undoLastAction = { app.actions.undoLastAction() }
            result.search = { SearchWindowManager.shared.show(for: app) }
            result.toggleCommandPalette = { app.toggleCommandPalette() }
            result.showOnboarding = { app.presentOnboarding() }
            result.goToFolder = { app.presentGoToFolder() }
            result.connectToServer = { app.presentConnectToServer() }
            result.goHome = {
                app.navigateToFolder(fm.homeDirectoryForCurrentUser)
            }
            result.goDesktop = {
                if let url = fm.urls(for: .desktopDirectory, in: .userDomainMask).first {
                    app.navigateToFolder(url)
                }
            }
            result.goDocuments = {
                if let url = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                    app.navigateToFolder(url)
                }
            }
            result.goDownloads = {
                if let url = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                    app.navigateToFolder(url)
                }
            }
            result.goApplications = {
                app.navigateToFolder(URL(fileURLWithPath: "/Applications", isDirectory: true))
            }
            result.newTab = { app.createNewTab() }
            result.saveWorkspace = { app.presentSaveWorkspace() }
            return result
        }

        let selection = browser.activeSelection
        let selectedEntries = browser.activeSelectionEntries
        let directory = browser.activeDirectory ?? fm.homeDirectoryForCurrentUser

        var result = BrowserCommandActions()
        result.hasSelection = !selectedEntries.isEmpty
        result.canPaste = app.clipboard.hasCopiedFiles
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

        result.cutSelection = { app.cutSelection(from: browser) }
        result.copySelection = { app.copySelection(from: browser) }
        result.pasteSelection = {
            guard !hasActiveOverlay else { return }
            app.pasteIntoCurrentDirectory()
        }
        result.moveClipboardHere = { app.moveClipboardIntoCurrentDirectory() }
        result.selectAll = {
            let candidates: [FileEntry]
            if browser.viewMode == .list {
                candidates = browser.visibleEntries
            } else {
                candidates = browser.activeColumn?.entries ?? []
            }
            let visible = app.settings.showHiddenFiles
                ? candidates
                : candidates.filter { !$0.isHidden }
            browser.selectAll(entries: visible, in: browser.activeColumn?.id)
        }
        result.undoLastAction = { app.actions.undoLastAction() }

        result.newTab = { app.createNewTab() }
        result.closeTab = { app.closeCurrentTab() }
        result.saveWorkspace = { app.presentSaveWorkspace() }
        result.selectTabByIndex = { index in app.tabManager.selectTab(at: index) }
        result.selectNextTab = { app.tabManager.selectNextTab() }
        result.selectPreviousTab = { app.tabManager.selectPreviousTab() }

        result.openSelection = { actions.open(selectedEntries, in: browser) }
        result.previewSelection = { if let selection { actions.preview(selection) } }
        result.revealSelection = { if let selection { actions.revealInFinder(selection) } }
        result.showInfo = { app.toggleInspector() }
        result.beginRename = { if let selection { app.beginRenaming(selection, in: browser) } }
        result.duplicateSelection = { actions.duplicate(selectedEntries, in: browser) }
        result.moveSelectionToTrash = { actions.moveToTrash(selectedEntries, in: browser) }
        result.deleteSelectionImmediately = { app.requestPermanentDelete(selectedEntries, in: browser) }
        result.copySelectionPath = { actions.copyPaths(selectedEntries) }
        result.openInTerminal = {
            if let selection {
                actions.openInTerminal(selection)
            } else {
                actions.openInTerminal(directory: directory)
            }
        }
        result.newFolder = { actions.createFolder(in: directory, in: browser) }
        result.refresh = {
            if app.activeSpecialView == .releaseSpace {
                app.releaseSpace.rescan()
            } else {
                browser.reloadAll()
            }
        }
        result.search = { SearchWindowManager.shared.show(for: app) }
        result.goBack = { browser.goBack() }
        result.goForward = { browser.goForward() }
        result.goUp = { browser.focusPreviousColumn() }
        result.goToFolder = { app.presentGoToFolder() }
        result.toggleCommandPalette = { app.toggleCommandPalette() }
        result.showOnboarding = { app.presentOnboarding() }
        result.editLocation = { app.requestPathBarEdit() }
        result.connectToServer = { app.presentConnectToServer() }

        result.goHome = {
            app.navigateToFolder(fm.homeDirectoryForCurrentUser)
        }
        result.goDesktop = {
            if let url = fm.urls(for: .desktopDirectory, in: .userDomainMask).first {
                app.navigateToFolder(url)
            }
        }
        result.goDocuments = {
            if let url = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                app.navigateToFolder(url)
            }
        }
        result.goDownloads = {
            if let url = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                app.navigateToFolder(url)
            }
        }
        result.goApplications = {
            app.navigateToFolder(URL(fileURLWithPath: "/Applications", isDirectory: true))
        }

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
        if app.activeSpecialView == .releaseSpace {
            sidebarSelection = SpecialView.releaseSpace.sidebarSelectionID
            return
        }
        guard let root = app.browser.rootURL?.standardizedFileURL else { return }

        if let location = SidebarLocation.commonLocations().first(where: {
            $0.url.standardizedFileURL == root
        }) {
            sidebarSelection = location.id
            return
        }
        if let favorite = app.settings.favoriteLocations.first(where: {
            $0.url.standardizedFileURL == root
        }) {
            sidebarSelection = "favorite:" + favorite.path
            return
        }
        if root == LocationsProvider.trashURL {
            sidebarSelection = SidebarItemID.trash.rawValue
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
