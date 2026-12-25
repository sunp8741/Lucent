import AppKit
import SwiftUI

extension OnboardingAccent {
    var color: Color {
        switch self {
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .teal: .teal
        case .green: .green
        case .orange: .orange
        }
    }
}

// MARK: - Shared Stage Primitives

struct OnboardingKeycap: View {
    let text: String
    var accented: Bool = false
    var accentColor: Color = .accentColor

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(accented ? accentColor : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(
                        accented
                            ? accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)
                            : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        accented
                            ? accentColor.opacity(0.35)
                            : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10),
                        lineWidth: 0.75
                    )
            )
    }
}

struct OnboardingStageSurface<Content: View>: View {
    let accent: OnboardingAccent
    let isCompact: Bool
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            LinearGradient(
                colors: [
                    accent.color.opacity(colorScheme == .dark ? 0.14 : 0.08),
                    Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            content()
                .padding(isCompact ? 10 : 14)
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.09),
                lineWidth: 0.75
            )
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.06), radius: 10, y: 4)
    }
}

struct OnboardingHighlightStrip: View {
    let points: [OnboardingHighlightPoint]
    let isCompact: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: isCompact ? 8 : 10) {
            ForEach(points) { point in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(point.accent.color.opacity(colorScheme == .dark ? 0.22 : 0.12))
                                .frame(width: 22, height: 22)
                            Image(systemName: point.iconName)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(point.accent.color)
                        }

                        Text(point.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.88)

                        Spacer(minLength: 2)

                        if let badge = point.badge {
                            OnboardingKeycap(text: badge)
                        }
                    }

                    Text(point.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(isCompact ? 8 : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06), lineWidth: 0.75)
                )
            }
        }
    }
}

// MARK: - Step 1: Welcome + 4 Bento Cards

struct WelcomeOnboardingStage: View {
    let commandPaletteShortcut: String
    let isCompact: Bool
    let onSelectStep: (OnboardingStep) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: isCompact ? 10 : 20) {
            VStack(spacing: isCompact ? 5 : 10) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.accentColor.opacity(colorScheme == .dark ? 0.34 : 0.22),
                                    Color.indigo.opacity(colorScheme == .dark ? 0.14 : 0.08),
                                    Color.clear
                                ],
                                center: .center,
                                startRadius: 6,
                                endRadius: isCompact ? 32 : 54
                            )
                        )
                        .frame(width: isCompact ? 64 : 108, height: isCompact ? 64 : 108)

                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: isCompact ? 46 : 70, height: isCompact ? 46 : 70)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.18), radius: 12, y: 6)
                }

                VStack(spacing: isCompact ? 3 : 5) {
                    Text(OnboardingStep.welcome.title)
                        .font(.system(size: isCompact ? 19 : 25, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)

                    Text(OnboardingStep.welcome.subtitle)
                        .font(.system(size: isCompact ? 12 : 13.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                }
            }

            let cards = OnboardingBentoCard.cards(commandPaletteShortcut: commandPaletteShortcut)
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: isCompact ? 8 : 12),
                    GridItem(.flexible(), spacing: isCompact ? 8 : 12)
                ],
                spacing: isCompact ? 8 : 12
            ) {
                ForEach(cards) { card in
                    OnboardingBentoCardButton(card: card, isCompact: isCompact) {
                        onSelectStep(card.targetStep)
                    }
                }
            }
        }
    }
}

private struct OnboardingBentoCardButton: View {
    let card: OnboardingBentoCard
    let isCompact: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: isCompact ? 5 : 8) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(card.accent.color.opacity(colorScheme == .dark ? 0.24 : 0.14))
                            .frame(width: isCompact ? 26 : 32, height: isCompact ? 26 : 32)
                        Image(systemName: card.symbolName)
                            .font(.system(size: isCompact ? 12.5 : 14.5, weight: .semibold))
                            .foregroundStyle(card.accent.color)
                    }

                    Spacer(minLength: 4)

                    if let shortcut = card.shortcutBadge {
                        OnboardingKeycap(
                            text: shortcut,
                            accented: isHovering,
                            accentColor: card.accent.color
                        )
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isHovering ? card.accent.color : Color.secondary.opacity(0.55))
                        .offset(x: isHovering ? 1.5 : 0)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(card.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(isCompact ? 9 : 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        isHovering
                            ? card.accent.color.opacity(colorScheme == .dark ? 0.14 : 0.08)
                            : Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.72)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        isHovering
                            ? card.accent.color.opacity(0.42)
                            : Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08),
                        lineWidth: isHovering ? 1.0 : 0.75
                    )
            )
            .shadow(
                color: .black.opacity(isHovering ? (colorScheme == .dark ? 0.25 : 0.08) : 0.02),
                radius: isHovering ? 10 : 4,
                y: isHovering ? 4 : 1
            )
            .scaleEffect(isHovering ? 1.01 : 1.0)
            .animation(.snappy(duration: 0.16), value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Step 2: Interactive Mini Command Palette + Search

struct NavigationStageIllustration: View {
    let commandPaletteShortcut: String
    let isCompact: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedFilter: OnboardingPaletteFilter = .all

    private struct SampleRow: Identifiable {
        let id: String
        let icon: String
        let accent: OnboardingAccent
        let title: String
        let subtitle: String
        let badge: String?
        let shortcut: String?
    }

    private var sampleRows: [SampleRow] {
        switch selectedFilter {
        case .all:
            return [
                SampleRow(
                    id: "all-1",
                    icon: "folder.fill",
                    accent: .blue,
                    title: "Lucent",
                    subtitle: "~/Code/Lucent",
                    badge: String(localized: "高频"),
                    shortcut: nil
                ),
                SampleRow(
                    id: "all-2",
                    icon: "rectangle.split.2x1",
                    accent: .indigo,
                    title: String(localized: "开启双栏模式"),
                    subtitle: String(localized: "左右并排浏览两个目录"),
                    badge: nil,
                    shortcut: "⌥⌘D"
                ),
                SampleRow(
                    id: "all-3",
                    icon: "rectangle.stack.fill",
                    accent: .purple,
                    title: String(localized: "开发工作区"),
                    subtitle: String(localized: "3 个标签页 · 含双栏"),
                    badge: String(localized: "工作区"),
                    shortcut: nil
                )
            ]
        case .action:
            return [
                SampleRow(
                    id: "act-1",
                    icon: "rectangle.split.2x1",
                    accent: .indigo,
                    title: String(localized: "开启双栏模式"),
                    subtitle: String(localized: "左右并排浏览两个目录"),
                    badge: nil,
                    shortcut: "⌥⌘D"
                ),
                SampleRow(
                    id: "act-2",
                    icon: "info.circle",
                    accent: .indigo,
                    title: String(localized: "显示简介检查器"),
                    subtitle: String(localized: "查看当前选中文件的详细属性与预览"),
                    badge: nil,
                    shortcut: "⌘I"
                ),
                SampleRow(
                    id: "act-3",
                    icon: "terminal",
                    accent: .indigo,
                    title: String(localized: "在终端中打开当前目录"),
                    subtitle: String(localized: "使用偏好设置中的默认终端打开当前路径"),
                    badge: nil,
                    shortcut: nil
                )
            ]
        case .openTab:
            return [
                SampleRow(
                    id: "tab-1",
                    icon: "rectangle.split.2x1",
                    accent: .teal,
                    title: "Lucent",
                    subtitle: String(localized: "~/Code/Lucent · 双栏"),
                    badge: String(localized: "当前"),
                    shortcut: nil
                ),
                SampleRow(
                    id: "tab-2",
                    icon: "arrow.down.circle.fill",
                    accent: .teal,
                    title: String(localized: "下载"),
                    subtitle: "~/Downloads",
                    badge: nil,
                    shortcut: nil
                ),
                SampleRow(
                    id: "tab-3",
                    icon: "doc.text.fill",
                    accent: .teal,
                    title: String(localized: "文稿"),
                    subtitle: "~/Documents",
                    badge: nil,
                    shortcut: nil
                )
            ]
        case .workspace:
            return [
                SampleRow(
                    id: "ws-1",
                    icon: "rectangle.stack.fill",
                    accent: .purple,
                    title: String(localized: "开发工作区"),
                    subtitle: String(localized: "3 个标签页 · 含双栏"),
                    badge: String(localized: "工作区"),
                    shortcut: nil
                ),
                SampleRow(
                    id: "ws-2",
                    icon: "rectangle.stack.fill",
                    accent: .purple,
                    title: String(localized: "设计素材"),
                    subtitle: String(localized: "2 个标签页 · 画廊视图"),
                    badge: String(localized: "工作区"),
                    shortcut: nil
                ),
                SampleRow(
                    id: "ws-3",
                    icon: "rectangle.stack.fill",
                    accent: .purple,
                    title: String(localized: "日常整理"),
                    subtitle: String(localized: "2 个标签页 · 双栏"),
                    badge: String(localized: "工作区"),
                    shortcut: nil
                )
            ]
        case .favorite:
            return [
                SampleRow(
                    id: "fav-1",
                    icon: "star.fill",
                    accent: .orange,
                    title: "Projects",
                    subtitle: "~/Code/Projects",
                    badge: String(localized: "收藏"),
                    shortcut: nil
                ),
                SampleRow(
                    id: "fav-2",
                    icon: "star.fill",
                    accent: .orange,
                    title: String(localized: "设计稿"),
                    subtitle: "~/Documents/Design",
                    badge: String(localized: "收藏"),
                    shortcut: nil
                ),
                SampleRow(
                    id: "fav-3",
                    icon: "star.fill",
                    accent: .orange,
                    title: String(localized: "下载"),
                    subtitle: "~/Downloads",
                    badge: String(localized: "收藏"),
                    shortcut: nil
                )
            ]
        }
    }

    var body: some View {
        VStack(spacing: isCompact ? 10 : 12) {
            OnboardingStageSurface(accent: .indigo, isCompact: isCompact) {
                VStack(spacing: 0) {
                    // Mini search header
                    HStack(spacing: 8) {
                        Image(systemName: selectedFilter.symbolName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(selectedFilter.accent.color)
                            .frame(width: 18)

                        Text(selectedFilter.queryPreviewText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(selectedFilter == .all ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 6)

                        OnboardingKeycap(
                            text: commandPaletteShortcut,
                            accented: true,
                            accentColor: .indigo
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 8)

                    // Interactive prefix filter capsules
                    HStack(spacing: 6) {
                        ForEach(OnboardingPaletteFilter.allCases) { filter in
                            let isSelected = (filter == selectedFilter)
                            Button {
                                withAnimation(.snappy(duration: 0.16)) {
                                    selectedFilter = filter
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    if let prefix = filter.prefix {
                                        Text(verbatim: prefix)
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(isSelected ? filter.accent.color : .secondary)
                                    }
                                    Text(filter.title)
                                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                }
                                .foregroundStyle(isSelected ? filter.accent.color : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    Capsule()
                                        .fill(
                                            isSelected
                                                ? filter.accent.color.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                                : Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045)
                                        )
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            isSelected ? filter.accent.color.opacity(0.4) : Color.clear,
                                            lineWidth: 0.75
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)

                    Divider().opacity(0.6)

                    // Dynamic result rows
                    VStack(spacing: 3) {
                        ForEach(Array(sampleRows.enumerated()), id: \.element.id) { index, row in
                            let isHighlighted = (index == 0)
                            HStack(spacing: 9) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(row.accent.color.opacity(colorScheme == .dark ? 0.22 : 0.13))
                                        .frame(width: 24, height: 24)
                                    Image(systemName: row.icon)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(row.accent.color)
                                }

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(row.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(row.subtitle)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 6)

                                if let badge = row.badge {
                                    Text(badge)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(row.accent.color)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            row.accent.color.opacity(colorScheme == .dark ? 0.20 : 0.12),
                                            in: Capsule()
                                        )
                                }

                                if let shortcut = row.shortcut {
                                    OnboardingKeycap(text: shortcut)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, isCompact ? 5 : 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        isHighlighted
                                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.11)
                                            : Color.clear
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        isHighlighted ? Color.accentColor.opacity(0.30) : Color.clear,
                                        lineWidth: 0.75
                                    )
                            )
                        }
                    }
                    .padding(6)
                }
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.85 : 0.94))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.75)
                )
            }

            OnboardingHighlightStrip(
                points: [
                    OnboardingHighlightPoint(
                        id: "nav-palette",
                        iconName: "command",
                        title: String(localized: "前缀精准直达"),
                        detail: String(localized: "点击上方胶囊或键入 > @ # *，按访问频次排序"),
                        badge: commandPaletteShortcut,
                        accent: .indigo
                    ),
                    OnboardingHighlightPoint(
                        id: "nav-search",
                        iconName: "magnifyingglass",
                        title: String(localized: "独立双引擎搜索"),
                        detail: String(localized: "Spotlight 索引 + 实时遍历，支持按访达标签与种类筛选"),
                        badge: "⌘F",
                        accent: .blue
                    ),
                    OnboardingHighlightPoint(
                        id: "nav-path",
                        iconName: "character.cursor.ibeam",
                        title: String(localized: "可编辑路径栏"),
                        detail: String(localized: "随时聚焦地址栏，直接输入或粘贴路径快速跳转"),
                        badge: "⌘L",
                        accent: .teal
                    )
                ],
                isCompact: isCompact
            )
        }
    }
}

// MARK: - Step 3: Interactive Dual-Pane + Tabs + Workspace

struct MultitaskingStageIllustration: View {
    let isCompact: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var focusedPane: TabItem.Pane = .left

    var body: some View {
        VStack(spacing: isCompact ? 10 : 12) {
            OnboardingStageSurface(accent: .purple, isCompact: isCompact) {
                VStack(spacing: 0) {
                    // Mini tab bar + workspace badge + interactive Tab switch button
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            miniTabPill(
                                title: "Lucent",
                                icon: "rectangle.split.2x1",
                                isActive: true
                            )
                            miniTabPill(
                                title: String(localized: "下载"),
                                icon: "arrow.down.circle",
                                isActive: false
                            )
                        }

                        Spacer(minLength: 4)

                        HStack(spacing: 4) {
                            Image(systemName: "rectangle.stack.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.purple)
                            Text("开发工作区")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Color.purple.opacity(colorScheme == .dark ? 0.18 : 0.10),
                            in: Capsule()
                        )

                        Button {
                            withAnimation(.snappy(duration: 0.18)) {
                                focusedPane = (focusedPane == .left) ? .right : .left
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: "Tab")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                Text("切换焦点")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.accentColor.opacity(0.40), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.03))

                    Divider().opacity(0.6)

                    // Dual panes
                    HStack(spacing: 0) {
                        leftPanePreview
                        splitHandle
                        rightPanePreview
                    }
                    .frame(height: isCompact ? 132 : 148)

                    Divider().opacity(0.6)

                    // Mini status bar showing active focus + view mode shortcuts
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 6, height: 6)
                            Text(focusedPane == .left
                                 ? String(localized: "当前焦点：左栏（列表就地展开）")
                                 : String(localized: "当前焦点：右栏（图标视图）"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 4)

                        HStack(spacing: 4) {
                            viewModeBadge("square.grid.2x2", active: focusedPane == .right)
                            viewModeBadge("list.bullet", active: focusedPane == .left)
                            viewModeBadge("rectangle.split.3x1", active: false)
                            viewModeBadge("squares.below.rectangle", active: false)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.02))
                }
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.85 : 0.94))
                )
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.75)
                )
            }

            OnboardingHighlightStrip(
                points: [
                    OnboardingHighlightPoint(
                        id: "mt-dual",
                        iconName: "rectangle.split.2x1",
                        title: String(localized: "双栏并排整理"),
                        detail: String(localized: "左右独立路径与拖拽互传，按 Tab 瞬间切换活动栏"),
                        badge: "⌥⌘D",
                        accent: .purple
                    ),
                    OnboardingHighlightPoint(
                        id: "mt-views",
                        iconName: "list.bullet.indent",
                        title: String(localized: "四视图按目录记忆"),
                        detail: String(localized: "图标/列表/分栏/画廊独立记忆，列表支持就地展开目录"),
                        badge: "⌥⌘1~4",
                        accent: .indigo
                    ),
                    OnboardingHighlightPoint(
                        id: "mt-workspace",
                        iconName: "rectangle.stack",
                        title: String(localized: "工作区一键还原"),
                        detail: String(localized: "保存多标签与双栏项目现场，下次一键完整恢复"),
                        badge: "⇧⌘S",
                        accent: .blue
                    )
                ],
                isCompact: isCompact
            )
        }
    }

    private func miniTabPill(title: String, icon: String, isActive: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
            Text(title)
                .font(.system(size: 10.5, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? .primary : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive ? Color(nsColor: .controlBackgroundColor) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isActive ? Color.primary.opacity(0.10) : Color.clear, lineWidth: 0.75)
        )
    }

    private var splitHandle: some View {
        ZStack {
            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 1)
            Capsule()
                .fill(Color.primary.opacity(0.25))
                .frame(width: 3, height: 22)
        }
        .frame(width: 7)
    }

    private var leftPanePreview: some View {
        let isFocused = (focusedPane == .left)
        return VStack(spacing: 0) {
            Rectangle()
                .fill(isFocused ? Color.accentColor : Color.clear)
                .frame(height: 2)

            HStack(spacing: 5) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.blue)
                Text(verbatim: "~/Projects")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isFocused ? .primary : .secondary)
                Spacer()
                Image(systemName: "list.bullet")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isFocused ? Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.07) : Color.clear)

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 3) {
                paneListRow(disclosure: "chevron.down", icon: "folder.fill", tint: .blue, name: "Views", size: "—", indent: 0, selected: false)
                paneListRow(disclosure: nil, icon: "swift", tint: .orange, name: "ContentView.swift", size: "14 KB", indent: 14, selected: isFocused)
                paneListRow(disclosure: nil, icon: "doc.text", tint: .secondary, name: "DualPaneView.swift", size: "11 KB", indent: 14, selected: false)
                paneListRow(disclosure: "chevron.right", icon: "folder.fill", tint: .blue, name: "Services", size: "—", indent: 0, selected: false)
            }
            .padding(6)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isFocused ? Color.clear : Color.primary.opacity(0.02))
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.18)) {
                focusedPane = .left
            }
        }
    }

    private func paneListRow(
        disclosure: String?,
        icon: String,
        tint: Color,
        name: String,
        size: String,
        indent: CGFloat,
        selected: Bool
    ) -> some View {
        HStack(spacing: 5) {
            if let disclosure {
                Image(systemName: disclosure)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 9)
            } else {
                Spacer().frame(width: 9)
            }

            Image(systemName: icon)
                .font(.system(size: 10.5))
                .foregroundStyle(selected ? .white : tint)
                .frame(width: 13)

            Text(verbatim: name)
                .font(.system(size: 10.5, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? .white : .primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Text(verbatim: size)
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(selected ? Color.white.opacity(0.82) : .secondary)
        }
        .padding(.leading, indent)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(selected ? Color.accentColor : Color.clear)
        )
    }

    private var rightPanePreview: some View {
        let isFocused = (focusedPane == .right)
        return VStack(spacing: 0) {
            Rectangle()
                .fill(isFocused ? Color.accentColor : Color.clear)
                .frame(height: 2)

            HStack(spacing: 5) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 10))
                    .foregroundStyle(.purple)
                Text(verbatim: "~/Assets")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isFocused ? .primary : .secondary)
                Spacer()
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isFocused ? Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.07) : Color.clear)

            Divider().opacity(0.5)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                miniGridTile(icon: "photo.fill", tint: .pink, name: "Hero.png", selected: isFocused)
                miniGridTile(icon: "sparkles.rectangle.stack", tint: .purple, name: "Icon.svg", selected: false)
                miniGridTile(icon: "doc.richtext.fill", tint: .orange, name: "Spec.pdf", selected: false)
                miniGridTile(icon: "doc.text.fill", tint: .teal, name: "Notes.md", selected: false)
            }
            .padding(7)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isFocused ? Color.clear : Color.primary.opacity(0.02))
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.18)) {
                focusedPane = .right
            }
        }
    }

    private func miniGridTile(icon: String, tint: Color, name: String, selected: Bool) -> some View {
        VStack(spacing: 3) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.13))
                    .frame(height: isCompact ? 26 : 30)
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(tint)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )

            Text(verbatim: name)
                .font(.system(size: 9.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .white : .primary)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(selected ? Color.accentColor : Color.clear)
                )
        }
    }

    private func viewModeBadge(_ symbol: String, active: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(active ? Color.accentColor : .secondary)
            .frame(width: 20, height: 17)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13) : Color.primary.opacity(0.05))
            )
    }
}

// MARK: - Step 4: Zero-Dependency Preview & Productivity Toolbox

struct PreviewAndToolsStageIllustration: View {
    let isCompact: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: OnboardingPreviewDemoTab = .markdown

    var body: some View {
        VStack(spacing: isCompact ? 10 : 12) {
            OnboardingStageSurface(accent: .teal, isCompact: isCompact) {
                VStack(spacing: 10) {
                    // Interactive 4-tab bar
                    HStack(spacing: 6) {
                        ForEach(OnboardingPreviewDemoTab.allCases) { tab in
                            let isSelected = (tab == selectedTab)
                            Button {
                                withAnimation(.snappy(duration: 0.18)) {
                                    selectedTab = tab
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: tab.symbolName)
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(tab.title)
                                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                }
                                .foregroundStyle(isSelected ? Color.teal : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(
                                    Capsule()
                                        .fill(
                                            isSelected
                                                ? Color.teal.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                                : Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045)
                                        )
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(isSelected ? Color.teal.opacity(0.42) : Color.clear, lineWidth: 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer(minLength: 0)

                        OnboardingKeycap(text: "Space")
                    }

                    // Demo canvas
                    ZStack {
                        switch selectedTab {
                        case .markdown:
                            markdownPreviewDemo
                                .transition(.opacity)
                        case .code:
                            codePreviewDemo
                                .transition(.opacity)
                        case .archive:
                            archivePreviewDemo
                                .transition(.opacity)
                        case .batch:
                            batchOperationsDemo
                                .transition(.opacity)
                        }
                    }
                    .frame(height: isCompact ? 136 : 152)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.85 : 0.94))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.75)
                    )
                }
            }

            OnboardingHighlightStrip(
                points: [
                    OnboardingHighlightPoint(
                        id: "pt-preview",
                        iconName: "eye",
                        title: String(localized: "原生多格式预览"),
                        detail: String(localized: "图片、PDF、Word、Excel、代码高亮与压缩包免解压查看"),
                        badge: "Space",
                        accent: .teal
                    ),
                    OnboardingHighlightPoint(
                        id: "pt-tools",
                        iconName: "wand.and.stars",
                        title: String(localized: "效率工具箱"),
                        detail: String(localized: "多选悬浮批量重命名、右键图片处理与剪贴板粘贴存文件"),
                        badge: nil,
                        accent: .orange
                    ),
                    OnboardingHighlightPoint(
                        id: "pt-inspector",
                        iconName: "info.circle",
                        title: String(localized: "原生简介检查器"),
                        detail: String(localized: "访达彩色标签、文件夹递归大小与 SHA-256 校验值"),
                        badge: "⌘I",
                        accent: .blue
                    )
                ],
                isCompact: isCompact
            )
        }
    }

    private var markdownPreviewDemo: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label {
                    Text(verbatim: "ReleaseNotes.md")
                        .font(.system(size: 11, weight: .semibold))
                } icon: {
                    Image(systemName: "doc.richtext")
                        .foregroundStyle(.teal)
                }
                Spacer()
                stageBadge(String(localized: "原生渲染"), color: .teal)
            }

            Divider().opacity(0.55)

            VStack(alignment: .leading, spacing: 6) {
                Text("Lucent 1.0 亮点")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.primary)

                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.teal)
                        .frame(width: 3, height: 16)
                    Text("零第三方依赖，支持 PDF、Word、Excel 与 Markdown 即开即看。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 12) {
                    checklistBadge(String(localized: "连续分页 PDF"))
                    checklistBadge(String(localized: "多工作表 Excel"))
                    checklistBadge(String(localized: "Quick Look 回退"))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func checklistBadge(_ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(.teal)
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.teal.opacity(colorScheme == .dark ? 0.16 : 0.09), in: Capsule())
    }

    private var codePreviewDemo: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label {
                    Text(verbatim: "FileEntry.swift")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                } icon: {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .foregroundStyle(.indigo)
                }
                Spacer()
                stageBadge(String(localized: "语法高亮 · JSON 格式化"), color: .indigo)
            }

            Divider().opacity(0.55)

            VStack(alignment: .leading, spacing: 3.5) {
                codeLine("01", parts: [("struct ", .purple), ("FileEntry", .teal), (": Identifiable, Sendable {", .primary)])
                codeLine("02", parts: [("    let ", .purple), ("url", .primary), (": ", .secondary), ("URL", .teal)])
                codeLine("03", parts: [("    let ", .purple), ("checksum", .primary), (": ", .secondary), ("\"sha256\"", .orange)])
                codeLine("04", parts: [("    // Zero external dependencies", .secondary)])
                codeLine("05", parts: [("}", .primary)])
            }
            .font(.system(size: 11, design: .monospaced))
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func codeLine(_ number: String, parts: [(String, Color)]) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: number)
                .foregroundStyle(.tertiary)
                .frame(width: 24, alignment: .leading)
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                Text(verbatim: part.0)
                    .foregroundStyle(part.1)
            }
            Spacer(minLength: 0)
        }
    }

    private var archivePreviewDemo: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label {
                    Text(verbatim: "Lucent-v1.0-arm64.zip")
                        .font(.system(size: 11, weight: .semibold))
                } icon: {
                    Image(systemName: "doc.zipper")
                        .foregroundStyle(.orange)
                }
                Spacer()
                stageBadge(String(localized: "免解压目录树预览"), color: .orange)
            }

            Divider().opacity(0.55)

            VStack(alignment: .leading, spacing: 4) {
                archiveTreeRow(disclosure: "chevron.down", icon: "folder.fill", tint: .blue, name: "FileManage.app/", meta: "18.4 MB", indent: 0)
                archiveTreeRow(disclosure: "chevron.down", icon: "folder.fill", tint: .blue, name: "Contents/", meta: "12.1 MB", indent: 14)
                archiveTreeRow(disclosure: nil, icon: "doc.text", tint: .teal, name: "Info.plist", meta: "2.6 KB", indent: 28)
                archiveTreeRow(disclosure: nil, icon: "doc.richtext", tint: .indigo, name: "README.md", meta: "11.8 KB", indent: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func archiveTreeRow(
        disclosure: String?,
        icon: String,
        tint: Color,
        name: String,
        meta: String,
        indent: CGFloat
    ) -> some View {
        HStack(spacing: 5) {
            if let disclosure {
                Image(systemName: disclosure)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
            } else {
                Spacer().frame(width: 10)
            }
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(tint)
            Text(verbatim: name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
            Spacer()
            Text(verbatim: meta)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.leading, indent)
    }

    private var batchOperationsDemo: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                batchRow(from: "IMG_1024.png", to: "Banner_01.png")
                batchRow(from: "IMG_1025.png", to: "Banner_02.png")
                batchRow(from: "IMG_1026.png", to: "Banner_03.png")
                Spacer(minLength: 0)
            }
            .padding(11)

            // Floating QuickActionBar capsule mockup
            HStack(spacing: 8) {
                Text("已选 3 项 · 4.2 MB")
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)

                Divider().frame(height: 11)

                Image(systemName: "pencil")
                    .foregroundStyle(Color.accentColor)
                Image(systemName: "archivebox")
                    .foregroundStyle(.primary)
                Image(systemName: "doc.on.doc")
                    .foregroundStyle(.primary)
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 8, y: 3)
            .padding(.bottom, 8)
        }
    }

    private func batchRow(from: String, to: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.accentColor)
            Text(verbatim: from)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .strikethrough(true, color: .secondary.opacity(0.6))
            Image(systemName: "arrow.right")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.teal)
            Text(verbatim: to)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08))
        )
    }

    private func stageBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(color.opacity(colorScheme == .dark ? 0.20 : 0.11), in: Capsule())
    }
}

// MARK: - Step 5: Smart Cleanup, LAN & System Integration

struct CleanupAndIntegrationStageIllustration: View {
    let isCompact: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: isCompact ? 10 : 12) {
            OnboardingStageSurface(accent: .green, isCompact: isCompact) {
                VStack(spacing: isCompact ? 8 : 10) {
                    // StorageOverviewCard-inspired visual
                    storageMiniCard

                    // Bottom two mini integration cards
                    HStack(spacing: isCompact ? 8 : 10) {
                        statusBarMiniCard
                        connectServerMiniCard
                    }
                }
            }

            OnboardingHighlightStrip(
                points: [
                    OnboardingHighlightPoint(
                        id: "ci-cleanup",
                        iconName: "checkmark.shield.fill",
                        title: String(localized: "12 类智能释放空间"),
                        detail: String(localized: "区分「可放心清除」与「由你决定」，安全护航且支持撤销"),
                        badge: nil,
                        accent: .green
                    ),
                    OnboardingHighlightPoint(
                        id: "ci-lan",
                        iconName: "bonjour",
                        title: String(localized: "局域网 & 菜单栏"),
                        detail: String(localized: "Bonjour 发现 SMB/WebDAV/FTP，菜单栏常驻最近文件"),
                        badge: "⌘E",
                        accent: .blue
                    ),
                    OnboardingHighlightPoint(
                        id: "ci-settings",
                        iconName: "gearshape.fill",
                        title: String(localized: "系统深度集成"),
                        detail: String(localized: "在设置中检查完全磁盘访问权限，或接管「在访达中显示」"),
                        badge: "⌘,",
                        accent: .orange
                    )
                ],
                isCompact: isCompact
            )
        }
    }

    private var storageMiniCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "128.4 GB")
                        .font(.system(size: isCompact ? 16 : 18, weight: .bold))
                        .monospacedDigit()
                    Text("可用 · Macintosh HD")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 11))
                    Text("可放心清除 · 14.6 GB")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(.green)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Color.green.opacity(colorScheme == .dark ? 0.20 : 0.12), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.green.opacity(0.32), lineWidth: 0.75)
                )
            }

            // Segmented storage bar with diagonal-stripe reclaimable overlay
            GeometryReader { proxy in
                let w = max(0, proxy.size.width)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.08))

                    HStack(spacing: 1) {
                        Rectangle().fill(Color.indigo).frame(width: w * 0.28)
                        Rectangle().fill(Color.blue).frame(width: w * 0.18)
                        Rectangle().fill(Color.teal).frame(width: w * 0.11)
                        Rectangle().fill(Color.orange).frame(width: w * 0.12)
                        Rectangle().fill(Color.pink).frame(width: w * 0.05)
                        Spacer(minLength: 0)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.green.opacity(0.84))
                        OnboardingDiagonalStripePattern()
                            .stroke(Color.white.opacity(0.34), lineWidth: 1.5)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.green, lineWidth: 1)
                    }
                    .frame(width: max(20, w * 0.16), height: 15)
                }
            }
            .frame(height: 15)

            HStack(spacing: 12) {
                storageLegendDot(color: .indigo, label: String(localized: "用户文件"))
                storageLegendDot(color: .blue, label: String(localized: "应用程序"))
                storageLegendDot(color: .orange, label: String(localized: "系统数据"))
                storageLegendDot(color: .green, label: String(localized: "可释放空间"))
                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.85 : 0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.75)
        )
    }

    private func storageLegendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var statusBarMiniCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.blue)
                Text("顶部菜单栏最近文件")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer()
            }

            VStack(spacing: 4) {
                miniRecentFileRow(icon: "doc.richtext.fill", tint: .purple, name: "Design_v2.fig", meta: "4.8 MB")
                miniRecentFileRow(icon: "doc.text.fill", tint: .red, name: "Report_Q4.pdf", meta: "1.2 MB")
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.82 : 0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.75)
        )
    }

    private func miniRecentFileRow(icon: String, tint: Color, name: String, meta: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10.5))
                .foregroundStyle(tint)
            Text(verbatim: name)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(verbatim: meta)
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.035), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var connectServerMiniCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.teal)
                Text("连接服务器")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                OnboardingKeycap(text: "⌘E")
            }

            VStack(spacing: 4) {
                miniServerRow(host: "NAS.local", proto: "SMB", color: .blue)
                miniServerRow(host: "Studio.local", proto: "WebDAV / FTP", color: .teal)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.82 : 0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.75)
        )
    }

    private func miniServerRow(host: String, proto: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.green)
                .frame(width: 5.5, height: 5.5)
            Text(verbatim: host)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(verbatim: proto)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(color.opacity(colorScheme == .dark ? 0.20 : 0.11), in: Capsule())
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.035), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

private struct OnboardingDiagonalStripePattern: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let spacing: CGFloat = 6
        let height = rect.height
        var x: CGFloat = -height
        while x < rect.width + height {
            path.move(to: CGPoint(x: x, y: height))
            path.addLine(to: CGPoint(x: x + height, y: 0))
            x += spacing
        }
        return path
    }
}
