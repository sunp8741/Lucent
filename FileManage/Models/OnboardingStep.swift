import Foundation

/// 引导界面语义强调色标识（保持 Model 层零 SwiftUI 依赖）。
enum OnboardingAccent: String, Hashable, Sendable {
    case blue
    case indigo
    case purple
    case teal
    case green
    case orange
}

/// 首次使用引导的 5 个交互步骤。
enum OnboardingStep: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case welcome = 0
    case navigation = 1
    case multitasking = 2
    case previewAndTools = 3
    case cleanupAndIntegration = 4

    var id: Int { rawValue }

    /// 1-based 步骤编号。
    var stepNumber: Int { rawValue + 1 }

    static var totalCount: Int { allCases.count }

    var isFirst: Bool { self == .welcome }
    var isLast: Bool { self == .cleanupAndIntegration }

    var previous: OnboardingStep? {
        OnboardingStep(rawValue: rawValue - 1)
    }

    var next: OnboardingStep? {
        OnboardingStep(rawValue: rawValue + 1)
    }

    var symbolName: String {
        switch self {
        case .welcome: "sparkles"
        case .navigation: "command"
        case .multitasking: "rectangle.split.2x1"
        case .previewAndTools: "eye"
        case .cleanupAndIntegration: "internaldrive"
        }
    }

    var accent: OnboardingAccent {
        switch self {
        case .welcome: .blue
        case .navigation: .indigo
        case .multitasking: .purple
        case .previewAndTools: .teal
        case .cleanupAndIntegration: .green
        }
    }

    /// 顶部胶囊进度条悬停提示与紧凑标题。
    var shortTitle: String {
        switch self {
        case .welcome: String(localized: "欢迎")
        case .navigation: String(localized: "快速跳转")
        case .multitasking: String(localized: "双栏与工作区")
        case .previewAndTools: String(localized: "预览与工具")
        case .cleanupAndIntegration: String(localized: "清理与集成")
        }
    }

    var title: String {
        switch self {
        case .welcome:
            String(localized: "欢迎使用 Lucent")
        case .navigation:
            String(localized: "全局快速跳转 & 双引擎搜索")
        case .multitasking:
            String(localized: "双栏并排 & 多标签工作区")
        case .previewAndTools:
            String(localized: "零依赖内置预览 & 效率工具箱")
        case .cleanupAndIntegration:
            String(localized: "智能清理、局域网与深度集成")
        }
    }

    var subtitle: String {
        switch self {
        case .welcome:
            String(localized: "专为 macOS 原生打造的轻快文件管理器，点击下方卡片可直达对应亮点。")
        case .navigation:
            String(localized: "键入关键词瞬间直达高频目录、标签与操作，搭配独立双引擎搜索全盘定位文件。")
        case .multitasking:
            String(localized: "左右双栏高效对照整理，按目录记住视图与排序，工作区一键还原整套项目布局。")
        case .previewAndTools:
            String(localized: "零第三方依赖直接预览文档、代码与压缩包，并内置批量重命名、图片处理与简介检查器。")
        case .cleanupAndIntegration:
            String(localized: "12 类智能磁盘清理安全可控，配合局域网挂载与顶部菜单栏随时取用最近文件。")
        }
    }

    var primaryButtonTitle: String {
        switch self {
        case .welcome: String(localized: "开始探索")
        case .navigation, .multitasking, .previewAndTools: String(localized: "下一步")
        case .cleanupAndIntegration: String(localized: "开始使用")
        }
    }

    var tryActionTitle: String? {
        switch self {
        case .welcome: nil
        case .navigation: String(localized: "体验快速跳转")
        case .multitasking: String(localized: "开启双栏试试")
        case .previewAndTools: String(localized: "打开简介检查器")
        case .cleanupAndIntegration: String(localized: "前往释放空间")
        }
    }

    var tryActionSymbolName: String? {
        switch self {
        case .welcome: nil
        case .navigation: "command"
        case .multitasking: "rectangle.split.2x1"
        case .previewAndTools: "info.circle"
        case .cleanupAndIntegration: "sparkles"
        }
    }
}

/// 欢迎页 4 张特色亮点 Bento 卡片描述。
struct OnboardingBentoCard: Identifiable, Hashable, Sendable {
    let targetStep: OnboardingStep
    let title: String
    let subtitle: String
    let symbolName: String
    let shortcutBadge: String?
    let accent: OnboardingAccent

    var id: OnboardingStep { targetStep }

    static func cards(commandPaletteShortcut: String) -> [OnboardingBentoCard] {
        [
            OnboardingBentoCard(
                targetStep: .navigation,
                title: String(localized: "快速跳转"),
                subtitle: String(localized: "模糊直达高频目录、标签、工作区与常用操作"),
                symbolName: "command",
                shortcutBadge: commandPaletteShortcut,
                accent: .indigo
            ),
            OnboardingBentoCard(
                targetStep: .multitasking,
                title: String(localized: "双栏与工作区"),
                subtitle: String(localized: "左右并排浏览与四种视图，工作区一键还原"),
                symbolName: "rectangle.split.2x1",
                shortcutBadge: "⌥⌘D",
                accent: .purple
            ),
            OnboardingBentoCard(
                targetStep: .previewAndTools,
                title: String(localized: "零依赖预览与工具"),
                subtitle: String(localized: "多格式内置预览、免解压看包与批量处理"),
                symbolName: "eye",
                shortcutBadge: "Space",
                accent: .teal
            ),
            OnboardingBentoCard(
                targetStep: .cleanupAndIntegration,
                title: String(localized: "智能清理与集成"),
                subtitle: String(localized: "12 类磁盘清理、局域网挂载与菜单栏常驻"),
                symbolName: "internaldrive",
                shortcutBadge: "⌘E",
                accent: .green
            )
        ]
    }
}

/// 引导步骤下方的精炼功能要点。
struct OnboardingHighlightPoint: Identifiable, Hashable, Sendable {
    let id: String
    let iconName: String
    let title: String
    let detail: String
    let badge: String?
    let accent: OnboardingAccent
}

/// 步骤 2 迷你命令面板交互式前缀过滤项。
enum OnboardingPaletteFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case action
    case openTab
    case workspace
    case favorite

    var id: String { rawValue }

    var prefix: String? {
        switch self {
        case .all: nil
        case .action: ">"
        case .openTab: "@"
        case .workspace: "#"
        case .favorite: "*"
        }
    }

    var title: String {
        switch self {
        case .all: String(localized: "全部")
        case .action: String(localized: "操作")
        case .openTab: String(localized: "commandPalette.category.openTab", defaultValue: "标签")
        case .workspace: String(localized: "工作区")
        case .favorite: String(localized: "收藏")
        }
    }

    var queryPreviewText: String {
        switch self {
        case .all: String(localized: "搜索目录、收藏、标签、工作区或操作…")
        case .action: String(localized: "> 双栏 / 新建 / 检查器…")
        case .openTab: String(localized: "@ 已打开的标签页…")
        case .workspace: String(localized: "# 已保存的工作区布局…")
        case .favorite: String(localized: "* 侧边栏个人收藏…")
        }
    }

    var symbolName: String {
        switch self {
        case .all: "magnifyingglass"
        case .action: "bolt.fill"
        case .openTab: "macwindow"
        case .workspace: "rectangle.stack"
        case .favorite: "star.fill"
        }
    }

    var accent: OnboardingAccent {
        switch self {
        case .all: .indigo
        case .action: .indigo
        case .openTab: .teal
        case .workspace: .purple
        case .favorite: .orange
        }
    }
}

/// 步骤 4 迷你内置预览与效率工具交互标签。
enum OnboardingPreviewDemoTab: String, CaseIterable, Identifiable, Sendable {
    case markdown
    case code
    case archive
    case batch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .markdown: "Markdown"
        case .code: String(localized: "代码")
        case .archive: String(localized: "压缩包")
        case .batch: String(localized: "批量操作")
        }
    }

    var symbolName: String {
        switch self {
        case .markdown: "doc.richtext"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .archive: "doc.zipper"
        case .batch: "slider.horizontal.3"
        }
    }
}
