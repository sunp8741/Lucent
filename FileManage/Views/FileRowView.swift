import SwiftUI

struct FileRowView: View {
    let entry: FileEntry
    let iconSize: IconSize
    let showsExtension: Bool
    /// 所在列获得焦点且该行被选中时为 true，此时文字反白。
    let isEmphasized: Bool
    var isCut: Bool = false
    var isRenaming: Bool = false
    var onRenameCommit: (String) -> Bool = { _ in true }
    var onRenameCancel: () -> Void = {}

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: IconProvider.icon(for: entry.url))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize.dimension, height: iconSize.dimension)

            if isRenaming {
                InlineRenameField(
                    initialName: entry.name,
                    isDirectory: entry.isBrowsableDirectory,
                    onCommit: onRenameCommit,
                    onCancel: onRenameCancel
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(entry.displayName(includingExtension: showsExtension))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rowText(emphasized: isEmphasized))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if !entry.tagNames.isEmpty {
                    FinderTagDots(tagNames: entry.tagNames)
                }
            }

            Spacer(minLength: 4)

            if entry.isBrowsableDirectory && !isRenaming {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, iconSize.rowVerticalPadding)
        .opacity(isCut ? 0.45 : (entry.isHidden ? 0.6 : 1))
        .contentShape(Rectangle())
    }
}

/// 精致的 Finder 彩色标签重叠圆点（最多展示 3 个），与访达列表视觉一致。
struct FinderTagDots: View {
    let tagNames: [String]

    private var colors: [Color] {
        tagNames.compactMap { FinderTagOption.color(forTagName: $0) }
    }

    var body: some View {
        let visible = Array(colors.prefix(3))
        if !visible.isEmpty {
            HStack(spacing: -2.5) {
                ForEach(Array(visible.enumerated()), id: \.offset) { _, color in
                    Circle()
                        .fill(color)
                        .frame(width: 7.5, height: 7.5)
                        .overlay(
                            Circle()
                                .strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 0.75)
                        )
                }
            }
        }
    }
}
