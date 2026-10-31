import SwiftUI

struct StatusBarView: View {
    @Environment(AppState.self) private var app

    private var activeColumn: BrowserModel.Column? {
        app.browser.activeColumn
    }

    private var itemCount: Int {
        guard let column = activeColumn else { return 0 }
        if app.settings.showHiddenFiles {
            return column.entries.count
        }
        return column.entries.reduce(into: 0) { count, entry in
            if !entry.isHidden { count += 1 }
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("\(itemCount) 个项目")

            if let selection = app.browser.activeSelection {
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(selection.displayName(includingExtension: app.settings.showFileExtensions))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(selection.isDirectory ? "文件夹" : "文件")
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)

            if activeColumn?.isLoading == true {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(.bar)
    }
}
