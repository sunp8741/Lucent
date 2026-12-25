import AppKit
import Foundation
import SwiftUI

@main
enum LocalizationTests {
    @MainActor
    static func main() async {
        print("Running LocalizationTests...")
        testAppLanguagePersistenceAndAppleLanguagesSync()
        testCommandPaletteIsActiveDecoupling()
        testReleaseSpaceWasCancelledDecoupling()
        testReleaseSpaceIsInstalledAppDecoupling()
        await testReleaseSpaceSafetyIdentifierDecoupling()
        testFinderTagUnifiedColorMapping()
        testStringCatalogValidityAndEnglishCoverage()
        print("LocalizationTests passed!")
    }

    // MARK: - 1. AppSettings.appLanguage & AppleLanguages sync

    @MainActor
    private static func testAppLanguagePersistenceAndAppleLanguagesSync() {
        let suite = "dev.sunpeng.FileManage.LocalizationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // 原生语言展示名固定，防止误切后找不到入口
        assert(AppLanguage.zhHans.title == "简体中文", "zhHans title should stay 简体中文")
        assert(AppLanguage.en.title == "English", "en title should stay English")
        assert(!AppLanguage.system.title.isEmpty, "system title should be non-empty")

        // 契约：init 不得覆写已有 AppleLanguages（如用户在系统设置或启动参数指定了语言）
        defaults.set(["ja", "en"], forKey: "AppleLanguages")
        let initialSettings = AppSettings(defaults: defaults)
        assert(initialSettings.appLanguage == .system, "default appLanguage should be .system")
        assert(!initialSettings.requiresRelaunchForLanguageChange, "no relaunch required immediately after init")
        assert(defaults.stringArray(forKey: "AppleLanguages") == ["ja", "en"],
               "AppSettings.init must NOT overwrite existing AppleLanguages")

        // 切换到英文：持久化 settings.appLanguage 并写入 AppleLanguages = ["en"]
        initialSettings.appLanguage = .en
        assert(defaults.string(forKey: "settings.appLanguage") == "en",
               "settings.appLanguage should persist 'en'")
        assert(defaults.stringArray(forKey: "AppleLanguages") == ["en"],
               "AppleLanguages should sync to ['en']")
        assert(initialSettings.requiresRelaunchForLanguageChange,
               "changing from .system to .en requires relaunch")

        // 切换到简体中文：持久化并写入 AppleLanguages = ["zh-Hans"]
        initialSettings.appLanguage = .zhHans
        assert(defaults.string(forKey: "settings.appLanguage") == "zh-Hans",
               "settings.appLanguage should persist 'zh-Hans'")
        assert(defaults.stringArray(forKey: "AppleLanguages") == ["zh-Hans"],
               "AppleLanguages should sync to ['zh-Hans']")
        assert(initialSettings.requiresRelaunchForLanguageChange,
               "changing from .system to .zhHans requires relaunch")

        // 切回跟随系统：移除当前域的 AppleLanguages 覆盖（不依赖全局 NSGlobalDomain 回退值），且与启动时一致不再需要重启
        initialSettings.appLanguage = .system
        assert(defaults.string(forKey: "settings.appLanguage") == "system",
               "settings.appLanguage should persist 'system'")
        assert(defaults.persistentDomain(forName: suite)?["AppleLanguages"] == nil,
               ".system must remove AppleLanguages override from the suite domain")
        assert(!initialSettings.requiresRelaunchForLanguageChange,
               "reverting to initialAppLanguage should clear relaunch requirement")

        // 重新实例化验证持久化恢复，且 init 依然不改写 AppleLanguages
        initialSettings.appLanguage = .en
        defaults.set(["en-GB"], forKey: "AppleLanguages")
        let reloaded = AppSettings(defaults: defaults)
        assert(reloaded.appLanguage == .en, "reloaded appLanguage should restore .en")
        assert(!reloaded.requiresRelaunchForLanguageChange,
               "reloaded settings start matching initialAppLanguage")
        assert(defaults.stringArray(forKey: "AppleLanguages") == ["en-GB"],
               "reloaded AppSettings.init must NOT overwrite AppleLanguages")
    }

    // MARK: - 2. CommandPaletteItem.isActive decoupling

    private static func testCommandPaletteIsActiveDecoupling() {
        let activeID = UUID()
        let inactiveID = UUID()
        let snapshot = CommandPaletteSnapshot(
            openTabs: [
                .init(id: activeID, title: "Workspace", path: "/tmp/a/Workspace", isActive: true),
                .init(id: inactiveID, title: "Workspace", path: "/tmp/b/Workspace", isActive: false)
            ],
            environment: .init(currentViewMode: .columns)
        )

        // 搜索同名标签页：非当前标签应排在当前标签之前，由结构化 isActive 驱动而非 badge 文案
        let tabSections = CommandPaletteEngine.results(for: "Workspace", category: .openTab, snapshot: snapshot)
        let tabItems = tabSections.flatMap(\.items)
        assert(tabItems.count == 2, "expected 2 matching open tabs")
        assert(tabItems[0].payload == .switchTab(inactiveID), "inactive tab should outrank active tab")
        assert(tabItems[0].isActive == false, "inactive tab must have isActive == false")
        assert(tabItems[1].payload == .switchTab(activeID), "active tab should come second")
        assert(tabItems[1].isActive == true, "active tab must have isActive == true")

        // 视图模式操作条目：当前模式 .columns 对应项 isActive == true，其余为 false
        let actionSections = CommandPaletteEngine.results(for: "", category: .action, snapshot: snapshot)
        let actions = actionSections.flatMap(\.items)
        let columnsAction = actions.first { $0.payload == .runAction(.viewModeColumns) }
        let listAction = actions.first { $0.payload == .runAction(.viewModeList) }
        assert(columnsAction?.isActive == true, "current view mode action must have isActive == true")
        assert(listAction?.isActive == false, "other view mode actions must have isActive == false")

        // 验证多语关键词搜索仍可在任意语言下命中中文和英文
        let englishHit = CommandPaletteEngine.results(for: "dual pane", category: .action, snapshot: snapshot)
            .flatMap(\.items)
            .contains { $0.payload == .runAction(.toggleDualPane) }
        let chineseHit = CommandPaletteEngine.results(for: "双栏", category: .action, snapshot: snapshot)
            .flatMap(\.items)
            .contains { $0.payload == .runAction(.toggleDualPane) }
        assert(englishHit && chineseHit, "CommandPalette keywords must match both English and Chinese")
    }

    // MARK: - 3. ReleaseSpace CleanupScanProgress.wasCancelled decoupling

    @MainActor
    private static func testReleaseSpaceWasCancelledDecoupling() {
        let normal = CleanupScanProgress(
            completedLocations: 12,
            totalLocations: 12,
            currentLocationTitle: "Scan Complete",
            elapsedSeconds: 1.5
        )
        assert(normal.wasCancelled == false, "default wasCancelled should be false")

        let cancelledEnglish = CleanupScanProgress(
            completedLocations: 3,
            totalLocations: 12,
            currentLocationTitle: "Scan Cancelled",
            elapsedSeconds: 0.4,
            wasCancelled: true
        )
        assert(cancelledEnglish.wasCancelled == true,
               "wasCancelled should not depend on Chinese currentLocationTitle")

        let session = ReleaseSpaceSession()
        assert(session.scanProgress.wasCancelled == false, "initial session wasCancelled should be false")
        session.cancelScan()
        assert(session.scanProgress.wasCancelled == true, "cancelScan() must set wasCancelled = true")
    }

    // MARK: - 4. ReleaseSpace CleanupItem.isInstalledApp decoupling

    private static func testReleaseSpaceIsInstalledAppDecoupling() {
        let installed1 = CleanupItem(
            url: URL(fileURLWithPath: "/tmp/AppA.dmg"),
            detail: "App already installed · ~/Downloads", // 刻意不含中文"已安装"
            categoryID: .installers,
            sizeBytes: 1024,
            groupTag: "Installers",
            usesGroupTagAsSafetyIdentifier: false,
            isInstalledApp: true
        )
        let installed2 = CleanupItem(
            url: URL(fileURLWithPath: "/tmp/AppB.pkg"),
            detail: "Already installed · ~/Downloads",
            categoryID: .installers,
            sizeBytes: 2048,
            groupTag: "Installers",
            usesGroupTagAsSafetyIdentifier: false,
            isInstalledApp: true
        )
        let notInstalled = CleanupItem(
            url: URL(fileURLWithPath: "/tmp/ToolC.dmg"),
            detail: "Contains 已安装 in unrelated text", // 即使 detail 含“已安装”但 isInstalledApp == false 也不应计入
            categoryID: .installers,
            sizeBytes: 4096,
            groupTag: "Installers",
            usesGroupTagAsSafetyIdentifier: false,
            isInstalledApp: false
        )

        let allInstalled = CleanupCategoryResult(categoryID: .installers, items: [installed1, installed2])
        assert(allInstalled.dynamicSubtitle == String(localized: "对应的 App 已安装"),
               "all-installed subtitle must rely on isInstalledApp, got: \(allInstalled.dynamicSubtitle)")

        let partialInstalled = CleanupCategoryResult(categoryID: .installers, items: [installed1, notInstalled])
        assert(partialInstalled.dynamicSubtitle == String(localized: "含 \(1) 个已安装 App 的安装包"),
               "partial-installed subtitle must count only isInstalledApp == true, got: \(partialInstalled.dynamicSubtitle)")

        let noneInstalled = CleanupCategoryResult(categoryID: .installers, items: [notInstalled])
        assert(noneInstalled.dynamicSubtitle == String(localized: "\(1) 个磁盘映像或安装包"),
               "none-installed subtitle must ignore detail text and rely on isInstalledApp, got: \(noneInstalled.dynamicSubtitle)")
    }

    // MARK: - 5. ReleaseSpace usesGroupTagAsSafetyIdentifier decoupling

    @MainActor
    private static func testReleaseSpaceSafetyIdentifierDecoupling() async {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("FileManage-LocalizationTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempRoot) }

        do {
            let logsDir = tempRoot.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
            try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)

            let fileA = logsDir.appendingPathComponent("sample-a.ips")
            let fileB = logsDir.appendingPathComponent("sample-b.ips")
            try Data("log-a".utf8).write(to: fileA)
            try Data("log-b".utf8).write(to: fileB)

            // 模拟存在名为 "Diagnostic Reports" 的活跃进程，以验证 groupTag 是否被误当成 appName
            let guardObj = CleanupSafetyGuard(
                homeDirectory: tempRoot,
                runningBundleIDs: [],
                runningProcessNames: ["Diagnostic Reports"]
            )
            let session = ReleaseSpaceSession(safetyGuard: guardObj)

            guard let snapA = guardObj.captureIdentity(for: fileA),
                  let snapB = guardObj.captureIdentity(for: fileB) else {
                assertionFailure("Failed to capture PathIdentitySnapshot")
                return
            }

            // usesGroupTagAsSafetyIdentifier == true：groupTag 被作为 appName 校验 → 应被运行中进程规则拦截
            let blockedItem = CleanupItem(
                url: fileA,
                detail: "Crash log",
                categoryID: .logsAndReports,
                sizeBytes: 5,
                groupTag: "Diagnostic Reports",
                usesGroupTagAsSafetyIdentifier: true,
                identitySnapshot: snapA
            )
            let blockedReport = await session.performMoveToTrash([blockedItem])
            assert(blockedReport.trashedRecords.isEmpty,
                   "item with usesGroupTagAsSafetyIdentifier=true matching running process should be skipped")
            assert(!blockedReport.skippedReasons.isEmpty,
                   "blocked item should record a skipped reason")
            assert(fm.fileExists(atPath: fileA.path), "blocked file should remain on disk")

            // usesGroupTagAsSafetyIdentifier == false：忽略通用展示 groupTag，改用文件名检查 → 应允许移入废纸篓并可恢复
            let allowedItem = CleanupItem(
                url: fileB,
                detail: "Crash log",
                categoryID: .logsAndReports,
                sizeBytes: 5,
                groupTag: "Diagnostic Reports",
                usesGroupTagAsSafetyIdentifier: false,
                identitySnapshot: snapB
            )
            let allowedReport = await session.performMoveToTrash([allowedItem])
            assert(allowedReport.trashedRecords.count == 1,
                   "item with usesGroupTagAsSafetyIdentifier=false should NOT be falsely blocked by generic groupTag")
            // 立即从废纸篓恢复回临时目录，保持系统废纸篓干净
            let restoredCount = await session.restoreTrashedRecords(allowedReport.trashedRecords)
            assert(restoredCount == 1 && fm.fileExists(atPath: fileB.path),
                   "trashed test file should restore cleanly")
        } catch {
            assertionFailure("testReleaseSpaceSafetyIdentifierDecoupling failed: \(error)")
        }
    }

    // MARK: - 6. FinderTagOption unified Chinese + English color mapping

    private static func testFinderTagUnifiedColorMapping() {
        assert(FinderTagOption.standardTags.count == 7, "should define 7 standard Finder tags")

        let pairs: [(String, [String])] = [
            ("红色", ["Red", "red", "RED"]),
            ("橙色", ["Orange", "orange"]),
            ("黄色", ["Yellow", "yellow"]),
            ("绿色", ["Green", "green"]),
            ("蓝色", ["Blue", "blue"]),
            ("紫色", ["Purple", "purple"]),
            ("灰色", ["Gray", "gray", "Grey", "grey"])
        ]

        for (zhName, enVariants) in pairs {
            let zhSwiftUIColor = FinderTagOption.color(forTagName: zhName)
            let zhNSColor = FinderTagOption.nsColor(forTagName: zhName)
            assert(zhSwiftUIColor != nil, "missing SwiftUI color for '\(zhName)'")
            assert(zhNSColor != nil, "missing NSColor for '\(zhName)'")

            for enName in enVariants {
                let enSwiftUIColor = FinderTagOption.color(forTagName: enName)
                let enNSColor = FinderTagOption.nsColor(forTagName: enName)
                assert(enSwiftUIColor == zhSwiftUIColor,
                       "SwiftUI color mismatch between '\(zhName)' and '\(enName)'")
                assert(enNSColor == zhNSColor,
                       "NSColor mismatch between '\(zhName)' and '\(enName)'")
            }
        }

        assert(FinderTagOption.color(forTagName: "CustomTag") == nil,
               "unknown tag should return nil SwiftUI color")
        assert(FinderTagOption.nsColor(forTagName: "CustomTag") == nil,
               "unknown tag should return nil NSColor")
    }

    // MARK: - 7. Localizable.xcstrings JSON & English coverage validation

    private static func testStringCatalogValidityAndEnglishCoverage() {
        let catalogURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("FileManage/Localizable.xcstrings")
        guard let data = try? Data(contentsOf: catalogURL) else {
            assertionFailure("Could not read \(catalogURL.path)")
            return
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            assertionFailure("Localizable.xcstrings is not valid JSON")
            return
        }

        assert(root["sourceLanguage"] as? String == "zh-Hans", "sourceLanguage must be zh-Hans")
        assert(root["version"] as? String == "1.0", "version must be 1.0")

        guard let strings = root["strings"] as? [String: [String: Any]], !strings.isEmpty else {
            assertionFailure("strings dictionary must be non-empty")
            return
        }

        let forbiddenPunctuation = CharacterSet(charactersIn: "“”「」（）：、，。！？；")

        func validateEnglishText(_ text: String, context: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            assert(!trimmed.isEmpty, "Empty English translation for \(context)")
            for scalar in text.unicodeScalars {
                let isCJK = (0x4E00...0x9FFF).contains(scalar.value)
                assert(!isCJK, "Unexpected CJK character '\(scalar)' in English translation for \(context): \(text)")
                assert(!forbiddenPunctuation.contains(scalar),
                       "Unexpected Chinese punctuation '\(scalar)' in English translation for \(context): \(text)")
            }
        }

        for (key, entry) in strings {
            guard let localizations = entry["localizations"] as? [String: Any],
                  let en = localizations["en"] as? [String: Any] else {
                assertionFailure("Missing 'en' localization for key: \(key)")
                continue
            }

            var foundAnyValue = false

            if let stringUnit = en["stringUnit"] as? [String: Any],
               let value = stringUnit["value"] as? String {
                validateEnglishText(value, context: "key '\(key)'")
                foundAnyValue = true
            }

            if let variations = en["variations"] as? [String: Any],
               let plural = variations["plural"] as? [String: Any] {
                for form in ["one", "other"] {
                    guard let branch = plural[form] as? [String: Any],
                          let su = branch["stringUnit"] as? [String: Any],
                          let value = su["value"] as? String else {
                        assertionFailure("Missing plural form '\(form)' for key: \(key)")
                        continue
                    }
                    validateEnglishText(value, context: "key '\(key)' plural.\(form)")
                    foundAnyValue = true
                }
            }

            if let substitutions = en["substitutions"] as? [String: Any] {
                for (subName, subObj) in substitutions {
                    guard let subDict = subObj as? [String: Any],
                          let vars = subDict["variations"] as? [String: Any],
                          let plural = vars["plural"] as? [String: Any] else {
                        assertionFailure("Invalid substitution '\(subName)' for key: \(key)")
                        continue
                    }
                    for form in ["one", "other"] {
                        guard let branch = plural[form] as? [String: Any],
                              let su = branch["stringUnit"] as? [String: Any],
                              let value = su["value"] as? String else {
                            assertionFailure("Missing substitution '\(subName)' plural '\(form)' for key: \(key)")
                            continue
                        }
                        validateEnglishText(value, context: "key '\(key)' sub.\(subName).\(form)")
                        foundAnyValue = true
                    }
                }
            }

            assert(foundAnyValue, "No English stringUnit/plural/substitution found for key: \(key)")
        }
    }
}
