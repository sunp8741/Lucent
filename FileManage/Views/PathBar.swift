import SwiftUI

/// 路径面包屑：逐级可点击，点击右侧空白处切换为可编辑地址栏。
/// `compact` 为 true 时用于双栏顶部嵌入（无自带底色与外边距）。
struct PathBar: View {
    let url: URL
    var editRequestToken: Int = 0
    var compact: Bool = false
    let onNavigate: (URL) -> Void

    @State private var isEditing = false
    @State private var draft = ""
    @State private var contentWidth: CGFloat = 0
    @FocusState private var isFieldFocused: Bool

    private struct Component: Identifiable {
        let title: String
        let url: URL
        let isLast: Bool
        let isHome: Bool
        var id: String { url.path }
    }

    private var components: [Component] {
        let standardized = url.standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL

        // 双栏紧凑模式下，若路径位于主目录内则将前导路径缩写为 ~，避免宽长卷名占据有限栏宽。
        if compact,
           standardized.path == home.path || standardized.path.hasPrefix(home.path + "/") {
            let relativePath = String(standardized.path.dropFirst(home.path.count))
            let relativeParts = relativePath.split(separator: "/").map(String.init)
            var result: [Component] = [
                Component(title: "~", url: home, isLast: relativeParts.isEmpty, isHome: true)
            ]
            var current = home
            for (index, part) in relativeParts.enumerated() {
                current.appendPathComponent(part, isDirectory: true)
                result.append(
                    Component(
                        title: part,
                        url: current,
                        isLast: index == relativeParts.count - 1,
                        isHome: false
                    )
                )
            }
            return result
        }

        let parts = standardized.pathComponents.dropFirst()
        var result: [Component] = []
        var current = URL(fileURLWithPath: "/", isDirectory: true)

        let rootName = FileManager.default.displayName(atPath: "/")
        result.append(
            Component(title: rootName, url: current, isLast: parts.isEmpty, isHome: false)
        )

        for part in parts {
            current.appendPathComponent(part, isDirectory: true)
            let isLast = current.path == standardized.path
            result.append(Component(title: part, url: current, isLast: isLast, isHome: false))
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
                    .padding(.horizontal, compact ? 4 : 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                breadcrumbScroll
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: compact ? 24 : 26)
        .clipped()
        .background {
            if !compact {
                Rectangle().fill(.bar)
            }
        }
        .onChange(of: url) { _, _ in cancelEditing() }
        .onChange(of: editRequestToken) { _, _ in beginEditing() }
    }

    private var breadcrumbScroll: some View {
        GeometryReader { geo in
            let horizontalPadding: CGFloat = compact ? 2 : 10
            let isOverflowing = (contentWidth + horizontalPadding * 2) > geo.size.width + 1

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        HStack(spacing: 2) {
                            ForEach(components) { component in
                                Button {
                                    onNavigate(component.url)
                                } label: {
                                    HStack(spacing: 3) {
                                        if component.isHome {
                                            Image(systemName: "house")
                                                .font(.system(size: 9.5, weight: .medium))
                                        }
                                        Text(component.title)
                                            .font(.caption.weight(component.isLast ? .medium : .regular))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background {
                                        if component.isLast {
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(.quaternary.opacity(0.75))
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
                        }
                        .background(
                            GeometryReader { contentGeo in
                                Color.clear
                                    .onAppear { contentWidth = contentGeo.size.width }
                                    .onChange(of: contentGeo.size.width) { _, width in contentWidth = width }
                            }
                        )

                        Color.clear
                            .frame(width: 1, height: 1)
                            .id("path-end")

                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture { beginEditing() }
                    }
                    .padding(.horizontal, compact ? 2 : 10)
                    .frame(minWidth: geo.size.width, alignment: .leading)
                }
                .mask {
                    if isOverflowing {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black, location: min(0.14, 18 / max(1, geo.size.width))),
                                .init(color: .black, location: 1)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    } else {
                        Rectangle()
                    }
                }
                .onAppear {
                    proxy.scrollTo("path-end", anchor: .trailing)
                }
                .onChange(of: url) { _, _ in
                    proxy.scrollTo("path-end", anchor: .trailing)
                }
                .onChange(of: geo.size.width) { _, _ in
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
