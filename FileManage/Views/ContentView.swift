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
        .sheet(item: $app.renamingEntry) { entry in
            RenameSheet(entry: entry) { newName in
                try app.actions.rename(entry, to: newName)
            }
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

        result.newTab = { app.createNewTab() }
        result.closeTab = { app.closeCurrentTab() }
        result.selectTabByIndex = { index in app.tabManager.selectTab(at: index) }
        result.selectNextTab = { app.tabManager.selectNextTab() }
        result.selectPreviousTab = { app.tabManager.selectPreviousTab() }

        result.openSelection = { if let selection { actions.open(selection) } }
        result.previewSelection = { if let selection { actions.preview(selection) } }
        result.revealSelection = { if let selection { actions.revealInFinder(selection) } }
        result.showInfo = { if let selection { actions.showInfo(selection) } }
        result.beginRename = { if let selection { app.renamingEntry = selection } }
        result.duplicateSelection = { if let selection { actions.duplicate(selection) } }
        result.moveSelectionToTrash = { if let selection { actions.moveToTrash(selection) } }
        result.copySelectionPath = { if let selection { actions.copyPath(selection) } }
        result.openInTerminal = { if let selection { actions.openInTerminal(selection) } }
        result.newFolder = { actions.createFolder(in: directory) }
        result.refresh = { browser.reloadAll() }
        result.goBack = { browser.goBack() }
        result.goForward = { browser.goForward() }
        result.goUp = { browser.focusPreviousColumn() }
        result.toggleHiddenFiles = { app.settings.showHiddenFiles.toggle() }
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
