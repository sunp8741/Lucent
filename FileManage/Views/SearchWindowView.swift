import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 独立搜索窗口：与 QSpace 的「聚焦搜索」一致，输入即搜、结果实时增量更新。
struct SearchWindowView: View {
    @Bindable var session: SearchSession
    let appState: AppState
    var openFolder: (URL) -> Void
    var close: () -> Void
    var togglePreview: ([URL]) -> Void
    var anchorWindow: () -> NSWindow? = { nil }

    @State private var selection: Set<URL> = []
    @Environment(\.appearsActive) private var appearsActive
    @FocusState private var inputFocused: Bool
    @FocusState private var resultsFocused: Bool

    private let locationWidth: CGFloat = 220
    private let sizeWidth: CGFloat = 90
    private let dateWidth: CGFloat = 130

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            optionsBar
            Divider()
            header
            Divider()
            content
            Divider()
            statusBar
        }
        .frame(minWidth: 680, minHeight: 420)
        .foregroundStyle(Color.appText)
        .defaultFocus($inputFocused, true)
        .onAppear {
            // 窗口刚显示时 SwiftUI 还没把焦点交给输入框，下一轮 runloop 再设置。
            DispatchQueue.main.async { inputFocused = true }
        }
        .onChange(of: session.focusRequest) { _, _ in inputFocused = true }
    }

    // MARK: - Search bar

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)

            if let tag = session.tagFilter, !tag.isEmpty {
                HStack(spacing: 4) {
                    if let color = FinderTagOption.color(forTagName: tag) {
                        Circle()
                            .fill(color)
                            .frame(width: 8, height: 8)
                    }
                    Text(tag)
                        .font(.caption.weight(.medium))
                    Button {
                        session.tagFilter = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
            }

            TextField("聚焦搜索", text: $session.query)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($inputFocused)
                .onSubmit { session.searchNow() }

            scopeMenu
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var scopeMenu: some View {
        Menu {
            scopeButton(.currentFolder, detail: currentFolderName)
            scopeButton(.workspace, detail: String(localized: "\(appState.tabManager.tabs.count) 个标签页"))
            scopeButton(.global, detail: String(localized: "所有可访问位置"))
            if let url = session.scope.customURL {
                Button {
                    session.setCustomScope(url)
                } label: {
                    Label("\(url.lastPathComponent)（已选）", systemImage: "checkmark")
                }
            }
            Divider()
            Button("选择文件夹…") { chooseFolder() }
        } label: {
            HStack(spacing: 3) {
                Text(session.scopeTitle)
                    .font(.system(size: 12))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("搜索范围")
    }

    private func scopeButton(_ scope: SearchScope, detail: String) -> some View {
        Button {
            session.scope = scope
        } label: {
            if session.scope == scope {
                Label("\(scopeTitle(for: scope))（\(detail)）", systemImage: "checkmark")
            } else {
                Text("\(scopeTitle(for: scope))（\(detail)）")
            }
        }
    }

    private func scopeTitle(for scope: SearchScope) -> String {
        switch scope {
        case .currentFolder: String(localized: "当前路径")
        case .workspace: String(localized: "当前工作区")
        case .global: String(localized: "全局")
        case .custom: String(localized: "所选文件夹")
        }
    }

    private var currentFolderName: String {
        appState.browser.activeDirectory?.lastPathComponent
            ?? appState.browser.rootURL?.lastPathComponent
            ?? String(localized: "未选择目录")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "搜索")
        panel.message = String(localized: "选择要搜索的文件夹")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.setCustomScope(url)
    }

    // MARK: - Options

    private var optionsBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Toggle("名称", isOn: $session.matchesName)
                    .toggleStyle(.checkbox)
                Toggle("内容", isOn: $session.matchesContent)
                    .toggleStyle(.checkbox)
                    .help("在文本文件内容中搜索，实时扫描最多读取 \(SearchEngine.maxContentBytes / 1024 / 1024) MB")
                Toggle("正则", isOn: $session.useRegex)
                    .toggleStyle(.checkbox)
                    .help("启用正则表达式匹配（自动切换为实时扫描引擎）")
                Toggle("忽略依赖目录", isOn: $session.ignoreDevFolders)
                    .toggleStyle(.checkbox)
                    .help("跳过 .git、node_modules、Pods、.build、target 等开发目录")

                Spacer(minLength: 0)

                Picker("引擎", selection: $session.engineMode) {
                    ForEach(SearchEngineMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 112)
                .help("选择检索引擎")
            }

            HStack(spacing: 10) {
                Picker("种类", selection: $session.kind) {
                    ForEach(SearchKindFilter.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 96)

                Picker("大小", selection: $session.sizeFilter) {
                    ForEach(SearchSizeFilter.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 108)

                Picker("时间", selection: $session.dateFilter) {
                    ForEach(SearchDateFilter.allCases) { date in
                        Text(date.title).tag(date)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 100)

                Spacer(minLength: 0)

                if let regexError = session.regexError {
                    Text(regexError)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else {
                    Text(session.scopeDetail)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 0) {
            headerButton(.name)
                .frame(maxWidth: .infinity, alignment: .leading)
            headerButton(.location)
                .frame(width: locationWidth, alignment: .leading)
            headerButton(.size)
                .frame(width: sizeWidth, alignment: .leading)
            headerButton(.date)
                .frame(width: dateWidth, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .frame(height: 26)
        .background(.thinMaterial)
    }

    private func headerButton(_ key: SearchSession.SortKey) -> some View {
        Button {
            session.selectSort(key)
        } label: {
            HStack(spacing: 4) {
                Text(key.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if session.sortKey == key {
                    Image(systemName: session.sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(session.sortKey == key ? Color.appText : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if !session.hasActiveCriteria {
            emptyState(icon: "magnifyingglass", title: "输入关键词或选择标签开始搜索")
        } else if session.isSearching && session.displayed.isEmpty {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在搜索…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.displayed.isEmpty {
            emptyState(icon: "questionmark.folder", title: "没有找到匹配的项目")
        } else {
            resultList
        }
    }

    private func emptyState(icon: String, title: LocalizedStringKey) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resultList: some View {
        List(selection: $selection) {
            ForEach(session.displayed) { hit in
                row(hit)
                    .tag(hit.url)
                    .listRowSeparator(.hidden)
                    .contextMenu { contextMenu(for: hit) }
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded { open(hit) }
                    )
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .focused($resultsFocused)
        .onKeyPress(.return) {
            openSelection()
            return .handled
        }
        .onKeyPress(.space) {
            previewSelection()
            return .handled
        }
    }

    private func row(_ hit: SearchHit) -> some View {
        // 蓝色高亮只出现在结果列表获得焦点时，此时文字反白。
        let emphasized = resultsFocused && appearsActive && selection.contains(hit.url)

        return HStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(nsImage: IconProvider.icon(for: hit.fileEntry))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
                Text(hit.name)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rowText(emphasized: emphasized))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(abbreviatedPath(hit.parentPath))
                .foregroundStyle(Color.rowSecondaryText(emphasized: emphasized))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: locationWidth, alignment: .leading)

            Text(hit.isDirectory ? "--" : listSizeText(for: hit.fileEntry))
                .foregroundStyle(Color.rowSecondaryText(emphasized: emphasized))
                .frame(width: sizeWidth, alignment: .leading)

            Text(listDateText(hit.modificationDate))
                .foregroundStyle(Color.rowSecondaryText(emphasized: emphasized))
                .frame(width: dateWidth, alignment: .leading)
        }
        .font(.system(size: 12))
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func abbreviatedPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: - Selection actions

    private var selectedHits: [SearchHit] {
        session.displayed.filter { selection.contains($0.url) }
    }

    private func openSelection() {
        guard let hit = selectedHits.first ?? session.displayed.first else { return }
        open(hit)
    }

    private func open(_ hit: SearchHit) {
        if hit.isDirectory && !hit.isPackage {
            openFolder(hit.url)
        } else {
            NSWorkspace.shared.open(hit.url)
        }
    }

    private func previewSelection() {
        let urls = selectedHits.map(\.url)
        guard !urls.isEmpty else { return }
        togglePreview(urls)
    }

    @ViewBuilder
    private func contextMenu(for hit: SearchHit) -> some View {
        let targets = selection.contains(hit.url) ? selectedHits : [hit]

        Button("打开") { open(hit) }
        Button("快速查看") { togglePreview(targets.map(\.url)) }

        if let first = targets.first {
            let targetURLs = targets.map(\.url)
            let targetEntries = targets.map(\.fileEntry)
            let fileURLs = targetURLs.filter(\.isFileURL)

            Button("在访达中显示") {
                appState.actions.revealInFinder(first.fileEntry)
            }
            if first.isDirectory && !first.isPackage {
                Button("在终端中打开") {
                    appState.actions.openInTerminal(directory: first.url)
                }
            }

            Divider()

            Button(targets.count > 1 ? String(localized: "拷贝（\(targets.count) 项）") : String(localized: "拷贝")) {
                appState.actions.copyItems(targetURLs)
            }
            Button(targets.count > 1 ? String(localized: "剪切（\(targets.count) 项）") : String(localized: "剪切")) {
                appState.actions.cutItems(targetURLs)
            }
            Button(targets.count > 1 ? String(localized: "拷贝路径（\(targets.count) 项）") : String(localized: "拷贝路径")) {
                appState.actions.copyPaths(targetEntries)
            }

            if !fileURLs.isEmpty {
                StatelessFinderTagsSubmenu(
                    targetURLs: fileURLs,
                    actions: appState.actions,
                    browser: appState.browser,
                    onTagsChanged: {
                        if session.tagFilter != nil {
                            session.searchNow()
                        }
                    }
                )
            }

            Divider()

            if !QuickActionService.availableCategories(for: targetEntries).isEmpty {
                QuickActionsSubmenu(
                    targets: targetEntries,
                    actions: appState.actions,
                    browser: appState.browser,
                    preferredWindow: anchorWindow
                )
            }

            Button(targets.count > 1 ? String(localized: "共享（\(targets.count) 项）…") : String(localized: "共享…")) {
                appState.actions.share(urls: targetURLs, preferredWindow: anchorWindow())
            }
            Button(targets.count > 1 ? String(localized: "隔空投送（\(targets.count) 项）") : String(localized: "隔空投送")) {
                appState.actions.sendViaAirDrop(urls: targetURLs, preferredWindow: anchorWindow())
            }
            .disabled(!appState.actions.canAirDrop(urls: targetURLs))

            Divider()

            Button(targets.count > 1 ? String(localized: "移到废纸篓（\(targets.count) 项）") : String(localized: "移到废纸篓"), role: .destructive) {
                appState.actions.moveToTrash(targetEntries, in: appState.browser)
                selection.subtract(targetURLs)
                session.searchNow()
            }
            Button(targets.count > 1 ? String(localized: "立即删除（\(targets.count) 项）…") : String(localized: "立即删除…"), role: .destructive) {
                appState.requestPermanentDelete(targetEntries, in: appState.browser)
            }
        }
    }

    // MARK: - Status

    private var statusBar: some View {
        HStack(spacing: 8) {
            if session.isSearching {
                ProgressView()
                    .controlSize(.mini)
            }

            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)

            if session.hasSearched {
                Text(session.lastUsedSpotlight ? String(localized: "Spotlight 索引") : String(localized: "实时扫描"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            if session.truncated {
                Text("结果过多，仅显示前 20,000 项")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 28)
    }

    private var statusText: String {
        if session.isSearching {
            return String(localized: "正在搜索… 已找到 \(session.results.count) 项")
        }
        if !session.hasSearched {
            return String(localized: "共 \(session.results.count) 个项目")
        }
        if session.displayed.isEmpty {
            return String(localized: "共 \(0) 个项目")
        }
        return String(localized: "共 \(session.results.count) 个项目")
    }
}
