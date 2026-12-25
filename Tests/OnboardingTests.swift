import AppKit
import Foundation

@main
enum OnboardingTests {
    @MainActor
    static func main() async {
        print("Running OnboardingTests...")
        testSettingsPersistence()
        testOnboardingStepNavigationAndMetadata()
        testPerfBenchSilence()
        testMultiWindowSingleAutoPresentIsolation()
        testModalGuardsIdempotencyAndDismissLifecycle()
        testExternalOpenRaceAndSuppression()
        testAppWindowsPendingQueuePriority()
        testOnboardingKeyboardPolicyWhitelistAndSwallow()
        testCommandPaletteShowOnboardingAction()
        print("OnboardingTests passed!")
    }

    // MARK: - 1. AppSettings.hasCompletedOnboarding persistence

    @MainActor
    private static func testSettingsPersistence() {
        let suite = "dev.sunpeng.FileManage.OnboardingSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        assert(settings.hasCompletedOnboarding == false, "hasCompletedOnboarding should default to false")
        assert(defaults.object(forKey: "settings.hasCompletedOnboarding") == nil,
               "Fresh defaults should not pre-populate hasCompletedOnboarding")

        settings.hasCompletedOnboarding = true
        assert(defaults.bool(forKey: "settings.hasCompletedOnboarding") == true,
               "Setting hasCompletedOnboarding = true should persist to UserDefaults")

        let reloaded = AppSettings(defaults: defaults)
        assert(reloaded.hasCompletedOnboarding == true,
               "Reloaded AppSettings should restore hasCompletedOnboarding == true")

        reloaded.hasCompletedOnboarding = false
        let reloadedFalse = AppSettings(defaults: defaults)
        assert(reloadedFalse.hasCompletedOnboarding == false,
               "Resetting hasCompletedOnboarding = false should persist")
    }

    // MARK: - 2. OnboardingStep navigation & metadata

    private static func testOnboardingStepNavigationAndMetadata() {
        let steps = OnboardingStep.allCases
        assert(steps == [.welcome, .navigation, .multitasking, .previewAndTools, .cleanupAndIntegration],
               "OnboardingStep must define exact 5 steps in order")
        assert(OnboardingStep.totalCount == 5)

        // Forward traversal
        var cursor: OnboardingStep? = .welcome
        var forwardVisited: [OnboardingStep] = []
        while let current = cursor {
            forwardVisited.append(current)
            assert(current.stepNumber == current.rawValue + 1)
            assert(!current.shortTitle.isEmpty)
            assert(!current.title.isEmpty)
            assert(!current.subtitle.isEmpty)
            assert(!current.primaryButtonTitle.isEmpty)
            cursor = current.next
        }
        assert(forwardVisited == steps, "Forward traversal should visit all 5 steps")

        // Backward traversal
        cursor = .cleanupAndIntegration
        var backwardVisited: [OnboardingStep] = []
        while let current = cursor {
            backwardVisited.append(current)
            cursor = current.previous
        }
        assert(backwardVisited == steps.reversed(), "Backward traversal should visit all 5 steps in reverse")

        assert(OnboardingStep.welcome.isFirst && !OnboardingStep.welcome.isLast)
        assert(OnboardingStep.welcome.previous == nil)
        assert(OnboardingStep.welcome.tryActionTitle == nil)

        assert(OnboardingStep.cleanupAndIntegration.isLast && !OnboardingStep.cleanupAndIntegration.isFirst)
        assert(OnboardingStep.cleanupAndIntegration.next == nil)

        for step in steps.dropFirst() {
            assert(step.tryActionTitle != nil, "Step \(step) should provide a quick try action title")
        }

        // Welcome Bento cards map to steps 2~5 and propagate custom shortcut display
        let bento = OnboardingBentoCard.cards(commandPaletteShortcut: "⌥⌘P")
        assert(bento.count == 4)
        assert(bento.map(\.targetStep) == [.navigation, .multitasking, .previewAndTools, .cleanupAndIntegration])
        assert(bento[0].shortcutBadge == "⌥⌘P", "Bento card should reflect dynamic commandPaletteShortcut")

        // Interactive stage filter/tab enums
        assert(OnboardingPaletteFilter.allCases.map(\.prefix) == [nil, ">", "@", "#", "*"])
        assert(OnboardingPreviewDemoTab.allCases == [.markdown, .code, .archive, .batch])
    }

    // MARK: - 3. --perf-bench= silence

    @MainActor
    private static func testPerfBenchSilence() {
        assert(!AppState.isPerfBenchLaunch(arguments: ["FileManage"]))
        assert(AppState.isPerfBenchLaunch(arguments: ["FileManage", "--perf-bench=startup-load"]))
        assert(AppState.isPerfBenchLaunch(arguments: ["FileManage", "--perf-bench=window-churn"]))

        let suite = "dev.sunpeng.FileManage.OnboardingPerfTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            OnboardingAutoPresentGate.resetForTesting()
        }

        OnboardingAutoPresentGate.resetForTesting()
        let settings = AppSettings(defaults: defaults)
        let app = AppState(settings: settings)

        let shownInBench = app.presentOnboardingIfNeeded(arguments: ["FileManage", "--perf-bench=startup-load"])
        assert(!shownInBench, "Onboarding must NEVER auto-present during --perf-bench= launch")
        assert(!app.isOnboardingPresented)
        assert(!OnboardingAutoPresentGate.hasAutoPresentedInProcess,
               "Perf-bench suppression must not burn the process-level auto-present gate")

        // Normal launch arguments should now succeed
        let shownNormally = app.presentOnboardingIfNeeded(arguments: ["FileManage"])
        assert(shownNormally, "Normal launch should present onboarding after perf-bench check")
        assert(app.isOnboardingPresented)
        app.dismissOnboarding(markCompleted: true, restoreFocus: false)
    }

    // MARK: - 4. Multi-window single auto-present isolation

    @MainActor
    private static func testMultiWindowSingleAutoPresentIsolation() {
        let suite = "dev.sunpeng.FileManage.OnboardingMultiWinTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            OnboardingAutoPresentGate.resetForTesting()
        }

        OnboardingAutoPresentGate.resetForTesting()
        let settings = AppSettings(defaults: defaults)
        let firstWindowState = AppState(settings: settings)
        let secondWindowState = AppState(settings: settings)

        let firstShown = firstWindowState.presentOnboardingIfNeeded(arguments: ["FileManage"])
        assert(firstShown == true, "First main window should auto-present onboarding on first run")
        assert(firstWindowState.isOnboardingPresented == true)
        assert(firstWindowState.onboardingPresentationID == 1)

        let secondShown = secondWindowState.presentOnboardingIfNeeded(arguments: ["FileManage"])
        assert(secondShown == false, "Second concurrent window must NOT auto-present onboarding")
        assert(secondWindowState.isOnboardingPresented == false)

        // Even before completion is persisted, gate blocks repeat auto-present within same process
        firstWindowState.dismissOnboarding(markCompleted: false, restoreFocus: false)
        assert(!settings.hasCompletedOnboarding)
        assert(!secondWindowState.presentOnboardingIfNeeded(arguments: ["FileManage"]),
               "Process gate must prevent repeat auto-present within the same session")

        // Once completed, even a fresh process (reset gate) will not auto-present
        firstWindowState.dismissOnboarding(markCompleted: true, restoreFocus: false)
        assert(settings.hasCompletedOnboarding == true)
        OnboardingAutoPresentGate.resetForTesting()
        assert(!secondWindowState.presentOnboardingIfNeeded(arguments: ["FileManage"]),
               "Completed onboarding must not auto-present on subsequent launches")
    }

    // MARK: - 5. Modal guards, idempotency & dismiss lifecycle

    @MainActor
    private static func testModalGuardsIdempotencyAndDismissLifecycle() {
        let suite = "dev.sunpeng.FileManage.OnboardingModalTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            OnboardingAutoPresentGate.resetForTesting()
        }

        OnboardingAutoPresentGate.resetForTesting()
        let settings = AppSettings(defaults: defaults)
        let app = AppState(settings: settings)
        let secondWindow = AppState(settings: settings)

        assert(!app.hasBlockingModalSheet)
        assert(!app.hasOtherBlockingModalSheet)

        // Other blocking modal prevents both auto-present and manual present without burning gate
        app.isGoToFolderPresented = true
        assert(app.hasOtherBlockingModalSheet)
        assert(app.hasBlockingModalSheet)
        assert(!app.presentOnboardingIfNeeded(arguments: ["FileManage"]),
               "Auto-present must yield when another modal sheet is open")
        assert(!OnboardingAutoPresentGate.hasAutoPresentedInProcess,
               "Blocked auto-present must not claim the gate")
        app.presentOnboarding()
        assert(!app.isOnboardingPresented, "Manual presentOnboarding must not stack on other blocking modals")
        assert(!OnboardingAutoPresentGate.hasAutoPresentedInProcess,
               "Blocked manual presentOnboarding must not claim the gate")
        app.isGoToFolderPresented = false

        // Command palette open blocks auto-present, but manual present closes palette cleanly
        app.presentCommandPalette()
        assert(app.isCommandPalettePresented)
        assert(!app.presentOnboardingIfNeeded(arguments: ["FileManage"]),
               "Auto-present must not interrupt open command palette")
        assert(!OnboardingAutoPresentGate.hasAutoPresentedInProcess)

        // Active inline rename should be cancelled when onboarding opens
        let dummyURL = FileManager.default.temporaryDirectory.appendingPathComponent("onboarding-rename.txt")
        let dummyEntry = FileEntry(
            url: dummyURL,
            name: "onboarding-rename.txt",
            isDirectory: false,
            isPackage: false,
            isHidden: false
        )
        app.renamingContext = RenamingContext(entry: dummyEntry, targetBrowser: app.browser)

        let idBefore = app.onboardingPresentationID
        app.presentOnboarding()
        assert(!app.isCommandPalettePresented, "Manual presentOnboarding should close command palette")
        assert(app.renamingContext == nil, "presentOnboarding should cancel active inline rename")
        assert(app.isOnboardingPresented)
        assert(app.onboardingPresentationID == idBefore + 1)
        assert(OnboardingAutoPresentGate.hasAutoPresentedInProcess,
               "Manual presentOnboarding should claim process gate so sibling windows don't auto-present")
        assert(!secondWindow.presentOnboardingIfNeeded(arguments: ["FileManage"]),
               "Sibling window must not auto-present once manual onboarding claimed the gate")

        // Repeated presentOnboarding() while already shown must be idempotent (no ID increment / no step reset)
        let idWhilePresented = app.onboardingPresentationID
        app.presentOnboarding()
        assert(app.isOnboardingPresented)
        assert(app.onboardingPresentationID == idWhilePresented,
               "Repeated presentOnboarding() while presented must be idempotent")

        // While onboarding is presented, all modal entry points must be blocked
        assert(app.hasBlockingModalSheet, "isOnboardingPresented must be included in hasBlockingModalSheet")
        assert(!app.hasOtherBlockingModalSheet, "hasOtherBlockingModalSheet must exclude isOnboardingPresented")

        app.presentCommandPalette()
        assert(!app.isCommandPalettePresented, "Command palette must not stack over onboarding")
        app.presentGoToFolder()
        assert(!app.isGoToFolderPresented, "GoToFolder must not stack over onboarding")
        app.presentSaveWorkspace()
        assert(!app.isSaveWorkspacePresented, "SaveWorkspace must not stack over onboarding")
        app.presentConnectToServer()
        assert(!app.isConnectToServerPresented, "Connect to Server must not stack over onboarding")

        // Dismiss without marking completed
        app.dismissOnboarding(markCompleted: false, restoreFocus: false)
        assert(!app.isOnboardingPresented)
        assert(!app.hasBlockingModalSheet)
        assert(!settings.hasCompletedOnboarding)

        // Re-present manually and dismiss marking completed
        app.presentOnboarding()
        assert(app.isOnboardingPresented)
        assert(app.onboardingPresentationID == idWhilePresented + 1)
        app.dismissOnboarding(markCompleted: true, restoreFocus: false)
        assert(!app.isOnboardingPresented)
        assert(settings.hasCompletedOnboarding)
    }

    // MARK: - 6. External open cold-start race & suppression

    @MainActor
    private static func testExternalOpenRaceAndSuppression() {
        let home = FileManager.default.homeDirectoryForCurrentUser

        // Case A: handleExternalOpen runs BEFORE presentOnboardingIfNeeded (cold-start race)
        do {
            let suite = "dev.sunpeng.FileManage.OnboardingExternalRaceA.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer {
                defaults.removePersistentDomain(forName: suite)
                OnboardingAutoPresentGate.resetForTesting()
            }

            OnboardingAutoPresentGate.resetForTesting()
            let settings = AppSettings(defaults: defaults)
            let app = AppState(settings: settings)

            app.handleExternalOpen([home])
            assert(OnboardingAutoPresentGate.hasAutoPresentedInProcess,
                   "handleExternalOpen must suppress process-level auto-present")
            assert(!settings.hasCompletedOnboarding,
                   "handleExternalOpen must NOT mark hasCompletedOnboarding = true")

            let autoPresented = app.presentOnboardingIfNeeded(arguments: ["FileManage"])
            assert(!autoPresented, "presentOnboardingIfNeeded after handleExternalOpen must not pop onboarding")
            assert(!app.isOnboardingPresented)
            assert(!settings.hasCompletedOnboarding,
                   "hasCompletedOnboarding must stay false so next normal launch still shows onboarding")
        }

        // Case B: onboarding is already showing when handleExternalOpen arrives
        do {
            let suite = "dev.sunpeng.FileManage.OnboardingExternalRaceB.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer {
                defaults.removePersistentDomain(forName: suite)
                OnboardingAutoPresentGate.resetForTesting()
            }

            OnboardingAutoPresentGate.resetForTesting()
            let settings = AppSettings(defaults: defaults)
            let app = AppState(settings: settings)

            assert(app.presentOnboardingIfNeeded(arguments: ["FileManage"]))
            assert(app.isOnboardingPresented)
            assert(!settings.hasCompletedOnboarding)

            app.handleExternalOpen([home])
            assert(!app.isOnboardingPresented, "handleExternalOpen must dismiss active onboarding")
            assert(!settings.hasCompletedOnboarding,
                   "External open dismissal must NOT falsely mark first-run onboarding completed")
            assert(!app.presentOnboardingIfNeeded(arguments: ["FileManage"]),
                   "Gate remains suppressed for rest of process after external open")
        }
    }

    // MARK: - 7. AppWindows pendingURL vs pendingOnboarding priority

    @MainActor
    private static func testAppWindowsPendingQueuePriority() {
        let windows = AppWindows.shared
        let previousOpenNewWindow = windows.openNewWindow
        defer {
            windows.openNewWindow = previousOpenNewWindow
            windows.resetPendingActionsForTesting()
            OnboardingAutoPresentGate.resetForTesting()
        }

        // 7a. Without openNewWindow registered, presentOnboarding must NOT leave stale pendingOnboarding
        windows.resetPendingActionsForTesting()
        windows.openNewWindow = nil
        windows.presentOnboarding()
        assert(windows.consumeNextPendingAction() == nil,
               "presentOnboarding without openNewWindow must not enqueue pendingOnboarding")

        // 7b. presentOnboarding queues onboarding, then external open overrides it and suppresses auto-present
        OnboardingAutoPresentGate.resetForTesting()
        windows.resetPendingActionsForTesting()
        var openedCount = 0
        windows.openNewWindow = { openedCount += 1 }

        windows.presentOnboarding()
        assert(openedCount == 1)
        let urlA = URL(fileURLWithPath: "/tmp/external-a", isDirectory: true)
        windows.handleExternalOpen([urlA])
        assert(OnboardingAutoPresentGate.hasAutoPresentedInProcess,
               "AppWindows.handleExternalOpen must suppress OnboardingAutoPresentGate")
        assert(windows.consumeNextPendingAction() == .externalOpen(urlA),
               "pendingURL must override previously queued pendingOnboarding")
        assert(windows.consumeNextPendingAction() == nil,
               "No stale pendingOnboarding may remain after consuming pendingURL")

        // 7c. Reverse order: external open queued first, then presentOnboarding before register -> pendingURL still strictly wins without double dispatch
        windows.resetPendingActionsForTesting()
        let urlB = URL(fileURLWithPath: "/tmp/external-b", isDirectory: true)
        windows.handleExternalOpen([urlB])
        windows.presentOnboarding()
        assert(windows.consumeNextPendingAction() == .externalOpen(urlB),
               "pendingURL must strictly take priority over pendingOnboarding")
        assert(windows.consumeNextPendingAction() == nil,
               "Consuming pendingURL must clear pendingOnboarding to avoid concurrent dispatch")

        // 7d. Standalone presentOnboarding delivers .onboarding cleanly once
        windows.resetPendingActionsForTesting()
        windows.presentOnboarding()
        assert(windows.consumeNextPendingAction() == .onboarding)
        assert(windows.consumeNextPendingAction() == nil)
    }

    // MARK: - 8. OnboardingKeyEventPolicy whitelist & swallow contract

    private static func testOnboardingKeyboardPolicyWhitelistAndSwallow() {
        func makeKeyEvent(
            keyCode: UInt16,
            chars: String,
            ignoring: String? = nil,
            modifiers: NSEvent.ModifierFlags = []
        ) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: ignoring ?? chars,
                isARepeat: false,
                keyCode: keyCode
            )!
        }

        // Allowed system shortcuts: ⌘Q, ⌘H, ⌥⌘H, ⌘M, ⌘,, ⌘N
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 12, chars: "q", modifiers: .command)) == .passThroughSystemShortcut)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 4, chars: "h", modifiers: .command)) == .passThroughSystemShortcut)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 4, chars: "˙", ignoring: "h", modifiers: [.command, .option])) == .passThroughSystemShortcut)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 46, chars: "m", modifiers: .command)) == .passThroughSystemShortcut)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 43, chars: ",", modifiers: .command)) == .passThroughSystemShortcut)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 45, chars: "n", modifiers: .command)) == .passThroughSystemShortcut)

        // Navigation keys (unmodified only)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 53, chars: "\u{1B}")) == .dismiss)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 123, chars: "")) == .previousStep)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 124, chars: "")) == .nextOrFinishStep)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 36, chars: "\r")) == .nextOrFinishStep)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 76, chars: "\r")) == .nextOrFinishStep)

        // Blocked background business shortcuts & modifier combinations
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 51, chars: "\u{7F}", modifiers: .command)) == .consume) // ⌘⌫
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 51, chars: "\u{7F}", modifiers: [.command, .option])) == .consume) // ⌥⌘⌫
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 31, chars: "o", modifiers: .command)) == .consume) // ⌘O
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 45, chars: "N", ignoring: "n", modifiers: [.command, .shift])) == .consume) // ⇧⌘N
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 7, chars: "x", modifiers: .command)) == .consume) // ⌘X
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 5, chars: "G", ignoring: "g", modifiers: [.command, .shift])) == .consume) // ⇧⌘G
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 1, chars: "S", ignoring: "s", modifiers: [.command, .shift])) == .consume) // ⇧⌘S
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 37, chars: "l", modifiers: .command)) == .consume) // ⌘L
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 13, chars: "w", modifiers: .command)) == .consume) // ⌘W
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 40, chars: "k", modifiers: .command)) == .consume) // ⌘K

        // Blocked plain/other keys that could penetrate to underlying file views (type-ahead, Quick Look, Shift/Option+Return, PageUp/Down)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 0, chars: "a")) == .consume)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 49, chars: " ")) == .consume)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 48, chars: "\t")) == .consume)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 36, chars: "\r", modifiers: .shift)) == .consume)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 36, chars: "\r", modifiers: .option)) == .consume)
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 116, chars: "")) == .consume) // PageUp
        assert(OnboardingKeyEventPolicy.evaluate(makeKeyEvent(keyCode: 121, chars: "")) == .consume) // PageDown
    }

    // MARK: - 9. Command Palette search for showOnboarding

    private static func testCommandPaletteShowOnboardingAction() {
        let snapshot = CommandPaletteSnapshot()
        for query in ["新手引导", "引导", "onboarding", "guide", ">onboarding"] {
            let items = CommandPaletteEngine.results(for: query, category: .all, snapshot: snapshot)
                .flatMap(\.items)
            let hit = items.contains { $0.payload == .runAction(.showOnboarding) }
            assert(hit, "CommandPaletteEngine should find .showOnboarding for query '\(query)'")
        }
    }
}
