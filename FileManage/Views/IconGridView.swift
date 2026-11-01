import AppKit
import SwiftUI

/// 访达式图标视图：自适应网格，单元格显示文件内容缩略图。
struct IconGridView: View {
    @Environment(AppState.self) private var app

    let browser: BrowserModel
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil

    @FocusState private var isFocused: Bool
    @State private var columnCount = 1

    private let spacing: CGFloat = 12
    private var settings: AppSettings { app.settings }

    private var directory: URL {
        browser.activeDirectory ?? browser.rootURL ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private var cellSize: CGFloat { iconCellSize(for: settings.iconSize) }

    private var entries: [FileEntry] {
        let all = browser.activeColumn?.entries ?? []
        return settings.showHiddenFiles ? all : all.filter { !$0.isHidden }
    }

    var body: some View {
        GeometryReader { geometry in
            content
                .onAppear { updateColumnCount(width: geometry.size.width) }
                .onChange(of: geometry.size.width) { _, width in
                    updateColumnCount(width: width)
                }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(.space) {
            guard let selection = browser.activeSelection else { return .ignored }
            app.actions.preview(selection)
            return .handled
        }
        .onKeyPress(.return) {
            guard let selection = browser.activeSelection else { return .ignored }
            app.actions.open(selection, in: browser)
            return .handled
        }
        .onKeyPress(.leftArrow) { moveSelection(by: -1) }
        .onKeyPress(.rightArrow) { moveSelection(by: 1) }
        .onKeyPress(.upArrow) { moveSelection(by: -columnCount) }
        .onKeyPress(.downArrow) { moveSelection(by: columnCount) }
    }

    @ViewBuilder
    private var content: some View {
        if let column = browser.activeColumn, column.isLoading && column.entries.isEmpty {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = browser.activeColumn?.errorMessage {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                Text("无法读取文件夹")
                    .font(.callout)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") { browser.refreshDirectory(directory) }
                    .buttonStyle(.link)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { backgroundMenu }
        } else if entries.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 26))
                    .foregroundStyle(.tertiary)
                Text("文件夹为空")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("新建文件夹") {
                    app.actions.createFolder(in: directory, in: browser)
                }
                .buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { backgroundMenu }
        } else {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: cellSize), spacing: spacing)],
                    spacing: spacing
                ) {
                    ForEach(entries) { entry in
                        IconCell(
                            entry: entry,
                            isSelected: isSelected(entry),
                            cellSize: cellSize,
                            showsExtension: settings.showFileExtensions
                        )
                        .contextMenu {
                            FileContextMenu(entry: entry, browser: browser, tab: tab, pane: pane)
                        }
                        .fileItemInteraction(
                            entry: entry,
                            browser: browser,
                            column: browser.activeColumn
                        ) {
                            app.actions.open(entry, in: browser)
                        }
                        .onTapGesture {
                            handleTap(entry)
                        }
                    }
                }
                .padding(spacing)
            }
            .contextMenu { backgroundMenu }
            .onDrop(of: FileItemInteractionModifier.dropTypes, isTargeted: nil) { providers in
                acceptDrop(providers, into: directory, app: app, browser: browser)
            }
        }
    }

    // MARK: - Selection

    private func isSelected(_ entry: FileEntry) -> Bool {
        browser.activeColumn?.selection.contains(entry.url) ?? false
    }

    private func handleTap(_ entry: FileEntry) {
        guard let columnID = browser.activeColumn?.id else { return }
        if let tab, let pane, tab.isDualPane {
            tab.activePane = pane
        }

        let flags = NSEvent.modifierFlags
        var selection = browser.activeColumn?.selection ?? []

        if flags.contains(.command) {
            if selection.contains(entry.url) {
                selection.remove(entry.url)
            } else {
                selection.insert(entry.url)
            }
        } else if flags.contains(.shift),
                  let anchor = browser.activeSelection,
                  let from = entries.firstIndex(where: { $0.url.hasSameFileLocation(as: anchor.url) }),
                  let to = entries.firstIndex(where: { $0.url.hasSameFileLocation(as: entry.url) }) {
            let range = from <= to ? from...to : to...from
            selection = Set(range.map { entries[$0].url })
        } else {
            selection = [entry.url]
        }

        browser.updateSelection(selection, in: columnID)
        isFocused = true
    }

    private func moveSelection(by offset: Int) -> KeyPress.Result {
        guard !entries.isEmpty, let columnID = browser.activeColumn?.id else { return .ignored }
        let current = browser.activeSelection.flatMap { selection in
            entries.firstIndex { $0.url.hasSameFileLocation(as: selection.url) }
        } ?? 0
        let target = min(max(0, current + offset), entries.count - 1)
        browser.updateSelection([entries[target].url], in: columnID)
        isFocused = true
        return .handled
    }

    private func updateColumnCount(width: CGFloat) {
        let available = max(width - spacing * 2, cellSize)
        columnCount = max(1, Int((available + spacing) / (cellSize + spacing)))
    }

    @ViewBuilder
    private var backgroundMenu: some View {
        Button("新建文件夹") { app.actions.createFolder(in: directory, in: browser) }
        Button("刷新") { browser.reloadAll() }
        Divider()
        Button("在终端中打开") { app.actions.openInTerminal(directory: directory) }
        Divider()
        Button(settings.showHiddenFiles ? "隐藏隐藏文件" : "显示隐藏文件") {
            settings.showHiddenFiles.toggle()
        }
    }
}

// MARK: - Cell

private struct IconCell: View {
    let entry: FileEntry
    let isSelected: Bool
    let cellSize: CGFloat
    let showsExtension: Bool

    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)

                image
            }
            .frame(height: cellSize * 0.6)

            Text(entry.displayName(includingExtension: showsExtension))
                .font(.system(size: 11))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 2)
        }
        .padding(6)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        }
        .contentShape(Rectangle())
        .opacity(entry.isHidden ? 0.6 : 1)
        .task(id: entry.url) {
            guard !entry.isBrowsableDirectory else { return }
            let image = await ThumbnailProvider.thumbnail(for: entry.url, size: 128)
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
    }

    @ViewBuilder
    private var image: some View {
        if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .padding(4)
        } else {
            Image(nsImage: IconProvider.icon(for: entry.url))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(height: cellSize * 0.5)
        }
    }
}
