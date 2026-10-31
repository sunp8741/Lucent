import SwiftUI

/// 底部路径面包屑：逐级可点击，导航到任一上级目录。
struct PathBar: View {
    let url: URL
    let onNavigate: (URL) -> Void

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
                }
                .padding(.horizontal, 10)
            }
            .onAppear {
                proxy.scrollTo("path-end", anchor: .trailing)
            }
            .onChange(of: url) { _, _ in
                proxy.scrollTo("path-end", anchor: .trailing)
            }
        }
        .frame(height: 26)
        .background(.bar)
    }
}
