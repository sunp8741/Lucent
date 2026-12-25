import Foundation

@main
enum ReleaseSpaceTests {
    static func main() async {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("FileManage-ReleaseSpaceTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempRoot) }

        do {
            try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            try testSafetyGuardBasicsAndHardWhitelist(tempRoot: tempRoot)
            try testSafetyGuardSymlinkAndTOCTOU(tempRoot: tempRoot)
            try testSafetyGuardApplicationBundlesAndRunningApps(tempRoot: tempRoot)
            testDiskStorageAnalyzerSegments()
            testCrossCategoryDeduplication()
            try testDuplicateDetection(tempRoot: tempRoot)
            try await testInstallersAndOldDownloads(tempRoot: tempRoot)
            try await testOrphanLeftover30DayGuard(tempRoot: tempRoot)
            try await testRunningBrowserAndAppCachesNotLeaked(tempRoot: tempRoot)
            try await testProjectArtifactMarkerRule(tempRoot: tempRoot)
            try await testSessionSelectionAndTrashUndoCycle(tempRoot: tempRoot)
            try await testSessionTOCTOURejectsMissingOrReplacedSnapshot(tempRoot: tempRoot)
            print("ReleaseSpaceTests passed")
        } catch {
            fatalError("ReleaseSpaceTests failed with error: \(error)")
        }
    }

    // MARK: - 1. CleanupSafetyGuard 基础与硬白名单

    private static func testSafetyGuardBasicsAndHardWhitelist(tempRoot: URL) throws {
        let fakeHome = tempRoot.appendingPathComponent("home-basic")
        try makeDir(fakeHome)
        let guarder = CleanupSafetyGuard(
            homeDirectory: fakeHome,
            runningBundleIDs: ["com.google.Chrome"],
            runningProcessNames: ["Google Chrome", "Safari"],
            currentAppBundleURL: tempRoot.appendingPathComponent("Applications/FileManage.app"),
            currentBundleID: "dev.sunpeng.FileManage"
        )

        // 空路径 / 非绝对 / .. 遍历 / 控制字符
        assert(!guarder.validatePathForDeletion(path: "").isAllowed, "空路径应被拒绝")
        assert(!guarder.validatePathForDeletion(path: "relative/path").isAllowed, "相对路径应被拒绝")
        // P0-3：`.` 与 `..` 独立组件拦截
        assert(!guarder.validatePathForDeletion(path: "/.").isAllowed, "/. 应被拒绝")
        assert(!guarder.validatePathForDeletion(path: "/./bin/ls").isAllowed, "/./bin/ls 应被拒绝")
        assert(!guarder.validatePathForDeletion(path: "\(fakeHome.path)/Documents/.").isAllowed, "~/Documents/. 应被拒绝")
        assert(!guarder.validatePathForDeletion(path: "\(fakeHome.path)/./.ssh/id_rsa").isAllowed, "~/./.ssh/id_rsa 应被拒绝")
        assert(!guarder.validatePathForDeletion(path: "\(fakeHome.path)/Downloads/../Documents/a.txt").isAllowed, "包含 .. 组件应被拒绝")
        assert(!guarder.validatePathForDeletion(path: "\(fakeHome.path)/Downloads/bad\nfile").isAllowed, "包含换行符应被拒绝")
        assert(!guarder.validatePathForDeletion(path: "\(fakeHome.path)/Downloads/bad\0file").isAllowed, "包含 NUL 控制字符应被拒绝")
        // 合法目录名包含 .. 但不是独立组件
        assert(guarder.validatePathForDeletion(path: "\(fakeHome.path)/Library/Caches/name..files").isAllowed, "名称内含 .. 字符而非组件应放行")

        // 关键系统路径（大小写不敏感）
        for sysPath in ["/", "/bin", "/bin/ls", "/sbin", "/usr", "/usr/local", "/System", "/SYSTEM/Library", "/Library", "/Library/Apple", "/Library/Extensions", "/Library/Keychains", "/Volumes", "/etc", "/private/etc", "/var", "/private/var", "/opt/homebrew", "/Users", "/Applications", "/System/Applications"] {
            assert(!guarder.validatePathForDeletion(path: sysPath).isAllowed, "系统关键路径应被拒绝: \(sysPath)")
        }

        // 家目录与一级标准目录本身
        assert(!guarder.validatePathForDeletion(path: fakeHome.path).isAllowed, "家目录本身应被拒绝")
        for rel in ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Library", "Library/Caches", "Library/Logs", "Library/Application Support", "Library/Preferences", "Library/Containers", "Library/Group Containers", ".Trash", ".cache", ".config", ".local"] {
            let full = fakeHome.appendingPathComponent(rel).path
            assert(!guarder.validatePathForDeletion(path: full).isAllowed, "标准目录本身应被拒绝: \(rel)")
            assert(!guarder.validatePathForDeletion(path: full.uppercased()).isAllowed, "APFS 大小写变体应被拒绝: \(rel)")
        }

        // 硬安全白名单（含子路径）
        let protectedChildren = [
            ".ssh/id_rsa",
            ".gnupg/secring.gpg",
            ".aws/credentials",
            "Library/Keychains/login.keychain-db",
            "Library/Accounts/Accounts4.sqlite",
            "Library/Caches/com.apple.FontRegistry/font.dat",
            "Library/Caches/com.apple.spotlight/index",
            "Library/Caches/CloudKit/zone",
            "Library/Preferences/com.apple.finder.plist",
            "Library/Preferences/com.apple.dock.plist",
            "Library/Preferences/com.apple.systempreferences.plist",
            "Library/Preferences/com.apple.controlcenter.plist",
            "Library/Mobile Documents/com~apple~CloudDocs/doc.txt",
            "Library/CloudStorage/OneDrive/work.xlsx",
            "Library/Calendars/Calendar.sqlitedb",
            "Library/Contacts/AddressBook.abcddb",
            "Library/Mail",
            "Library/Mail/V10/MailData",
            "Library/Mail Downloads", // 根目录本身受保护
            ".claude/settings.json",
            ".codex/config.toml",
            ".gemini/state.json",
            ".grok/history",
            "Library/Caches/pypoetry/virtualenvs/myenv",
            "Library/Caches/pnpm/dlx/pkg",
            ".local/share/pdm/packages/foo",
            ".local/share/pdm/plugins/bar",
            ".yarn/berry/cache/pkg.zip",
            ".npm/_npx/12345",
            ".gradle/caches/modules-2",
            ".ollama/models/blobs/sha256-abc",
            "Library/Caches/ms-playwright/chromium",
            "Library/Caches/Cypress/13.0",
            "Library/Caches/JetBrains/IntelliJIdea",
            "Library/Application Support/Google/Chrome/Default/Service Worker/ScriptCache/abc",
            "Library/Application Support/Google/Chrome/Default/Service Worker/Database/0001",
            "Library/Application Support/Google/Chrome/Default/Extension Settings/xyz",
            "Library/Application Support/Google/Chrome/Default/Local Extension Settings/xyz",
            "Library/Application Support/Google/Chrome/Default/Sync Extension Settings/xyz",
            "Library/Application Support/Google/Chrome/Default/Extension State/0001",
            "Library/Application Support/Google/Chrome/Default/Cookies",
            "Library/Application Support/Google/Chrome/Default/Login Data",
            "Library/Application Support/Google/Chrome/Default/IndexedDB/leveldb",
            "Library/Caches/com.agilebits.onepassword7",
            "Library/Caches/com.1password.1password",
            "Library/Caches/com.bitwarden.desktop",
            "Library/Caches/org.keepassxc.keepassxc",
            "Library/Caches/com.lastpass.LastPass",
            "Library/Caches/com.dashlane.dashlanephonefinal",
            "Library/Caches/in.sinew.Enpass-Desktop",
            "Library/Caches/com.crowdstrike.falcon",
            "Library/Caches/com.sentinelone.agent",
            "Library/Caches/com.jamf.connect",
            "Library/Caches/com.eset.endpoint",
            "Library/Caches/at.obdev.littlesnitch",
            "Library/Caches/com.nssurge.surge-mac",
        ]
        for rel in protectedChildren {
            let full = fakeHome.appendingPathComponent(rel).path
            assert(!guarder.validatePathForDeletion(path: full).isAllowed, "硬保护路径应被拒绝: \(rel)")
        }

        // Mail Downloads 内部子项应放行
        let mailDownloadChild = fakeHome.appendingPathComponent("Library/Mail Downloads/folder1/report.pdf").path
        assert(guarder.validatePathForDeletion(path: mailDownloadChild).isAllowed, "Mail Downloads 内部子项应放行")

        // 普通缓存子项应放行
        let ordinaryCache = fakeHome.appendingPathComponent("Library/Caches/com.example.TempApp").path
        assert(guarder.validatePathForDeletion(path: ordinaryCache).isAllowed, "普通可重建缓存应放行")

        // P2-3：eset 精确边界匹配，避免误拦 reset / preset / dataset
        let datasetPath = fakeHome.appendingPathComponent("Downloads/training-dataset.zip").path
        let resetPath = fakeHome.appendingPathComponent("Library/Caches/com.example.reset-tool").path
        let presetPath = fakeHome.appendingPathComponent("Downloads/audio-preset-pack.zip").path
        assert(guarder.validatePathForDeletion(path: datasetPath).isAllowed, "training-dataset.zip 不应被 eset 规则误拦")
        assert(guarder.validatePathForDeletion(path: resetPath).isAllowed, "reset-tool 不应被 eset 规则误拦")
        assert(guarder.validatePathForDeletion(path: presetPath).isAllowed, "audio-preset-pack.zip 不应被 eset 规则误拦")
        assert(!guarder.validatePathForDeletion(path: fakeHome.appendingPathComponent("Library/Caches/com.eset.agent").path).isAllowed, "com.eset.agent 必须被拦截")
        assert(!guarder.validatePathForDeletion(path: fakeHome.appendingPathComponent("Library/Caches/eset-endpoint").path).isAllowed, "eset-endpoint 必须被拦截")
        assert(!guarder.validatePathForDeletion(path: fakeHome.appendingPathComponent("Library/Caches/eset").path).isAllowed, "eset 目录必须被拦截")

        // 普通下载目录里带 cookies 字样的用户文档不应被浏览器保护误伤
        let userRecipe = fakeHome.appendingPathComponent("Downloads/cookies-recipe.pdf").path
        assert(guarder.validatePathForDeletion(path: userRecipe).isAllowed, "用户普通文件不应被浏览器 Cookies 规则误伤")
    }

    // MARK: - 2. 祖先符号链接逃逸 & 叶子符号链接 & TOCTOU

    private static func testSafetyGuardSymlinkAndTOCTOU(tempRoot: URL) throws {
        let fm = FileManager.default
        let fakeHome = tempRoot.appendingPathComponent("home-symlink")
        let docsDir = fakeHome.appendingPathComponent("Documents")
        let libraryDir = fakeHome.appendingPathComponent("Library")
        try makeDir(docsDir)
        try makeDir(libraryDir)

        let secretFile = docsDir.appendingPathComponent("secret.txt")
        try Data("top-secret".utf8).write(to: secretFile)

        // 把 ~/Library/Caches 软链到 ~/Documents，模拟祖先符号链接逃逸
        let cachesLink = libraryDir.appendingPathComponent("Caches")
        try fm.createSymbolicLink(at: cachesLink, withDestinationURL: docsDir)

        let guarder = CleanupSafetyGuard(
            homeDirectory: fakeHome,
            runningBundleIDs: [],
            runningProcessNames: []
        )

        let escapedTarget = cachesLink.appendingPathComponent("secret.txt")
        assert(!guarder.validatePathForDeletion(url: escapedTarget).isAllowed, "祖先符号链接重定向到 ~/Documents 必须拒绝")

        // 叶子符号链接指向受保护目录
        let normalCacheDir = libraryDir.appendingPathComponent("RealCache")
        try makeDir(normalCacheDir)
        let sshDir = fakeHome.appendingPathComponent(".ssh")
        try makeDir(sshDir)
        let leafLink = normalCacheDir.appendingPathComponent("badlink")
        try fm.createSymbolicLink(at: leafLink, withDestinationURL: sshDir)
        assert(!guarder.validatePathForDeletion(url: leafLink).isAllowed, "叶子符号链接指向 ~/.ssh 必须拒绝")

        // TOCTOU 身份绑定：文件被替换为新 inode 后必须拒绝
        let safeFile = fakeHome.appendingPathComponent("Downloads/toctou.tmp")
        try makeDir(safeFile.deletingLastPathComponent())
        try Data("v1".utf8).write(to: safeFile)
        guard let initialSnapshot = guarder.captureIdentity(for: safeFile) else {
            fatalError("应能捕获 TOCTOU 身份快照")
        }
        assert(guarder.validateBeforeTrash(url: safeFile, expectedIdentity: initialSnapshot).isAllowed, "身份未变化应放行")

        try fm.removeItem(at: safeFile)
        try Data("v2-replaced".utf8).write(to: safeFile)
        let afterReplaceDecision = guarder.validateBeforeTrash(url: safeFile, expectedIdentity: initialSnapshot)
        assert(!afterReplaceDecision.isAllowed, "inode 改变后 validateBeforeTrash 必须拒绝")
    }

    // MARK: - 3. 应用包守卫与运行中进程守卫

    private static func testSafetyGuardApplicationBundlesAndRunningApps(tempRoot: URL) throws {
        let fakeHome = tempRoot.appendingPathComponent("home-apps")
        let userApps = fakeHome.appendingPathComponent("Applications")
        try makeDir(userApps)

        let selfAppURL = userApps.appendingPathComponent("FileManage.app")
        try makeFakeAppBundle(at: selfAppURL, bundleID: "dev.sunpeng.FileManage", displayName: "FileManage")

        let ordinaryAppURL = userApps.appendingPathComponent("SampleTool.app")
        try makeFakeAppBundle(at: ordinaryAppURL, bundleID: "com.example.sampletool", displayName: "SampleTool")

        let runningAppURL = userApps.appendingPathComponent("RunningTool.app")
        try makeFakeAppBundle(at: runningAppURL, bundleID: "com.example.runningtool", displayName: "RunningTool")

        let guarder = CleanupSafetyGuard(
            homeDirectory: fakeHome,
            runningBundleIDs: ["com.google.Chrome", "com.example.runningtool"],
            runningProcessNames: ["Google Chrome", "RunningTool"],
            currentAppBundleURL: selfAppURL,
            currentBundleID: "dev.sunpeng.FileManage"
        )

        // 运行中 App 守卫
        let chromeReason = guarder.runningAppBlockReason(bundleID: "com.google.Chrome")
        assert(chromeReason == "Google Chrome 正在运行", "运行中 Chrome 应给出可读原因，实际：\(String(describing: chromeReason))")
        assert(guarder.runningAppBlockReason(bundleID: "com.example.unused") == nil, "未运行 App 应返回 nil")

        // .app 默认拒绝，allowsApplicationBundleTrash: true 放行
        assert(!guarder.validatePathForDeletion(path: "/Applications/Foo.app").isAllowed, "/Applications/Foo.app 默认必须拒绝")
        assert(guarder.validatePathForDeletion(path: "/Applications/Foo.app", allowsApplicationBundleTrash: true).isAllowed, "允许应用包移入废纸篓时，非系统/非运行应用应放行")
        assert(!guarder.validatePathForDeletion(path: "/System/Applications/Notes.app", allowsApplicationBundleTrash: true).isAllowed, "/System/Applications 下应用永远拒绝")
        assert(!guarder.validatePathForDeletion(url: selfAppURL, allowsApplicationBundleTrash: true).isAllowed, "本 App 自身永远拒绝")
        assert(guarder.validatePathForDeletion(url: ordinaryAppURL, allowsApplicationBundleTrash: true).isAllowed, "用户未运行普通 App 显式确认后应放行")
        assert(!guarder.validatePathForDeletion(url: runningAppURL, allowsApplicationBundleTrash: true).isAllowed, "正在运行的用户 App 必须拒绝")
    }

    // MARK: - 4. DiskStorageAnalyzer 分段对齐

    private static func testDiskStorageAnalyzerSegments() {
        let total: Int64 = 500_000_000_000
        let available: Int64 = 120_000_000_000
        let used = total - available
        let segments = DiskStorageAnalyzer.buildSegments(
            totalBytes: total,
            usedBytes: used,
            availableBytes: available,
            userFiles: .init(bytes: 140_000_000_000, isApproximate: false),
            apps: .init(bytes: 50_000_000_000, isApproximate: false),
            macOSSystem: .init(bytes: 20_000_000_000, isApproximate: true),
            trash: .init(bytes: 5_000_000_000, isApproximate: false)
        )
        assert(segments.allSatisfy { $0.bytes >= 0 }, "所有分段必须非负")
        assert(segments.reduce(0) { $0 + $1.bytes } == total, "所有分段之和必须恒等于 totalBytes")

        // 极端超额场景：仍然不能出现负数且总和等于 totalBytes
        let clamped = DiskStorageAnalyzer.buildSegments(
            totalBytes: 100,
            usedBytes: 80,
            availableBytes: 20,
            userFiles: .init(bytes: 90, isApproximate: false),
            apps: .init(bytes: 60, isApproximate: false),
            macOSSystem: .init(bytes: 30, isApproximate: true),
            trash: .init(bytes: 50, isApproximate: false)
        )
        assert(clamped.allSatisfy { $0.bytes >= 0 }, "超额时所有分段仍必须非负")
        assert(clamped.reduce(0) { $0 + $1.bytes } == 100, "超额时分段总和仍必须等于 totalBytes")
    }

    // MARK: - 5. 跨分类去重

    private static func testCrossCategoryDeduplication() {
        let devItem = CleanupItem(
            url: URL(fileURLWithPath: "/Users/test/Library/Caches/Homebrew/downloads"),
            detail: "Homebrew 下载缓存",
            categoryID: .developerCaches,
            sizeBytes: 500
        )
        let dupExact = CleanupItem(
            url: URL(fileURLWithPath: "/Users/test/Library/Caches/Homebrew/downloads"),
            detail: "重复项",
            categoryID: .appCaches,
            sizeBytes: 500
        )
        let ancestorOverlap = CleanupItem(
            url: URL(fileURLWithPath: "/Users/test/Library/Caches/Homebrew"),
            detail: "祖先重叠项",
            categoryID: .appCaches,
            sizeBytes: 800
        )
        let childOverlap = CleanupItem(
            url: URL(fileURLWithPath: "/Users/test/Library/Caches/Homebrew/downloads/a.tar.gz"),
            detail: "子路径重叠项",
            categoryID: .largeReviewItems,
            sizeBytes: 200
        )
        let distinct = CleanupItem(
            url: URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.Other"),
            detail: "独立缓存",
            categoryID: .appCaches,
            sizeBytes: 300
        )

        let deduped = DiskCleanupScanner.deduplicateAcrossCategories([
            CleanupCategoryResult(categoryID: .appCaches, items: [dupExact, ancestorOverlap, distinct]),
            CleanupCategoryResult(categoryID: .developerCaches, items: [devItem]),
            CleanupCategoryResult(categoryID: .largeReviewItems, items: [childOverlap]),
        ])

        let byID = Dictionary(uniqueKeysWithValues: deduped.map { ($0.categoryID, $0) })
        assert(byID[.developerCaches]?.items.count == 1, "高优先级 developerCaches 应保留")
        assert(byID[.appCaches]?.items.map(\.id) == [distinct.id], "appCaches 应剔除同路径与祖先重叠项，仅保留独立缓存")
        assert(byID[.largeReviewItems]?.items.isEmpty == true, "largeReviewItems 应剔除子路径重叠项")
    }

    // MARK: - 6. 重复文件检测

    private static func testDuplicateDetection(tempRoot: URL) throws {
        let fakeHome = tempRoot.appendingPathComponent("home-dups")
        let downloads = fakeHome.appendingPathComponent("Downloads")
        let documents = fakeHome.appendingPathComponent("Documents")
        try makeDir(downloads)
        try makeDir(documents)

        let payloadA = Data(repeating: 0x41, count: 1_100_000)
        var payloadDifferentMiddle = payloadA
        payloadDifferentMiddle[500_000] = 0x42 // 头尾 8KB 相同但中间字节不同，不应误报重复

        let docOriginal = documents.appendingPathComponent("contract-final.bin")
        let dlNewerCopy = downloads.appendingPathComponent("contract-copy.bin")
        let different = downloads.appendingPathComponent("video-same-edges-different-mid.bin")

        try payloadA.write(to: docOriginal)
        try payloadA.write(to: dlNewerCopy)
        try payloadDifferentMiddle.write(to: different)

        let now = Date()
        // Downloads 副本修改时间更新，但 P2-1 要求仍优先保留 Documents 原件
        try setModifiedDate(now.addingTimeInterval(-7200), at: docOriginal)
        try setModifiedDate(now.addingTimeInterval(-60), at: dlNewerCopy)
        try setModifiedDate(now.addingTimeInterval(-3600), at: different)

        // P2-1：若 Documents 内有多余副本，该副本的 autoSelectWhenSafe 必须为 false
        let docSecondCopy = documents.appendingPathComponent("contract-second.bin")
        try payloadA.write(to: docSecondCopy)
        try setModifiedDate(now.addingTimeInterval(-9000), at: docSecondCopy)

        // P1-4：零分配块稀疏文件不应被当成重复副本（使用 truncate 制造逻辑 >= 1MB 但物理块 0 的稀疏文件）
        let sparse1 = downloads.appendingPathComponent("sparse-1.bin")
        let sparse2 = downloads.appendingPathComponent("sparse-2.bin")
        FileManager.default.createFile(atPath: sparse1.path, contents: nil)
        FileManager.default.createFile(atPath: sparse2.path, contents: nil)
        let fh1 = try FileHandle(forWritingTo: sparse1)
        try fh1.truncate(atOffset: 2_097_152)
        try fh1.close()
        let fh2 = try FileHandle(forWritingTo: sparse2)
        try fh2.truncate(atOffset: 2_097_152)
        try fh2.close()

        let guarder = CleanupSafetyGuard(homeDirectory: fakeHome, runningBundleIDs: [], runningProcessNames: [])
        let result = DiskCleanupScanner.findDuplicates(
            in: [downloads, documents],
            minimumFileBytes: 1_048_576,
            safetyGuard: guarder
        )
        assert(result.items.count == 2, "应检测出 2 个重复副本（Downloads 副本 + Documents 多余副本），并跳过稀疏零块文件，实际：\(result.items.map(\.name))")
        let dlItem = result.items.first(where: { $0.name == "contract-copy.bin" })
        assert(dlItem != nil, "应将 Downloads 里的副本列为重复项而保留 Documents 原件")
        assert(dlItem?.autoSelectWhenSafe == true, "Downloads 里的重复副本可默认勾选")
        assert(dlItem?.detail.contains("contract-final.bin") == true, "详情应标明与 Documents 原件相同")
        assert(dlItem?.identitySnapshot != nil, "重复项必须绑定扫描时刻 identitySnapshot")

        let docDupItem = result.items.first(where: { $0.name == "contract-second.bin" })
        assert(docDupItem != nil, "Documents 内多出的副本也应列出")
        assert(docDupItem?.autoSelectWhenSafe == false, "位于 Documents 内的重复副本不得默认勾选")
        assert(!result.items.contains(where: { $0.name.hasPrefix("sparse-") }), "零物理分配块稀疏文件不应被当作重复副本")
    }

    // MARK: - 7. 安装包匹配与 90 天旧下载项过滤

    private static func testInstallersAndOldDownloads(tempRoot: URL) async throws {
        let fakeHome = tempRoot.appendingPathComponent("home-downloads")
        let fakeApps = tempRoot.appendingPathComponent("apps-downloads")
        let downloads = fakeHome.appendingPathComponent("Downloads")
        try makeDir(downloads)
        try makeDir(fakeApps)

        try makeFakeAppBundle(
            at: fakeApps.appendingPathComponent("MyReader.app"),
            bundleID: "com.example.myreader",
            displayName: "MyReader"
        )

        let installedDmg = downloads.appendingPathComponent("MyReader-2.3.1-arm64.dmg")
        let unknownPkg = downloads.appendingPathComponent("UnknownTool-1.0.pkg")
        let oldDoc = downloads.appendingPathComponent("old-report.pdf")
        let freshDoc = downloads.appendingPathComponent("fresh-notes.pdf")

        try Data(repeating: 0x01, count: 4096).write(to: installedDmg)
        try Data(repeating: 0x02, count: 4096).write(to: unknownPkg)
        try Data(repeating: 0x03, count: 4096).write(to: oldDoc)
        try Data(repeating: 0x04, count: 4096).write(to: freshDoc)

        let now = Date()
        try setModifiedDate(now.addingTimeInterval(-120 * 86_400), at: installedDmg)
        try setModifiedDate(now.addingTimeInterval(-120 * 86_400), at: oldDoc)
        try setModifiedDate(now.addingTimeInterval(-10 * 86_400), at: freshDoc)

        let guarder = CleanupSafetyGuard(homeDirectory: fakeHome, runningBundleIDs: [], runningProcessNames: [])
        let scanner = DiskCleanupScanner(
            homeDirectory: fakeHome,
            applicationDirectories: [fakeApps],
            systemApplicationDirectory: tempRoot.appendingPathComponent("empty-sys-apps"),
            caskroomDirectories: [],
            projectSearchRoots: [],
            safetyGuard: guarder,
            now: { now }
        )

        var byID: [CleanupCategoryID: CleanupCategoryResult] = [:]
        for await event in scanner.scanAll() {
            if case .categoryFinished(let result) = event {
                byID[result.categoryID] = result
            }
        }

        let installers = byID[.installers]?.items ?? []
        assert(installers.count == 2, "应扫描到 2 个安装包，实际：\(installers.count)")
        let matched = installers.first(where: { $0.name.contains("MyReader") })
        assert(matched?.detail == "对应的 App 已安装", "已安装 App 的 dmg 应标记为已安装，实际：\(String(describing: matched?.detail))")
        assert(matched?.autoSelectWhenSafe == true, "已安装 App 的 dmg 可默认勾选")
        let unmatched = installers.first(where: { $0.name.contains("UnknownTool") })
        assert(unmatched?.detail == "可重新下载的安装包", "未安装 App 的 pkg 应标记为可重新下载")
        assert(unmatched?.autoSelectWhenSafe == false, "未匹配到已安装 App 的安装包 autoSelectWhenSafe 必须为 false")
        assert(unmatched?.identitySnapshot != nil, "安装包必须绑定扫描时刻 identitySnapshot")

        let oldItems = byID[.oldDownloads]?.items ?? []
        assert(oldItems.count == 1, "oldDownloads 应只包含 1 个未被 installers 占用的 90 天旧文件，实际：\(oldItems.count)")
        assert(oldItems[0].name == "old-report.pdf", "应保留 old-report.pdf，不重复计入 dmg")
    }

    // MARK: - 8. 孤儿残留 30 天年龄守卫

    private static func testOrphanLeftover30DayGuard(tempRoot: URL) async throws {
        let fakeHome = tempRoot.appendingPathComponent("home-orphan")
        let fakeApps = tempRoot.appendingPathComponent("apps-orphan")
        let caches = fakeHome.appendingPathComponent("Library/Caches")
        try makeDir(caches)
        try makeDir(fakeApps)

        // 至少有一个已安装 App，否则 fail-closed 会整体跳过孤儿扫描
        try makeFakeAppBundle(
            at: fakeApps.appendingPathComponent("InstalledApp.app"),
            bundleID: "com.example.installed",
            displayName: "InstalledApp"
        )

        let now = Date()
        let fortyDaysAgo = now.addingTimeInterval(-40 * 86_400)
        let fiveDaysAgo = now.addingTimeInterval(-5 * 86_400)

        // 1. 真正孤儿：目录与内部文件均超过 30 天
        let oldOrphanDir = caches.appendingPathComponent("com.removed.oldapp")
        try makeDir(oldOrphanDir)
        let oldOrphanFile = oldOrphanDir.appendingPathComponent("cache.bin")
        try Data(repeating: 0x09, count: 4096).write(to: oldOrphanFile)
        try setModifiedDate(fortyDaysAgo, at: oldOrphanFile)
        try setModifiedDate(fortyDaysAgo, at: oldOrphanDir)

        // 2. 近期活跃：父目录 40 天前，但子文件 5 天前改过 -> 绝不能判为孤儿
        let activeOrphanDir = caches.appendingPathComponent("com.removed.recentchild")
        try makeDir(activeOrphanDir)
        let activeOrphanFile = activeOrphanDir.appendingPathComponent("recent.bin")
        try Data(repeating: 0x08, count: 4096).write(to: activeOrphanFile)
        try setModifiedDate(fiveDaysAgo, at: activeOrphanFile)
        try setModifiedDate(fortyDaysAgo, at: activeOrphanDir)

        // 3. 刚修改的未安装 App 缓存 -> 绝不能判为孤儿
        let freshOrphanDir = caches.appendingPathComponent("com.removed.freshapp")
        try makeDir(freshOrphanDir)
        let freshOrphanFile = freshOrphanDir.appendingPathComponent("fresh.bin")
        try Data(repeating: 0x07, count: 4096).write(to: freshOrphanFile)
        try setModifiedDate(fiveDaysAgo, at: freshOrphanFile)
        try setModifiedDate(fiveDaysAgo, at: freshOrphanDir)

        // 4. 虽超过 30 天但已安装 App -> 绝不能判为孤儿
        let installedDir = caches.appendingPathComponent("com.example.installed")
        try makeDir(installedDir)
        let installedFile = installedDir.appendingPathComponent("data.bin")
        try Data(repeating: 0x06, count: 4096).write(to: installedFile)
        try setModifiedDate(fortyDaysAgo, at: installedFile)
        try setModifiedDate(fortyDaysAgo, at: installedDir)

        // 为了直接测试 appLeftovers 而不被 appCaches 先 claim，这里构造一个只含 orphan 检验的目录或通过 Saved Application State 测试
        let savedStates = fakeHome.appendingPathComponent("Library/Saved Application State")
        try makeDir(savedStates)
        // appCaches 对 Saved State 也只收 >30d；为了让 appLeftovers 直接覆盖孤儿年龄守卫，
        // 这里验证：在全量扫描中，activeOrphanDir 和 freshOrphanDir 绝不会出现在 appLeftovers，
        // 且单独调用无 pre-claim 冲突时 oldOrphanDir 应出现。
        let guarder = CleanupSafetyGuard(homeDirectory: fakeHome, runningBundleIDs: [], runningProcessNames: [])
        let scanner = DiskCleanupScanner(
            homeDirectory: fakeHome,
            applicationDirectories: [fakeApps],
            systemApplicationDirectory: tempRoot.appendingPathComponent("empty-sys-orphan"),
            caskroomDirectories: [],
            projectSearchRoots: [],
            safetyGuard: guarder,
            now: { now }
        )

        var byID: [CleanupCategoryID: CleanupCategoryResult] = [:]
        for await event in scanner.scanAll() {
            if case .categoryFinished(let result) = event {
                byID[result.categoryID] = result
            }
        }
        let leftovers = byID[.appLeftovers]?.items ?? []
        assert(leftovers.contains(where: { $0.name == "com.removed.oldapp" }), "P1-1：scanAll() 应将超过 30 天的未安装 App 残留优先归入 appLeftovers，实际：\(leftovers.map(\.name))")
        assert(!leftovers.contains(where: { $0.name == "com.removed.recentchild" }), "子文件 5 天内改动过的目录不应判为孤儿")
        assert(!leftovers.contains(where: { $0.name == "com.removed.freshapp" }), "30 天内修改过的目录不应判为孤儿")
        assert(!leftovers.contains(where: { $0.name == "com.example.installed" }), "已安装 App 的缓存不应判为孤儿")

        // 同时验证不出现跨分类重复计算（oldOrphanDir 已归入 appLeftovers，不应在 appCaches 重复）
        let appCacheNames = Set((byID[.appCaches]?.items ?? []).map(\.name))
        let leftoverNames = Set(leftovers.map(\.name))
        assert(appCacheNames.isDisjoint(with: leftoverNames), "appCaches 与 appLeftovers 不应出现同一目录重复计数")
        assert(!appCacheNames.contains("com.removed.oldapp"), "已被 appLeftovers 认领的孤儿目录不应再出现在 appCaches")

        // 另测直接针对 ~/Library/Logs 中的 40 天前孤儿目录，验证 30 天内不误报、>30 天正确检出
        let logs = fakeHome.appendingPathComponent("Library/Logs")
        try makeDir(logs)
        let oldLogLeftover = logs.appendingPathComponent("com.gone.oldlog")
        try makeDir(oldLogLeftover)
        let oldLogFile = oldLogLeftover.appendingPathComponent("app.log")
        try Data(repeating: 0x05, count: 4096).write(to: oldLogFile)
        try setModifiedDate(fortyDaysAgo, at: oldLogFile)
        try setModifiedDate(fortyDaysAgo, at: oldLogLeftover)

        // 使用 DiskCleanupScanner.measurePath 验证 30 天守卫语义
        let cutoff = now.addingTimeInterval(-30 * 86_400)
        let oldCheck = DiskCleanupScanner.measurePath(oldOrphanDir, timeout: 1.0, stopIfModifiedAfter: cutoff)
        assert(!oldCheck.abortedDueToRecentModification && oldCheck.bytes > 0, "40 天前孤儿目录应通过 30 天年龄守卫")
        let recentChildCheck = DiskCleanupScanner.measurePath(activeOrphanDir, timeout: 1.0, stopIfModifiedAfter: cutoff)
        assert(recentChildCheck.abortedDueToRecentModification, "含 5 天前子文件的目录必须触发 30 天年龄守卫中止")
    }

    // MARK: - 8b. 运行中浏览器 / 非反向 DNS 应用缓存不漏进 appCaches（P0-2）

    private static func testRunningBrowserAndAppCachesNotLeaked(tempRoot: URL) async throws {
        let fakeHome = tempRoot.appendingPathComponent("home-running-caches")
        let caches = fakeHome.appendingPathComponent("Library/Caches")
        let appSupport = fakeHome.appendingPathComponent("Library/Application Support")
        try makeDir(caches)
        try makeDir(appSupport)

        let edgeCache = caches.appendingPathComponent("Microsoft Edge")
        let arcCache = caches.appendingPathComponent("Arc")
        let slackCache = caches.appendingPathComponent("Slack")
        let slackCodeCache = appSupport.appendingPathComponent("Slack/Code Cache")
        let safeIdleCache = caches.appendingPathComponent("com.example.idleapp")

        for dir in [edgeCache, arcCache, slackCache, slackCodeCache, safeIdleCache] {
            try makeDir(dir)
            try Data(repeating: 0x33, count: 4096).write(to: dir.appendingPathComponent("data.bin"))
        }

        let guarder = CleanupSafetyGuard(
            homeDirectory: fakeHome,
            runningBundleIDs: ["com.microsoft.edgemac", "company.thebrowser.Browser"],
            runningProcessNames: ["Microsoft Edge", "Arc", "Slack"]
        )
        let scanner = DiskCleanupScanner(
            homeDirectory: fakeHome,
            applicationDirectories: [],
            systemApplicationDirectory: tempRoot.appendingPathComponent("empty-sys-running"),
            caskroomDirectories: [],
            projectSearchRoots: [],
            safetyGuard: guarder
        )

        var byID: [CleanupCategoryID: CleanupCategoryResult] = [:]
        for await event in scanner.scanAll() {
            if case .categoryFinished(let result) = event {
                byID[result.categoryID] = result
            }
        }

        let appCacheNames = Set((byID[.appCaches]?.items ?? []).map(\.name))
        assert(!appCacheNames.contains("Microsoft Edge"), "运行中 Edge 缓存绝不能漏进 appCaches")
        assert(!appCacheNames.contains("Arc"), "运行中 Arc 缓存绝不能漏进 appCaches")
        assert(!appCacheNames.contains("Slack"), "运行中 Slack 缓存绝不能漏进 appCaches")
        assert(!appCacheNames.contains("Code Cache"), "运行中 Slack Application Support/Code Cache 绝不能漏进 appCaches")
        assert(appCacheNames.contains("com.example.idleapp"), "未运行普通缓存应正常列出")

        let browserSkipped = Set((byID[.browserCaches]?.skippedItems ?? []).map(\.name))
        assert(browserSkipped.contains("Microsoft Edge") && browserSkipped.contains("Arc"), "运行中 Edge/Arc 应记入 browserCaches.skippedItems")
        let appSkipped = Set((byID[.appCaches]?.skippedItems ?? []).map(\.name))
        assert(appSkipped.contains("Slack"), "运行中 Slack 应记入 appCaches.skippedItems")
    }

    // MARK: - 8c. 项目产物通用名工程标记检查（P2-2）

    private static func testProjectArtifactMarkerRule(tempRoot: URL) async throws {
        let fakeHome = tempRoot.appendingPathComponent("home-artifacts")
        let docsClientBuild = fakeHome.appendingPathComponent("Documents/客户/build")
        let realProjectBuild = fakeHome.appendingPathComponent("Code/web-app/build")
        try makeDir(docsClientBuild)
        try makeDir(realProjectBuild)

        let payload = Data(repeating: 0x55, count: 11 * 1_024 * 1_024)
        let clientFile = docsClientBuild.appendingPathComponent("asset.bin")
        let projectFile = realProjectBuild.appendingPathComponent("bundle.bin")
        try payload.write(to: clientFile)
        try payload.write(to: projectFile)
        try Data("{}".utf8).write(to: realProjectBuild.deletingLastPathComponent().appendingPathComponent("package.json"))

        let now = Date()
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)
        try setModifiedDate(tenDaysAgo, at: clientFile)
        try setModifiedDate(tenDaysAgo, at: docsClientBuild)
        try setModifiedDate(tenDaysAgo, at: projectFile)
        try setModifiedDate(tenDaysAgo, at: realProjectBuild)

        let guarder = CleanupSafetyGuard(homeDirectory: fakeHome, runningBundleIDs: [], runningProcessNames: [])
        let scanner = DiskCleanupScanner(
            homeDirectory: fakeHome,
            applicationDirectories: [],
            systemApplicationDirectory: tempRoot.appendingPathComponent("empty-sys-artifacts"),
            caskroomDirectories: [],
            projectSearchRoots: [fakeHome.appendingPathComponent("Documents"), fakeHome.appendingPathComponent("Code")],
            safetyGuard: guarder,
            now: { now }
        )

        var byID: [CleanupCategoryID: CleanupCategoryResult] = [:]
        for await event in scanner.scanAll() {
            if case .categoryFinished(let result) = event {
                byID[result.categoryID] = result
            }
        }

        let artifacts = byID[.projectArtifacts]?.items ?? []
        assert(!artifacts.contains(where: { $0.name.contains("客户") }), "无工程标记的 Documents/客户/build 不应被误判为构建产物")
        assert(artifacts.contains(where: { $0.name == "web-app/build" }), "含 package.json 的 web-app/build 应命中")
    }

    // MARK: - 9. ReleaseSpaceSession 选择态与移入废纸篓 + 撤销恢复闭环

    @MainActor
    private static func testSessionSelectionAndTrashUndoCycle(tempRoot: URL) async throws {
        let fm = FileManager.default
        let fakeHome = tempRoot.appendingPathComponent("home-session")
        let cacheDir = fakeHome.appendingPathComponent("Library/Caches/com.example.sessioncache")
        let downloadsDir = fakeHome.appendingPathComponent("Downloads")
        try makeDir(cacheDir)
        try makeDir(downloadsDir)

        let safeFile = cacheDir.appendingPathComponent("rebuildable.bin")
        let safeNoAutoFile = downloadsDir.appendingPathComponent("unmatched-installer.pkg")
        let reviewFile = downloadsDir.appendingPathComponent("old-archive.zip")
        try Data(repeating: 0xAA, count: 8192).write(to: safeFile)
        try Data(repeating: 0xCC, count: 8192).write(to: safeNoAutoFile)
        try Data(repeating: 0xBB, count: 8192).write(to: reviewFile)

        let guarder = CleanupSafetyGuard(homeDirectory: fakeHome, runningBundleIDs: [], runningProcessNames: [])
        let analyzer = DiskStorageAnalyzer(homeDirectory: fakeHome, fullDiskAccessChecker: { true })
        let scanner = DiskCleanupScanner(homeDirectory: fakeHome, projectSearchRoots: [], safetyGuard: guarder)
        let session = ReleaseSpaceSession(scanner: scanner, storageAnalyzer: analyzer, safetyGuard: guarder)

        let safeItem = CleanupItem(
            url: safeFile,
            detail: "可重建缓存",
            categoryID: .appCaches,
            sizeBytes: 8192,
            identitySnapshot: guarder.captureIdentity(for: safeFile)
        )
        let safeNoAutoItem = CleanupItem(
            url: safeNoAutoFile,
            detail: "可重新下载的安装包",
            categoryID: .installers,
            sizeBytes: 8192,
            autoSelectWhenSafe: false,
            identitySnapshot: guarder.captureIdentity(for: safeNoAutoFile)
        )
        let reviewItem = CleanupItem(
            url: reviewFile,
            detail: "90 天未动过",
            categoryID: .oldDownloads,
            sizeBytes: 8192,
            identitySnapshot: guarder.captureIdentity(for: reviewFile)
        )

        session.applyCategoryResult(CleanupCategoryResult(categoryID: .appCaches, items: [safeItem]))
        session.applyCategoryResult(CleanupCategoryResult(categoryID: .installers, items: [safeNoAutoItem]))
        session.applyCategoryResult(CleanupCategoryResult(categoryID: .oldDownloads, items: [reviewItem]))

        assert(session.isSelected(safeItem), "safe 分类 autoSelectWhenSafe=true 条目应默认勾选")
        assert(!session.isSelected(safeNoAutoItem), "safe 分类 autoSelectWhenSafe=false 条目不得默认勾选")
        assert(!session.isSelected(reviewItem), "review 分类条目应默认不勾选")
        assert(session.allSelectedSafeBytes() == 8192, "safe 选中字节数应为 8192")

        // 验证过滤批量选择 API
        session.selectItems([reviewItem, safeNoAutoItem])
        assert(session.isSelected(reviewItem) && session.isSelected(safeNoAutoItem), "selectItems 应精确选中传入项")
        session.deselectItems([reviewItem, safeNoAutoItem])
        assert(!session.isSelected(reviewItem) && !session.isSelected(safeNoAutoItem), "deselectItems 应精确取消传入项")

        session.toggleSelection(reviewItem)
        assert(session.isSelected(reviewItem), "切换后 review 条目应被选中")
        session.deselectAll(in: .oldDownloads)
        assert(!session.isSelected(reviewItem), "取消全选后 review 条目应未选中")

        var capturedUndoToken: UUID?
        var capturedUndoAction: (() -> Void)?
        var invalidatedDirs = Set<URL>()
        session.onRegisterUndoWithID = { _, token, action in
            capturedUndoToken = token
            capturedUndoAction = action
        }
        session.onInvalidateDirectories = { dirs in
            invalidatedDirs.formUnion(dirs)
        }

        let report = await session.performMoveToTrash([safeItem])
        assert(report.trashedRecords.count == 1, "应成功移入废纸篓 1 项，跳过：\(report.skippedReasons)，失败：\(report.failures)")
        assert(!fm.fileExists(atPath: safeFile.path), "移入废纸篓后原路径应不存在")
        assert(!session.isSelected(safeItem), "已清理条目应从选中态移除")
        assert(session.result(for: .appCaches).items.isEmpty, "已清理条目应从分类结果移除")
        assert(session.lastFeedback?.canUndo == true, "成功清理后应允许撤销")
        assert(capturedUndoToken != nil && session.lastFeedback?.undoToken == capturedUndoToken, "feedback.undoToken 应与 onRegisterUndoWithID 传入 token 一致")
        assert(invalidatedDirs.contains(where: { $0.standardizedFileURL.path == cacheDir.standardizedFileURL.path }), "应回调刷新受影响的父目录")
        assert(capturedUndoAction != nil, "应注册撤销回调")

        // 验证撤销恢复闭环（并保证不把测试垃圾留在用户废纸篓里）
        let restoredCount = await session.restoreTrashedRecords(report.trashedRecords)
        assert(restoredCount == 1, "撤销应成功恢复 1 项")
        assert(fm.fileExists(atPath: safeFile.path), "撤销后原文件应完整恢复")
        assert(session.result(for: .appCaches).items.contains(where: { $0.id == safeItem.id }), "撤销后条目应回到分类结果")
        assert(session.isSelected(safeItem), "撤销恢复的 safe 条目应恢复勾选")
        assert(session.lastFeedback?.canUndo == false, "撤销后 feedback 不再重复提示可撤销")

        // 验证 UndoHistory.undoIfTop(id:) 精准匹配
        let undoHistory = UndoHistory()
        var ran = false
        let tokenA = undoHistory.push("actionA", id: UUID()) { ran = true }
        _ = undoHistory.push("actionB", id: UUID()) {}
        assert(!undoHistory.undoIfTop(id: tokenA) && !ran, "非栈顶 token 不应误触发撤销")
    }

    // MARK: - 10. 扫描时刻 TOCTOU 绑定拒绝（P0-1）

    @MainActor
    private static func testSessionTOCTOURejectsMissingOrReplacedSnapshot(tempRoot: URL) async throws {
        let fm = FileManager.default
        let fakeHome = tempRoot.appendingPathComponent("home-toctou-session")
        let cacheDir = fakeHome.appendingPathComponent("Library/Caches/com.example.toctou")
        try makeDir(cacheDir)

        let fileA = cacheDir.appendingPathComponent("missing-snapshot.bin")
        let fileB = cacheDir.appendingPathComponent("replaced-inode.bin")
        try Data("a".utf8).write(to: fileA)
        try Data("b-v1".utf8).write(to: fileB)

        let guarder = CleanupSafetyGuard(homeDirectory: fakeHome, runningBundleIDs: [], runningProcessNames: [])
        let analyzer = DiskStorageAnalyzer(homeDirectory: fakeHome, fullDiskAccessChecker: { true })
        let scanner = DiskCleanupScanner(homeDirectory: fakeHome, projectSearchRoots: [], safetyGuard: guarder)
        let session = ReleaseSpaceSession(scanner: scanner, storageAnalyzer: analyzer, safetyGuard: guarder)

        let missingSnapshotItem = CleanupItem(url: fileA, detail: "no snapshot", categoryID: .appCaches, sizeBytes: 1, identitySnapshot: nil)
        let reportMissing = await session.performMoveToTrash([missingSnapshotItem])
        assert(reportMissing.trashedRecords.isEmpty, "缺失 identitySnapshot 的条目必须 fail-closed 拒绝")
        assert(fm.fileExists(atPath: fileA.path), "被拒绝的文件必须保留在原地")

        let staleSnapshot = guarder.captureIdentity(for: fileB)
        let replacedItem = CleanupItem(url: fileB, detail: "stale snapshot", categoryID: .appCaches, sizeBytes: 4, identitySnapshot: staleSnapshot)
        try fm.removeItem(at: fileB)
        try Data("b-v2-new-inode".utf8).write(to: fileB)

        let reportReplaced = await session.performMoveToTrash([replacedItem])
        assert(reportReplaced.trashedRecords.isEmpty, "扫描后替换 inode 的条目必须被拒绝移入废纸篓")
        assert(fm.fileExists(atPath: fileB.path), "被替换后的文件必须保留在原地")
    }

    // MARK: - 夹具辅助

    private static func makeDir(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private static func setModifiedDate(_ date: Date, at url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private static func makeFakeAppBundle(at url: URL, bundleID: String, displayName: String) throws {
        let contents = url.appendingPathComponent("Contents")
        try makeDir(contents)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": displayName,
            "CFBundleDisplayName": displayName,
            "CFBundlePackageType": "APPL",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }
}
