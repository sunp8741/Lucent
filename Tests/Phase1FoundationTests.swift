import AppKit
import Foundation

@main
enum Phase1FoundationTests {
    @MainActor
    static func main() async {
        print("Running Phase1FoundationTests...")
        await testBrowserModelSelectionAndCache()
        testClipboardCutState()
        await testConflictResolverQueueAndCancel()
        testTransferManagerLifecycle()
        await testTransferEngineDropRulesAndSafety()
        await testTransferEngineCopyMoveConflictsAndCancel()
        await testFileActionsBatchAndCreateFile()
        testInlineRenameSelectionRanges()
        testTypeAheadController()
        testPathInputResolverRelativeAndCompletions()
        testAppSettingsPhase1()
        testTerminalAppResolution()
        await testReviewRegressionFixes()
        print("Phase1FoundationTests passed!")
    }

    // MARK: - Helpers

    @MainActor
    private static func makeTempDir(_ prefix: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private static func makeSettings() -> (AppSettings, String) {
        let suite = "dev.sunpeng.FileManage.Phase1Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (AppSettings(defaults: defaults), suite)
    }

    @MainActor
    private static func waitUntil(timeout: TimeInterval = 3.0, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - BrowserModel

    @MainActor
    private static func testBrowserModelSelectionAndCache() async {
        let dir = makeTempDir("bm")
        let other = makeTempDir("bm-other")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: other)
        }
        let a = dir.appendingPathComponent("a.txt")
        let b = dir.appendingPathComponent("b.txt")
        let c = dir.appendingPathComponent("c.txt")
        FileManager.default.createFile(atPath: a.path, contents: Data("a".utf8))
        FileManager.default.createFile(atPath: b.path, contents: Data("b".utf8))
        FileManager.default.createFile(atPath: c.path, contents: Data("c".utf8))

        let (settings, suite) = makeSettings()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let browser = BrowserModel(settings: settings)
        browser.navigate(to: dir)
        await waitUntil { browser.columns.first?.isLoading == false }

        let col = browser.columns[0]
        browser.updateSelection([a, c], in: col.id)
        assert(browser.activeSelectionEntries.map(\.name) == ["a.txt", "c.txt"],
               "activeSelectionEntries should preserve visible order")

        let entryA = col.entries.first { $0.name == "a.txt" }!
        let entryB = col.entries.first { $0.name == "b.txt" }!
        assert(browser.targetEntries(for: entryA, in: browser.activeColumn).map(\.name) == ["a.txt", "c.txt"],
               "targetEntries for selected item should return whole selection")
        assert(browser.targetEntries(for: entryB, in: browser.activeColumn).map(\.name) == ["b.txt"],
               "targetEntries for unselected item should return only that item")

        browser.selectAll(entries: col.entries, in: col.id)
        assert(browser.activeSelectionEntries.count == 3, "selectAll should select all entries")

        // 缓存优先展示：离开再回来时，同步立即可见旧条目（避免白屏闪烁），同时后台静默刷新。
        browser.navigate(to: other)
        await waitUntil { browser.columns.first?.isLoading == false }

        let d = dir.appendingPathComponent("d.txt")
        FileManager.default.createFile(atPath: d.path, contents: Data("d".utf8))

        browser.navigate(to: dir)
        assert(browser.columns[0].entries.count == 3,
               "Cached entries should display immediately before background refresh completes")
        await waitUntil { browser.columns.first?.isLoading == false }
        assert(browser.columns[0].entries.contains { $0.name == "d.txt" },
               "Background silent refresh should pick up new file d.txt")
    }

    // MARK: - Clipboard

    @MainActor
    private static func testClipboardCutState() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let watcher = ClipboardWatcher(pasteboard: pb, startWatching: false)
        let urlA = URL(fileURLWithPath: "/tmp/fileA.txt").standardizedFileURL
        let urlB = URL(fileURLWithPath: "/tmp/fileB.txt").standardizedFileURL

        FileClipboard.writeCut([urlA], pasteboard: pb)
        watcher.refresh()
        assert(watcher.hasCutFiles, "Cut state should be active after writeCut")
        assert(watcher.isCut(urlA), "urlA should be marked cut")
        assert(!watcher.isCut(urlB), "urlB should not be marked cut")
        assert(watcher.hasCopiedFiles, "Cut URLs should also appear as file URLs")

        // 模拟外部修改剪贴板，changeCount 变化后剪切态应自动清除。
        pb.clearContents()
        pb.setString("external text", forType: .string)
        watcher.refresh()
        assert(!watcher.hasCutFiles, "External pasteboard change must clear cut state")
        assert(!watcher.hasCopiedFiles, "String pasteboard should not report copied files")

        // 拷贝写入也会清除已有剪切态。
        FileClipboard.writeCut([urlA], pasteboard: pb)
        watcher.refresh()
        assert(watcher.hasCutFiles, "Cut state should be active again")
        FileClipboard.write([urlB], pasteboard: pb)
        watcher.refresh()
        assert(!watcher.hasCutFiles, "Copy write must clear cut state")
        assert(watcher.hasCopiedFiles, "Copied file URLs should remain present")

        // 取消剪切态（Esc）。
        FileClipboard.writeCut([urlA], pasteboard: pb)
        watcher.refresh()
        watcher.cancelCut()
        assert(!watcher.hasCutFiles, "cancelCut should clear cut state")
    }

    // MARK: - Conflict Resolver

    @MainActor
    private static func testConflictResolverQueueAndCancel() async {
        let resolver = FileConflictResolver()
        let src1 = URL(fileURLWithPath: "/tmp/a.txt")
        let dst1 = URL(fileURLWithPath: "/tmp/dst/a.txt")
        let src2 = URL(fileURLWithPath: "/tmp/b.txt")
        let dst2 = URL(fileURLWithPath: "/tmp/dst/b.txt")
        let info1 = FileConflictInfo(
            sourceURL: src1, destinationURL: dst1,
            sourceIsDirectory: false, destinationIsDirectory: false,
            sourceSize: 10, destinationSize: 20,
            sourceModificationDate: nil, destinationModificationDate: nil
        )
        let info2 = FileConflictInfo(
            sourceURL: src2, destinationURL: dst2,
            sourceIsDirectory: true, destinationIsDirectory: true,
            sourceSize: nil, destinationSize: nil,
            sourceModificationDate: nil, destinationModificationDate: nil
        )
        assert(!info1.canMerge, "Files must not allow merge")
        assert(info2.canMerge, "Plain directories must allow merge")

        let task1ID = UUID()
        let task2ID = UUID()
        async let decision1 = resolver.resolve(info1, taskID: task1ID)
        async let decision2 = resolver.resolve(info2, taskID: task2ID)

        await waitUntil { resolver.queue.count == 2 }
        assert(resolver.currentConflict?.id == info1.id, "FIFO queue should expose first conflict")

        resolver.respond(FileConflictDecision(resolution: .keepBoth, applyToAll: true), for: info1.id)
        let r1 = await decision1
        assert(r1 == FileConflictDecision(resolution: .keepBoth, applyToAll: true))

        // 取消 task2 应立即唤醒其 continuation，避免挂死。
        resolver.cancel(taskID: task2ID)
        let r2 = await decision2
        assert(r2.resolution == .skip && r2.applyToAll)
        assert(resolver.currentConflict == nil)
    }

    // MARK: - Transfer Manager

    @MainActor
    private static func testTransferManagerLifecycle() {
        let manager = FileTransferManager()
        assert(!manager.hasTasks && !manager.hasActiveTasks)

        let id = manager.beginTask(kind: .copy, title: "拷贝 2 个项目", totalItems: 2, totalBytes: 100)
        assert(manager.hasTasks && manager.hasActiveTasks)
        manager.updateProgress(id: id, completedItems: 1, completedBytes: 50, currentItemName: "a.bin")
        assert(abs(manager.aggregateProgress - 0.5) < 0.001, "Progress should reflect 50/100 bytes")

        manager.finish(id: id, state: .completed)
        assert(!manager.hasActiveTasks && manager.hasCompletedTasks)
        assert(abs((manager.tasks.first?.progress ?? 0) - 1.0) < 0.001)

        manager.clearCompleted()
        assert(!manager.hasTasks)
    }

    // MARK: - Transfer Engine

    @MainActor
    private static func testTransferEngineDropRulesAndSafety() async {
        let base = makeTempDir("engine-rules")
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("alpha", isDirectory: true)
        let sub = folder.appendingPathComponent("nested", isDirectory: true)
        let sibling = base.appendingPathComponent("alpha-sibling", isDirectory: true)
        try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

        assert(FileTransferEngine.isSelfOrDescendant(source: folder, destinationDirectory: folder))
        assert(FileTransferEngine.isSelfOrDescendant(source: folder, destinationDirectory: sub))
        assert(!FileTransferEngine.isSelfOrDescendant(source: folder, destinationDirectory: sibling),
               "Prefix-similar sibling folder must NOT match as descendant")

        assert(FileTransferEngine.isSameVolume(folder, sibling))
        assert(FileTransferEngine.resolveDropMode(source: folder, destinationDirectory: sibling, optionPressed: false, commandPressed: false) == .move,
               "Same volume default drop mode must be move")
        assert(FileTransferEngine.resolveDropMode(source: folder, destinationDirectory: sibling, optionPressed: true, commandPressed: false) == .copy,
               "Option drag must force copy")
        assert(FileTransferEngine.resolveDropMode(source: folder, destinationDirectory: sibling, optionPressed: false, commandPressed: true) == .move,
               "Command drag must force move")

        // 禁止将文件夹移入其自身或子目录。
        let selfMoveOutcome = await FileTransferEngine.execute(
            sources: [folder],
            into: sub,
            mode: .move,
            onProgress: { _ in },
            resolveConflict: { _ in FileConflictDecision(resolution: .skip, applyToAll: true) }
        )
        assert(!selfMoveOutcome.failures.isEmpty, "Moving folder into descendant must fail gracefully")
        assert(FileManager.default.fileExists(atPath: folder.path), "Source folder must remain intact")
    }

    @MainActor
    private static func testTransferEngineCopyMoveConflictsAndCancel() async {
        let fm = FileManager.default
        let base = makeTempDir("engine-io")
        let srcDir = base.appendingPathComponent("src", isDirectory: true)
        let dstDir = base.appendingPathComponent("dst", isDirectory: true)
        try! fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try! fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let fileA = srcDir.appendingPathComponent("a.txt")
        let fileB = srcDir.appendingPathComponent("b.txt")
        try! "NEW_A".write(to: fileA, atomically: true, encoding: .utf8)
        try! "NEW_B".write(to: fileB, atomically: true, encoding: .utf8)
        try! "OLD_A".write(to: dstDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try! "OLD_B".write(to: dstDir.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)

        // 1. 冲突决策：全部应用 + 保留两者
        var prompts = 0
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var value = 0
            func inc() { lock.lock(); value += 1; lock.unlock() }
            func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let counter = Counter()
        let keepBothOutcome = await FileTransferEngine.execute(
            sources: [fileA, fileB],
            into: dstDir,
            mode: .copy,
            onProgress: { _ in },
            resolveConflict: { _ in
                counter.inc()
                return FileConflictDecision(resolution: .keepBoth, applyToAll: true)
            }
        )
        prompts = counter.get()
        assert(prompts == 1, "applyToAll should only prompt once, got \(prompts)")
        assert(keepBothOutcome.createdURLs.count == 2)
        assert(fm.fileExists(atPath: dstDir.appendingPathComponent("a 副本.txt").path))
        assert(fm.fileExists(atPath: dstDir.appendingPathComponent("b 副本.txt").path))

        // 2. 冲突决策：替换
        let replaceOutcome = await FileTransferEngine.execute(
            sources: [fileA],
            into: dstDir,
            mode: .copy,
            onProgress: { _ in },
            resolveConflict: { _ in FileConflictDecision(resolution: .replace, applyToAll: false) }
        )
        assert(replaceOutcome.createdURLs.count == 1)
        let replacedContent = try! String(contentsOf: dstDir.appendingPathComponent("a.txt"), encoding: .utf8)
        assert(replacedContent == "NEW_A", "Replace must overwrite destination contents")

        // 3. 冲突决策：跳过
        try! "DIFF".write(to: fileA, atomically: true, encoding: .utf8)
        let skipOutcome = await FileTransferEngine.execute(
            sources: [fileA],
            into: dstDir,
            mode: .move,
            onProgress: { _ in },
            resolveConflict: { _ in FileConflictDecision(resolution: .skip, applyToAll: false) }
        )
        assert(skipOutcome.skippedCount == 1)
        assert(fm.fileExists(atPath: fileA.path), "Skipped move must keep source file")

        // 4. 文件夹合并 + 移动后删空源文件夹
        let srcFolder = srcDir.appendingPathComponent("pack", isDirectory: true)
        let dstFolder = dstDir.appendingPathComponent("pack", isDirectory: true)
        try! fm.createDirectory(at: srcFolder, withIntermediateDirectories: true)
        try! fm.createDirectory(at: dstFolder, withIntermediateDirectories: true)
        try! "from-src".write(to: srcFolder.appendingPathComponent("one.txt"), atomically: true, encoding: .utf8)
        try! "from-dst".write(to: dstFolder.appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)
        let mergeOutcome = await FileTransferEngine.execute(
            sources: [srcFolder],
            into: dstDir,
            mode: .move,
            onProgress: { _ in },
            resolveConflict: { info in
                assert(info.canMerge, "Both directories should support merge")
                return FileConflictDecision(resolution: .merge, applyToAll: false)
            }
        )
        assert(mergeOutcome.failures.isEmpty)
        assert(fm.fileExists(atPath: dstFolder.appendingPathComponent("one.txt").path))
        assert(fm.fileExists(atPath: dstFolder.appendingPathComponent("two.txt").path))
        assert(!fm.fileExists(atPath: srcFolder.path), "Merged empty source folder should be removed after move")

        // 5. 同目录移动跳过；同目录复制自动生成副本不弹窗
        let sameMove = await FileTransferEngine.execute(
            sources: [fileB],
            into: srcDir,
            mode: .move,
            onProgress: { _ in },
            resolveConflict: { _ in fatalError("Should never prompt on same-dir move") }
        )
        assert(sameMove.skippedCount == 1 && sameMove.movedPairs.isEmpty)

        let sameCopy = await FileTransferEngine.execute(
            sources: [fileB],
            into: srcDir,
            mode: .copy,
            autoRenameOnSameSource: true,
            onProgress: { _ in },
            resolveConflict: { _ in fatalError("Should auto-rename instead of prompting on self copy") }
        )
        assert(sameCopy.createdURLs.count == 1)
        assert(fm.fileExists(atPath: srcDir.appendingPathComponent("b 副本.txt").path))

        // 6. 大文件分块复制取消并清理未写完的临时文件
        let bigFile = srcDir.appendingPathComponent("big.bin")
        let chunkData = Data(repeating: 0xAB, count: 8 * 1024 * 1024)
        try! chunkData.write(to: bigFile)
        let cancelDest = makeTempDir("engine-cancel")
        defer { try? fm.removeItem(at: cancelDest) }

        let cancelTask = Task.detached {
            await FileTransferEngine.execute(
                sources: [bigFile],
                into: cancelDest,
                mode: .copy,
                chunkSize: 64 * 1024,
                onProgress: { snapshot in
                    if snapshot.completedBytes >= 64 * 1024 {
                        // 由外部 task.cancel 触发取消
                    }
                },
                resolveConflict: { _ in FileConflictDecision(resolution: .skip, applyToAll: true) }
            )
        }
        cancelTask.cancel()
        let cancelOutcome = await cancelTask.value
        assert(cancelOutcome.cancelled, "Cancelled copy should report cancelled")
        let leftovers = (try? fm.contentsOfDirectory(atPath: cancelDest.path)) ?? []
        assert(leftovers.isEmpty, "Cancelled copy must not leave partial files behind, got \(leftovers)")
    }

    // MARK: - FileActions

    @MainActor
    private static func testFileActionsBatchAndCreateFile() async {
        let fm = FileManager.default
        let dir = makeTempDir("actions")
        defer { try? fm.removeItem(at: dir) }

        let (settings, suite) = makeSettings()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let browser = BrowserModel(settings: settings)
        let undo = UndoHistory()
        let transferManager = FileTransferManager()
        let actions = FileActions(
            browserProvider: { browser },
            preview: PreviewManager(),
            undoHistory: undo,
            transferManager: transferManager,
            settings: settings
        )

        browser.navigate(to: dir)
        await waitUntil { browser.columns.first?.isLoading == false }

        // 新建文件（防重名递增 + 撤销）
        var createdEntries: [FileEntry] = []
        actions.createFile(template: .json, in: dir, in: browser) { createdEntries.append($0) }
        actions.createFile(template: .json, in: dir, in: browser) { createdEntries.append($0) }
        actions.createFile(template: .shellScript, in: dir, in: browser) { createdEntries.append($0) }
        assert(createdEntries.map(\.name) == ["未命名.json", "未命名 2.json", "未命名.sh"],
               "Unexpected created names: \(createdEntries.map(\.name))")
        assert((try? String(contentsOf: createdEntries[0].url, encoding: .utf8)) == "{\n}\n")
        assert((try? String(contentsOf: createdEntries[2].url, encoding: .utf8))?.hasPrefix("#!/bin/zsh") == true)

        // 重命名校验边界
        do {
            try actions.rename(createdEntries[0], to: "   ", in: browser)
            fatalError("Empty name should throw")
        } catch FileActionError.emptyName {} catch { fatalError("Unexpected error: \(error)") }

        do {
            try actions.rename(createdEntries[0], to: "a/b.json", in: browser)
            fatalError("Slash name should throw")
        } catch FileActionError.invalidName {} catch { fatalError("Unexpected error: \(error)") }

        do {
            try actions.rename(createdEntries[0], to: "..", in: browser)
            fatalError(".. name should throw")
        } catch FileActionError.invalidName {} catch { fatalError("Unexpected error: \(error)") }

        // 批量复制副本 + 单次撤销
        let dupUndoCountBefore = undo.actions.count
        actions.duplicate([createdEntries[0], createdEntries[1]], in: browser)
        await waitUntil { !transferManager.hasActiveTasks }
        assert(undo.actions.count == dupUndoCountBefore + 1, "Batch duplicate must push a single undo entry")
        assert(fm.fileExists(atPath: dir.appendingPathComponent("未命名 副本.json").path))
        assert(fm.fileExists(atPath: dir.appendingPathComponent("未命名 2 副本.json").path))
        undo.undo()
        await waitUntil {
            !fm.fileExists(atPath: dir.appendingPathComponent("未命名 副本.json").path)
                && !fm.fileExists(atPath: dir.appendingPathComponent("未命名 2 副本.json").path)
        }
        assert(!fm.fileExists(atPath: dir.appendingPathComponent("未命名 副本.json").path))
        assert(!fm.fileExists(atPath: dir.appendingPathComponent("未命名 2 副本.json").path))

        // 批量移到废纸篓 + 单次撤销恢复全部
        let trashUndoCountBefore = undo.actions.count
        actions.moveToTrash([createdEntries[0], createdEntries[1]], in: browser)
        await waitUntil {
            !fm.fileExists(atPath: createdEntries[0].url.path)
                && !fm.fileExists(atPath: createdEntries[1].url.path)
        }
        assert(undo.actions.count == trashUndoCountBefore + 1, "Batch trash must push a single undo entry")
        undo.undo()
        assert(fm.fileExists(atPath: createdEntries[0].url.path), "Undo trash must restore first file")
        assert(fm.fileExists(atPath: createdEntries[1].url.path), "Undo trash must restore second file")

        // 彻底删除（无撤销记录）
        let deleteUndoBefore = undo.actions.count
        actions.deletePermanently([createdEntries[0], createdEntries[1], createdEntries[2]], in: browser)
        await waitUntil { !transferManager.hasActiveTasks }
        assert(undo.actions.count == deleteUndoBefore, "Permanent delete must not push undo entry")
        assert(!fm.fileExists(atPath: createdEntries[0].url.path))
        assert(!fm.fileExists(atPath: createdEntries[1].url.path))
        assert(!fm.fileExists(atPath: createdEntries[2].url.path))
    }

    // MARK: - Inline rename selection ranges

    @MainActor
    private static func testInlineRenameSelectionRanges() {
        let txtRange = InlineRenameField.initialSelectionRange(for: "notes.txt", isDirectory: false)
        assert(txtRange == NSRange(location: 0, length: 5), "Should select stem before .txt")

        let cjkRange = InlineRenameField.initialSelectionRange(for: "项目计划.md", isDirectory: false)
        assert(cjkRange == NSRange(location: 0, length: ("项目计划" as NSString).length))

        let folderRange = InlineRenameField.initialSelectionRange(for: "release.v1.2", isDirectory: true)
        assert(folderRange == NSRange(location: 0, length: ("release.v1.2" as NSString).length),
               "Folders should select full name")

        let noExtRange = InlineRenameField.initialSelectionRange(for: "Makefile", isDirectory: false)
        assert(noExtRange == NSRange(location: 0, length: 8), "Extensionless files should select full name")

        let dotfileRange = InlineRenameField.initialSelectionRange(for: ".gitignore", isDirectory: false)
        assert(dotfileRange == NSRange(location: 0, length: 10), "Hidden dotfile should select full name")
    }

    // MARK: - Type-ahead

    @MainActor
    private static func testTypeAheadController() {
        let controller = TypeAheadController(resetInterval: 0.8)
        let t0 = Date(timeIntervalSince1970: 100)
        assert(controller.append("r", now: t0) == "r")
        assert(controller.append("e", now: t0.addingTimeInterval(0.3)) == "re")
        assert(controller.append("d", now: t0.addingTimeInterval(1.5)) == "d",
               "Typing after >0.8s should reset buffer")

        let entries = [
            FileEntry(url: URL(fileURLWithPath: "/tmp/Alpha.txt"), name: "Alpha.txt", isDirectory: false, isPackage: false, isHidden: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/beta.md"), name: "beta.md", isDirectory: false, isPackage: false, isHidden: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/README.md"), name: "README.md", isDirectory: false, isPackage: false, isHidden: false)
        ]
        assert(TypeAheadController.matchIndex(prefix: "re", in: entries) == 2)
        assert(TypeAheadController.matchIndex(prefix: "be", in: entries) == 1)
        assert(TypeAheadController.matchIndex(prefix: "zzz", in: entries) == nil)
    }

    // MARK: - PathInputResolver

    @MainActor
    private static func testPathInputResolverRelativeAndCompletions() {
        let fm = FileManager.default
        let root = makeTempDir("path-resolver")
        defer { try? fm.removeItem(at: root) }
        try! fm.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: root.appendingPathComponent("downloads"), withIntermediateDirectories: true)
        fm.createFile(atPath: root.appendingPathComponent("dummy.txt").path, contents: Data())

        let rel = PathInputResolver.resolve("docs", relativeTo: root)
        assert(rel?.isDirectory == true && rel?.url.lastPathComponent == "docs")

        let comps = PathInputResolver.directoryCompletions(for: root.path + "/do", relativeTo: nil)
        assert(comps.count == 2, "Should match docs and downloads only, got \(comps)")
        assert(!comps.contains { $0.hasSuffix("dummy.txt") }, "Completions should exclude plain files")
    }

    // MARK: - AppSettings

    @MainActor
    private static func testAppSettingsPhase1() {
        let (settings, suite) = makeSettings()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        assert(settings.returnKeyAction == .open)
        settings.returnKeyAction = .rename
        settings.defaultTerminalBundleID = "com.googlecode.iterm2"
        for i in 0..<20 {
            settings.recordRecentPath("/tmp/recent-\(i)")
        }
        assert(settings.recentPaths.count == AppSettings.maxRecentPaths)
        assert(settings.recentPaths.first == "/tmp/recent-19")
        settings.recordRecentPath("/tmp/recent-10")
        assert(settings.recentPaths.first == "/tmp/recent-10")
        assert(settings.recentPaths.filter { $0 == "/tmp/recent-10" }.count == 1)

        settings.favoriteLocations = [
            FavoriteLocation(path: "/tmp/a", name: "a"),
            FavoriteLocation(path: "/tmp/b", name: "b"),
            FavoriteLocation(path: "/tmp/c", name: "c")
        ]
        settings.moveFavorite(draggedPath: "/tmp/c", beforePath: "/tmp/a")
        assert(settings.favoriteLocations.map(\.name) == ["c", "a", "b"])
        settings.moveFavorite(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        assert(settings.favoriteLocations.map(\.name) == ["b", "c", "a"])

        let reloaded = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        assert(reloaded.returnKeyAction == .rename)
        assert(reloaded.defaultTerminalBundleID == "com.googlecode.iterm2")
        assert(reloaded.favoriteLocations.map(\.name) == ["b", "c", "a"])
        assert(reloaded.contextMenuItems.contains { $0.id == .deleteImmediately })
        assert(SidebarItemID.allCases.contains(.trash))
    }

    // MARK: - TerminalApp

    @MainActor
    private static func testTerminalAppResolution() {
        let fakeApps: [String: URL] = [
            "com.apple.Terminal": URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
            "com.googlecode.iterm2": URL(fileURLWithPath: "/Applications/iTerm.app"),
            "com.mitchellh.ghostty": URL(fileURLWithPath: "/Applications/Ghostty.app")
        ]
        let installed = TerminalApp.installedApps { fakeApps[$0] }
        assert(installed.count == 3, "Should detect 3 fake terminals")
        assert(TerminalApp.resolvePreferred(bundleID: "com.mitchellh.ghostty", installed: installed)?.bundleID == "com.mitchellh.ghostty")
        assert(TerminalApp.resolvePreferred(bundleID: "com.missing.app", installed: installed)?.bundleID == "com.apple.Terminal",
               "Missing preferred terminal should fall back to Apple Terminal")
        assert(TerminalApp.resolvePreferred(bundleID: "", installed: [installed[1]])?.bundleID == "com.googlecode.iterm2",
               "Without Apple Terminal, should fall back to first installed")
    }

    // MARK: - Review regressions

    @MainActor
    private static func testReviewRegressionFixes() async {
        let fm = FileManager.default
        let root = makeTempDir("review-regressions")
        defer { try? fm.removeItem(at: root) }

        // 1. Pre-cancelled taskID must NOT hang or enqueue a ghost conflict dialog.
        let resolver = FileConflictResolver()
        let preCancelledID = UUID()
        resolver.cancel(taskID: preCancelledID)
        let dummyA = root.appendingPathComponent("a.txt")
        let dummyB = root.appendingPathComponent("b.txt")
        fm.createFile(atPath: dummyA.path, contents: Data("a".utf8))
        fm.createFile(atPath: dummyB.path, contents: Data("b".utf8))
        let decision = await resolver.resolve(
            FileConflictInfo.inspect(source: dummyA, destination: dummyB),
            taskID: preCancelledID
        )
        assert(decision.resolution == .skip && decision.applyToAll,
               "Pre-cancelled task must resolve immediately to skip")
        assert(resolver.currentConflict == nil, "Pre-cancelled task must not enqueue conflict sheet")
        resolver.clearCancelled(taskID: preCancelledID)

        // 2. Same-volume move estimateTotals must be O(1) (1 item, 0 bytes) and not walk folder tree.
        let bigDir = root.appendingPathComponent("bigDir", isDirectory: true)
        let destDir = root.appendingPathComponent("destDir", isDirectory: true)
        try! fm.createDirectory(at: bigDir, withIntermediateDirectories: true)
        try! fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        for i in 0..<10 {
            fm.createFile(atPath: bigDir.appendingPathComponent("f\(i).txt").path, contents: Data(repeating: 65, count: 1024))
        }
        let moveTotals = FileTransferEngine.estimateTotals(for: [bigDir], mode: .move, destinationDirectory: destDir)
        assert(moveTotals.items == 1 && moveTotals.bytes == 0,
               "Same-volume move should treat folder as 1 O(1) item, got \(moveTotals)")
        let copyTotals = FileTransferEngine.estimateTotals(for: [bigDir], mode: .copy, destinationDirectory: destDir)
        assert(copyTotals.items == 10 && copyTotals.bytes == 10 * 1024,
               "Copy should still count all child files and bytes, got \(copyTotals)")

        // 3. Cancelling FileTransferManager must actually propagate cancellation into FileActions detached task.
        let srcFile = root.appendingPathComponent("cancel-me.bin")
        let dstDir = root.appendingPathComponent("cancel-dst", isDirectory: true)
        try! fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        // Create conflict target so copyFiles suspends at conflictResolver, then cancel via manager.
        let existingDst = dstDir.appendingPathComponent("cancel-me.bin")
        fm.createFile(atPath: srcFile.path, contents: Data("new".utf8))
        fm.createFile(atPath: existingDst.path, contents: Data("old".utf8))

        let (settings, suite) = makeSettings()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let browser = BrowserModel(settings: settings)
        let transferManager = FileTransferManager()
        let actions = FileActions(
            browserProvider: { browser },
            preview: PreviewManager(),
            undoHistory: UndoHistory(),
            transferManager: transferManager,
            settings: settings
        )
        actions.copyFiles([srcFile], into: dstDir, in: browser)
        await waitUntil { transferManager.conflictResolver.currentConflict != nil }
        assert(transferManager.conflictResolver.currentConflict != nil, "Copy should pause on conflict")
        let taskID = transferManager.tasks.first!.id
        transferManager.cancel(id: taskID)
        await waitUntil { !transferManager.hasActiveTasks }
        assert(transferManager.conflictResolver.currentConflict == nil, "Cancelling task should clear conflict sheet")
        assert(transferManager.tasks.first?.state == .cancelled, "Task should end in cancelled state")
        let surviving = try! String(contentsOf: existingDst, encoding: .utf8)
        assert(surviving == "old", "Cancelled copy must not overwrite existing destination")
    }
}
