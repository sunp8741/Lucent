import SwiftUI

struct FileRowView: View {
    let entry: FileEntry
    let iconSize: IconSize
    let showsExtension: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: IconProvider.icon(for: entry.url))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize.dimension, height: iconSize.dimension)

            Text(entry.displayName(includingExtension: showsExtension))
                .font(.system(size: 13))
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
