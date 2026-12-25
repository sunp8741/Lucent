import AppKit
import SwiftUI

struct StatusBarPopoverView: View {
    var store: StatusBarRecentFilesStore
    var settings: AppSettings

    var onOpenFile: (URL) -> Void
    var onRevealInApp: (URL) -> Void
    var onRevealInFinder: (URL) -> Void
    var onOpenInFinder: (URL) -> Void
    var onCopyPath: (URL) -> Void
    var onOpenFolder: (URL) -> Void
    var onRemoveFolder: (String) -> Void
    var onAddFolder: () -> Void
    var onOpenMainWindow: () -> Void
    var onOpenSettings: () -> Void

    private static let popoverWidth: CGFloat = 562
    private static let cardHeight: CGFloat = 124

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar
            recentFilesSection
            Divider()
            quickAccessSection
            Divider()
            footerBar
        }
        .padding(16)
        .frame(width: Self.popoverWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("最近文件")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer()

            Text("点按以打开，或将其拖出")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Recent Files

    @ViewBuilder
    private var recentFilesSection: some View {
        if store.items.isEmpty {
            emptyRecentFilesView
                .frame(maxWidth: .infinity)
                .frame(height: Self.cardHeight)
                .background(
                    Color.primary.opacity(0.03),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(store.items) { item in
                        StatusBarRecentFileCard(
                            item: item,
                            now: store.lastUpdated,
                            onOpenFile: { onOpenFile(item.url) },
                            onRevealInApp: { onRevealInApp(item.url) },
                            onRevealInFinder: { onRevealInFinder(item.url) },
                            onCopyPath: { onCopyPath(item.url) }
                        )
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(height: Self.cardHeight + 2)
        }
    }

    private var emptyRecentFilesView: some View {
        let noFolders = settings.statusBarMonitoredPaths.isEmpty
        return VStack(spacing: 6) {
            Image(systemName: noFolders ? "folder.badge.plus" : "clock")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.tertiary)
            Text(noFolders ? String(localized: "尚未添加监控文件夹") : String(localized: "暂无最近文件"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(noFolders ? String(localized: "在下方点击「添加文件夹…」开始监控") : String(localized: "监控文件夹中新增或修改的文件会显示在这里"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Quick Access

    private var quickAccessSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("快速访问")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(settings.statusBarMonitoredPaths, id: \.self) { path in
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    QuickAccessFolderChip(
                        path: path,
                        url: url,
                        onOpenFolder: { onOpenFolder(url) },
                        onOpenInFinder: { onOpenInFinder(url) },
                        onRemove: { onRemoveFolder(path) }
                    )
                }

                AddFolderChipButton(action: onAddFolder)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            Button("打开文件管理器", action: onOpenMainWindow)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

            Spacer()

            Button("设置…", action: onOpenSettings)
                .controlSize(.regular)
        }
    }
}

// MARK: - Recent File Card

private struct StatusBarRecentFileCard: View {
    struct ThumbnailKey: Hashable {
        let id: String
        let modifiedAt: Date
    }

    let item: StatusBarRecentFile
    let now: Date
    var onOpenFile: () -> Void
    var onRevealInApp: () -> Void
    var onRevealInFinder: () -> Void
    var onCopyPath: () -> Void

    @State private var isHovered = false
    @State private var loadedThumbnail: NSImage?
    @State private var loadedKey: ThumbnailKey?

    private var currentKey: ThumbnailKey {
        ThumbnailKey(id: item.id, modifiedAt: item.modifiedAt)
    }

    private var resolvedThumbnail: NSImage? {
        guard item.isImage else { return nil }
        if let cached = ThumbnailProvider.cachedImage(for: item.url, size: 128) {
            return cached
        }
        if loadedKey == currentKey {
            return loadedThumbnail
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 6) {
            previewView
                .frame(width: 72, height: 60)

            Text(item.name)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)

            Text(StatusBarRecentFilesLogic.relativeTimeText(for: item.modifiedAt, now: now))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(width: 98, height: 124)
        .background(
            isHovered ? Color.primary.opacity(0.08) : Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHovered ? Color.primary.opacity(0.18) : Color.primary.opacity(0.09),
                    lineWidth: 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .onTapGesture(perform: onOpenFile)
        .onDrag {
            FileDragItem.provider(for: [item.url])
        }
        .contextMenu {
            Button("打开", action: onOpenFile)
            Button("在文件管理器中显示", action: onRevealInApp)
            Button("在访达中显示", action: onRevealInFinder)
            Divider()
            Button("拷贝路径", action: onCopyPath)
        }
        .help(item.url.path)
        .task(id: currentKey) {
            guard item.isImage else { return }
            let key = currentKey
            if let cached = ThumbnailProvider.cachedImage(for: item.url, size: 128) {
                loadedThumbnail = cached
                loadedKey = key
                return
            }
            let image = await ThumbnailProvider.thumbnail(for: item.url, size: 128)
            guard !Task.isCancelled else { return }
            loadedThumbnail = image
            loadedKey = key
        }
    }

    @ViewBuilder
    private var previewView: some View {
        if let thumbnail = resolvedThumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 68, maxHeight: 58)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
        } else {
            Image(nsImage: IconProvider.icon(for: item.url))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 48, height: 48)
        }
    }
}

// MARK: - Quick Access Chips

private struct QuickAccessFolderChip: View {
    let path: String
    let url: URL
    var onOpenFolder: () -> Void
    var onOpenInFinder: () -> Void
    var onRemove: () -> Void

    @State private var isHovered = false

    private var displayName: String {
        FileManager.default.displayName(atPath: path)
    }

    var body: some View {
        Button(action: onOpenFolder) {
            HStack(spacing: 6) {
                Image(nsImage: IconProvider.icon(for: url))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 15, height: 15)

                Text(displayName)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                isHovered ? Color.primary.opacity(0.09) : Color.primary.opacity(0.045),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        isHovered ? Color.primary.opacity(0.18) : Color.primary.opacity(0.1),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            Button("在文件管理器中打开", action: onOpenFolder)
            Button("在访达中打开", action: onOpenInFinder)
            Divider()
            Button("移出监控列表", role: .destructive, action: onRemove)
        }
        .help((path as NSString).abbreviatingWithTildeInPath)
    }
}

private struct AddFolderChipButton: View {
    var action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("添加文件夹…")
                    .font(.system(size: 12))
                    .lineLimit(1)
            }
            .foregroundStyle(isHovered ? .primary : .secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                isHovered ? Color.primary.opacity(0.05) : Color.clear,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        isHovered ? Color.primary.opacity(0.32) : Color.primary.opacity(0.2),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - FlowLayout

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let layout = computeRows(maxWidth: maxWidth, subviews: subviews)
        let resolvedWidth = proposal.width ?? layout.maxRowWidth
        return CGSize(width: resolvedWidth, height: layout.totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let layout = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in layout.rows {
            var x = bounds.minX
            for item in row.items {
                item.subview.place(
                    at: CGPoint(x: x, y: y + (row.height - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct RowItem {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private struct LayoutResult {
        var rows: [Row] = []
        var maxRowWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> LayoutResult {
        var result = LayoutResult()
        var currentRow = Row()

        for subview in subviews {
            let itemProposal = ProposedViewSize(
                width: maxWidth.isFinite ? maxWidth : nil,
                height: nil
            )
            let size = subview.sizeThatFits(itemProposal)
            let candidateWidth = currentRow.items.isEmpty ? size.width : currentRow.width + spacing + size.width

            if !currentRow.items.isEmpty && candidateWidth > maxWidth {
                result.maxRowWidth = max(result.maxRowWidth, currentRow.width)
                result.totalHeight += currentRow.height + lineSpacing
                result.rows.append(currentRow)
                currentRow = Row(items: [RowItem(subview: subview, size: size)], width: size.width, height: size.height)
            } else {
                currentRow.items.append(RowItem(subview: subview, size: size))
                currentRow.width = candidateWidth
                currentRow.height = max(currentRow.height, size.height)
            }
        }

        if !currentRow.items.isEmpty {
            result.maxRowWidth = max(result.maxRowWidth, currentRow.width)
            result.totalHeight += currentRow.height
            result.rows.append(currentRow)
        }

        return result
    }
}
