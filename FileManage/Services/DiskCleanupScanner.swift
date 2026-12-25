import CoreServices
import CryptoKit
import Darwin
import Foundation

/// 扫描过程实时事件流，供 `ReleaseSpaceSession` 增量更新界面。
enum CleanupScanEvent: Sendable {
    case progress(CleanupScanProgress)
    case categoryFinished(CleanupCategoryResult)
    case completed(totalElapsedSeconds: TimeInterval, cancelled: Bool)
}

/// 无 root 用户态磁盘清理扫描引擎（参考 Mole 的安全扫描与分层逻辑）。
struct DiskCleanupScanner: Sendable {
    let homeDirectory: URL
    let applicationDirectories: [URL]
    let systemApplicationDirectory: URL
    let caskroomDirectories: [URL]
    let projectSearchRoots: [URL]
    let safetyGuard: CleanupSafetyGuard
    let nowProvider: @Sendable () -> Date

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationDirectories: [URL]? = nil,
        systemApplicationDirectory: URL = URL(fileURLWithPath: "/System/Applications"),
        caskroomDirectories: [URL] = [
            URL(fileURLWithPath: "/opt/homebrew/Caskroom"),
            URL(fileURLWithPath: "/usr/local/Caskroom"),
        ],
        projectSearchRoots: [URL]? = nil,
        safetyGuard: CleanupSafetyGuard? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let stdHome = homeDirectory.standardizedFileURL
        self.homeDirectory = stdHome
        self.applicationDirectories = applicationDirectories ?? [
            URL(fileURLWithPath: "/Applications"),
            stdHome.appendingPathComponent("Applications"),
        ]
        self.systemApplicationDirectory = systemApplicationDirectory
        self.caskroomDirectories = caskroomDirectories
        self.projectSearchRoots = projectSearchRoots ?? [
            stdHome.appendingPathComponent("Code"),
            stdHome.appendingPathComponent("Projects"),
            stdHome.appendingPathComponent("Developer"),
            stdHome.appendingPathComponent("Workspace"),
            stdHome.appendingPathComponent("Documents"),
        ]
        self.safetyGuard = safetyGuard ?? CleanupSafetyGuard(homeDirectory: stdHome)
        self.nowProvider = now
    }

    /// 跨分类顺序执行全部 12 项清理扫描，边完成边推送事件，保证规范路径与祖先路径全局不重复计数。
    func scanAll() -> AsyncStream<CleanupScanEvent> {
        let scanner = self
        return AsyncStream { continuation in
            let worker = Task.detached(priority: .utility) {
                let startTime = Date()
                let plan = Self.scanOrder
                let totalCount = plan.count
                let registry = ClaimedPathRegistry()

                // 预先收集已安装应用快照供安装包匹配、孤儿残留判定共用
                let installedApps = scanner.collectInstalledApps()

                for (index, categoryID) in plan.enumerated() {
                    if Task.isCancelled {
                        continuation.yield(.completed(
                            totalElapsedSeconds: Date().timeIntervalSince(startTime),
                            cancelled: true
                        ))
                        continuation.finish()
                        return
                    }

                    continuation.yield(.progress(CleanupScanProgress(
                        completedLocations: index,
                        totalLocations: totalCount,
                        currentLocationTitle: categoryID.title,
                        elapsedSeconds: Date().timeIntervalSince(startTime)
                    )))

                    let rawResult = scanner.scanCategory(
                        categoryID,
                        installedApps: installedApps,
                        claimedPaths: registry
                    )

                    let deduped = registry.filterAndClaim(rawResult)
                    continuation.yield(.categoryFinished(deduped))

                    continuation.yield(.progress(CleanupScanProgress(
                        completedLocations: index + 1,
                        totalLocations: totalCount,
                        currentLocationTitle: categoryID.title,
                        elapsedSeconds: Date().timeIntervalSince(startTime)
                    )))
                }

                continuation.yield(.completed(
                    totalElapsedSeconds: Date().timeIntervalSince(startTime),
                    cancelled: Task.isCancelled
                ))
                continuation.finish()
            }

            continuation.onTermination = { _ in
                worker.cancel()
            }
        }
    }

    /// 扫描优先级顺序：先精细（开发/浏览器缓存、孤儿残留、安装包、重复项），再泛化（应用缓存、日志、旧下载、大文件审阅），确保绝不重复计费且孤儿不被吞并。
    static let scanOrder: [CleanupCategoryID] = [
        .developerCaches,
        .browserCaches,
        .appLeftovers,
        .appCaches,
        .logsAndReports,
        .installers,
        .duplicates,
        .unusedApps,
        .oldDownloads,
        .mailAttachments,
        .projectArtifacts,
        .largeReviewItems,
    ]

    /// 静态工具：对一组分类结果按 `scanOrder` 执行跨分类规范路径与祖先路径去重（便于单元测试与二次校核）。
    static func deduplicateAcrossCategories(_ results: [CleanupCategoryResult]) -> [CleanupCategoryResult] {
        let byID = Dictionary(results.map { ($0.categoryID, $0) }, uniquingKeysWith: { first, _ in first })
        let registry = ClaimedPathRegistry()
        var output: [CleanupCategoryResult] = []
        for categoryID in scanOrder {
            guard let result = byID[categoryID] else { continue }
            output.append(registry.filterAndClaim(result))
        }
        return output
    }

    // MARK: - 分类分发

    private func scanCategory(
        _ categoryID: CleanupCategoryID,
        installedApps: InstalledAppSnapshot,
        claimedPaths: ClaimedPathRegistry
    ) -> CleanupCategoryResult {
        switch categoryID {
        case .developerCaches:
            return scanDeveloperCaches()
        case .browserCaches:
            return scanBrowserCaches(claimedPaths: claimedPaths)
        case .appCaches:
            return scanAppCaches(claimedPaths: claimedPaths)
        case .logsAndReports:
            return scanLogsAndReports()
        case .installers:
            return scanInstallers(installedApps: installedApps)
        case .duplicates:
            return scanDuplicates(claimedPaths: claimedPaths)
        case .appLeftovers:
            return scanAppLeftovers(installedApps: installedApps, claimedPaths: claimedPaths)
        case .unusedApps:
            return scanUnusedApps()
        case .oldDownloads:
            return scanOldDownloads(claimedPaths: claimedPaths)
        case .mailAttachments:
            return scanMailAttachments()
        case .projectArtifacts:
            return scanProjectArtifacts(claimedPaths: claimedPaths)
        case .largeReviewItems:
            return scanLargeReviewItems(claimedPaths: claimedPaths)
        }
    }

    // MARK: - 1. 开发者缓存

    private func scanDeveloperCaches() -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var skipped: [SkippedActiveItem] = []
        var isPartial = false
        let home = homeDirectory

        // 进程检查：Xcode / Rust
        let xcodeRunningReason = safetyGuard.runningAppBlockReason(bundleID: "com.apple.dt.Xcode", appName: "Xcode")
            ?? safetyGuard.runningAppBlockReason(appName: "xcodebuild")
        let rustRunningReason = safetyGuard.runningAppBlockReason(appName: "cargo")
            ?? safetyGuard.runningAppBlockReason(appName: "rustc")

        struct Target {
            let url: URL
            let tag: String
            let detail: String
            let expandChildren: Bool
        }

        var targets: [Target] = [
            // npm（保留 _npx）
            Target(url: home.appendingPathComponent(".npm/_cacache"), tag: "npm", detail: String(localized: "npm 包下载缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".npm/_logs"), tag: "npm", detail: String(localized: "npm 运行日志"), expandChildren: false),
            Target(url: home.appendingPathComponent(".npm/_prebuilds"), tag: "npm", detail: String(localized: "npm 预编译二进制缓存"), expandChildren: false),
            // Yarn Classic（不碰 Berry）
            Target(url: home.appendingPathComponent("Library/Caches/Yarn"), tag: "Yarn", detail: String(localized: "Yarn Classic 包缓存"), expandChildren: false),
            // Homebrew（仅 downloads，不碰 api 与锁文件）
            Target(url: home.appendingPathComponent("Library/Caches/Homebrew/downloads"), tag: "Homebrew", detail: String(localized: "Homebrew 已下载的安装包缓存"), expandChildren: false),
            // Go
            Target(url: home.appendingPathComponent("go/pkg/mod/cache"), tag: "Go", detail: String(localized: "Go Module 下载缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent("Library/Caches/go-build"), tag: "Go", detail: String(localized: "Go 编译构建缓存"), expandChildren: false),
            // Python
            Target(url: home.appendingPathComponent("Library/Caches/pip"), tag: "pip", detail: String(localized: "pip 下载缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".cache/pip"), tag: "pip", detail: String(localized: "pip 下载缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".cache/uv"), tag: "uv", detail: String(localized: "uv 包管理器缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent("Library/Caches/pypoetry/cache"), tag: "Poetry", detail: String(localized: "Poetry 下载缓存（保留虚拟环境）"), expandChildren: false),
            Target(url: home.appendingPathComponent(".cache/ruff"), tag: "Ruff", detail: String(localized: "Ruff 检查缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".cache/mypy"), tag: "mypy", detail: String(localized: "mypy 类型检查缓存"), expandChildren: false),
            // Gradle（仅安全部分，不碰 ~/.gradle/caches）
            Target(url: home.appendingPathComponent(".gradle/daemon"), tag: "Gradle", detail: String(localized: "Gradle 守护进程日志与缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".gradle/notifications"), tag: "Gradle", detail: String(localized: "Gradle 通知状态文件"), expandChildren: false),
            Target(url: home.appendingPathComponent(".gradle/workers"), tag: "Gradle", detail: String(localized: "Gradle 工作线程缓存"), expandChildren: false),
            // 前端/Node 工具
            Target(url: home.appendingPathComponent(".cache/vite"), tag: "Vite", detail: String(localized: "Vite 预构建缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".cache/webpack"), tag: "Webpack", detail: String(localized: "Webpack 构建缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".cache/electron"), tag: "Electron", detail: String(localized: "Electron 预编译包缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".cache/node-gyp"), tag: "node-gyp", detail: String(localized: "node-gyp 头文件与编译缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".turbo/cache"), tag: "Turborepo", detail: String(localized: "Turborepo 本地构建缓存"), expandChildren: false),
            Target(url: home.appendingPathComponent(".parcel-cache"), tag: "Parcel", detail: String(localized: "Parcel 构建缓存"), expandChildren: false),
            // Android
            Target(url: home.appendingPathComponent(".android/cache"), tag: "Android", detail: String(localized: "Android 工具缓存"), expandChildren: false),
        ]

        // Xcode 缓存（Xcode 未运行时才扫）
        if let reason = xcodeRunningReason {
            let derived = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
            if directoryExists(derived) {
                skipped.append(SkippedActiveItem(
                    name: "Xcode DerivedData",
                    path: derived.path,
                    reason: reason,
                    categoryID: .developerCaches
                ))
            }
        } else {
            targets.append(Target(url: home.appendingPathComponent("Library/Developer/Xcode/DerivedData"), tag: "Xcode", detail: String(localized: "Xcode 编译中间产物"), expandChildren: true))
            targets.append(Target(url: home.appendingPathComponent("Library/Caches/com.apple.dt.Xcode"), tag: "Xcode", detail: String(localized: "Xcode 应用缓存"), expandChildren: false))
            targets.append(Target(url: home.appendingPathComponent("Library/Developer/Xcode/Products"), tag: "Xcode", detail: String(localized: "Xcode Products 缓存"), expandChildren: false))
            targets.append(Target(url: home.appendingPathComponent("Library/Developer/CoreSimulator/Caches"), tag: "Simulator", detail: String(localized: "模拟器运行时缓存"), expandChildren: false))
        }

        // Rust 缓存（cargo/rustc 未运行时才扫）
        if let reason = rustRunningReason {
            let cargoCache = home.appendingPathComponent(".cargo/registry/cache")
            if directoryExists(cargoCache) {
                skipped.append(SkippedActiveItem(
                    name: String(localized: "Cargo 缓存"),
                    path: cargoCache.path,
                    reason: reason,
                    categoryID: .developerCaches
                ))
            }
        } else {
            targets.append(Target(url: home.appendingPathComponent(".cargo/registry/cache"), tag: "Rust", detail: String(localized: "Cargo crate 下载缓存"), expandChildren: false))
            targets.append(Target(url: home.appendingPathComponent(".rustup/downloads"), tag: "Rust", detail: String(localized: "rustup 工具链下载临时包"), expandChildren: false))
        }

        // pnpm：只扫描非 `dlx` 的安全子项（硬保护 pnpm/dlx）
        let pnpmRoot = home.appendingPathComponent("Library/Caches/pnpm")
        if let pnpmChildren = listImmediateChildren(of: pnpmRoot) {
            for child in pnpmChildren where child.lastPathComponent.lowercased() != "dlx" {
                targets.append(Target(url: child, tag: "pnpm", detail: String(localized: "pnpm 缓存（保留 dlx）"), expandChildren: false))
            }
        }

        // AndroidStudio* 通配目录
        let googleCachesDir = home.appendingPathComponent("Library/Caches/Google")
        if let googleChildren = listImmediateChildren(of: googleCachesDir) {
            for child in googleChildren where child.lastPathComponent.lowercased().hasPrefix("androidstudio") {
                targets.append(Target(url: child, tag: "Android", detail: String(localized: "Android Studio 缓存"), expandChildren: false))
            }
        }

        for target in targets {
            if Task.isCancelled { isPartial = true; break }
            if target.expandChildren {
                guard let children = listImmediateChildren(of: target.url) else { continue }
                for child in children {
                    if Task.isCancelled { isPartial = true; break }
                    if let item = buildSafeCacheItem(url: child, categoryID: .developerCaches, detail: target.detail, groupTag: target.tag, isPartial: &isPartial) {
                        items.append(item)
                    }
                }
            } else {
                if let item = buildSafeCacheItem(url: target.url, categoryID: .developerCaches, detail: target.detail, groupTag: target.tag, isPartial: &isPartial) {
                    items.append(item)
                }
            }
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .developerCaches, items: items, skippedItems: skipped, isPartial: isPartial)
    }

    // MARK: - 2. 浏览器缓存

    private struct BrowserFamilySpec {
        let tag: String
        let displayName: String
        let bundleIDs: [String]
        let processNames: [String]
        let cacheRelativePaths: [String]
        let supportProfileRoots: [String]
    }

    private func scanBrowserCaches(claimedPaths: ClaimedPathRegistry) -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var skipped: [SkippedActiveItem] = []
        var isPartial = false

        let families: [BrowserFamilySpec] = [
            BrowserFamilySpec(
                tag: "Safari",
                displayName: "Safari",
                bundleIDs: ["com.apple.Safari"],
                processNames: ["Safari"],
                cacheRelativePaths: ["Library/Caches/com.apple.Safari"],
                supportProfileRoots: []
            ),
            BrowserFamilySpec(
                tag: "Chrome",
                displayName: "Google Chrome",
                bundleIDs: ["com.google.Chrome", "com.google.Chrome.canary"],
                processNames: ["Google Chrome", "Google Chrome Canary"],
                cacheRelativePaths: ["Library/Caches/Google/Chrome", "Library/Caches/com.google.Chrome"],
                supportProfileRoots: ["Library/Application Support/Google/Chrome"]
            ),
            BrowserFamilySpec(
                tag: "Edge",
                displayName: "Microsoft Edge",
                bundleIDs: ["com.microsoft.edgemac"],
                processNames: ["Microsoft Edge"],
                cacheRelativePaths: ["Library/Caches/Microsoft Edge", "Library/Caches/com.microsoft.edgemac"],
                supportProfileRoots: ["Library/Application Support/Microsoft Edge"]
            ),
            BrowserFamilySpec(
                tag: "Arc",
                displayName: "Arc",
                bundleIDs: ["company.thebrowser.Browser"],
                processNames: ["Arc"],
                cacheRelativePaths: ["Library/Caches/company.thebrowser.Browser", "Library/Caches/Arc"],
                supportProfileRoots: ["Library/Application Support/Arc/User Data"]
            ),
            BrowserFamilySpec(
                tag: "Brave",
                displayName: "Brave",
                bundleIDs: ["com.brave.Browser"],
                processNames: ["Brave Browser", "Brave"],
                cacheRelativePaths: ["Library/Caches/BraveSoftware", "Library/Caches/com.brave.Browser"],
                supportProfileRoots: ["Library/Application Support/BraveSoftware/Brave-Browser"]
            ),
            BrowserFamilySpec(
                tag: "Vivaldi",
                displayName: "Vivaldi",
                bundleIDs: ["com.vivaldi.Vivaldi"],
                processNames: ["Vivaldi"],
                cacheRelativePaths: ["Library/Caches/Vivaldi", "Library/Caches/com.vivaldi.Vivaldi"],
                supportProfileRoots: ["Library/Application Support/Vivaldi"]
            ),
            BrowserFamilySpec(
                tag: "Opera",
                displayName: "Opera",
                bundleIDs: ["com.operasoftware.Opera"],
                processNames: ["Opera"],
                cacheRelativePaths: ["Library/Caches/com.operasoftware.Opera"],
                supportProfileRoots: ["Library/Application Support/com.operasoftware.Opera"]
            ),
            BrowserFamilySpec(
                tag: "Firefox",
                displayName: "Firefox",
                bundleIDs: ["org.mozilla.firefox"],
                processNames: ["Firefox"],
                cacheRelativePaths: ["Library/Caches/Firefox", "Library/Caches/org.mozilla.firefox"],
                supportProfileRoots: []
            ),
        ]

        // 仅允许的安全浏览器缓存叶子（绝不触碰 Service Worker/ScriptCache、扩展设置、Cookies、Login Data、IndexedDB）
        let safeLeafNames = ["Code Cache", "GPUCache", "ShaderCache", "Crashpad/completed"]

        for family in families {
            if Task.isCancelled { isPartial = true; break }
            let candidateURLs = family.cacheRelativePaths.map { homeDirectory.appendingPathComponent($0) }
            let supportRoots = family.supportProfileRoots.map { homeDirectory.appendingPathComponent($0) }
            let anyExists = candidateURLs.contains(where: directoryExists) || supportRoots.contains(where: directoryExists)
            guard anyExists else { continue }

            // 浏览器运行中则跳过整个家族
            var blockReason: String?
            for bid in family.bundleIDs {
                if let r = safetyGuard.runningAppBlockReason(bundleID: bid, appName: family.displayName) {
                    blockReason = r
                    break
                }
            }
            if blockReason == nil {
                for pname in family.processNames {
                    if let r = safetyGuard.runningAppBlockReason(appName: pname) {
                        blockReason = r
                        break
                    }
                }
            }
            if let reason = blockReason {
                // 屏蔽认领全部候选缓存目录与 Application Support 根，防止后续 appCaches 将运行中浏览器缓存误扫为可安全清理
                for url in candidateURLs {
                    claimedPaths.claim(url.path)
                }
                for root in supportRoots {
                    claimedPaths.claim(root.path)
                }
                let firstExisting = candidateURLs.first(where: directoryExists) ?? supportRoots.first!
                skipped.append(SkippedActiveItem(
                    name: family.displayName,
                    path: firstExisting.path,
                    reason: reason,
                    categoryID: .browserCaches
                ))
                continue
            }

            // 1. ~/Library/Caches 下目录
            for url in candidateURLs {
                if Task.isCancelled { isPartial = true; break }
                if let item = buildSafeCacheItem(
                    url: url,
                    categoryID: .browserCaches,
                    detail: String(localized: "\(family.displayName) 网页缓存"),
                    groupTag: family.tag,
                    isPartial: &isPartial
                ) {
                    items.append(item)
                }
            }

            // 2. Application Support 安全缓存叶子（根级 + 各 Profile 目录）
            for root in supportRoots {
                guard directoryExists(root) else { continue }
                var profileDirs: [URL] = [root]
                if let children = listImmediateChildren(of: root) {
                    for child in children {
                        let name = child.lastPathComponent
                        if name == "Default" || name.hasPrefix("Profile ") || name == "Guest Profile" || name == "System Profile" {
                            profileDirs.append(child)
                        }
                    }
                }
                for dir in profileDirs {
                    for leaf in safeLeafNames {
                        if Task.isCancelled { isPartial = true; break }
                        let leafURL = dir.appendingPathComponent(leaf)
                        guard directoryExists(leafURL) else { continue }
                        if let item = buildSafeCacheItem(
                            url: leafURL,
                            categoryID: .browserCaches,
                            detail: String(localized: "\(family.displayName) \(leaf)（不触碰登录态与扩展）"),
                            groupTag: family.tag,
                            isPartial: &isPartial
                        ) {
                            items.append(item)
                        }
                    }
                }
            }
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .browserCaches, items: items, skippedItems: skipped, isPartial: isPartial)
    }

    // MARK: - 3. 用户与应用缓存

    private func scanAppCaches(claimedPaths: ClaimedPathRegistry) -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var skipped: [SkippedActiveItem] = []
        var isPartial = false

        let excludedTopCacheDirs: Set<String> = [
            "homebrew",
            "pnpm",
            "pypoetry",
            "google",
            "microsoft edge",
            "bravesoftware",
            "arc",
            "vivaldi",
            "firefox",
            "opera",
            "com.google.chrome",
            "com.google.chrome.canary",
            "com.microsoft.edgemac",
            "company.thebrowser.browser",
            "com.brave.browser",
            "com.vivaldi.vivaldi",
            "com.operasoftware.opera",
            "org.mozilla.firefox",
            "com.apple.safari",
        ]
        let safeAppleCacheAllowlist: Set<String> = [
            "com.apple.quicklook.thumbnailcache",
        ]

        let cachesRoot = homeDirectory.appendingPathComponent("Library/Caches")
        if let children = listImmediateChildren(of: cachesRoot) {
            for child in children {
                if Task.isCancelled { isPartial = true; break }
                if claimedPaths.isClaimedOrOverlapping(child.path) { continue }

                // 避免误扫含受保护子目录、主流浏览器缓存根或系统后台守护进程缓存
                let name = child.lastPathComponent
                let lowerTop = name.lowercased()
                if excludedTopCacheDirs.contains(lowerTop) {
                    continue
                }
                if lowerTop.hasPrefix("com.apple.") && !safeAppleCacheAllowlist.contains(lowerTop) {
                    continue
                }

                let decision = safetyGuard.validatePathForDeletion(url: child)
                guard decision.isAllowed else {
                    continue
                }

                if let reason = safetyGuard.runningAppBlockReason(bundleID: name, appName: name, path: child.path) {
                    skipped.append(SkippedActiveItem(
                        name: name,
                        path: child.path,
                        reason: reason,
                        categoryID: .appCaches
                    ))
                    continue
                }

                let isQuickLook = lowerTop == "com.apple.quicklook.thumbnailcache"
                let detail = isQuickLook ? String(localized: "QuickLook 缩略图缓存") : String(localized: "可重建的应用缓存")
                if let item = buildSafeCacheItem(
                    url: child,
                    categoryID: .appCaches,
                    detail: detail,
                    groupTag: name,
                    isPartial: &isPartial
                ) {
                    items.append(item)
                }
            }
        }

        // Electron/桌面应用明确缓存叶子：~/Library/Application Support/<App>/{Code Cache,GPUCache,DawnCache,Crashpad/completed}
        let appSupportRoot = homeDirectory.appendingPathComponent("Library/Application Support")
        let safeSupportLeaves = ["Code Cache", "GPUCache", "DawnCache", "Crashpad/completed"]
        if let appDirs = listImmediateChildren(of: appSupportRoot) {
            for appDir in appDirs {
                if Task.isCancelled { isPartial = true; break }
                let appName = appDir.lastPathComponent
                if safetyGuard.isProtectedBundleIdentifier(appName) { continue }
                if safetyGuard.isProtectedPath(appDir.path) { continue }
                // 避免与已处理的浏览器重复扫描
                let lowerName = appName.lowercased()
                if ["google", "microsoft edge", "arc", "bravesoftware", "vivaldi", "com.operasoftware.opera", "firefox"].contains(lowerName) {
                    continue
                }

                let appRunningReason = safetyGuard.runningAppBlockReason(bundleID: appName, appName: appName, path: appDir.path)
                var recordedSkip = false

                for leaf in safeSupportLeaves {
                    let leafURL = appDir.appendingPathComponent(leaf)
                    guard directoryExists(leafURL) else { continue }
                    if claimedPaths.isClaimedOrOverlapping(leafURL.path) { continue }
                    if !safetyGuard.validatePathForDeletion(url: leafURL).isAllowed { continue }

                    if let reason = appRunningReason {
                        if !recordedSkip {
                            skipped.append(SkippedActiveItem(
                                name: appName,
                                path: leafURL.path,
                                reason: reason,
                                categoryID: .appCaches
                            ))
                            recordedSkip = true
                        }
                        continue
                    }

                    if let item = buildSafeCacheItem(
                        url: leafURL,
                        categoryID: .appCaches,
                        detail: "\(appName) · \(leaf)",
                        groupTag: appName,
                        isPartial: &isPartial
                    ) {
                        items.append(item)
                    }
                }
            }
        }

        // Saved Application State（>30 天且对应 App 未运行）
        let savedStateRoot = homeDirectory.appendingPathComponent("Library/Saved Application State")
        let thirtyDaysAgo = nowProvider().addingTimeInterval(-30 * 86_400)
        if let states = listImmediateChildren(of: savedStateRoot) {
            for stateURL in states where stateURL.pathExtension.lowercased() == "savedstate" {
                if Task.isCancelled { isPartial = true; break }
                if claimedPaths.isClaimedOrOverlapping(stateURL.path) { continue }
                guard safetyGuard.validatePathForDeletion(url: stateURL).isAllowed else { continue }
                let bundleID = stateURL.deletingPathExtension().lastPathComponent
                if let reason = safetyGuard.runningAppBlockReason(bundleID: bundleID, appName: bundleID, path: stateURL.path) {
                    skipped.append(SkippedActiveItem(
                        name: bundleID,
                        path: stateURL.path,
                        reason: reason,
                        categoryID: .appCaches
                    ))
                    continue
                }
                let statResult = Self.measurePath(stateURL, timeout: 0.5)
                if statResult.isPartial { isPartial = true }
                guard statResult.bytes > 0 else { continue }
                guard let snapshot = safetyGuard.captureIdentity(for: stateURL) else { continue }
                if let latest = statResult.latestModifiedDate, latest < thirtyDaysAgo {
                    items.append(CleanupItem(
                        url: stateURL,
                        name: stateURL.lastPathComponent,
                        detail: String(localized: "超过 30 天未更新的窗口恢复状态"),
                        categoryID: .appCaches,
                        sizeBytes: statResult.bytes,
                        lastModifiedDate: latest,
                        isDirectory: true,
                        groupTag: String(localized: "窗口状态"),
                        usesGroupTagAsSafetyIdentifier: false,
                        identitySnapshot: snapshot
                    ))
                }
            }
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .appCaches, items: items, skippedItems: skipped, isPartial: isPartial)
    }

    // MARK: - 4. 日志与诊断报告

    private func scanLogsAndReports() -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var skipped: [SkippedActiveItem] = []
        var isPartial = false

        let logsRoot = homeDirectory.appendingPathComponent("Library/Logs")
        guard let children = listImmediateChildren(of: logsRoot) else {
            return CleanupCategoryResult(categoryID: .logsAndReports)
        }

        for child in children {
            if Task.isCancelled { isPartial = true; break }
            let name = child.lastPathComponent
            let lowerName = name.lowercased()

            // 保留 DiagnosticReports 目录本身，改为扫描内部子项
            if lowerName == "diagnosticreports" {
                if let reportChildren = listImmediateChildren(of: child) {
                    for report in reportChildren {
                        if Task.isCancelled { isPartial = true; break }
                        if report.lastPathComponent.lowercased().contains("filemanage") { continue }
                        if let item = buildSafeCacheItem(
                            url: report,
                            categoryID: .logsAndReports,
                            detail: String(localized: "系统或应用崩溃诊断报告"),
                            groupTag: String(localized: "诊断报告"),
                            usesGroupTagAsSafetyIdentifier: false,
                            isPartial: &isPartial
                        ) {
                            items.append(item)
                        }
                    }
                }
                continue
            }

            // 跳过本应用自身日志
            if lowerName.contains("filemanage") || lowerName.contains(safetyGuard.currentBundleID.lowercased()) {
                continue
            }

            guard safetyGuard.validatePathForDeletion(url: child).isAllowed else {
                continue
            }
            if let reason = safetyGuard.runningAppBlockReason(bundleID: name, appName: name, path: child.path) {
                skipped.append(SkippedActiveItem(
                    name: name,
                    path: child.path,
                    reason: reason,
                    categoryID: .logsAndReports
                ))
                continue
            }
            if let item = buildSafeCacheItem(
                url: child,
                categoryID: .logsAndReports,
                detail: String(localized: "应用运行日志"),
                groupTag: name,
                isPartial: &isPartial
            ) {
                items.append(item)
            }
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .logsAndReports, items: items, skippedItems: skipped, isPartial: isPartial)
    }

    // MARK: - 5. 安装包

    private func scanInstallers(installedApps: InstalledAppSnapshot) -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var isPartial = false
        let installerExtensions: Set<String> = ["dmg", "pkg", "xip"]
        let searchRoots = [
            homeDirectory.appendingPathComponent("Downloads"),
            homeDirectory.appendingPathComponent("Desktop"),
        ]

        var candidateFiles: [URL] = []
        for root in searchRoots {
            guard let level1 = listImmediateChildren(of: root) else { continue }
            for entry in level1 {
                if Task.isCancelled { isPartial = true; break }
                var st = stat()
                guard lstat(entry.path, &st) == 0 else { continue }
                let type = st.st_mode & S_IFMT
                if type == S_IFLNK { continue }

                if type == S_IFREG {
                    if installerExtensions.contains(entry.pathExtension.lowercased()) {
                        candidateFiles.append(entry)
                    }
                } else if type == S_IFDIR, !Self.isBundleLikeDirectoryName(entry.lastPathComponent) {
                    // 仅向下一层子目录扫描
                    if let level2 = listImmediateChildren(of: entry) {
                        for sub in level2 {
                            var subStat = stat()
                            guard lstat(sub.path, &subStat) == 0,
                                  (subStat.st_mode & S_IFMT) == S_IFREG,
                                  installerExtensions.contains(sub.pathExtension.lowercased())
                            else { continue }
                            candidateFiles.append(sub)
                        }
                    }
                }
            }
        }

        var seen = Set<String>()
        for fileURL in candidateFiles {
            if Task.isCancelled { isPartial = true; break }
            let stdPath = fileURL.standardizedFileURL.path
            guard seen.insert(stdPath).inserted else { continue }
            guard safetyGuard.validatePathForDeletion(url: fileURL).isAllowed else { continue }

            let measurement = Self.measurePath(fileURL, timeout: 0.5)
            guard measurement.bytes > 0 else { continue }

            let isInstalled = Self.doesInstallerMatchInstalledApp(
                filename: fileURL.lastPathComponent,
                installedAppNormalizedNames: installedApps.normalizedNames
            )
            let detail = isInstalled ? String(localized: "对应的 App 已安装") : String(localized: "可重新下载的安装包")
            guard let snapshot = safetyGuard.captureIdentity(for: fileURL) else { continue }

            items.append(CleanupItem(
                url: fileURL,
                name: fileURL.lastPathComponent,
                detail: detail,
                categoryID: .installers,
                sizeBytes: measurement.bytes,
                lastModifiedDate: measurement.latestModifiedDate,
                isDirectory: false,
                groupTag: fileURL.pathExtension.uppercased(),
                usesGroupTagAsSafetyIdentifier: false,
                isInstalledApp: isInstalled,
                autoSelectWhenSafe: isInstalled,
                identitySnapshot: snapshot
            ))
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .installers, items: items, isPartial: isPartial)
    }

    /// 规范化安装包名称并比对已安装应用集合（剥离扩展名、版本号、架构与常见打包词缀）。
    static func doesInstallerMatchInstalledApp(
        filename: String,
        installedAppNormalizedNames: Set<String>
    ) -> Bool {
        let base = (filename as NSString).deletingPathExtension.lowercased()
        let cleaned = normalizeInstallerBaseName(base)
        guard !cleaned.isEmpty else { return false }

        if installedAppNormalizedNames.contains(cleaned) {
            return true
        }
        // 前缀/包含模糊匹配（要求词长 >= 4 防止 "app"/"mac" 误配）
        for appName in installedAppNormalizedNames where appName.count >= 4 {
            if cleaned == appName || cleaned.hasPrefix(appName) || appName.hasPrefix(cleaned) {
                if min(cleaned.count, appName.count) >= 4 {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizeInstallerBaseName(_ raw: String) -> String {
        let noiseTokens: Set<String> = [
            "arm64", "x64", "x86", "x86_64", "aarch64", "universal", "intel", "apple",
            "silicon", "macos", "mac", "osx", "darwin", "installer", "setup", "install",
            "release", "stable", "beta", "alpha", "nightly", "latest", "dmg", "pkg", "xip",
        ]
        // 拆分为字母/数字令牌，跳过版本号与架构噪声词
        let parts = raw.split { ch in
            !(ch.isLetter || ch.isNumber)
        }.map(String.init)

        var kept: [String] = []
        for part in parts {
            let lower = part.lowercased()
            if noiseTokens.contains(lower) { continue }
            // 纯数字或 v123 版本号开头：一旦进入版本号通常后面都是构建号，直接停止
            if lower.allSatisfy(\.isNumber) { break }
            if lower.hasPrefix("v"), lower.count > 1, lower.dropFirst().first?.isNumber == true { break }
            kept.append(lower)
        }
        return kept.joined()
    }

    // MARK: - 6. 重复项

    private func scanDuplicates(claimedPaths: ClaimedPathRegistry) -> CleanupCategoryResult {
        let roots = [
            homeDirectory.appendingPathComponent("Downloads"),
            homeDirectory.appendingPathComponent("Desktop"),
            homeDirectory.appendingPathComponent("Documents"),
        ]
        return Self.findDuplicates(
            in: roots,
            minimumFileBytes: 1_048_576, // 1 MB
            maxDepth: 4,
            timeBudget: 4.0,
            safetyGuard: safetyGuard,
            excludedCheck: { claimedPaths.isClaimedOrOverlapping($0) }
        )
    }

    /// 独立可测的重复文件检测（大小分桶 → 头尾 8 KB 采样哈希 → SHA256 全量校验）。
    static func findDuplicates(
        in roots: [URL],
        minimumFileBytes: Int64 = 1_048_576,
        maxDepth: Int = 4,
        timeBudget: TimeInterval = 4.0,
        safetyGuard: CleanupSafetyGuard,
        excludedCheck: (String) -> Bool = { _ in false }
    ) -> CleanupCategoryResult {
        let deadline = Date().addingTimeInterval(timeBudget)
        var isPartial = false
        var bucketsBySize: [Int64: [(url: URL, modDate: Date?, allocatedSize: Int64, dev: dev_t, ino: ino_t)]] = [:]
        var seenInodes = Set<DiskStorageAnalyzer.FileIdentityKey>()
        let fm = FileManager.default

        for root in roots {
            if Date() >= deadline || Task.isCancelled { isPartial = true; break }
            var rootStat = stat()
            guard lstat(root.path, &rootStat) == 0,
                  (rootStat.st_mode & S_IFMT) == S_IFDIR
            else { continue }
            let rootDevice = rootStat.st_dev
            let rootDepth = root.standardizedFileURL.pathComponents.count

            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles],
                errorHandler: { _, _ in
                    isPartial = true
                    return true
                }
            ) else {
                isPartial = true
                continue
            }

            for case let fileURL as URL in enumerator {
                if Date() >= deadline || Task.isCancelled { isPartial = true; break }

                let stdURL = fileURL.standardizedFileURL
                let depth = stdURL.pathComponents.count - rootDepth
                if depth > maxDepth {
                    enumerator.skipDescendants()
                    continue
                }

                let lowerPath = stdURL.path.lowercased()
                if lowerPath.contains("/library/mobile documents") || lowerPath.contains("/library/cloudstorage") {
                    enumerator.skipDescendants()
                    continue
                }

                let name = stdURL.lastPathComponent
                if isBundleLikeDirectoryName(name) {
                    enumerator.skipDescendants()
                    continue
                }

                var st = stat()
                guard lstat(stdURL.path, &st) == 0 else { continue }
                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFLNK {
                    enumerator.skipDescendants()
                    continue
                }
                if st.st_dev != rootDevice {
                    if fileType == S_IFDIR { enumerator.skipDescendants() }
                    continue
                }
                guard fileType == S_IFREG else { continue }

                // 跳过 iCloud 云占位文件（SF_DATALESS），绝不触发隐式下载
                if (st.st_flags & UInt32(SF_DATALESS)) != 0 { continue }

                let logicalSize = Int64(st.st_size)
                guard logicalSize >= minimumFileBytes else { continue }
                if excludedCheck(stdURL.path) { continue }
                if !safetyGuard.validatePathForDeletion(url: stdURL).isAllowed { continue }

                let identity = DiskStorageAnalyzer.FileIdentityKey(device: st.st_dev, inode: st.st_ino)
                // 同一个硬链接 inode 不是可额外释放空间的重复副本
                guard seenInodes.insert(identity).inserted else { continue }

                let values = try? stdURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey])
                let allocBytes = Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? Int(st.st_blocks) * 512)
                // 零物理分配块的文件视为占位/稀疏无收益文件，跳过且不读内容
                guard allocBytes > 0 else { continue }
                let modDate = values?.contentModificationDate ?? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))

                bucketsBySize[logicalSize, default: []].append((stdURL, modDate, allocBytes, st.st_dev, st.st_ino))
            }
        }

        // 第二步：头尾 8 KB 采样哈希
        var items: [CleanupItem] = []
        for (logicalSize, group) in bucketsBySize where group.count >= 2 {
            if Date() >= deadline || Task.isCancelled { isPartial = true; break }

            var bySampleHash: [String: [(url: URL, modDate: Date?, allocatedSize: Int64, dev: dev_t, ino: ino_t)]] = [:]
            for candidate in group {
                if Date() >= deadline || Task.isCancelled { isPartial = true; break }
                if let sample = computeHeadTailSampleHash(url: candidate.url, fileSize: logicalSize, sampleBytes: 8_192) {
                    bySampleHash[sample, default: []].append(candidate)
                }
            }

            // 第三步：全量 SHA256 精确确认
            for (_, sampleGroup) in bySampleHash where sampleGroup.count >= 2 {
                if Date() >= deadline || Task.isCancelled { isPartial = true; break }
                var byFullHash: [String: [(url: URL, modDate: Date?, allocatedSize: Int64, dev: dev_t, ino: ino_t)]] = [:]
                for candidate in sampleGroup {
                    if Date() >= deadline || Task.isCancelled { isPartial = true; break }
                    if let full = computeFullSHA256(url: candidate.url, deadline: deadline) {
                        byFullHash[full, default: []].append(candidate)
                    } else if Date() >= deadline || Task.isCancelled {
                        isPartial = true
                        break
                    }
                }

                for (_, exactGroup) in byFullHash where exactGroup.count >= 2 {
                    // 原件保留优先级：~/Documents > ~/Desktop > ~/Downloads > 其他；同级再按修改时间最新 / 路径最短 / 字典序靠前
                    let sorted = exactGroup.sorted { lhs, rhs in
                        let lRank = Self.duplicateOriginalLocationRank(for: lhs.url, homeDirectory: safetyGuard.homeDirectory)
                        let rRank = Self.duplicateOriginalLocationRank(for: rhs.url, homeDirectory: safetyGuard.homeDirectory)
                        if lRank != rRank { return lRank > rRank }
                        let lDate = lhs.modDate ?? .distantPast
                        let rDate = rhs.modDate ?? .distantPast
                        if lDate != rDate { return lDate > rDate }
                        if lhs.url.path.count != rhs.url.path.count { return lhs.url.path.count < rhs.url.path.count }
                        return lhs.url.path < rhs.url.path
                    }
                    let original = sorted[0]
                    for duplicate in sorted.dropFirst() {
                        guard let snapshot = safetyGuard.captureIdentity(for: duplicate.url) else { continue }
                        let inDocuments = Self.isInsideHomeSubdirectory(
                            duplicate.url,
                            subdirectory: "documents",
                            homeDirectory: safetyGuard.homeDirectory
                        )
                        items.append(CleanupItem(
                            url: duplicate.url,
                            name: duplicate.url.lastPathComponent,
                            detail: String(localized: "与 \(original.url.lastPathComponent) 内容完全相同"),
                            categoryID: .duplicates,
                            sizeBytes: duplicate.allocatedSize,
                            lastModifiedDate: duplicate.modDate,
                            isDirectory: false,
                            groupTag: original.url.lastPathComponent,
                            usesGroupTagAsSafetyIdentifier: false,
                            autoSelectWhenSafe: !inDocuments,
                            identitySnapshot: snapshot
                        ))
                    }
                }
            }
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .duplicates, items: items, isPartial: isPartial)
    }

    private static func computeHeadTailSampleHash(url: URL, fileSize: Int64, sampleBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            let head = try handle.read(upToCount: sampleBytes) ?? Data()
            hasher.update(data: head)
            if fileSize > Int64(sampleBytes) {
                let tailOffset = UInt64(max(0, fileSize - Int64(sampleBytes)))
                try handle.seek(toOffset: tailOffset)
                let tail = try handle.read(upToCount: sampleBytes) ?? Data()
                hasher.update(data: tail)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func duplicateOriginalLocationRank(for url: URL, homeDirectory: URL) -> Int {
        if isInsideHomeSubdirectory(url, subdirectory: "documents", homeDirectory: homeDirectory) { return 3 }
        if isInsideHomeSubdirectory(url, subdirectory: "desktop", homeDirectory: homeDirectory) { return 2 }
        if isInsideHomeSubdirectory(url, subdirectory: "downloads", homeDirectory: homeDirectory) { return 1 }
        return 0
    }

    private static func isInsideHomeSubdirectory(_ url: URL, subdirectory: String, homeDirectory: URL) -> Bool {
        let candidateRaw = url.standardizedFileURL.path.lowercased()
        let candidateReal = (CleanupSafetyGuard.realpathString(url.path) ?? url.standardizedFileURL.path).lowercased()
        let homeRaw = homeDirectory.standardizedFileURL.path.lowercased()
        let homeReal = (CleanupSafetyGuard.realpathString(homeDirectory.path) ?? homeDirectory.standardizedFileURL.path).lowercased()
        let prefixes = [
            homeRaw + "/" + subdirectory,
            homeReal + "/" + subdirectory,
        ]
        return prefixes.contains { prefix in
            candidateRaw == prefix || candidateRaw.hasPrefix(prefix + "/")
                || candidateReal == prefix || candidateReal.hasPrefix(prefix + "/")
        }
    }

    private static func computeFullSHA256(url: URL, deadline: Date) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 262_144 // 256 KB
        do {
            while let data = try handle.read(upToCount: chunkSize), !data.isEmpty {
                if Date() >= deadline || Task.isCancelled { return nil }
                hasher.update(data: data)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 7. App 残留文件（孤儿数据，30 天年龄守卫）

    private func scanAppLeftovers(
        installedApps: InstalledAppSnapshot,
        claimedPaths: ClaimedPathRegistry
    ) -> CleanupCategoryResult {
        // fail-closed：已安装应用快照为空视为异常，整体跳过
        guard !installedApps.bundleIDs.isEmpty || !installedApps.normalizedNames.isEmpty else {
            return CleanupCategoryResult(categoryID: .appLeftovers, isPartial: true)
        }

        var items: [CleanupItem] = []
        var skipped: [SkippedActiveItem] = []
        var isPartial = false
        let cutoff = nowProvider().addingTimeInterval(-30 * 86_400)

        let searchRoots = [
            homeDirectory.appendingPathComponent("Library/Caches"),
            homeDirectory.appendingPathComponent("Library/Logs"),
            homeDirectory.appendingPathComponent("Library/Saved Application State"),
        ]

        for root in searchRoots {
            guard let children = listImmediateChildren(of: root) else { continue }
            for child in children {
                if Task.isCancelled { isPartial = true; break }
                if claimedPaths.isClaimedOrOverlapping(child.path) { continue }

                let rawName = child.lastPathComponent
                let lowerRaw = rawName.lowercased()
                let isSavedState = lowerRaw.hasSuffix(".savedstate")
                let candidateID = isSavedState
                    ? String(rawName.dropLast(".savedState".count))
                    : rawName
                let lowerID = candidateID.lowercased()

                // 仅匹配反向 DNS 命名项或 .savedState
                guard isReverseDNSOrSavedState(lowerRaw: lowerRaw, lowerID: lowerID) else { continue }
                if lowerID.hasPrefix("com.apple.") { continue }
                if safetyGuard.isProtectedBundleIdentifier(lowerID) { continue }
                guard safetyGuard.validatePathForDeletion(url: child).isAllowed else { continue }

                // 如果正在运行则跳过
                if let reason = safetyGuard.runningAppBlockReason(bundleID: candidateID, path: child.path) {
                    skipped.append(SkippedActiveItem(
                        name: candidateID,
                        path: child.path,
                        reason: reason,
                        categoryID: .appLeftovers
                    ))
                    continue
                }

                // 如果匹配到已安装应用（bundleID 或末段应用名 / Caskroom）则不是残留
                if isBundleMatchingInstalledApps(lowerID, installedApps: installedApps) {
                    continue
                }

                // 30 天年龄守卫：目录本身或任意子项 30 天内有修改则绝不视为孤儿
                let measurement = Self.measurePath(
                    child,
                    timeout: 1.5,
                    stopIfModifiedAfter: cutoff
                )
                if measurement.abortedDueToRecentModification {
                    continue
                }
                if measurement.isPartial {
                    isPartial = true
                    // 无法完整确认目录内没有近期修改时 fail-closed 跳过
                    continue
                }
                guard measurement.bytes > 0 else { continue }
                if let latest = measurement.latestModifiedDate, latest >= cutoff {
                    continue
                }

                guard let snapshot = safetyGuard.captureIdentity(for: child) else { continue }
                items.append(CleanupItem(
                    url: child,
                    name: rawName,
                    detail: String(localized: "疑似来自已卸载 App（超过 30 天未更新）"),
                    categoryID: .appLeftovers,
                    sizeBytes: measurement.bytes,
                    lastModifiedDate: measurement.latestModifiedDate,
                    isDirectory: measurement.isDirectory,
                    groupTag: candidateID,
                    identitySnapshot: snapshot
                ))
            }
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .appLeftovers, items: items, skippedItems: skipped, isPartial: isPartial)
    }

    private func isReverseDNSOrSavedState(lowerRaw: String, lowerID: String) -> Bool {
        if lowerRaw.hasSuffix(".savedstate") { return true }
        let prefixes = ["com.", "org.", "net.", "io.", "dev.", "me.", "co.", "app.", "ch.", "de.", "jp.", "cn."]
        return prefixes.contains(where: { lowerID.hasPrefix($0) }) && lowerID.split(separator: ".").count >= 2
    }

    private func isBundleMatchingInstalledApps(_ lowerBundleID: String, installedApps: InstalledAppSnapshot) -> Bool {
        if installedApps.bundleIDs.contains(lowerBundleID) {
            return true
        }
        // 检查前缀关系（如 com.vendor.AppHelper vs com.vendor.App）
        for installed in installedApps.bundleIDs {
            if lowerBundleID.hasPrefix(installed + ".") || installed.hasPrefix(lowerBundleID + ".") {
                return true
            }
        }
        // 检查末段名与已安装应用规范名
        let parts = lowerBundleID.split(separator: ".").map(String.init)
        if let last = parts.last, last.count >= 4 {
            let normLast = Self.normalizeAppName(last)
            if installedApps.normalizedNames.contains(normLast) {
                return true
            }
        }
        return false
    }

    // MARK: - 8. 未使用的 App（>90 天 & >5 MB）

    private func scanUnusedApps() -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var skipped: [SkippedActiveItem] = []
        var isPartial = false
        let now = nowProvider()
        let cutoff = now.addingTimeInterval(-90 * 86_400)
        let minBytes: Int64 = 5 * 1_024 * 1_024

        for appDir in applicationDirectories {
            guard let children = listImmediateChildren(of: appDir) else { continue }
            for appURL in children where appURL.pathExtension.lowercased() == "app" {
                if Task.isCancelled { isPartial = true; break }

                let info = safetyGuard.readAppBundleInfo(at: appURL)
                let appName = info.displayName ?? appURL.deletingPathExtension().lastPathComponent

                if safetyGuard.isCurrentAppBundle(url: appURL, bundleID: info.bundleID) { continue }
                if safetyGuard.isSystemCoreApplication(url: appURL, bundleID: info.bundleID) { continue }
                if let bid = info.bundleID, safetyGuard.isProtectedBundleIdentifier(bid) { continue }

                if let reason = safetyGuard.runningAppBlockReason(bundleID: info.bundleID, appName: appName, path: appURL.path) {
                    skipped.append(SkippedActiveItem(
                        name: appName,
                        path: appURL.path,
                        reason: reason,
                        categoryID: .unusedApps
                    ))
                    continue
                }

                guard safetyGuard.validatePathForDeletion(url: appURL, allowsApplicationBundleTrash: true).isAllowed else {
                    continue
                }

                guard let lastUsed = Self.readApplicationLastUsedDate(at: appURL),
                      lastUsed < cutoff
                else {
                    continue
                }

                let measurement = Self.measurePath(appURL, timeout: 1.5)
                if measurement.isPartial { isPartial = true }
                guard measurement.bytes > minBytes else { continue }

                let days = max(90, Int(now.timeIntervalSince(lastUsed) / 86_400))
                guard let snapshot = safetyGuard.captureIdentity(for: appURL) else { continue }
                items.append(CleanupItem(
                    url: appURL,
                    name: appName,
                    detail: String(localized: "已 \(days) 天未打开"),
                    categoryID: .unusedApps,
                    sizeBytes: measurement.bytes,
                    lastModifiedDate: measurement.latestModifiedDate,
                    lastUsedDate: lastUsed,
                    isDirectory: true,
                    groupTag: info.bundleID,
                    allowsApplicationBundleTrash: true,
                    identitySnapshot: snapshot
                ))
            }
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .unusedApps, items: items, skippedItems: skipped, isPartial: isPartial)
    }

    private static func readApplicationLastUsedDate(at url: URL) -> Date? {
        if let mdItem = MDItemCreateWithURL(nil, url as CFURL),
           let value = MDItemCopyAttribute(mdItem, kMDItemLastUsedDate) as? Date
        {
            return value
        }
        return (try? url.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate
    }

    // MARK: - 9. 旧下载项（>90 天）

    private func scanOldDownloads(claimedPaths: ClaimedPathRegistry) -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var isPartial = false
        let now = nowProvider()
        let cutoff = now.addingTimeInterval(-90 * 86_400)
        let downloadsRoot = homeDirectory.appendingPathComponent("Downloads")

        var rootStat = stat()
        guard lstat(downloadsRoot.path, &rootStat) == 0,
              let children = listImmediateChildren(of: downloadsRoot)
        else {
            return CleanupCategoryResult(categoryID: .oldDownloads)
        }
        let rootDevice = rootStat.st_dev

        for child in children {
            if Task.isCancelled { isPartial = true; break }
            let name = child.lastPathComponent
            if name.hasPrefix(".") { continue }
            if claimedPaths.isClaimedOrOverlapping(child.path) { continue }

            var st = stat()
            guard lstat(child.path, &st) == 0 else { continue }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK { continue }
            if st.st_dev != rootDevice { continue }
            guard safetyGuard.validatePathForDeletion(url: child).isAllowed else { continue }

            let measurement = Self.measurePath(child, timeout: 1.0, stopIfModifiedAfter: cutoff)
            if measurement.abortedDueToRecentModification { continue }
            if measurement.isPartial {
                isPartial = true
                continue
            }
            guard measurement.bytes > 0,
                  let latest = measurement.latestModifiedDate,
                  latest < cutoff
            else { continue }

            let days = max(90, Int(now.timeIntervalSince(latest) / 86_400))
            guard let snapshot = safetyGuard.captureIdentity(for: child) else { continue }
            items.append(CleanupItem(
                url: child,
                name: name,
                detail: String(localized: "\(days) 天未动过"),
                categoryID: .oldDownloads,
                sizeBytes: measurement.bytes,
                lastModifiedDate: latest,
                isDirectory: (type == S_IFDIR),
                groupTag: "Downloads",
                usesGroupTagAsSafetyIdentifier: false,
                identitySnapshot: snapshot
            ))
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .oldDownloads, items: items, isPartial: isPartial)
    }

    // MARK: - 10. 邮件附件

    private func scanMailAttachments() -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var skipped: [SkippedActiveItem] = []
        var isPartial = false
        let now = nowProvider()
        let cutoff = now.addingTimeInterval(-30 * 86_400)
        let minTotalBytes: Int64 = 5 * 1_024 * 1_024

        let mailRoots = [
            homeDirectory.appendingPathComponent("Library/Mail Downloads"),
            homeDirectory.appendingPathComponent("Library/Containers/com.apple.mail/Data/Library/Mail Downloads"),
        ]
        let existingRoots = mailRoots.filter(directoryExists)
        guard !existingRoots.isEmpty else {
            return CleanupCategoryResult(categoryID: .mailAttachments)
        }

        if let reason = safetyGuard.runningAppBlockReason(bundleID: "com.apple.mail", appName: "Mail") {
            for root in existingRoots {
                skipped.append(SkippedActiveItem(
                    name: String(localized: "邮件附件缓存"),
                    path: root.path,
                    reason: reason,
                    categoryID: .mailAttachments
                ))
            }
            return CleanupCategoryResult(categoryID: .mailAttachments, skippedItems: skipped)
        }

        var candidateItems: [CleanupItem] = []
        var totalOldBytes: Int64 = 0

        for root in existingRoots {
            guard let children = listImmediateChildren(of: root) else {
                isPartial = true
                continue
            }
            for child in children {
                if Task.isCancelled { isPartial = true; break }
                if child.lastPathComponent.hasPrefix(".") { continue }
                guard safetyGuard.validatePathForDeletion(url: child).isAllowed else { continue }

                let measurement = Self.measurePath(child, timeout: 1.0, stopIfModifiedAfter: cutoff)
                if measurement.abortedDueToRecentModification { continue }
                if measurement.isPartial { isPartial = true; continue }
                guard measurement.bytes > 0,
                      let latest = measurement.latestModifiedDate,
                      latest < cutoff
                else { continue }

                let days = max(30, Int(now.timeIntervalSince(latest) / 86_400))
                guard let snapshot = safetyGuard.captureIdentity(for: child) else { continue }
                totalOldBytes += measurement.bytes
                candidateItems.append(CleanupItem(
                    url: child,
                    name: child.lastPathComponent,
                    detail: String(localized: "已打开超过 \(days) 天的邮件附件副本"),
                    categoryID: .mailAttachments,
                    sizeBytes: measurement.bytes,
                    lastModifiedDate: latest,
                    isDirectory: measurement.isDirectory,
                    groupTag: "Mail",
                    usesGroupTagAsSafetyIdentifier: false,
                    identitySnapshot: snapshot
                ))
            }
        }

        if totalOldBytes > minTotalBytes {
            items = candidateItems.sorted { $0.sizeBytes > $1.sizeBytes }
        }
        return CleanupCategoryResult(categoryID: .mailAttachments, items: items, skippedItems: skipped, isPartial: isPartial)
    }

    // MARK: - 11. 项目构建产物

    private func scanProjectArtifacts(claimedPaths: ClaimedPathRegistry) -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var isPartial = false
        let now = nowProvider()
        let cutoff = now.addingTimeInterval(-7 * 86_400)
        let minBytes: Int64 = 10 * 1_024 * 1_024
        let deadline = Date().addingTimeInterval(3.5)
        let maxDepth = 4
        let targetNames: Set<String> = [
            "node_modules", "target", "DerivedData", ".next", ".nuxt",
            "dist", "build", "__pycache__", ".venv",
        ]
        let fm = FileManager.default

        for root in projectSearchRoots {
            if Date() >= deadline || Task.isCancelled { isPartial = true; break }
            var rootStat = stat()
            guard lstat(root.path, &rootStat) == 0,
                  (rootStat.st_mode & S_IFMT) == S_IFDIR
            else { continue }
            let rootDevice = rootStat.st_dev
            let rootDepth = root.standardizedFileURL.pathComponents.count

            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsPackageDescendants],
                errorHandler: { _, _ in
                    isPartial = true
                    return true
                }
            ) else {
                continue
            }

            for case let dirURL as URL in enumerator {
                if Date() >= deadline || Task.isCancelled { isPartial = true; break }

                let stdURL = dirURL.standardizedFileURL
                let depth = stdURL.pathComponents.count - rootDepth
                let name = stdURL.lastPathComponent

                if depth > maxDepth {
                    enumerator.skipDescendants()
                    continue
                }
                if name == ".git" || (name.hasPrefix(".") && !targetNames.contains(name)) {
                    enumerator.skipDescendants()
                    continue
                }

                let lowerPath = stdURL.path.lowercased()
                if lowerPath.contains("/library/mobile documents") || lowerPath.contains("/library/cloudstorage") {
                    enumerator.skipDescendants()
                    continue
                }

                var st = stat()
                guard lstat(stdURL.path, &st) == 0 else { continue }
                let type = st.st_mode & S_IFMT
                if type == S_IFLNK {
                    enumerator.skipDescendants()
                    continue
                }
                if st.st_dev != rootDevice {
                    if type == S_IFDIR { enumerator.skipDescendants() }
                    continue
                }
                guard type == S_IFDIR else { continue }

                guard targetNames.contains(name) else { continue }
                // 命中构建产物目录后不再深入其内部
                enumerator.skipDescendants()

                // P2-2：通用目录名 build / dist / target 必须要求父目录存在工程标记文件
                let parentDirURL = stdURL.deletingLastPathComponent()
                if Self.genericArtifactNamesRequiringMarker.contains(name),
                   !Self.hasProjectMarker(in: parentDirURL)
                {
                    continue
                }

                if claimedPaths.isClaimedOrOverlapping(stdURL.path) { continue }
                guard safetyGuard.validatePathForDeletion(url: stdURL).isAllowed else { continue }

                let remainingBudget = max(0.2, deadline.timeIntervalSinceNow)
                let measurement = Self.measurePath(
                    stdURL,
                    timeout: min(1.0, remainingBudget),
                    stopIfModifiedAfter: cutoff
                )
                if measurement.abortedDueToRecentModification { continue }
                if measurement.isPartial { isPartial = true; continue }
                guard measurement.bytes >= minBytes,
                      let latest = measurement.latestModifiedDate,
                      latest < cutoff
                else { continue }

                guard let snapshot = safetyGuard.captureIdentity(for: stdURL) else { continue }
                let days = max(7, Int(now.timeIntervalSince(latest) / 86_400))
                let projectName = parentDirURL.lastPathComponent
                items.append(CleanupItem(
                    url: stdURL,
                    name: "\(projectName)/\(name)",
                    detail: String(localized: "\(days) 天未改动的可重建产物"),
                    categoryID: .projectArtifacts,
                    sizeBytes: measurement.bytes,
                    lastModifiedDate: latest,
                    isDirectory: true,
                    groupTag: name,
                    usesGroupTagAsSafetyIdentifier: false,
                    identitySnapshot: snapshot
                ))
            }
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .projectArtifacts, items: items, isPartial: isPartial)
    }

    static let genericArtifactNamesRequiringMarker: Set<String> = ["build", "dist", "target"]

    static func hasProjectMarker(in parentDirectory: URL) -> Bool {
        let markerFiles: Set<String> = [
            "package.json",
            "cargo.toml",
            "package.swift",
            "pom.xml",
            "build.gradle",
            "build.gradle.kts",
            "cmakelists.txt",
            "makefile",
            "pyproject.toml",
            "go.mod",
        ]
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: parentDirectory.path) else {
            return false
        }
        for entry in entries {
            let lower = entry.lowercased()
            if markerFiles.contains(lower) {
                return true
            }
            if lower.hasSuffix(".xcodeproj") || lower.hasSuffix(".xcworkspace") {
                return true
            }
        }
        return false
    }

    // MARK: - 12. 大文件与镜像数据

    private func scanLargeReviewItems(claimedPaths: ClaimedPathRegistry) -> CleanupCategoryResult {
        var items: [CleanupItem] = []
        var skipped: [SkippedActiveItem] = []
        var isPartial = false
        let home = homeDirectory
        let minDirBytes: Int64 = 100 * 1_024 * 1_024
        let minFileBytes: Int64 = 200 * 1_024 * 1_024

        let knownDirs: [(path: String, displayName: String, detail: String, tag: String)] = [
            ("Library/Developer/Xcode/Archives", "Xcode Archives", String(localized: "历史打包归档，若不再需要排查崩溃可清理"), "Xcode"),
            ("Library/Application Support/MobileSync/Backup", String(localized: "iOS / iPadOS 本地备份"), String(localized: "设备本地备份文件，删除前确认已有 iCloud 或其他备份"), String(localized: "备份")),
            ("Library/Developer/CoreSimulator/Devices", String(localized: "CoreSimulator 设备数据"), String(localized: "模拟器设备镜像与数据"), "Simulator"),
            ("Library/Containers/com.docker.docker/Data", String(localized: "Docker Desktop 数据"), String(localized: "本地容器镜像与虚拟磁盘（建议优先在 Docker 内清理）"), "Docker"),
            (".ollama/models", String(localized: "Ollama 本地模型"), String(localized: "已下载的大语言模型权重"), String(localized: "AI 模型")),
            (".cache/huggingface", String(localized: "Hugging Face 缓存"), String(localized: "本地模型与数据集缓存"), String(localized: "AI 模型")),
            (".gradle/caches", String(localized: "Gradle 全局依赖缓存"), String(localized: "Gradle 依赖缓存（删除后下次构建需重新下载）"), "Gradle"),
        ]

        for entry in knownDirs {
            if Task.isCancelled { isPartial = true; break }
            let url = home.appendingPathComponent(entry.path)
            guard directoryExists(url) else { continue }
            if claimedPaths.isClaimedOrOverlapping(url.path) { continue }

            // P1-3：Docker Desktop / CoreSimulator 运行中时跳过并记录
            if entry.path == "Library/Containers/com.docker.docker/Data" {
                let dockerReason = safetyGuard.runningAppBlockReason(bundleID: "com.docker.docker", appName: "Docker Desktop", path: url.path)
                    ?? safetyGuard.runningAppBlockReason(appName: "docker")
                    ?? safetyGuard.runningAppBlockReason(appName: "com.docker.backend")
                    ?? safetyGuard.runningAppBlockReason(appName: "Docker")
                if let reason = dockerReason {
                    skipped.append(SkippedActiveItem(
                        name: entry.displayName,
                        path: url.path,
                        reason: reason,
                        categoryID: .largeReviewItems
                    ))
                    continue
                }
            } else if entry.path == "Library/Developer/CoreSimulator/Devices" {
                let simReason = safetyGuard.runningAppBlockReason(bundleID: "com.apple.iphonesimulator", appName: "Simulator", path: url.path)
                    ?? safetyGuard.runningAppBlockReason(bundleID: "com.apple.dt.Xcode", appName: "Xcode")
                    ?? safetyGuard.runningAppBlockReason(appName: "xcodebuild")
                if let reason = simReason {
                    skipped.append(SkippedActiveItem(
                        name: entry.displayName,
                        path: url.path,
                        reason: reason,
                        categoryID: .largeReviewItems
                    ))
                    continue
                }
            }

            let measurement = Self.measurePath(url, timeout: 2.0)
            if measurement.isPartial { isPartial = true }
            guard measurement.bytes >= minDirBytes else { continue }

            let safety = safetyGuard.validatePathForDeletion(url: url)
            if !safety.isAllowed {
                // 硬保护项仅作安全提示记录，不提供直接删除按钮以免触发拒绝
                let denial = safety.denialReason ?? String(localized: "受保护路径")
                let formattedSize = ByteCountFormatter.string(fromByteCount: measurement.bytes, countStyle: .file)
                skipped.append(SkippedActiveItem(
                    name: entry.displayName,
                    path: url.path,
                    reason: String(localized: "\(denial)（占 \(formattedSize)，如需清理请手动操作）"),
                    categoryID: .largeReviewItems
                ))
                continue
            }

            guard let snapshot = safetyGuard.captureIdentity(for: url) else { continue }
            items.append(CleanupItem(
                url: url,
                name: entry.displayName,
                detail: entry.detail,
                categoryID: .largeReviewItems,
                sizeBytes: measurement.bytes,
                lastModifiedDate: measurement.latestModifiedDate,
                isDirectory: true,
                groupTag: entry.tag,
                usesGroupTagAsSafetyIdentifier: false,
                identitySnapshot: snapshot
            ))
        }

        // ~/Downloads 与 ~/Desktop 中 >= 200 MB 的单文件（未在其他分类出现）
        let fileRoots = [
            home.appendingPathComponent("Downloads"),
            home.appendingPathComponent("Desktop"),
        ]
        for root in fileRoots {
            guard let children = listImmediateChildren(of: root) else { continue }
            for child in children {
                if Task.isCancelled { isPartial = true; break }
                if child.lastPathComponent.hasPrefix(".") { continue }
                if claimedPaths.isClaimedOrOverlapping(child.path) { continue }
                var st = stat()
                guard lstat(child.path, &st) == 0,
                      (st.st_mode & S_IFMT) == S_IFREG
                else { continue }
                guard safetyGuard.validatePathForDeletion(url: child).isAllowed else { continue }
                let measurement = Self.measurePath(child, timeout: 0.5)
                guard measurement.bytes >= minFileBytes else { continue }
                guard let snapshot = safetyGuard.captureIdentity(for: child) else { continue }

                items.append(CleanupItem(
                    url: child,
                    name: child.lastPathComponent,
                    detail: String(localized: "位于 \(root.lastPathComponent) 的大文件"),
                    categoryID: .largeReviewItems,
                    sizeBytes: measurement.bytes,
                    lastModifiedDate: measurement.latestModifiedDate,
                    isDirectory: false,
                    groupTag: String(localized: "大文件"),
                    usesGroupTagAsSafetyIdentifier: false,
                    identitySnapshot: snapshot
                ))
            }
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }
        return CleanupCategoryResult(categoryID: .largeReviewItems, items: items, skippedItems: skipped, isPartial: isPartial)
    }

    // MARK: - 通用辅助工具

    private func buildSafeCacheItem(
        url: URL,
        categoryID: CleanupCategoryID,
        detail: String,
        groupTag: String?,
        usesGroupTagAsSafetyIdentifier: Bool = true,
        isPartial: inout Bool
    ) -> CleanupItem? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        guard safetyGuard.validatePathForDeletion(url: url).isAllowed else { return nil }
        let measurement = Self.measurePath(url, timeout: 1.5)
        if measurement.isPartial { isPartial = true }
        guard measurement.bytes > 0 else { return nil }
        guard let snapshot = safetyGuard.captureIdentity(for: url) else { return nil }
        return CleanupItem(
            url: url,
            name: url.lastPathComponent,
            detail: detail,
            categoryID: categoryID,
            sizeBytes: measurement.bytes,
            lastModifiedDate: measurement.latestModifiedDate,
            isDirectory: measurement.isDirectory,
            groupTag: groupTag,
            usesGroupTagAsSafetyIdentifier: usesGroupTagAsSafetyIdentifier,
            identitySnapshot: snapshot
        )
    }

    private func directoryExists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private func listImmediateChildren(of dir: URL) -> [URL]? {
        var st = stat()
        guard lstat(dir.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR
        else { return nil }
        return try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: []
        )
    }

    private static func isBundleLikeDirectoryName(_ name: String) -> Bool {
        let lower = name.lowercased()
        let suffixes = [".app", ".bundle", ".framework", ".xcarchive", ".photoslibrary", ".musiclibrary", ".tvlibrary", ".vmwarevm", ".parallels"]
        return suffixes.contains(where: { lower.hasSuffix($0) })
    }

    // MARK: - 已安装应用快照

    private struct InstalledAppSnapshot {
        let bundleIDs: Set<String>
        let normalizedNames: Set<String>
    }

    private func collectInstalledApps() -> InstalledAppSnapshot {
        var bundleIDs = Set<String>()
        var normalizedNames = Set<String>()

        var scanDirs = applicationDirectories
        scanDirs.append(systemApplicationDirectory)

        for dir in scanDirs {
            guard let children = listImmediateChildren(of: dir) else { continue }
            for child in children {
                let ext = child.pathExtension.lowercased()
                if ext == "app" {
                    let info = safetyGuard.readAppBundleInfo(at: child)
                    if let bid = info.bundleID, !bid.isEmpty {
                        bundleIDs.insert(bid.lowercased())
                    }
                    let fileBase = child.deletingPathExtension().lastPathComponent
                    let normFile = Self.normalizeAppName(fileBase)
                    if !normFile.isEmpty { normalizedNames.insert(normFile) }
                    if let display = info.displayName {
                        let normDisplay = Self.normalizeAppName(display)
                        if !normDisplay.isEmpty { normalizedNames.insert(normDisplay) }
                    }
                } else if ext.isEmpty && dir.path == systemApplicationDirectory.path {
                    // /System/Applications/Utilities
                    if let utilities = listImmediateChildren(of: child) {
                        for util in utilities where util.pathExtension.lowercased() == "app" {
                            let info = safetyGuard.readAppBundleInfo(at: util)
                            if let bid = info.bundleID, !bid.isEmpty {
                                bundleIDs.insert(bid.lowercased())
                            }
                            let norm = Self.normalizeAppName(util.deletingPathExtension().lastPathComponent)
                            if !norm.isEmpty { normalizedNames.insert(norm) }
                        }
                    }
                }
            }
        }

        for caskDir in caskroomDirectories {
            guard let casks = listImmediateChildren(of: caskDir) else { continue }
            for cask in casks {
                let norm = Self.normalizeAppName(cask.lastPathComponent)
                if !norm.isEmpty { normalizedNames.insert(norm) }
            }
        }

        return InstalledAppSnapshot(bundleIDs: bundleIDs, normalizedNames: normalizedNames)
    }

    private static func normalizeAppName(_ raw: String) -> String {
        raw.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: - 单路径物理体积与最近修改时间测量

    struct PathMeasurement {
        let bytes: Int64
        let latestModifiedDate: Date?
        let isDirectory: Bool
        let isPartial: Bool
        let abortedDueToRecentModification: Bool
    }

    static func measurePath(
        _ url: URL,
        timeout: TimeInterval,
        stopIfModifiedAfter cutoff: Date? = nil
    ) -> PathMeasurement {
        var rootStat = stat()
        guard lstat(url.path, &rootStat) == 0 else {
            return PathMeasurement(bytes: 0, latestModifiedDate: nil, isDirectory: false, isPartial: false, abortedDueToRecentModification: false)
        }
        let rootType = rootStat.st_mode & S_IFMT
        if rootType == S_IFLNK {
            return PathMeasurement(bytes: 0, latestModifiedDate: nil, isDirectory: false, isPartial: false, abortedDueToRecentModification: false)
        }

        let rootMod = Date(timeIntervalSince1970: TimeInterval(rootStat.st_mtimespec.tv_sec))
        if rootType == S_IFREG {
            let bytes = allocatedFileSize(of: url, fallbackStat: rootStat)
            let isRecent = (cutoff != nil && rootMod >= cutoff!)
            return PathMeasurement(
                bytes: bytes,
                latestModifiedDate: rootMod,
                isDirectory: false,
                isPartial: false,
                abortedDueToRecentModification: isRecent
            )
        }

        guard rootType == S_IFDIR else {
            return PathMeasurement(bytes: 0, latestModifiedDate: rootMod, isDirectory: false, isPartial: false, abortedDueToRecentModification: false)
        }

        // 若目录自身 mtime 就晚于 cutoff 且要求新鲜度提前退出
        if let cutoff, rootMod >= cutoff {
            return PathMeasurement(
                bytes: 0,
                latestModifiedDate: rootMod,
                isDirectory: true,
                isPartial: false,
                abortedDueToRecentModification: true
            )
        }

        let deadline = Date().addingTimeInterval(timeout)
        let rootDevice = rootStat.st_dev
        var total: Int64 = 0
        var latestMod = rootMod
        var isPartial = false
        var seenInodes = Set<DiskStorageAnalyzer.FileIdentityKey>()
        let fm = FileManager.default

        let keys: Set<URLResourceKey> = [
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey,
            .contentModificationDateKey,
        ]

        // 先尝试读顶层以捕捉 EPERM
        if (try? fm.contentsOfDirectory(atPath: url.path)) == nil {
            return PathMeasurement(bytes: 0, latestModifiedDate: rootMod, isDirectory: true, isPartial: true, abortedDueToRecentModification: false)
        }

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in
                isPartial = true
                return true
            }
        ) else {
            return PathMeasurement(bytes: 0, latestModifiedDate: rootMod, isDirectory: true, isPartial: true, abortedDueToRecentModification: false)
        }

        for case let entryURL as URL in enumerator {
            if Date() >= deadline || Task.isCancelled {
                isPartial = true
                break
            }

            let lowerPath = entryURL.path.lowercased()
            if lowerPath.contains("/library/mobile documents") || lowerPath.contains("/library/cloudstorage") {
                enumerator.skipDescendants()
                continue
            }

            var st = stat()
            guard lstat(entryURL.path, &st) == 0 else {
                isPartial = true
                continue
            }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK {
                enumerator.skipDescendants()
                continue
            }
            if st.st_dev != rootDevice {
                if type == S_IFDIR { enumerator.skipDescendants() }
                continue
            }

            let entryMod = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            if entryMod > latestMod {
                latestMod = entryMod
            }
            if let cutoff, entryMod >= cutoff {
                return PathMeasurement(
                    bytes: total,
                    latestModifiedDate: latestMod,
                    isDirectory: true,
                    isPartial: false,
                    abortedDueToRecentModification: true
                )
            }

            if type == S_IFREG {
                let key = DiskStorageAnalyzer.FileIdentityKey(device: st.st_dev, inode: st.st_ino)
                if seenInodes.insert(key).inserted {
                    total += allocatedFileSize(of: entryURL, fallbackStat: st)
                }
            }
        }

        return PathMeasurement(
            bytes: total,
            latestModifiedDate: latestMod,
            isDirectory: true,
            isPartial: isPartial,
            abortedDueToRecentModification: false
        )
    }

    private static func allocatedFileSize(of url: URL, fallbackStat: stat) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        if let values = try? url.resourceValues(forKeys: keys) {
            if let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize {
                return max(0, Int64(bytes))
            }
        }
        return max(0, Int64(fallbackStat.st_blocks) * 512)
    }
}

// MARK: - 跨分类规范路径与祖先路径去重注册表

final class ClaimedPathRegistry: @unchecked Sendable {
    private var claimedNormalizedPaths: Set<String> = []
    private let lock = NSLock()

    func claim(_ path: String) {
        let norm = canonicalKey(for: path)
        lock.lock()
        claimedNormalizedPaths.insert(norm)
        lock.unlock()
    }

    func isClaimedOrOverlapping(_ path: String) -> Bool {
        let norm = canonicalKey(for: path)
        lock.lock()
        defer { lock.unlock() }
        return overlapsLocked(norm)
    }

    func filterAndClaim(_ result: CleanupCategoryResult) -> CleanupCategoryResult {
        var kept: [CleanupItem] = []
        kept.reserveCapacity(result.items.count)

        lock.lock()
        for item in result.items {
            let norm = canonicalKey(for: item.url.path)
            if overlapsLocked(norm) {
                continue
            }
            claimedNormalizedPaths.insert(norm)
            kept.append(item)
        }
        lock.unlock()

        return CleanupCategoryResult(
            categoryID: result.categoryID,
            items: kept,
            skippedItems: result.skippedItems,
            isPartial: result.isPartial
        )
    }

    private func overlapsLocked(_ candidate: String) -> Bool {
        if claimedNormalizedPaths.contains(candidate) {
            return true
        }
        for existing in claimedNormalizedPaths {
            // 已有项是候选的祖先，或候选是已有项的祖先
            if isStrictAncestor(ancestor: existing, descendant: candidate)
                || isStrictAncestor(ancestor: candidate, descendant: existing)
            {
                return true
            }
        }
        return false
    }

    private func isStrictAncestor(ancestor: String, descendant: String) -> Bool {
        if ancestor == "/" { return descendant.hasPrefix("/") && descendant.count > 1 }
        return descendant.hasPrefix(ancestor + "/")
    }

    private func canonicalKey(for path: String) -> String {
        let resolved = CleanupSafetyGuard.realpathString(path) ?? path
        var cleaned = URL(fileURLWithPath: resolved).standardizedFileURL.path
        while cleaned.count > 1 && cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        return cleaned.lowercased()
    }
}
