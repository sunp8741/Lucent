import AppKit
import SwiftUI

// MARK: - Window-scoped shortcut monitor

/// 挂载在主窗口中的本地快捷键监听器：
/// - 仅响应所属 `NSWindow`（多窗口严格隔离）；
/// - 录制快捷键（`settings.isRecordingShortcut`）或存在阻断性模态 Sheet 时自动让出；
/// - 命中呼出快捷键时返回 `nil` 消费事件，避免与菜单栏 `.keyboardShortcut` 双触发；
/// - 在视图卸载、脱离窗口与 `deinit` 时严格注销 `NSEvent` monitor，杜绝泄漏。
struct CommandPaletteWindowMonitor: NSViewRepresentable {
    let app: AppState

    func makeNSView(context: Context) -> MonitorHostView {
        let view = MonitorHostView()
        view.app = app
        return view
    }

    func updateNSView(_ nsView: MonitorHostView, context: Context) {
        nsView.app = app
    }

    static func dismantleNSView(_ nsView: MonitorHostView, coordinator: ()) {
        nsView.removeMonitor()
    }

    final class MonitorHostView: NSView {
        weak var app: AppState?
        private var monitor: Any?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                removeMonitor()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installMonitorIfNeeded()
            }
        }

        private func installMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      let app = self.app,
                      let hostingWindow = self.window,
                      event.window === hostingWindow
                else {
                    return event
                }

                // 设置页正在录制快捷键时不抢占，确保用户可重新录制当前快捷键。
                guard !app.settings.isRecordingShortcut else {
                    return event
                }

                guard app.settings.commandPaletteShortcut.matches(event) else {
                    return event
                }

                // 已有模态弹窗打开且面板未展示时，不叠加呼出面板。
                if !app.isCommandPalettePresented, app.hasBlockingModalSheet {
                    return event
                }

                app.toggleCommandPalette()
                return nil
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}

// MARK: - Top-level Overlay

/// 挂载在 `ContentView` 顶层的全局快速跳转面板遮罩与悬浮卡片。
struct CommandPaletteOverlay: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ZStack(alignment: .top) {
            if app.isCommandPalettePresented {
                Color.black
                    .opacity(colorScheme == .dark ? 0.34 : 0.16)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        app.dismissCommandPalette(restoreFocus: true)
                    }
                    .transition(.opacity)

                GeometryReader { proxy in
                    let cardWidth = min(620, max(440, proxy.size.width - 48))
                    let cardMaxHeight = min(470, max(280, proxy.size.height - 96))
                    let topPadding = min(88, max(44, proxy.size.height * 0.11))

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        CommandPaletteCard(
                            app: app,
                            maxHeight: cardMaxHeight,
                            cardWidth: cardWidth,
                            onOpenSettings: {
                                NSApp.activate(ignoringOtherApps: true)
                                openSettings()
                            }
                        )
                        .id(app.commandPalettePresentationID)
                        .frame(width: cardWidth)
                        .padding(.top, topPadding)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.975, anchor: .top)))
            }
        }
        .animation(.snappy(duration: 0.16), value: app.isCommandPalettePresented)
        .allowsHitTesting(app.isCommandPalettePresented)
    }
}

// MARK: - Floating Card

private struct CommandPaletteCard: View {
    let app: AppState
    let maxHeight: CGFloat
    let cardWidth: CGFloat
    let onOpenSettings: () -> Void
    private let snapshotDate: Date

    @Environment(\.colorScheme) private var colorScheme

    @State private var snapshot: CommandPaletteSnapshot
    @State private var query: String = ""
    @State private var selectedCategory: CommandPaletteCategory = .all
    @State private var cachedSections: [CommandPaletteSection]
    @State private var cachedFlatItems: [CommandPaletteItem]
    @State private var selectedItemID: String?
    @State private var toastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var focusTrigger: Int = 0
    /// 键盘移动选中项时锁定当前鼠标屏幕坐标，仅在鼠标真实位移超过阈值后才恢复 hover 选中。
    @State private var lockedMouseLocation: CGPoint?

    init(
        app: AppState,
        maxHeight: CGFloat,
        cardWidth: CGFloat,
        onOpenSettings: @escaping () -> Void
    ) {
        self.app = app
        self.maxHeight = maxHeight
        self.cardWidth = cardWidth
        self.onOpenSettings = onOpenSettings
        let capturedDate = Date.now
        self.snapshotDate = capturedDate
        let initialSnapshot = Self.captureSnapshot(from: app)
        let initialSections = CommandPaletteEngine.results(
            for: "",
            category: .all,
            snapshot: initialSnapshot,
            now: capturedDate
        )
        let initialFlat = initialSections.flatMap(\.items)
        _snapshot = State(initialValue: initialSnapshot)
        _cachedSections = State(initialValue: initialSections)
        _cachedFlatItems = State(initialValue: initialFlat)
        _selectedItemID = State(initialValue: initialFlat.first?.id)
    }

    private var parsedQuery: CommandPaletteEngine.ParsedQuery {
        CommandPaletteEngine.parseQuery(query, selectedCategory: selectedCategory)
    }

    private var selectedItem: CommandPaletteItem? {
        if let selectedItemID, let found = cachedFlatItems.first(where: { $0.id == selectedItemID }) {
            return found
        }
        return cachedFlatItems.first
    }

    var body: some View {
        styledCard
            .onAppear {
                if selectedItemID == nil {
                    selectedItemID = cachedFlatItems.first?.id
                }
                focusTrigger &+= 1
            }
            .onDisappear {
                toastDismissTask?.cancel()
                toastDismissTask = nil
            }
            .onChange(of: query) { _, _ in
                recomputeResults()
            }
            .onChange(of: selectedCategory) { _, _ in
                recomputeResults()
            }
    }

    @ViewBuilder
    private var styledCard: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if #available(macOS 26.0, *) {
            cardContent
                .frame(maxHeight: maxHeight)
                .glassEffect(.regular, in: shape)
                .overlay(
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10),
                        lineWidth: 0.75
                    )
                )
                .shadow(
                    color: .black.opacity(colorScheme == .dark ? 0.42 : 0.20),
                    radius: 28,
                    y: 12
                )
        } else {
            cardContent
                .frame(maxHeight: maxHeight)
                .background(.regularMaterial, in: shape)
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12),
                        lineWidth: 0.75
                    )
                )
                .shadow(
                    color: .black.opacity(colorScheme == .dark ? 0.44 : 0.22),
                    radius: 28,
                    y: 12
                )
        }
    }

    private var cardContent: some View {
        VStack(spacing: 0) {
            searchHeader
            categoryPillBar
            Divider().opacity(0.65)
            resultsArea
            Divider().opacity(0.65)
            footerBar
        }
    }

    // MARK: - 1. Search Header

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: parsedQuery.effectiveCategory.symbolName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(headerIconColor)
                .frame(width: 20, height: 20)
                .animation(.snappy(duration: 0.14), value: parsedQuery.effectiveCategory)

            CommandPaletteSearchField(
                text: $query,
                placeholder: searchPlaceholder,
                focusTrigger: focusTrigger,
                isPresented: app.isCommandPalettePresented,
                toggleShortcut: app.settings.commandPaletteShortcut,
                onMoveUp: { moveSelection(by: -1) },
                onMoveDown: { moveSelection(by: 1) },
                onNextCategory: { cycleCategory(by: 1) },
                onPreviousCategory: { cycleCategory(by: -1) },
                onSubmit: { openInNewTab in
                    activateSelectedItem(openInNewTab: openInNewTab)
                },
                onCancel: {
                    app.dismissCommandPalette(restoreFocus: true)
                }
            )
            .frame(height: 24)

            if !query.isEmpty {
                Button {
                    query = ""
                    focusTrigger &+= 1
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("清空搜索")
                .transition(.opacity)
            }

            Text(app.settings.commandPaletteShortcut.displayString)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var headerIconColor: Color {
        switch parsedQuery.effectiveCategory {
        case .all: .secondary
        case .frequentFolder: .blue
        case .favorite: .orange
        case .workspace: .purple
        case .openTab: .teal
        case .action: .indigo
        }
    }

    private var searchPlaceholder: String {
        switch parsedQuery.effectiveCategory {
        case .all: String(localized: "搜索目录、收藏、标签、工作区或操作…")
        case .frequentFolder: String(localized: "搜索高频访问目录…")
        case .favorite: String(localized: "搜索收藏文件夹…")
        case .workspace: String(localized: "搜索工作区预设…")
        case .openTab: String(localized: "搜索当前窗口已打开标签…")
        case .action: String(localized: "搜索常用操作命令…")
        }
    }

    // MARK: - 2. Category Pill Bar

    private var categoryPillBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(CommandPaletteCategory.allCases) { category in
                    let isSelected = (parsedQuery.effectiveCategory == category)
                    Button {
                        selectCategoryPill(category)
                    } label: {
                        HStack(spacing: 4) {
                            Text(category.title)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            if let prefix = category.prefixSymbol, !isSelected {
                                Text(prefix)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            isSelected
                                ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13)
                                : Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected ? Color.accentColor.opacity(0.35) : Color.clear,
                                    lineWidth: 0.75
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 9)
        }
    }

    private func selectCategoryPill(_ category: CommandPaletteCategory) {
        if parsedQuery.prefixMatched {
            query = parsedQuery.searchText
        }
        selectedCategory = category
        lockedMouseLocation = NSEvent.mouseLocation
        focusTrigger &+= 1
    }

    // MARK: - 3. Results List

    private var resultsArea: some View {
        let activeSelectedID = selectedItem?.id
        return Group {
            if cachedFlatItems.isEmpty {
                emptyResultsView
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(cachedSections) { section in
                                if cachedSections.count > 1 || parsedQuery.searchText.isEmpty {
                                    Text(section.title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 12)
                                        .padding(.top, section.id == cachedSections.first?.id ? 6 : 10)
                                        .padding(.bottom, 3)
                                }

                                ForEach(section.items) { item in
                                    let isRowSelected = (activeSelectedID == item.id)
                                    CommandPaletteRowView(
                                        item: item,
                                        isSelected: isRowSelected
                                    )
                                    .id(item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        let openInNewTab = NSEvent.modifierFlags.contains(.command)
                                        selectedItemID = item.id
                                        activate(item: item, openInNewTab: openInNewTab)
                                    }
                                    .onContinuousHover { phase in
                                        if case .active = phase {
                                            handlePointerMove(over: item.id)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .onChange(of: selectedItemID) { _, newID in
                        guard let newID else { return }
                        withAnimation(.snappy(duration: 0.12)) {
                            scrollProxy.scrollTo(newID, anchor: nil)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 140, maxHeight: .infinity)
    }

    private var emptyResultsView: some View {
        VStack(spacing: 10) {
            Image(systemName: parsedQuery.searchText.isEmpty ? "tray" : "magnifyingglass")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)

            if parsedQuery.searchText.isEmpty {
                Text(emptyCategoryMessage)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("尝试切换到其他分类，或直接输入关键词搜索操作与目录")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Text("没有匹配「\(parsedQuery.searchText)」的结果")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    if parsedQuery.effectiveCategory != .all {
                        Button("在全部分类中搜索") {
                            if parsedQuery.prefixMatched {
                                query = parsedQuery.searchText
                            }
                            selectedCategory = .all
                            focusTrigger &+= 1
                        }
                        .controlSize(.small)
                    }
                    Button("清空输入") {
                        query = ""
                        focusTrigger &+= 1
                    }
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 168)
        .padding(.horizontal, 24)
    }

    private var emptyCategoryMessage: String {
        switch parsedQuery.effectiveCategory {
        case .all: String(localized: "暂无可显示的快速跳转项目")
        case .frequentFolder: String(localized: "暂无历史高频访问目录")
        case .favorite: String(localized: "暂无收藏目录")
        case .workspace: String(localized: "暂无已保存的工作区")
        case .openTab: String(localized: "当前窗口暂无标签页")
        case .action: String(localized: "暂无可用操作")
        }
    }

    // MARK: - 4. Context-Aware Footer Bar

    private var footerBar: some View {
        HStack(spacing: 12) {
            footerHint(key: "↑↓", label: String(localized: "选择"))
            footerHint(key: "↩", label: primaryActionVerb)
            if let current = selectedItem, current.supportsOpenInNewTab, current.isAvailable {
                footerHint(key: "⌘↩", label: String(localized: "新标签"))
            }
            footerHint(key: "Tab", label: String(localized: "分类"))
            footerHint(key: "Esc", label: String(localized: "关闭"))

            Spacer(minLength: 8)

            if let toastMessage {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                    Text(toastMessage)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.orange)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else if cardWidth >= 560 {
                Text("> 操作  @ 标签  # 工作区  * 收藏")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .animation(.snappy(duration: 0.16), value: toastMessage)
    }

    private var primaryActionVerb: String {
        guard let current = selectedItem else { return String(localized: "打开") }
        switch current.payload {
        case .switchTab: return String(localized: "切换")
        case .openFolder: return String(localized: "打开")
        case .applyWorkspace: return String(localized: "恢复")
        case .runAction: return String(localized: "执行")
        }
    }

    private func footerHint(key: String, label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4.5)
                .padding(.vertical, 1.5)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Navigation & Selection

    private func recomputeResults() {
        let updatedSections = CommandPaletteEngine.results(
            for: query,
            category: selectedCategory,
            snapshot: snapshot,
            now: snapshotDate
        )
        let updatedFlat = updatedSections.flatMap(\.items)
        cachedSections = updatedSections
        cachedFlatItems = updatedFlat
        syncSelectionAfterResultsChange()
    }

    private func syncSelectionAfterResultsChange() {
        lockedMouseLocation = NSEvent.mouseLocation
        let items = cachedFlatItems
        guard !items.isEmpty else {
            selectedItemID = nil
            return
        }
        if let currentID = selectedItemID, items.contains(where: { $0.id == currentID }) {
            // 输入查询词时始终将第 1 项最相关结果置为选中，方便敲完即回车；
            // 空查询下尽量保留原有选择或默认第 1 项。
            if !parsedQuery.searchText.isEmpty {
                selectedItemID = items[0].id
            }
            return
        }
        selectedItemID = items[0].id
    }

    private func moveSelection(by delta: Int) {
        let items = cachedFlatItems
        guard !items.isEmpty else { return }
        lockedMouseLocation = NSEvent.mouseLocation

        if let currentID = selectedItemID,
           let currentIndex = items.firstIndex(where: { $0.id == currentID }) {
            let nextIndex = (currentIndex + delta + items.count) % items.count
            selectedItemID = items[nextIndex].id
        } else {
            selectedItemID = delta >= 0 ? items.first?.id : items.last?.id
        }
    }

    private func cycleCategory(by delta: Int) {
        let categories = CommandPaletteCategory.allCases
        let current = parsedQuery.effectiveCategory
        guard let index = categories.firstIndex(of: current) else { return }
        let next = categories[(index + delta + categories.count) % categories.count]
        selectCategoryPill(next)
    }

    private func handlePointerMove(over itemID: String) {
        let currentMouse = NSEvent.mouseLocation
        if let locked = lockedMouseLocation {
            let distance = hypot(currentMouse.x - locked.x, currentMouse.y - locked.y)
            guard distance > 2.5 else { return }
            lockedMouseLocation = nil
        }
        if selectedItemID != itemID {
            selectedItemID = itemID
        }
    }

    // MARK: - Execution

    private func activateSelectedItem(openInNewTab: Bool) {
        guard let item = selectedItem else { return }
        activate(item: item, openInNewTab: openInNewTab)
    }

    private func activate(item: CommandPaletteItem, openInNewTab: Bool) {
        guard app.isCommandPalettePresented else { return }
        switch item.payload {
        case .switchTab(let tabID):
            app.dismissCommandPalette(restoreFocus: true)
            app.tabManager.selectTab(id: tabID)

        case .openFolder(let url):
            var isDir: ObjCBool = false
            let existsNow = item.isAvailable
                && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                && isDir.boolValue
            guard existsNow else {
                showToast(String(localized: "该目录已不存在或已被移动"))
                return
            }
            app.dismissCommandPalette(restoreFocus: true)
            if openInNewTab {
                app.createNewTab(url: url)
            } else {
                app.navigateToFolder(url)
            }

        case .applyWorkspace(let preset):
            app.dismissCommandPalette(restoreFocus: true)
            app.applyWorkspace(preset)

        case .runAction(let actionID):
            guard item.isAvailable else {
                showToast(item.subtitle)
                return
            }
            executeAction(actionID)
        }
    }

    private func executeAction(_ actionID: CommandPaletteActionID) {
        let directory = app.browser.activeDirectory
            ?? app.browser.rootURL
            ?? FileManager.default.homeDirectoryForCurrentUser

        switch actionID {
        case .newTab:
            app.dismissCommandPalette(restoreFocus: true)
            app.createNewTab()

        case .closeTab:
            app.dismissCommandPalette(restoreFocus: true)
            if app.tabManager.canCloseActiveTab {
                app.closeCurrentTab()
            }

        case .toggleDualPane:
            app.dismissCommandPalette(restoreFocus: true)
            app.tabManager.activeTab.toggleDualPane()

        case .toggleHiddenFiles:
            app.dismissCommandPalette(restoreFocus: true)
            app.settings.showHiddenFiles.toggle()

        case .newFolder:
            app.dismissCommandPalette(restoreFocus: true)
            DispatchQueue.main.async {
                app.actions.createFolder(in: directory, in: app.browser)
            }

        case .newTextFile:
            app.dismissCommandPalette(restoreFocus: false)
            DispatchQueue.main.async {
                app.createFile(template: .plainText, in: directory)
            }

        case .newMarkdownFile:
            app.dismissCommandPalette(restoreFocus: false)
            DispatchQueue.main.async {
                app.createFile(template: .markdown, in: directory)
            }

        case .viewModeIcons:
            app.dismissCommandPalette(restoreFocus: true)
            app.browser.setViewMode(.icons)

        case .viewModeList:
            app.dismissCommandPalette(restoreFocus: true)
            app.browser.setViewMode(.list)

        case .viewModeColumns:
            app.dismissCommandPalette(restoreFocus: true)
            if !app.tabManager.activeTab.isDualPane {
                app.browser.setViewMode(.columns)
            }

        case .viewModeGallery:
            app.dismissCommandPalette(restoreFocus: true)
            app.browser.setViewMode(.gallery)

        case .focusSearch:
            app.dismissCommandPalette(restoreFocus: false)
            DispatchQueue.main.async {
                SearchWindowManager.shared.show(for: app)
            }

        case .goToFolder:
            app.dismissCommandPalette(restoreFocus: false)
            DispatchQueue.main.async {
                app.presentGoToFolder()
            }

        case .editPathBar:
            let needsRevealPathBar = !app.tabManager.activeTab.isDualPane && !app.settings.showPathBar
            app.dismissCommandPalette(restoreFocus: false)
            DispatchQueue.main.async {
                if needsRevealPathBar {
                    app.settings.showPathBar = true
                    DispatchQueue.main.async {
                        app.requestPathBarEdit()
                    }
                } else {
                    app.requestPathBarEdit()
                }
            }

        case .openInTerminal:
            app.dismissCommandPalette(restoreFocus: true)
            app.actions.openInTerminal(directory: directory)

        case .saveWorkspace:
            app.dismissCommandPalette(restoreFocus: false)
            DispatchQueue.main.async {
                app.presentSaveWorkspace()
            }

        case .toggleInspector:
            app.dismissCommandPalette(restoreFocus: true)
            app.toggleInspector()

        case .togglePathBar:
            app.dismissCommandPalette(restoreFocus: true)
            app.settings.showPathBar.toggle()

        case .toggleStatusBar:
            app.dismissCommandPalette(restoreFocus: true)
            app.settings.showStatusBar.toggle()

        case .refresh:
            app.dismissCommandPalette(restoreFocus: true)
            app.browser.reloadAll()

        case .openSettings:
            let openSettingsAction = onOpenSettings
            app.dismissCommandPalette(restoreFocus: false)
            DispatchQueue.main.async {
                openSettingsAction()
            }

        case .showOnboarding:
            app.dismissCommandPalette(restoreFocus: false)
            DispatchQueue.main.async {
                app.presentOnboarding()
            }
        }
    }

    private func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastMessage = message
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }

    // MARK: - Snapshot capture

    private static func captureSnapshot(from app: AppState) -> CommandPaletteSnapshot {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        let activeTabID = app.tabManager.activeTabID

        let openTabs: [CommandPaletteSnapshot.OpenTabInfo] = app.tabManager.tabs.map { tab in
            let activeURL = tab.browser.activeDirectory ?? tab.browser.rootURL ?? fm.homeDirectoryForCurrentUser
            var secondaryTitle: String?
            if tab.isDualPane {
                let otherBrowser = (tab.activePane == .left) ? tab.rightBrowser : tab.leftBrowser
                if let otherURL = otherBrowser.activeDirectory ?? otherBrowser.rootURL {
                    secondaryTitle = fm.displayName(atPath: otherURL.path)
                }
            }
            return CommandPaletteSnapshot.OpenTabInfo(
                id: tab.id,
                title: tab.title,
                path: activeURL.standardizedFileURL.path,
                iconName: tab.iconName,
                isActive: tab.id == activeTabID,
                isDualPane: tab.isDualPane,
                secondaryTitle: secondaryTitle
            )
        }

        let visits = app.settings.directoryVisits
        let favorites = app.settings.favoriteLocations
        let allFolderPaths = visits.map(\.path) + favorites.map(\.path)
        let existenceMap = CommandPaletteSnapshot.checkDirectoryExistence(for: allFolderPaths, fileManager: fm)

        let env = CommandPaletteSnapshot.EnvironmentState(
            isDualPane: app.tabManager.activeTab.isDualPane,
            canCloseActiveTab: app.tabManager.canCloseActiveTab,
            showHiddenFiles: app.settings.showHiddenFiles,
            showInspector: app.settings.showInspector,
            showPathBar: app.settings.showPathBar,
            showStatusBar: app.settings.showStatusBar,
            currentViewMode: app.browser.viewMode
        )

        return CommandPaletteSnapshot(
            openTabs: openTabs,
            directoryVisits: visits,
            favorites: favorites,
            workspaces: app.settings.workspaces,
            environment: env,
            existingPaths: existenceMap,
            homePath: home
        )
    }
}

// MARK: - Result Row

private struct CommandPaletteRowView: View {
    let item: CommandPaletteItem
    let isSelected: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(badgeBackgroundColor)
                    .frame(width: 28, height: 28)

                Image(systemName: item.iconName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(iconForegroundColor)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(highlightedAttributedText(
                    item.title,
                    ranges: item.titleMatchedRanges,
                    baseColor: item.isAvailable ? .primary : .secondary,
                    highlightColor: .accentColor,
                    isTitle: true
                ))
                .font(.system(size: 13.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)

                if !item.subtitle.isEmpty {
                    Text(highlightedAttributedText(
                        item.subtitle,
                        ranges: item.subtitleMatchedRanges,
                        baseColor: .secondary,
                        highlightColor: .accentColor,
                        isTitle: false
                    ))
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
            }
            .opacity(item.isAvailable ? 1.0 : 0.6)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if isSelected, item.supportsOpenInNewTab, item.isAvailable {
                    Text("⌘↩ 新标签")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12),
                            in: Capsule()
                        )
                }

                if let badge = item.badge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(badgeTextColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(badgePillBackground, in: Capsule())
                }

                if let shortcutHint = item.shortcutHint {
                    Text(shortcutHint)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(rowBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor.opacity(colorScheme == .dark ? 0.40 : 0.28) : Color.clear,
                    lineWidth: 0.75
                )
        )
    }

    private var rowBackground: Color {
        guard isSelected else { return .clear }
        return Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13)
    }

    private var iconForegroundColor: Color {
        guard item.isAvailable else { return .secondary }
        switch item.tint {
        case .blue: return .blue
        case .amber: return .orange
        case .cyan: return .teal
        case .purple: return .purple
        case .indigo: return .indigo
        case .secondary: return .secondary
        }
    }

    private var badgeBackgroundColor: Color {
        iconForegroundColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
    }

    private var badgeTextColor: Color {
        if !item.isAvailable {
            return .orange
        }
        switch item.category {
        case .favorite: return .orange
        case .openTab: return .teal
        default: return .secondary
        }
    }

    private var badgePillBackground: Color {
        if !item.isAvailable {
            return Color.orange.opacity(colorScheme == .dark ? 0.20 : 0.13)
        }
        switch item.category {
        case .favorite:
            return Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.11)
        case .openTab:
            return Color.teal.opacity(colorScheme == .dark ? 0.20 : 0.12)
        default:
            return Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.05)
        }
    }

    private func highlightedAttributedText(
        _ string: String,
        ranges: [Range<String.Index>],
        baseColor: Color,
        highlightColor: Color,
        isTitle: Bool
    ) -> AttributedString {
        var attributed = AttributedString(string)
        attributed.foregroundColor = baseColor

        for range in ranges {
            guard range.lowerBound >= string.startIndex,
                  range.upperBound <= string.endIndex,
                  let attrLower = AttributedString.Index(range.lowerBound, within: attributed),
                  let attrUpper = AttributedString.Index(range.upperBound, within: attributed),
                  attrLower < attrUpper
            else { continue }

            attributed[attrLower..<attrUpper].foregroundColor = highlightColor
            if isTitle {
                attributed[attrLower..<attrUpper].font = .system(size: 13.5, weight: .bold)
            } else {
                attributed[attrLower..<attrUpper].font = .system(size: 11.5, weight: .semibold)
            }
        }
        return attributed
    }
}

// MARK: - IME-Safe Native Search Field & Zero-Beep Key Navigation

/// 基于原生 `NSTextField` 的 IME 安全搜索输入框：
/// - 面板打开自动聚焦，且点击分类胶囊后可重新拉回焦点；
/// - 检测 `NSTextView.hasMarkedText()`，中文/日文输入法组字期间绝不提前触发回车、方向键、Tab 或 Esc；
/// - 非组字状态下精确接管 `↑/↓/⌃N/⌃P/↩/⌘↩/Tab/⇧Tab/Esc`，零系统提示音（beep）。
private struct CommandPaletteSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusTrigger: Int
    let isPresented: Bool
    let toggleShortcut: KeyboardShortcutBinding
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onNextCategory: () -> Void
    let onPreviousCategory: () -> Void
    let onSubmit: (_ openInNewTab: Bool) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> PaletteSearchTextField {
        let field = PaletteSearchTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 16, weight: .regular)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.stringValue = text
        field.delegate = context.coordinator

        field.onMoveToWindow = { [weak field, weak coordinator = context.coordinator] in
            guard let field, let coordinator else { return }
            coordinator.installNavigationMonitorIfNeeded(for: field)
            coordinator.focus(field)
        }
        field.onDetachFromWindow = { [weak coordinator = context.coordinator] in
            coordinator?.removeNavigationMonitor()
        }
        return field
    }

    func updateNSView(_ nsView: PaletteSearchTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        nsView.placeholderString = placeholder

        if !isPresented {
            coordinator.removeNavigationMonitor()
            return
        }

        if nsView.stringValue != text, !coordinator.isUpdatingFromTextField {
            // 若当前正在中文 IME 组字，不要覆盖 field editor 中的未提交文本。
            let hasMarked = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
            if !hasMarked {
                nsView.stringValue = text
            }
        }

        if coordinator.lastFocusTrigger != focusTrigger, nsView.window != nil {
            coordinator.lastFocusTrigger = focusTrigger
            coordinator.focus(nsView)
        }
    }

    static func dismantleNSView(_ nsView: PaletteSearchTextField, coordinator: Coordinator) {
        coordinator.removeNavigationMonitor()
    }

    final class PaletteSearchTextField: NSTextField {
        var onMoveToWindow: (() -> Void)?
        var onDetachFromWindow: (() -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                onDetachFromWindow?()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                onMoveToWindow?()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommandPaletteSearchField
        var isUpdatingFromTextField = false
        var lastFocusTrigger = -1

        private weak var textField: NSTextField?
        private var navMonitor: Any?

        init(_ parent: CommandPaletteSearchField) {
            self.parent = parent
        }

        deinit {
            if let navMonitor {
                NSEvent.removeMonitor(navMonitor)
            }
        }

        func focus(_ field: NSTextField) {
            self.textField = field
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window else { return }
                if window.firstResponder !== field.currentEditor() {
                    window.makeFirstResponder(field)
                }
                if let editor = field.currentEditor() as? NSTextView {
                    let length = (editor.string as NSString).length
                    editor.selectedRange = NSRange(location: length, length: 0)
                }
            }
        }

        func installNavigationMonitorIfNeeded(for field: NSTextField) {
            self.textField = field
            guard navMonitor == nil else { return }
            navMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }

        func removeNavigationMonitor() {
            if let navMonitor {
                NSEvent.removeMonitor(navMonitor)
                self.navMonitor = nil
            }
        }

        private func isComposingIME(in window: NSWindow) -> Bool {
            if let textView = window.firstResponder as? NSTextView, textView.hasMarkedText() {
                return true
            }
            if let editor = textField?.currentEditor() as? NSTextView, editor.hasMarkedText() {
                return true
            }
            return false
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            guard parent.isPresented,
                  let field = textField,
                  let window = field.window,
                  event.window === window
            else {
                return event
            }

            // 若命中用户自定义的面板呼出快捷键（例如 ⌃P），交由窗口监听器负责关闭面板。
            if parent.toggleShortcut.matches(event) {
                return event
            }

            // IME 组字期间放行全部按键，由输入法自行处理候选词选择与提交。
            if isComposingIME(in: window) {
                return event
            }

            let flags = event.modifierFlags.intersection(KeyboardShortcutBinding.supportedModifierMask)

            // ⌘⌫ 清空当前搜索行，防止穿透到菜单栏误触发「移到废纸篓」。
            if event.keyCode == 51, flags == .command {
                if let editor = field.currentEditor() as? NSTextView {
                    editor.deleteToBeginningOfLine(nil)
                } else {
                    field.stringValue = ""
                    parent.text = ""
                }
                return nil
            }

            switch event.keyCode {
            case 126: // Up arrow
                if flags.isEmpty {
                    parent.onMoveUp()
                    return nil
                }
            case 125: // Down arrow
                if flags.isEmpty {
                    parent.onMoveDown()
                    return nil
                }
            case 36, 76: // Return / Keypad Enter
                if flags.isEmpty {
                    parent.onSubmit(false)
                    return nil
                }
                if flags == .command {
                    parent.onSubmit(true)
                    return nil
                }
            case 48: // Tab
                if flags.isEmpty {
                    parent.onNextCategory()
                    return nil
                }
                if flags == .shift {
                    parent.onPreviousCategory()
                    return nil
                }
            case 53: // Esc
                if flags.isEmpty {
                    parent.onCancel()
                    return nil
                }
            default:
                break
            }

            // ⌃N / ⌃P 键盘上下导航（支持 Emacs/macOS 习惯）
            if flags == .control {
                let key = event.characters(byApplyingModifiers: [])?.lowercased()
                    ?? event.charactersIgnoringModifiers?.lowercased()
                if key == "n" {
                    parent.onMoveDown()
                    return nil
                }
                if key == "p" {
                    parent.onMoveUp()
                    return nil
                }
            }

            // 面板打开期间屏蔽非文本编辑类 ⌘/⌃ 组合键，防止穿透到菜单栏误触发删除、关标签、弹 Sheet 等破坏性操作。
            if flags.contains(.command) || flags.contains(.control) {
                return isAllowedTextEditingShortcut(event, flags: flags) ? event : nil
            }

            return event
        }

        private func isAllowedTextEditingShortcut(
            _ event: NSEvent,
            flags: NSEvent.ModifierFlags
        ) -> Bool {
            // 仅允许左右方向键 + 修饰键进行单行光标移动与文本选择（如 ⌘←/⌘→/⇧⌘←/⇧⌘→），
            // 避免 ⌘↑ 穿透到菜单栏触发「上级目录」。
            if (event.keyCode == 123 || event.keyCode == 124),
               !flags.contains(.control),
               flags.isSubset(of: [.command, .option, .shift]) {
                return true
            }

            let key = event.characters(byApplyingModifiers: [])?.lowercased()
                ?? event.charactersIgnoringModifiers?.lowercased()

            if flags == .command {
                return key == "a" || key == "c" || key == "v" || key == "x" || key == "z"
            }
            if flags == [.command, .shift] {
                return key == "z"
            }
            return false
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            isUpdatingFromTextField = true
            parent.text = field.stringValue
            isUpdatingFromTextField = false
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            // 兜底拦截，防止任何未消费命令触发系统提示音（beep）；IME 组字期间放行。
            guard !textView.hasMarkedText() else { return false }

            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)):
                parent.onMoveUp()
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMoveDown()
                return true
            case #selector(NSResponder.insertNewline(_:)):
                let isCmd = NSApp.currentEvent?.modifierFlags.contains(.command) == true
                parent.onSubmit(isCmd)
                return true
            case #selector(NSResponder.insertTab(_:)):
                parent.onNextCategory()
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                parent.onPreviousCategory()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            default:
                return false
            }
        }
    }
}
