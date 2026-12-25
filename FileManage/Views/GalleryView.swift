import AppKit
import SwiftUI

/// 访达式画廊视图：上方大预览，下方缩略图条。
struct GalleryView: View {
    @Environment(AppState.self) private var app

    let browser: BrowserModel
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil

    private struct PreviewTaskKey: Equatable {
        let url: URL?
        let revision: Int
    }

    @State private var previewImage: NSImage?
    @State private var loadedPreviewURL: URL?
    @FocusState private var isFocused: Bool

    private var settings: AppSettings { app.settings }

    private var directory: URL {
        browser.activeDirectory ?? browser.rootURL ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private var entries: [FileEntry] {
        let all = browser.activeColumn?.entries ?? []
        return settings.showHiddenFiles ? all : all.filter { !$0.isHidden }
    }

    private var selectedEntry: FileEntry? {
        browser.activeSelection
    }

    var body: some View {
        VStack(spacing: 0) {
            preview
            infoBar
            Divider()
            thumbnailStrip
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onChange(of: browser.focusRequest) { _, request in
            guard let request, request == browser.activeColumn?.id else { return }
            if let tab, let pane, tab.isDualPane, tab.activePane != pane {
                return
            }
            isFocused = true
            browser.focusRequest = nil
        }
        .onKeyPress(.leftArrow) {
            guard app.renamingContext == nil, !(NSApp.keyWindow?.firstResponder is NSTextView) else { return .ignored }
            return moveSelection(by: -1)
        }
        .onKeyPress(.rightArrow) {
            guard app.renamingContext == nil, !(NSApp.keyWindow?.firstResponder is NSTextView) else { return .ignored }
            return moveSelection(by: 1)
        }
        .onKeyPress(.space) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView),
                  let selection = selectedEntry
            else { return .ignored }
            app.actions.preview(selection)
            return .handled
        }
        .onKeyPress(.return) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView)
            else { return .ignored }
            let selected = browser.activeSelectionEntries
            guard !selected.isEmpty else { return .ignored }
            if settings.returnKeyAction == .rename, selected.count == 1, let single = selected.first {
                app.beginRenaming(single, in: browser)
            } else {
                app.actions.open(selected, in: browser)
            }
            return .handled
        }
    }

    // MARK: - Preview

    @ViewBuilder
    private var preview: some View {
        ZStack {
            if let column = browser.activeColumn, column.isLoading && column.entries.isEmpty {
                ProgressView().controlSize(.small)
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
            } else if let entry = selectedEntry {
                if let previewImage {
                    Image(nsImage: previewImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(24)
                } else {
                    VStack(spacing: 12) {
                        Image(nsImage: IconProvider.icon(for: entry.url))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 96, height: 96)
                        Text(entry.displayName(includingExtension: settings.showFileExtensions))
                            .font(.title3)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .truncationMode(.middle)
                    }
                    .padding(24)
                }
            } else {
                Text("未选择项目")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.4))
        .contextMenu { backgroundMenu }
        .task(id: PreviewTaskKey(url: selectedEntry?.url, revision: app.fileContentRevision)) {
            let currentURL = selectedEntry?.url
            if loadedPreviewURL != currentURL {
                previewImage = nil
                loadedPreviewURL = currentURL
            }
            guard let entry = selectedEntry, !entry.isBrowsableDirectory else { return }
            let image = await ThumbnailProvider.thumbnail(for: entry.url, size: 1024)
            // 选中项可能在生成期间已经改变，过期结果不能覆盖当前预览。
            guard !Task.isCancelled else { return }
            previewImage = image
        }
    }

    private var infoBar: some View {
        HStack(spacing: 8) {
            if let entry = selectedEntry {
                if app.isInlineRenaming(entry, in: browser) {
                    InlineRenameField(
                        initialName: entry.name,
                        isDirectory: entry.isBrowsableDirectory,
                        font: .systemFont(ofSize: 12),
                        onCommit: { newName in app.commitInlineRename(newName) },
                        onCancel: { app.cancelInlineRename() }
                    )
                    .frame(maxWidth: 280)
                } else {
                    Text(entry.displayName(includingExtension: settings.showFileExtensions))
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(verbatim: "·").foregroundStyle(.tertiary)
                Text(listSizeText(for: entry))
                    .foregroundStyle(.secondary)
                Text(verbatim: "·").foregroundStyle(.tertiary)
                Text(listDateText(entry.modificationDate))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let entry = selectedEntry,
               let index = entries.firstIndex(where: { $0.url.hasSameFileLocation(as: entry.url) }) {
                Text(verbatim: "\(index + 1) / \(entries.count)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .frame(height: 28)
    }

    // MARK: - Thumbnail strip

    private var thumbnailStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(entries) { entry in
                        GalleryThumbnail(
                            entry: entry,
                            isSelected: isSelected(entry),
                            isCut: app.clipboard.isCut(entry.url),
                            contentRevision: app.fileContentRevision
                        )
                        .id(entry.url)
                        .onTapGesture { select(entry) }
                        .contextMenu {
                            FileContextMenu(
                                entry: entry,
                                browser: browser,
                                tab: tab,
                                pane: pane,
                                column: browser.activeColumn
                            )
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .frame(height: 96)
            .onChange(of: selectedEntry?.url) { _, url in
                guard let url else { return }
                withAnimation(.snappy(duration: 0.2)) {
                    proxy.scrollTo(url, anchor: .center)
                }
            }
        }
    }

    // MARK: - Selection

    private func isSelected(_ entry: FileEntry) -> Bool {
        browser.activeColumn?.selection.contains(entry.url) ?? false
    }

    private func select(_ entry: FileEntry) {
        guard let columnID = browser.activeColumn?.id else { return }
        if let tab, let pane, tab.isDualPane {
            tab.activePane = pane
        }
        browser.updateSelection([entry.url], in: columnID)
    }

    private func moveSelection(by offset: Int) -> KeyPress.Result {
        guard !entries.isEmpty, let columnID = browser.activeColumn?.id else { return .ignored }
        let current = selectedEntry.flatMap { selection in
            entries.firstIndex { $0.url.hasSameFileLocation(as: selection.url) }
        } ?? 0
        let target = min(max(0, current + offset), entries.count - 1)
        browser.updateSelection([entries[target].url], in: columnID)
        return .handled
    }

    private var backgroundMenu: some View {
        DirectoryBackgroundMenu(directory: directory, browser: browser) {
            browser.reloadAll()
        }
    }
}

// MARK: - Thumbnail

private struct GalleryThumbnail: View {
    let entry: FileEntry
    let isSelected: Bool
    let isCut: Bool
    let contentRevision: Int

    private struct ThumbnailTaskKey: Equatable {
        let url: URL
        let revision: Int
    }

    @State private var thumbnail: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.7))

            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(3)
            } else {
                Image(nsImage: IconProvider.icon(for: entry.url))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)
            }
        }
        .frame(width: 96, height: 72)
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
        }
        .contentShape(Rectangle())
        .opacity(isCut ? 0.45 : 1)
        .task(id: ThumbnailTaskKey(url: entry.url, revision: contentRevision)) {
            guard !entry.isBrowsableDirectory else { return }
            let image = await ThumbnailProvider.thumbnail(for: entry.url, size: 128)
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
    }
}
