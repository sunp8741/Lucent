import Foundation
import UniformTypeIdentifiers

@main
struct StatusBarRecentFilesTests {
    @MainActor
    static func main() throws {
        try testAppSettingsDefaultsAndPersistence()
        try testAppSettingsNotificationsIsolationAndDedup()
        try testAppSettingsBatchAddMonitoredPaths()
        try testNormalizedUniquePathsAndDefaults()
        try testImageTypeDetection()
        testRelativeTimeText()
        testChangedImageURLs()
        testThumbnailURLsToInvalidate()
        try testScanFilteringAggregationSymlinksAndTimestamps()
        try testScanSymlinkEdgeCases()
        try testScanSortingTruncationAndRefreshLifecycle()
        print("StatusBarRecentFilesTests passed")
    }

    @MainActor
    private static func testAppSettingsDefaultsAndPersistence() throws {
        let suite = "dev.sunpeng.FileManage.StatusBarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempRoot = try makeTempDir(prefix: "settings")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let folderA = tempRoot.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = tempRoot.appendingPathComponent("FolderB", isDirectory: true)
        let symlinkA = tempRoot.appendingPathComponent("FolderALink", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkA, withDestinationURL: folderA)

        // 默认值：图标开启、默认监控下载和文稿
        let settings = AppSettings(defaults: defaults)
        assert(settings.showStatusBarIcon == true, "Status bar icon should default to true")
        assert(
            settings.statusBarMonitoredPaths == StatusBarRecentFilesLogic.defaultMonitoredPaths(),
            "Default monitored paths should be Downloads and Documents"
        )

        // 开关持久化
        settings.showStatusBarIcon = false
        let reloadedOff = AppSettings(defaults: defaults)
        assert(reloadedOff.showStatusBarIcon == false, "showStatusBarIcon=false should persist")
        reloadedOff.showStatusBarIcon = true
        let reloadedOn = AppSettings(defaults: defaults)
        assert(reloadedOn.showStatusBarIcon == true, "showStatusBarIcon=true should persist")

        // 增删与去重（含符号链接和尾斜杠）
        settings.addStatusBarMonitoredPath(folderA)
        let countAfterA = settings.statusBarMonitoredPaths.count
        settings.addStatusBarMonitoredPath(URL(fileURLWithPath: folderA.path + "/"))
        settings.addStatusBarMonitoredPath(symlinkA)
        assert(settings.statusBarMonitoredPaths.count == countAfterA, "Duplicate/symlink folder should not be added")
        settings.addStatusBarMonitoredPath(folderB)
        assert(settings.statusBarMonitoredPaths.count == countAfterA + 1, "FolderB should be added")

        // 通过符号链接路径删除也应生效
        settings.removeStatusBarMonitoredPath(symlinkA.path)
        assert(settings.statusBarMonitoredPaths.count == countAfterA, "Removing by symlink path should remove FolderA")
        assert(
            !settings.statusBarMonitoredPaths.contains {
                StatusBarRecentFilesLogic.canonicalPath(for: $0) == StatusBarRecentFilesLogic.canonicalPath(for: folderA.path)
            },
            "FolderA should be removed"
        )

        // 恢复默认
        settings.resetStatusBarMonitoredPaths()
        assert(
            settings.statusBarMonitoredPaths == StatusBarRecentFilesLogic.defaultMonitoredPaths(),
            "Reset should restore Downloads and Documents"
        )

        // 显式清空全部监控目录后，重启仍应保持为空数组 []
        for path in settings.statusBarMonitoredPaths {
            settings.removeStatusBarMonitoredPath(path)
        }
        assert(settings.statusBarMonitoredPaths.isEmpty, "All monitored paths should be cleared")
        assert(
            defaults.stringArray(forKey: "settings.statusBarMonitoredPaths") == [],
            "Empty array should be persisted explicitly in UserDefaults"
        )

        let reloadedEmpty = AppSettings(defaults: defaults)
        assert(reloadedEmpty.statusBarMonitoredPaths.isEmpty, "Cleared monitored paths must stay empty after reload")

        // 直接赋重复/未规范化数组不会死循环且会规范化
        reloadedEmpty.statusBarMonitoredPaths = [
            folderA.path + "/",
            folderA.path,
            symlinkA.path,
            folderB.path,
            "   "
        ]
        assert(reloadedEmpty.statusBarMonitoredPaths.count == 2, "Direct assignment should normalize and deduplicate")
    }

    @MainActor
    private static func testAppSettingsNotificationsIsolationAndDedup() throws {
        let suiteA = "dev.sunpeng.FileManage.StatusBarNotifyA.\(UUID().uuidString)"
        let suiteB = "dev.sunpeng.FileManage.StatusBarNotifyB.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        let defaultsB = UserDefaults(suiteName: suiteB)!
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }

        let tempRoot = try makeTempDir(prefix: "notify")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let dir1 = tempRoot.appendingPathComponent("Dir1", isDirectory: true)
        let dir2 = tempRoot.appendingPathComponent("Dir2", isDirectory: true)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)

        let settingsA = AppSettings(defaults: defaultsA)
        let settingsB = AppSettings(defaults: defaultsB)

        var countA = 0
        var countB = 0
        let obsA = NotificationCenter.default.addObserver(
            forName: AppSettings.statusBarSettingsDidChangeNotification,
            object: settingsA,
            queue: nil
        ) { _ in countA += 1 }
        let obsB = NotificationCenter.default.addObserver(
            forName: AppSettings.statusBarSettingsDidChangeNotification,
            object: settingsB,
            queue: nil
        ) { _ in countB += 1 }
        defer {
            NotificationCenter.default.removeObserver(obsA)
            NotificationCenter.default.removeObserver(obsB)
        }

        settingsA.showStatusBarIcon = false
        assert(countA == 1 && countB == 0, "Notification should fire only for settingsA")

        // 设为相同值不应重复通知
        settingsA.showStatusBarIcon = false
        assert(countA == 1, "Unchanged showStatusBarIcon should not re-notify")

        settingsA.statusBarMonitoredPaths = [dir1.path]
        assert(countA == 2 && countB == 0, "Monitored path change should notify once")

        // 规范化后语义相同（带尾斜杠），不应触发多余通知
        settingsA.statusBarMonitoredPaths = [dir1.path + "/"]
        assert(countA == 2, "Semantically identical path with trailing slash should not notify")

        // 带重复项但有新目录时，仅通知一次
        settingsA.statusBarMonitoredPaths = [dir1.path + "/", dir1.path, dir2.path]
        assert(countA == 3, "Normalized new path assignment should notify exactly once")

        // 实例 B 变更不应影响 A
        settingsB.showStatusBarIcon = false
        assert(countA == 3 && countB == 1, "settingsB notification must be isolated from settingsA")
    }

    @MainActor
    private static func testAppSettingsBatchAddMonitoredPaths() throws {
        let suite = "dev.sunpeng.FileManage.StatusBarBatch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempRoot = try makeTempDir(prefix: "batch")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let dirA = tempRoot.appendingPathComponent("DirA", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("DirB", isDirectory: true)
        let dirALink = tempRoot.appendingPathComponent("DirALink", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dirALink, withDestinationURL: dirA)

        let settings = AppSettings(defaults: defaults)
        settings.statusBarMonitoredPaths = []

        var notifyCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: AppSettings.statusBarSettingsDidChangeNotification,
            object: settings,
            queue: nil
        ) { _ in notifyCount += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        settings.addStatusBarMonitoredPaths([
            dirA,
            URL(fileURLWithPath: dirA.path + "/"),
            dirALink,
            dirB,
            dirB
        ])
        assert(settings.statusBarMonitoredPaths.count == 2, "Batch add should deduplicate equivalent and symlinked folders")
        assert(notifyCount == 1, "Batch add should emit statusBarSettingsDidChangeNotification exactly once, got \(notifyCount)")

        // 全部重复时不应再次通知
        settings.addStatusBarMonitoredPaths([dirA, dirALink, dirB])
        assert(settings.statusBarMonitoredPaths.count == 2, "Duplicate batch add should keep count unchanged")
        assert(notifyCount == 1, "Duplicate batch add should emit 0 extra notifications, got \(notifyCount)")
    }

    private static func testNormalizedUniquePathsAndDefaults() throws {
        let defaults = StatusBarRecentFilesLogic.defaultMonitoredPaths()
        assert(!defaults.isEmpty, "Default monitored paths should not be empty on macOS")

        let tempRoot = try makeTempDir(prefix: "norm")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let realDir = tempRoot.appendingPathComponent("Real", isDirectory: true)
        let linkDir = tempRoot.appendingPathComponent("Link", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

        let normalized = StatusBarRecentFilesLogic.normalizedUniquePaths([
            "",
            "   ",
            realDir.path + "/",
            realDir.path + "/../Real",
            linkDir.path
        ])
        assert(normalized.count == 1, "Equivalent paths and symlinks should collapse to one entry")
        assert(normalized[0] == realDir.standardizedFileURL.path, "First standardized path should be preserved")
    }

    private static func testImageTypeDetection() throws {
        assert(StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/a.png")))
        assert(StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/a.JPG")))
        assert(StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/a.heic")))
        assert(StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/a.webp")))
        assert(StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/a.svg")))
        assert(!StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/a.pdf")))
        assert(!StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/a.txt")))
        assert(!StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/a.zip")))
        assert(!StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/noext")))

        // 显式 contentType 优先级高于扩展名
        assert(StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/blob.bin"), contentType: .png))
        assert(!StatusBarRecentFilesLogic.isImageFile(url: URL(fileURLWithPath: "/tmp/fake.png"), contentType: .pdf))
    }

    private static func testRelativeTimeText() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: .distantPast, now: now) == "未知时间")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(5), now: now) == "刚刚")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(-59), now: now) == "刚刚")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(-60), now: now) == "1 分钟前")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(-59 * 60), now: now) == "59 分钟前")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(-3600), now: now) == "1 小时前")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(-23 * 3600), now: now) == "23 小时前")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(-86_400), now: now) == "1 天前")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(-5 * 86_400), now: now) == "5 天前")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(-45 * 86_400), now: now) == "1 个月前")
        assert(StatusBarRecentFilesLogic.relativeTimeText(for: now.addingTimeInterval(-400 * 86_400), now: now) == "1 年前")
    }

    private static func testChangedImageURLs() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_100)

        let imgA = StatusBarRecentFile(
            id: "/a.png", url: URL(fileURLWithPath: "/a.png"),
            name: "a.png", modifiedAt: t1, isImage: true, sourceFolderPath: "/"
        )
        let imgAUpdated = StatusBarRecentFile(
            id: "/a.png", url: URL(fileURLWithPath: "/a.png"),
            name: "a.png", modifiedAt: t2, isImage: true, sourceFolderPath: "/"
        )
        let imgB = StatusBarRecentFile(
            id: "/b.jpg", url: URL(fileURLWithPath: "/b.jpg"),
            name: "b.jpg", modifiedAt: t1, isImage: true, sourceFolderPath: "/"
        )
        let imgCNew = StatusBarRecentFile(
            id: "/c.png", url: URL(fileURLWithPath: "/c.png"),
            name: "c.png", modifiedAt: t2, isImage: true, sourceFolderPath: "/"
        )
        let doc = StatusBarRecentFile(
            id: "/d.txt", url: URL(fileURLWithPath: "/d.txt"),
            name: "d.txt", modifiedAt: t1, isImage: false, sourceFolderPath: "/"
        )
        let docUpdated = StatusBarRecentFile(
            id: "/d.txt", url: URL(fileURLWithPath: "/d.txt"),
            name: "d.txt", modifiedAt: t2, isImage: false, sourceFolderPath: "/"
        )

        assert(StatusBarRecentFilesLogic.changedImageURLs(previous: [], current: [imgA, imgB]).isEmpty)
        let changed = StatusBarRecentFilesLogic.changedImageURLs(
            previous: [imgA, imgB, doc],
            current: [imgAUpdated, imgB, imgCNew, docUpdated]
        )
        assert(changed == [imgAUpdated.url], "Only previously present image with changed modifiedAt should be reported")
    }

    private static func testThumbnailURLsToInvalidate() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_100)

        let imgModifiedOld = StatusBarRecentFile(
            id: "/mod.png", url: URL(fileURLWithPath: "/mod.png"),
            name: "mod.png", modifiedAt: t1, isImage: true, sourceFolderPath: "/"
        )
        let imgModifiedNew = StatusBarRecentFile(
            id: "/mod.png", url: URL(fileURLWithPath: "/mod.png"),
            name: "mod.png", modifiedAt: t2, isImage: true, sourceFolderPath: "/"
        )
        let imgUnchanged = StatusBarRecentFile(
            id: "/same.jpg", url: URL(fileURLWithPath: "/same.jpg"),
            name: "same.jpg", modifiedAt: t1, isImage: true, sourceFolderPath: "/"
        )
        let imgRemoved = StatusBarRecentFile(
            id: "/removed.png", url: URL(fileURLWithPath: "/removed.png"),
            name: "removed.png", modifiedAt: t1, isImage: true, sourceFolderPath: "/"
        )
        let imgNew = StatusBarRecentFile(
            id: "/new.heic", url: URL(fileURLWithPath: "/new.heic"),
            name: "new.heic", modifiedAt: t2, isImage: true, sourceFolderPath: "/"
        )
        let textOld = StatusBarRecentFile(
            id: "/note.txt", url: URL(fileURLWithPath: "/note.txt"),
            name: "note.txt", modifiedAt: t1, isImage: false, sourceFolderPath: "/"
        )
        let textNew = StatusBarRecentFile(
            id: "/note.txt", url: URL(fileURLWithPath: "/note.txt"),
            name: "note.txt", modifiedAt: t2, isImage: false, sourceFolderPath: "/"
        )

        // 首次扫描（includeNewImages: false）不失效新进入的图片
        let initial = StatusBarRecentFilesLogic.thumbnailURLsToInvalidate(
            previous: [],
            current: [imgModifiedOld, imgUnchanged, textOld],
            includeNewImages: false
        )
        assert(initial.isEmpty, "Initial scan should not invalidate newly loaded images")

        // 非首次扫描：修改 + 删除/挤出 + 新进入的图片都应失效；未变图片及非图片除外
        let subsequent = StatusBarRecentFilesLogic.thumbnailURLsToInvalidate(
            previous: [imgModifiedOld, imgUnchanged, imgRemoved, textOld],
            current: [imgModifiedNew, imgUnchanged, imgNew, textNew],
            includeNewImages: true
        )
        let paths = Set(subsequent.map(\.path))
        assert(paths == Set(["/mod.png", "/new.heic", "/removed.png"]),
               "Expected modified, newly entered, and removed images to invalidate, got \(paths)")
    }

    private static func testScanFilteringAggregationSymlinksAndTimestamps() throws {
        let tempRoot = try makeTempDir(prefix: "scan")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dirA = tempRoot.appendingPathComponent("DirA", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("DirB", isDirectory: true)
        let dirALink = tempRoot.appendingPathComponent("DirALink", isDirectory: true)
        let subDir = dirA.appendingPathComponent("SubFolder", isDirectory: true)
        let appPkg = dirA.appendingPathComponent("Demo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appPkg.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dirALink, withDestinationURL: dirA)

        // 应被忽略：子目录内文件、隐藏点文件、隐藏属性文件、临时下载扩展名
        try writeFile("nested", to: subDir.appendingPathComponent("nested.txt"))
        try writeFile("dot", to: dirA.appendingPathComponent(".hidden.txt"))
        var hiddenFlagURL = dirA.appendingPathComponent("flagged_hidden.txt")
        try writeFile("hidden", to: hiddenFlagURL)
        var hiddenValues = URLResourceValues()
        hiddenValues.isHidden = true
        try hiddenFlagURL.setResourceValues(hiddenValues)

        for ext in ["crdownload", "PART", "opdownload", "download", "tmp"] {
            try writeFile("partial", to: dirA.appendingPathComponent("movie.\(ext)"))
        }

        // 应保留：普通文件、图片文件、包目录（.app）、DirB 文件
        let oldModifiedImage = dirA.appendingPathComponent("old_mtime_new_added.png")
        try writeFile("png", to: oldModifiedImage)
        let veryOldDate = Date().addingTimeInterval(-30 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: veryOldDate], ofItemAtPath: oldModifiedImage.path)

        let futureModifiedDoc = dirB.appendingPathComponent("future_mtime.pdf")
        try writeFile("pdf", to: futureModifiedDoc)
        let futureDate = Date().addingTimeInterval(3600)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: futureModifiedDoc.path)

        let docSymlinkInB = dirB.appendingPathComponent("link_to_image.png")
        try FileManager.default.createSymbolicLink(at: docSymlinkInB, withDestinationURL: oldModifiedImage)

        let results = StatusBarRecentFilesLogic.scanRecentFiles(in: [dirA.path, dirALink.path, dirB.path])
        let names = Set(results.map(\.name))

        // 验证过滤
        assert(!names.contains("SubFolder"), "Regular directory must be skipped")
        assert(!names.contains("nested.txt"), "Nested child file must be skipped")
        assert(!names.contains(".hidden.txt"), "Dot hidden file must be skipped")
        assert(!names.contains("flagged_hidden.txt"), "Hidden-flagged file must be skipped")
        for ext in ["crdownload", "PART", "opdownload", "download", "tmp"] {
            assert(!names.contains("movie.\(ext)"), "Temp extension \(ext) must be skipped")
        }

        // 验证保留与去重
        assert(names.contains("Demo.app"), "Package directory (.app) should be retained")
        assert(names.contains("future_mtime.pdf"), "DirB file should be included")
        assert(results.filter { $0.id == StatusBarRecentFilesLogic.canonicalPath(for: oldModifiedImage.path) }.count == 1,
               "Duplicate folder symlink and symlinked file must deduplicate by canonical path")
        assert(results.count == 3, "Expected exactly 3 items (future_mtime.pdf, old_mtime_new_added.png, Demo.app), got \(results.map(\.name))")

        // 验证排序：future_mtime.pdf (未来 mtime) > old_mtime_new_added.png (取 addedToDirectoryDate ~now 而非 30 天前 mtime)
        assert(results[0].name == "future_mtime.pdf", "Future contentModificationDate should rank first")
        assert(results[0].isImage == false, "PDF must not be classified as image")

        let expectedImageID = StatusBarRecentFilesLogic.canonicalPath(for: oldModifiedImage.path)
        let imgEntry = results.first { $0.id == expectedImageID }!
        assert(imgEntry.isImage == true, "PNG must be classified as image")
        assert(
            imgEntry.modifiedAt.timeIntervalSince(veryOldDate) > 86_400,
            "modifiedAt should use max(addedToDirectoryDate, contentModificationDate)"
        )
    }

    private static func testScanSymlinkEdgeCases() throws {
        let tempRoot = try makeTempDir(prefix: "symlink-edges")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let watchDir = tempRoot.appendingPathComponent("Watch", isDirectory: true)
        let externalDir = tempRoot.appendingPathComponent("ExternalDir", isDirectory: true)
        let externalAssets = tempRoot.appendingPathComponent("ExternalAssets", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalAssets, withIntermediateDirectories: true)

        // 1) 指向普通目录的 symlink -> 应过滤
        let dirLink = watchDir.appendingPathComponent("DirSymlink")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: externalDir)

        // 2) 断链 symlink（即使扩展名为 .png）-> 应过滤
        let brokenTarget = tempRoot.appendingPathComponent("nonexistent.png")
        let brokenLink = watchDir.appendingPathComponent("broken.png")
        try FileManager.default.createSymbolicLink(at: brokenLink, withDestinationURL: brokenTarget)

        // 3) 指向真实图片文件的 symlink（即使链接本身无扩展名）-> 应保留且识别为图片
        let realImage = externalAssets.appendingPathComponent("photo.png")
        try writeFile("fake-png-bytes", to: realImage)
        let imageLink = watchDir.appendingPathComponent("photo_alias")
        try FileManager.default.createSymbolicLink(at: imageLink, withDestinationURL: realImage)

        let results = StatusBarRecentFilesLogic.scanRecentFiles(in: [watchDir.path])
        assert(results.count == 1, "Expected only valid image symlink, got \(results.map(\.name))")
        assert(results[0].name == "photo_alias", "Image symlink should be retained")
        assert(results[0].isImage == true, "Symlink pointing to image must be classified as image")
        assert(results[0].id == StatusBarRecentFilesLogic.canonicalPath(for: realImage.path),
               "Symlink entry id should resolve to target canonical path")
    }

    private static func testScanSortingTruncationAndRefreshLifecycle() throws {
        let tempRoot = try makeTempDir(prefix: "lifecycle")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        // 构造 6 个文件并测试相同时间戳时的名称升序稳定排序 + maxCount 裁剪
        for idx in 0..<4 {
            let fileURL = tempRoot.appendingPathComponent("file_\(idx).txt")
            try writeFile("data", to: fileURL)
            try FileManager.default.setAttributes(
                [.modificationDate: baseDate.addingTimeInterval(Double(idx * 10))],
                ofItemAtPath: fileURL.path
            )
        }

        let tieB = tempRoot.appendingPathComponent("b_tie.txt")
        let tieA = tempRoot.appendingPathComponent("a_tie.txt")
        try writeFile("b", to: tieB)
        try writeFile("a", to: tieA)
        try FileManager.default.setAttributes([.modificationDate: baseDate], ofItemAtPath: tieB.path)
        try FileManager.default.setAttributes([.modificationDate: baseDate], ofItemAtPath: tieA.path)

        let truncated = StatusBarRecentFilesLogic.scanRecentFiles(in: [tempRoot.path], maxCount: 3)
        assert(truncated.count == 3, "Results must be truncated to maxCount")

        // 注意：这些新建文件的 addedToDirectoryDate 都在当前时间附近，
        // 所以测试纯 mtime 排序与 tie-break 使用未来时间（超过 addedToDirectoryDate）
        let futureBase = Date().addingTimeInterval(10_000)
        for name in ["c_tie.txt", "a_future.txt", "b_future.txt"] {
            let url = tempRoot.appendingPathComponent(name)
            try writeFile("x", to: url)
            try FileManager.default.setAttributes([.modificationDate: futureBase], ofItemAtPath: url.path)
        }
        let sortedFuture = StatusBarRecentFilesLogic.scanRecentFiles(in: [tempRoot.path], maxCount: 3)
        assert(
            sortedFuture.map(\.name) == ["a_future.txt", "b_future.txt", "c_tie.txt"],
            "Same modifiedAt should sort by name ascending, got \(sortedFuture.map(\.name))"
        )

        // 模拟增、改、删刷新闭环
        let imgURL = tempRoot.appendingPathComponent("shot.png")
        try writeFile("v1", to: imgURL)
        try FileManager.default.setAttributes([.modificationDate: futureBase.addingTimeInterval(60)], ofItemAtPath: imgURL.path)
        let afterAdd = StatusBarRecentFilesLogic.scanRecentFiles(in: [tempRoot.path])
        assert(afterAdd.first?.name == "shot.png", "Newly added image should appear at top")

        try writeFile("v2", to: imgURL)
        try FileManager.default.setAttributes([.modificationDate: futureBase.addingTimeInterval(120)], ofItemAtPath: imgURL.path)
        let afterModify = StatusBarRecentFilesLogic.scanRecentFiles(in: [tempRoot.path])
        let changed = StatusBarRecentFilesLogic.changedImageURLs(previous: afterAdd, current: afterModify)
        assert(changed.count == 1 && StatusBarRecentFilesLogic.canonicalPath(for: changed[0].path) == StatusBarRecentFilesLogic.canonicalPath(for: imgURL.path),
               "Modified image must be reported by changedImageURLs")

        try FileManager.default.removeItem(at: imgURL)
        let afterDelete = StatusBarRecentFilesLogic.scanRecentFiles(in: [tempRoot.path])
        assert(!afterDelete.contains { $0.name == "shot.png" }, "Deleted image should disappear after rescan")
    }

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileManage-StatusBarTests-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func writeFile(_ content: String, to url: URL) throws {
        try Data(content.utf8).write(to: url)
    }
}
