import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrowserColumnView: View {
    @Environment(AppState.self) private var app
    @Environment(\.appearsActive) private var appearsActive

    let column: BrowserModel.Column
    var width: CGFloat? = 258
    var browser: BrowserModel? = nil
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil
    @FocusState.Binding var focusedColumnID: UUID?
    @State private var scrollTarget: URL?
    @State private var anchorBox = WeakNSViewBox()
    @State private var typeAhead = TypeAheadController()
    let onFocusMove: (MoveDirection) -> Void

    private var effectiveBrowser: BrowserModel {
        browser ?? app.browser
    }

    private var settings: AppSettings { app.settings }

    private var isFocused: Bool { focusedColumnID == column.id }

    private var visibleEntries: [FileEntry] {
        if settings.showHiddenFiles {
            return column.entries
        }
        return column.entries.filter { !$0.isHidden }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: .infinity)
        .background(isFocused ? Color.accentColor.opacity(0.035) : Color.clear)
        .simultaneousGesture(
            TapGesture().onEnded {
                if let tab, let pane, tab.isDualPane {
                    tab.activePane = pane
                }
            }
        )
        .task(id: column.scrollRequest) {
            guard let request = column.scrollRequest else { return }
            // 选中项可能是刚加载出来的，等 List 完成一次布局后再滚动。
            try? await Task.sleep(for: .milliseconds(60))
            if let row = visibleEntries.firstIndex(where: { $0.url.hasSameFileLocation(as: request) }) {
                ListScrollHelper.scrollToRow(row, rowCount: visibleEntries.count, anchorView: anchorBox.view)
            }
            scrollTarget = request
            effectiveBrowser.consumeScrollRequest(in: column.id)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconProvider.icon(for: column.url))
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)

            Text(FileManager.default.displayName(atPath: column.url.path))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if column.isLoading && !column.entries.isEmpty {
                ProgressView()
                    .controlSize(.mini)
            }

            Menu {
                backgroundMenu
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("文件夹操作")
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(.thinMaterial)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if column.isLoading && column.entries.isEmpty {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在读取…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = column.errorMessage {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                Text("无法读取文件夹")
                    .font(.callout)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    effectiveBrowser.refreshDirectory(column.url)
                }
                .buttonStyle(.link)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { backgroundMenu }
        } else if visibleEntries.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 26))
                    .foregroundStyle(.tertiary)
                Text("文件夹为空")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("新建文件夹") {
                    app.actions.createFolder(in: column.url, in: effectiveBrowser)
                }
                .buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { backgroundMenu }
        } else {
            fileList
        }
    }

    private static let dropContentTypes: [UTType] = [
        .fileURL,
        UTType(importedAs: FileDragItem.multiFileType)
    ]

    private var fileList: some View {
        List(selection: selectionBinding) {
            ForEach(visibleEntries) { entry in
                let isRenaming = app.isInlineRenaming(entry, in: effectiveBrowser)
                FileRowView(
                    entry: entry,
                    iconSize: settings.iconSize,
                    showsExtension: settings.showFileExtensions,
                    isEmphasized: isFocused
                        && appearsActive
                        && column.selection.contains(entry.url),
                    isCut: app.clipboard.isCut(entry.url),
                    isRenaming: isRenaming,
                    onRenameCommit: { newName in app.commitInlineRename(newName) },
                    onRenameCancel: { app.cancelInlineRename() }
                )
                .tag(entry.url)
                .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 8))
                .listRowSeparator(.hidden)
                .contextMenu {
                    FileContextMenu(
                        entry: entry,
                        browser: effectiveBrowser,
                        tab: tab,
                        pane: pane,
                        column: column
                    )
                }
                .fileItemInteraction(
                    entry: entry,
                    browser: effectiveBrowser,
                    column: column,
                    isRenaming: isRenaming
                ) {
                    app.actions.open(entry, in: effectiveBrowser)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(ListAnchorReader { view in
            anchorBox.view = view
        })
        .contextMenu { backgroundMenu }
        .onDrop(of: Self.dropContentTypes, isTargeted: nil) { providers in
            acceptDrop(providers, into: column.url, app: app, browser: effectiveBrowser)
        }
        .focused($focusedColumnID, equals: column.id)
        .onKeyPress(.space) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView),
                  let selection = effectiveBrowser.activeSelection
            else { return .ignored }
            app.actions.preview(selection)
            return .handled
        }
        .onKeyPress(.return) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView)
            else { return .ignored }
            let entries = effectiveBrowser.activeSelectionEntries
            guard !entries.isEmpty else { return .ignored }
            if settings.returnKeyAction == .rename, entries.count == 1, let single = entries.first {
                app.beginRenaming(single, in: effectiveBrowser)
            } else {
                app.actions.open(entries, in: effectiveBrowser)
            }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView)
            else { return .ignored }
            onFocusMove(.left)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView)
            else { return .ignored }
            onFocusMove(.right)
            return .handled
        }
        .onKeyPress(phases: .down) { press in
            handleTypeAhead(press)
        }
        .scrollPosition(id: $scrollTarget, anchor: .center)
    }

    private func handleTypeAhead(_ press: KeyPress) -> KeyPress.Result {
        guard app.renamingContext == nil,
              let chars = TypeAheadController.extractCharacter(from: press)
        else { return .ignored }

        let prefix = typeAhead.append(chars)
        guard let index = TypeAheadController.matchIndex(
            prefix: prefix,
            in: visibleEntries,
            showsExtension: settings.showFileExtensions
        ) else {
            return .handled
        }

        let matched = visibleEntries[index]
        effectiveBrowser.updateSelection([matched.url], in: column.id)
        ListScrollHelper.scrollToRow(index, rowCount: visibleEntries.count, anchorView: anchorBox.view)
        scrollTarget = matched.url
        return .handled
    }

    private var selectionBinding: Binding<Set<URL>> {
        Binding(
            get: {
                effectiveBrowser.columns.first(where: { $0.id == column.id })?.selection ?? []
            },
            set: { newValue in
                let currentSelection = effectiveBrowser.columns.first(where: { $0.id == column.id })?.selection ?? []
                if newValue.isEmpty && currentSelection.isEmpty { return }
                if !newValue.isEmpty, let tab, let pane, tab.isDualPane {
                    tab.activePane = pane
                }
                effectiveBrowser.updateSelection(newValue, in: column.id)
                if !newValue.isEmpty {
                    focusedColumnID = column.id
                } else if let focused = focusedColumnID,
                          !effectiveBrowser.columns.contains(where: { $0.id == focused }) {
                    focusedColumnID = column.id
                }
            }
        )
    }

    // MARK: - Menus

    private var backgroundMenu: some View {
        DirectoryBackgroundMenu(directory: column.url, browser: effectiveBrowser) {
            effectiveBrowser.refreshDirectory(column.url)
        }
    }
}
