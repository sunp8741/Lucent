import SwiftUI

/// 底部路径面包屑：逐级可点击，导航到任一上级目录。
struct PathBar: View {
    let url: URL
    var editRequestToken: Int = 0
    let onNavigate: (URL) -> Void

    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var isFieldFocused: Bool

    private struct Component: Identifiable {
        let title: String
        let url: URL
        let isLast: Bool
        var id: String { url.path }
    }

    private var components: [Component] {
        let standardized = url.standardizedFileURL
        let parts = standardized.pathComponents.dropFirst()

        var result: [Component] = []
        var current = URL(fileURLWithPath: "/", isDirectory: true)

        let rootName = FileManager.default.displayName(atPath: "/")
        result.append(
            Component(title: rootName, url: current, isLast: parts.isEmpty)
        )

        for part in parts {
            current.appendPathComponent(part, isDirectory: true)
            let isLast = current.path == standardized.path
            result.append(Component(title: part, url: current, isLast: isLast))
        }
        return result
    }

    var body: some View {
        Group {
            if isEditing {
                TextField("路径", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .focused($isFieldFocused)
                    .onSubmit(commitEditing)
                    .onKeyPress(.escape) {
                        cancelEditing()
                        return .handled
                    }
                    .onChange(of: isFieldFocused) { _, focused in
                        if !focused { cancelEditing() }
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                breadcrumbScroll
            }
        }
        .frame(height: 26)
        .background(.bar)
        .onChange(of: url) { _, _ in cancelEditing() }
        .onChange(of: editRequestToken) { _, _ in beginEditing() }
    }

    private var breadcrumbScroll: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(components) { component in
                            Button {
                                onNavigate(component.url)
                            } label: {
                                Text(component.title)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background {
                                        if component.isLast {
                                            RoundedRectangle(cornerRadius: 4)
                                                .fill(.quaternary.opacity(0.6))
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(component.isLast ? .primary : .secondary)
                            .id(component.id)

                            if !component.isLast {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        Color.clear
                            .frame(width: 1, height: 1)
                            .id("path-end")

                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture { beginEditing() }
                    }
                    .padding(.horizontal, 10)
                    .frame(minWidth: geo.size.width, alignment: .leading)
                }
                .onAppear {
                    proxy.scrollTo("path-end", anchor: .trailing)
                }
                .onChange(of: url) { _, _ in
                    proxy.scrollTo("path-end", anchor: .trailing)
                }
            }
        }
    }

    private func beginEditing() {
        guard !isEditing else { return }
        draft = url.path
        isEditing = true
        isFieldFocused = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }

    private func commitEditing() {
        guard let resolved = PathInputResolver.resolve(draft, relativeTo: url) else { return }
        let directory = (resolved.isDirectory && !resolved.isPackage)
            ? resolved.url
            : resolved.url.deletingLastPathComponent()
        onNavigate(directory)
        cancelEditing()
    }

    private func cancelEditing() {
        isEditing = false
        isFieldFocused = false
        draft = ""
    }
}
