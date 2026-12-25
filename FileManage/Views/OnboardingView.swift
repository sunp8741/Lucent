import AppKit
import SwiftUI

// MARK: - Window-Scoped Keyboard Monitor

/// 引导展示期间的键盘事件判定策略（纯函数，便于单元测试）。
enum OnboardingKeyEventPolicy {
    enum Action: Equatable {
        case passThroughSystemShortcut
        case dismiss
        case previousStep
        case nextOrFinishStep
        case consume
    }

    /// 显式白名单放行应用级系统快捷键：`⌘Q`、`⌘H`、`⌥⌘H`、`⌘M`、`⌘,`、`⌘N`。
    static func isAllowedSystemShortcut(
        _ event: NSEvent,
        flags: NSEvent.ModifierFlags
    ) -> Bool {
        let baseChar = event.characters(byApplyingModifiers: [])?.lowercased()
        let ignoringChar = event.charactersIgnoringModifiers?.lowercased()

        func matches(_ key: String) -> Bool {
            ignoringChar == key || baseChar == key
        }

        if flags == .command {
            return matches("q")
                || matches("h")
                || matches("m")
                || matches(",")
                || matches("n")
        }
        if flags == [.command, .option] {
            return matches("h")
        }
        return false
    }

    static func evaluate(_ event: NSEvent) -> Action {
        let flags = event.modifierFlags.intersection(KeyboardShortcutBinding.supportedModifierMask)

        if isAllowedSystemShortcut(event, flags: flags) {
            return .passThroughSystemShortcut
        }

        if flags.isEmpty {
            switch event.keyCode {
            case 53: // Esc
                return .dismiss
            case 123: // Left arrow
                return .previousStep
            case 124, 36, 76: // Right arrow / Return / Keypad Enter
                return .nextOrFinishStep
            default:
                break
            }
        }

        // 其余所有非白名单 keyDown 一律吞掉，防止穿透到底层视图触发 Type-ahead、Quick Look 或后台业务快捷键。
        return .consume
    }
}

/// 挂载在新手引导卡片上的窗口级键盘监听器：
/// - 严格校验 `event.window === hostingWindow`、`app.isOnboardingPresented == true` 与当前 `presentationID`；
/// - 避开 IME 组字态；
/// - 显式白名单放行系统快捷键（`⌘Q`/`⌘H`/`⌥⌘H`/`⌘M`/`⌘,`/`⌘N`）；
/// - 处理 `Esc`（关闭并标记完成）、`←`（上一步）、`→`/`Return`/`KeypadEnter`（下一步或完成）；
/// - 其余所有非白名单按键一律消费（返回 `nil`），彻底防止穿透到底层文件视图或后台菜单；
/// - 在脱离窗口、`dismantleNSView` 与 `deinit` 严格注销 monitor 并清空回调闭包。
private struct OnboardingWindowMonitor: NSViewRepresentable {
    let app: AppState
    let presentationID: Int
    let onPrevious: () -> Void
    let onNextOrFinish: () -> Void
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> MonitorHostView {
        let view = MonitorHostView()
        view.app = app
        view.presentationID = presentationID
        view.onPrevious = onPrevious
        view.onNextOrFinish = onNextOrFinish
        view.onDismiss = onDismiss
        return view
    }

    func updateNSView(_ nsView: MonitorHostView, context: Context) {
        nsView.app = app
        nsView.presentationID = presentationID
        nsView.onPrevious = onPrevious
        nsView.onNextOrFinish = onNextOrFinish
        nsView.onDismiss = onDismiss
    }

    static func dismantleNSView(_ nsView: MonitorHostView, coordinator: ()) {
        nsView.removeMonitor()
        nsView.onPrevious = nil
        nsView.onNextOrFinish = nil
        nsView.onDismiss = nil
    }

    final class MonitorHostView: NSView {
        weak var app: AppState?
        var presentationID: Int = 0
        var onPrevious: (() -> Void)?
        var onNextOrFinish: (() -> Void)?
        var onDismiss: (() -> Void)?
        private var monitor: Any?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                removeMonitor()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installMonitorIfNeeded()
            }
        }

        private func installMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      let app = self.app,
                      app.isOnboardingPresented,
                      app.onboardingPresentationID == self.presentationID,
                      let hostingWindow = self.window,
                      event.window === hostingWindow
                else {
                    return event
                }

                // IME 组字期间放行，避免误拦截输入法候选确认或取消。
                if let textView = hostingWindow.firstResponder as? NSTextView,
                   textView.hasMarkedText() {
                    return event
                }

                switch OnboardingKeyEventPolicy.evaluate(event) {
                case .passThroughSystemShortcut:
                    return event
                case .dismiss:
                    self.onDismiss?()
                    return nil
                case .previousStep:
                    self.onPrevious?()
                    return nil
                case .nextOrFinishStep:
                    self.onNextOrFinish?()
                    return nil
                case .consume:
                    return nil
                }
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            onPrevious = nil
            onNextOrFinish = nil
            onDismiss = nil
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}

// MARK: - Top-Level Overlay

/// 挂载在 `ContentView` 最外层的首次使用新手引导覆盖层。
struct OnboardingOverlay: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if app.isOnboardingPresented {
                Color.black
                    .opacity(colorScheme == .dark ? 0.44 : 0.22)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .transition(.opacity)

                GeometryReader { proxy in
                    let cardWidth = min(756, max(560, proxy.size.width - 48))
                    let cardHeight = min(566, max(380, proxy.size.height - 32))
                    let isCompact = cardHeight < 495 || cardWidth < 680

                    OnboardingCard(
                        app: app,
                        presentationID: app.onboardingPresentationID,
                        cardWidth: cardWidth,
                        cardHeight: cardHeight,
                        isCompact: isCompact
                    )
                    .id(app.onboardingPresentationID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.snappy(duration: 0.2), value: app.isOnboardingPresented)
        .allowsHitTesting(app.isOnboardingPresented)
    }
}

// MARK: - Onboarding Card

private struct OnboardingCard: View {
    let app: AppState
    let presentationID: Int
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let isCompact: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var currentStep: OnboardingStep = .welcome
    @State private var isHoveringClose = false

    var body: some View {
        styledCard
            .background(
                OnboardingWindowMonitor(
                    app: app,
                    presentationID: presentationID,
                    onPrevious: goPrevious,
                    onNextOrFinish: goNextOrFinish,
                    onDismiss: dismissCompleted
                )
                .frame(width: 0, height: 0)
            )
    }

    @ViewBuilder
    private var styledCard: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if #available(macOS 26.0, *) {
            cardContent
                .frame(width: cardWidth, height: cardHeight)
                .glassEffect(.regular, in: shape)
                .overlay(
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.11),
                        lineWidth: 0.75
                    )
                )
                .shadow(
                    color: .black.opacity(colorScheme == .dark ? 0.46 : 0.22),
                    radius: 32,
                    y: 14
                )
        } else {
            cardContent
                .frame(width: cardWidth, height: cardHeight)
                .background(.regularMaterial, in: shape)
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12),
                        lineWidth: 0.75
                    )
                )
                .shadow(
                    color: .black.opacity(colorScheme == .dark ? 0.48 : 0.24),
                    radius: 32,
                    y: 14
                )
        }
    }

    private var cardContent: some View {
        VStack(spacing: 0) {
            topNavigationBar
            Divider().opacity(0.55)

            ScrollView(.vertical, showsIndicators: isCompact) {
                stepContent
                    .padding(.horizontal, isCompact ? 18 : 24)
                    .padding(.vertical, isCompact ? 10 : 16)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.55)
            footerBar
        }
    }

    // MARK: - Top 5-Step Progress Capsules + Close Button

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            Text(verbatim: "\(currentStep.stepNumber) / \(OnboardingStep.totalCount)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases) { step in
                    stepCapsuleButton(for: step)
                }
            }

            Spacer(minLength: 4)

            HStack {
                Spacer(minLength: 0)
                Button {
                    dismissCompleted()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isHoveringClose ? .primary : .secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            Circle()
                                .fill(Color.primary.opacity(isHoveringClose ? 0.12 : 0.05))
                        )
                }
                .buttonStyle(.plain)
                .onHover { isHoveringClose = $0 }
                .help("关闭引导")
            }
            .frame(width: 42, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .frame(height: isCompact ? 42 : 48)
    }

    private func stepCapsuleButton(for step: OnboardingStep) -> some View {
        let isCurrent = (step == currentStep)
        let isVisited = (step.rawValue < currentStep.rawValue)

        return Button {
            selectStep(step)
        } label: {
            ZStack {
                if isCurrent {
                    HStack(spacing: 5) {
                        Image(systemName: step.symbolName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(step.accent.color)
                        Text(step.shortTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(step.accent.color)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(
                        Capsule()
                            .fill(step.accent.color.opacity(colorScheme == .dark ? 0.24 : 0.14))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(step.accent.color.opacity(0.42), lineWidth: 0.75)
                    )
                } else {
                    Capsule()
                        .fill(
                            isVisited
                                ? Color.accentColor.opacity(colorScheme == .dark ? 0.55 : 0.45)
                                : Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.14)
                        )
                        .frame(width: 24, height: 7)
                }
            }
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(step.shortTitle)
        .animation(.snappy(duration: 0.2), value: currentStep)
    }

    // MARK: - Step Content

    @ViewBuilder
    private var stepContent: some View {
        VStack(alignment: .leading, spacing: isCompact ? 10 : 14) {
            if currentStep != .welcome {
                stepHeader
            }

            Group {
                switch currentStep {
                case .welcome:
                    WelcomeOnboardingStage(
                        commandPaletteShortcut: app.settings.commandPaletteShortcut.displayString,
                        isCompact: isCompact,
                        onSelectStep: selectStep
                    )

                case .navigation:
                    NavigationStageIllustration(
                        commandPaletteShortcut: app.settings.commandPaletteShortcut.displayString,
                        isCompact: isCompact
                    )

                case .multitasking:
                    MultitaskingStageIllustration(isCompact: isCompact)

                case .previewAndTools:
                    PreviewAndToolsStageIllustration(isCompact: isCompact)

                case .cleanupAndIntegration:
                    CleanupAndIntegrationStageIllustration(isCompact: isCompact)
                }
            }
            .id(currentStep)
            .transition(.opacity)
        }
        .animation(.snappy(duration: 0.2), value: currentStep)
    }

    private var stepHeader: some View {
        HStack(alignment: .center, spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(currentStep.accent.color.opacity(colorScheme == .dark ? 0.22 : 0.13))
                    .frame(width: isCompact ? 34 : 38, height: isCompact ? 34 : 38)
                Image(systemName: currentStep.symbolName)
                    .font(.system(size: isCompact ? 15 : 17, weight: .semibold))
                    .foregroundStyle(currentStep.accent.color)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                Text(currentStep.title)
                    .font(.system(size: isCompact ? 17 : 19, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(currentStep.subtitle)
                    .font(.system(size: isCompact ? 11.5 : 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Footer Navigation & Actions

    private var footerBar: some View {
        HStack(spacing: 10) {
            if currentStep.isFirst {
                Button("跳过引导") {
                    dismissCompleted()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            } else {
                Button {
                    goPrevious()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("上一步")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            Spacer(minLength: 8)

            if let tryTitle = currentStep.tryActionTitle {
                Button {
                    performTryAction(for: currentStep)
                } label: {
                    HStack(spacing: 5) {
                        if let symbol = currentStep.tryActionSymbolName {
                            Image(systemName: symbol)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(tryTitle)
                            .font(.system(size: 12.5, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            Button {
                goNextOrFinish()
            } label: {
                HStack(spacing: 5) {
                    Text(currentStep.primaryButtonTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                    Image(systemName: currentStep.isLast ? "checkmark" : "arrow.right")
                        .font(.system(size: 10.5, weight: .bold))
                }
                .padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 18)
        .frame(height: isCompact ? 50 : 56)
    }

    // MARK: - Navigation & Try Actions

    private func selectStep(_ step: OnboardingStep) {
        withAnimation(.snappy(duration: 0.2)) {
            currentStep = step
        }
    }

    private func goPrevious() {
        guard let previous = currentStep.previous else { return }
        withAnimation(.snappy(duration: 0.2)) {
            currentStep = previous
        }
    }

    private func goNextOrFinish() {
        if let next = currentStep.next {
            withAnimation(.snappy(duration: 0.2)) {
                currentStep = next
            }
        } else {
            dismissCompleted()
        }
    }

    private func dismissCompleted() {
        app.dismissOnboarding(markCompleted: true, restoreFocus: true)
    }

    private func performTryAction(for step: OnboardingStep) {
        switch step {
        case .welcome:
            goNextOrFinish()

        case .navigation:
            app.dismissOnboarding(markCompleted: true, restoreFocus: false)
            let targetApp = app
            DispatchQueue.main.async { [weak targetApp] in
                targetApp?.presentCommandPalette()
            }

        case .multitasking:
            app.dismissOnboarding(markCompleted: true, restoreFocus: true)
            app.closeSpecialView()
            if !app.tabManager.activeTab.isDualPane {
                app.tabManager.activeTab.isDualPane = true
            }

        case .previewAndTools:
            app.dismissOnboarding(markCompleted: true, restoreFocus: true)
            app.closeSpecialView()
            app.settings.showInspector = true

        case .cleanupAndIntegration:
            app.dismissOnboarding(markCompleted: true, restoreFocus: false)
            app.openSpecialView(.releaseSpace)
        }
    }
}
