import AppKit
import SwiftUI

/// 清理分类详情检视页：支持搜索、排序、勾选、跳转定位与安全移入废纸篓。
struct ReleaseSpaceCategoryDetailView: View {
    @Environment(AppState.self) private var app
    let session: ReleaseSpaceSession
    let categoryID: CleanupCategoryID

    @State private var searchText = ""
    @State private var sortOrder: ItemSortOrder = .sizeDescending
    @State private var showSkippedDetails = false
    @State private var hoveredItemID: String?

    private enum ItemSortOrder: String, CaseIterable, Identifiable {
        case sizeDescending
        case nameAscending
        case dateDescending

        var id: String { rawValue }

        var title: String {
            switch self {
            case .sizeDescending: String(localized: "按大小")
            case .nameAscending: String(localized: "按名称")
            case .dateDescending: String(localized: "按时间")
            }
        }
    }

    private var result: CleanupCategoryResult {
        session.result(for: categoryID)
    }

    private var filteredItems: [CleanupItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching: [CleanupItem]
        if query.isEmpty {
            matching = result.items
        } else {
            matching = result.items.filter { item in
                item.name.localizedCaseInsensitiveContains(query)
                    || item.detail.localizedCaseInsensitiveContains(query)
                    || item.url.path.localizedCaseInsensitiveContains(query)
                    || (item.groupTag?.localizedCaseInsensitiveContains(query) ?? false)
            }
        }

        return matching.sorted { lhs, rhs in
            switch sortOrder {
            case .sizeDescending:
                if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .nameAscending:
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return lhs.sizeBytes > rhs.sizeBytes
            case .dateDescending:
                let lDate = lhs.lastUsedDate ?? lhs.lastModifiedDate ?? .distantPast
                let rDate = rhs.lastUsedDate ?? rhs.lastModifiedDate ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.sizeBytes > rhs.sizeBytes
            }
        }
    }

    private var selectedItems: [CleanupItem] {
        session.selectedItems(in: categoryID)
    }

    private var selectedBytes: Int64 {
        session.selectedBytes(in: categoryID)
    }

    private var visibleSelectedCount: Int {
        filteredItems.filter { session.isSelected($0) }.count
    }

    private var allVisibleSelected: Bool {
        !filteredItems.isEmpty && visibleSelectedCount == filteredItems.count
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 14)

            if !result.skippedItems.isEmpty || result.isPartial {
                skippedNoticeBar
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
            }

            Divider()

            itemsListContent

            bottomActionBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Header & Controls

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button {
                    session.closeCategory()
                } label: {
                    Label("智能清理", systemImage: "chevron.left")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                FolderCategoryBadge(
                    accent: categoryID.accent,
                    symbolName: categoryID.symbolName,
                    compact: true
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(categoryID.title)
                            .font(.title2.bold())
                        SafetyTierBadge(tier: categoryID.tier)
                    }
                    Text(result.dynamicSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 12)

                Text("\(result.items.count) 项 · 共 \(formatByteCount(result.totalBytes))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                searchField

                Picker("排序", selection: $sortOrder) {
                    ForEach(ItemSortOrder.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)

                Button(allVisibleSelected ? String(localized: "取消全选") : String(localized: "全选")) {
                    if allVisibleSelected {
                        session.deselectItems(filteredItems)
                    } else {
                        session.selectItems(filteredItems)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(filteredItems.isEmpty)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.callout)

            TextField("搜索名称、路径或说明…", text: $searchText)
                .textFieldStyle(.plain)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
        )
        .frame(maxWidth: 360)
    }

    // MARK: - Skipped / Partial Notice

    private var skippedNoticeBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.orange)

                if !result.skippedItems.isEmpty {
                    Text("已自动跳过 \(result.skippedItems.count) 个正在运行的应用或受保护项目以防数据异常")
                        .font(.caption)
                        .foregroundStyle(.primary)
                } else {
                    Text("部分受保护位置未完整读取，已尽量保留可安全扫描的结果")
                        .font(.caption)
                        .foregroundStyle(.primary)
                }

                Spacer(minLength: 8)

                if !result.skippedItems.isEmpty {
                    Button(showSkippedDetails ? String(localized: "收起") : String(localized: "查看详情")) {
                        withAnimation(.snappy(duration: 0.18)) {
                            showSkippedDetails.toggle()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                }
            }

            if showSkippedDetails && !result.skippedItems.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(result.skippedItems) { skipped in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(skipped.name)
                                .font(.caption.weight(.medium))
                            Text(skipped.reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text((skipped.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.orange.opacity(0.24), lineWidth: 1)
        )
    }

    // MARK: - Items List

    @ViewBuilder
    private var itemsListContent: some View {
        if result.items.isEmpty && session.isScanning {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text("正在扫描\(categoryID.title)…")
                    .font(.headline)
                Text("发现的可清理项目将实时显示在这里")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if result.items.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 36))
                    .foregroundStyle(.green)
                Text("此分类下暂无可清理项目")
                    .font(.headline)
                Button("返回智能清理") {
                    session.closeCategory()
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredItems.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                Text("没有匹配“\(searchText)”的项目")
                    .font(.headline)
                Button("清除搜索条件") {
                    searchText = ""
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(filteredItems) { item in
                        itemRow(item)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        }
    }

    private func itemRow(_ item: CleanupItem) -> some View {
        let isSelected = session.isSelected(item)
        let isHovered = hoveredItemID == item.id
        let abbreviatedPath = (item.url.path as NSString).abbreviatingWithTildeInPath

        return HStack(spacing: 12) {
            Button {
                session.toggleSelection(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Image(nsImage: IconProvider.icon(for: item.url))
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let groupTag = item.groupTag, !groupTag.isEmpty, groupTag != item.name {
                        Text(groupTag)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill(Color.primary.opacity(0.06))
                            )
                    }
                }

                HStack(spacing: 6) {
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text(verbatim: "·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)

                    Text(abbreviatedPath)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 12)

            if isHovered {
                HStack(spacing: 4) {
                    Button {
                        openParentFolder(for: item)
                    } label: {
                        Image(systemName: "folder")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("在文件管理器中打开所在文件夹")

                    Button {
                        FinderReveal.reveal(item.url)
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("在访达中显示")
                }
                .transition(.opacity)
            }

            Text(formatByteCount(item.sizeBytes))
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .frame(minWidth: 74, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.05) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            session.toggleSelection(item)
        }
        .onHover { hovering in
            hoveredItemID = hovering ? item.id : (hoveredItemID == item.id ? nil : hoveredItemID)
        }
        .contextMenu {
            Button(isSelected ? String(localized: "取消勾选") : String(localized: "勾选此项目")) {
                session.toggleSelection(item)
            }
            Divider()
            Button("在文件管理器中打开所在文件夹") {
                openParentFolder(for: item)
            }
            Button("在访达中显示") {
                FinderReveal.reveal(item.url)
            }
            Divider()
            Button("移到废纸篓", role: .destructive) {
                session.moveItemsToTrash([item])
            }
        }
    }

    private func openParentFolder(for item: CleanupItem) {
        let parent = item.url.deletingLastPathComponent()
        app.closeSpecialView()
        app.navigateToFolder(parent)
    }

    // MARK: - Bottom Bar

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已选 \(selectedItems.count) 项 · 共 \(formatByteCount(selectedBytes))")
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()

                    Text("所有项目都将移到废纸篓，可通过 ⌘Z 撤销")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 12)

                if session.isCleaning {
                    ProgressView()
                        .controlSize(.small)
                }

                Button(role: .destructive) {
                    session.moveSelectedItemsToTrash(in: categoryID)
                } label: {
                    Label("移到废纸篓", systemImage: "trash")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(selectedItems.isEmpty || session.isCleaning)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }
}
