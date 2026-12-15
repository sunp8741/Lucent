import SwiftUI

struct FileRowView: View {
    let entry: FileEntry
    let iconSize: IconSize
    let showsExtension: Bool
    /// 所在列获得焦点且该行被选中时为 true，此时文字反白。
    let isEmphasized: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: IconProvider.icon(for: entry.url))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize.dimension, height: iconSize.dimension)

            Text(entry.displayName(includingExtension: showsExtension))
                .font(.system(size: 13))
                .foregroundStyle(Color.rowText(emphasized: isEmphasized))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if entry.isBrowsableDirectory {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, iconSize.rowVerticalPadding)
        .opacity(entry.isHidden ? 0.6 : 1)
        .contentShape(Rectangle())
    }
}
