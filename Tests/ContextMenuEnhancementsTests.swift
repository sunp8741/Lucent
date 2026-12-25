import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
enum ContextMenuEnhancementsTests {
    @MainActor
    static func main() async {
        testContextMenuSectionsAndDividers()
        testLegacy17ItemUpgrade()
        testFinderTagUpdatingAndDotImages()
        testFinderTagReadWriteRoundTrip()
        testFinderTagThrowingReadAndSerialization()
        testNewFolderWithSelectionPlanning()
        testSymlinkExistenceAndUndoDanglingSymlink()
        testThumbnailProviderInvalidationAliases()
        testQuickActionTypeDetection()
        testQuickActionImageProcessingRoundTrip()
        testStripMetadataAcrossFormatsAndDisplayP3()
        testAllExifOrientationsRotateAndStrip()
        testSymlinkImageRejected()
        print("ContextMenuEnhancementsTests passed")
    }

    // MARK: - Sections & Dividers

    private static func testContextMenuSectionsAndDividers() {
        let openItems: [ContextMenuItemID] = [
            .open, .openWith, .openWithCommand, .quickLook, .getInfo, .revealInFinder, .addToFavorites
        ]
        let organizeItems: [ContextMenuItemID] = [
            .copy, .cut, .rename, .duplicate, .newFolderWithSelection, .copyPath, .finderTags
        ]
        let actionItems: [ContextMenuItemID] = [
            .showInTerminal, .quickActions, .compress, .unzip, .share, .airDrop
        ]
        let destructiveItems: [ContextMenuItemID] = [
            .moveToTrash, .deleteImmediately
        ]

        assert(openItems.allSatisfy { $0.section == .open })
        assert(organizeItems.allSatisfy { $0.section == .organize })
        assert(actionItems.allSatisfy { $0.section == .actions })
        assert(destructiveItems.allSatisfy { $0.section == .destructive })
        assert(openItems.count + organizeItems.count + actionItems.count + destructiveItems.count == ContextMenuItemID.allCases.count)

        let defaultIDs = ContextMenuEntry.defaults.map(\.id)
        let dividerIndices = defaultIDs.indices.filter { ContextMenuItemID.needsDivider(before: $0, in: defaultIDs) }
        assert(dividerIndices == [
            defaultIDs.firstIndex(of: .copy)!,
            defaultIDs.firstIndex(of: .showInTerminal)!,
            defaultIDs.firstIndex(of: .moveToTrash)!
        ], "Dividers in defaults should appear only at section boundaries, got \(dividerIndices)")

        // 整组禁用时不产生连续双分隔线
        let withoutActions = defaultIDs.filter { $0.section != .actions }
        let withoutActionsDividers = withoutActions.indices.filter {
            ContextMenuItemID.needsDivider(before: $0, in: withoutActions)
        }
        assert(withoutActionsDividers == [
            withoutActions.firstIndex(of: .copy)!,
            withoutActions.firstIndex(of: .moveToTrash)!
        ], "Disabling entire actions section must not produce double dividers")

        // 边界与空数组/单项
        assert(!ContextMenuItemID.needsDivider(before: -1, in: defaultIDs))
        assert(!ContextMenuItemID.needsDivider(before: 0, in: defaultIDs))
        assert(!ContextMenuItemID.needsDivider(before: defaultIDs.count, in: defaultIDs))
        assert(!ContextMenuItemID.needsDivider(before: 0, in: []))
        assert(!ContextMenuItemID.needsDivider(before: 0, in: [.open]))

        // 自定义乱序：每次相邻 section 变化才插入分隔线
        let shuffled: [ContextMenuItemID] = [.open, .copy, .quickLook, .share, .airDrop, .moveToTrash]
        let shuffledDividers = shuffled.indices.filter {
            ContextMenuItemID.needsDivider(before: $0, in: shuffled)
        }
        assert(shuffledDividers == [1, 2, 3, 5])
    }

    private static func testLegacy17ItemUpgrade() {
        let legacy17: [ContextMenuEntry] = [
            .init(id: .open, isEnabled: true),
            .init(id: .openWith, isEnabled: true),
            .init(id: .openWithCommand, isEnabled: false),
            .init(id: .addToFavorites, isEnabled: true),
            .init(id: .quickLook, isEnabled: true),
            .init(id: .revealInFinder, isEnabled: true),
            .init(id: .getInfo, isEnabled: true),
            .init(id: .rename, isEnabled: true),
            .init(id: .duplicate, isEnabled: false),
            .init(id: .copyPath, isEnabled: true),
            .init(id: .showInTerminal, isEnabled: true),
            .init(id: .compress, isEnabled: true),
            .init(id: .unzip, isEnabled: true),
            .init(id: .share, isEnabled: false),
            .init(id: .airDrop, isEnabled: true),
            .init(id: .moveToTrash, isEnabled: true),
            .init(id: .deleteImmediately, isEnabled: true)
        ]

        let upgraded = ContextMenuEntry.mergedWithDefaults(legacy17)
        assert(upgraded.count == ContextMenuEntry.defaults.count)
        assert(Set(upgraded.map(\.id)) == Set(ContextMenuItemID.allCases))

        // 用户禁用态保留
        assert(upgraded.first { $0.id == .openWithCommand }?.isEnabled == false)
        assert(upgraded.first { $0.id == .duplicate }?.isEnabled == false)
        assert(upgraded.first { $0.id == .share }?.isEnabled == false)

        // 新整理组项紧跟原有整理组末尾（.copyPath 之后），且在动作组（含 .showInTerminal）之前
        let ids = upgraded.map(\.id)
        let copyPathIdx = ids.firstIndex(of: .copyPath)!
        let copyIdx = ids.firstIndex(of: .copy)!
        let cutIdx = ids.firstIndex(of: .cut)!
        let newFolderIdx = ids.firstIndex(of: .newFolderWithSelection)!
        let tagsIdx = ids.firstIndex(of: .finderTags)!
        let terminalIdx = ids.firstIndex(of: .showInTerminal)!
        assert(copyIdx == copyPathIdx + 1)
        assert(cutIdx == copyIdx + 1)
        assert(newFolderIdx == cutIdx + 1)
        assert(tagsIdx == newFolderIdx + 1)
        assert(tagsIdx < terminalIdx)

        // .showInTerminal 归入 .actions 后不再被两条分隔线孤立
        assert(ContextMenuItemID.needsDivider(before: terminalIdx, in: ids))
        assert(!ContextMenuItemID.needsDivider(before: terminalIdx + 1, in: ids),
               "showInTerminal must merge into actions section without trailing divider")

        // 新快捷操作项紧跟原有动作组末尾（.airDrop 之后），且在破坏性组之前
        let airDropIdx = ids.firstIndex(of: .airDrop)!
        let quickActionsIdx = ids.firstIndex(of: .quickActions)!
        let trashIdx = ids.firstIndex(of: .moveToTrash)!
        assert(quickActionsIdx == airDropIdx + 1)
        assert(quickActionsIdx < trashIdx)
    }

    // MARK: - Finder Tags

    @MainActor
    private static func testFinderTagUpdatingAndDotImages() {
        let initial = ["工作", "红色"]
        assert(FileInspectorService.updatingTags(initial, tagName: "蓝色", enabled: true) == ["工作", "红色", "蓝色"])
        assert(FileInspectorService.updatingTags(initial, tagName: "红色", enabled: true) == ["工作", "红色"])
        assert(FileInspectorService.updatingTags(["红色", "工作", "红色"], tagName: "红色", enabled: false) == ["工作"])
        assert(FileInspectorService.updatingTags(initial, tagName: "绿色", enabled: false) == ["工作", "红色"])
        assert(FileInspectorService.updatingTags([], tagName: "橙色", enabled: true) == ["橙色"])

        assert(FinderTagOption.standardTags.count == 7)
        for option in FinderTagOption.standardTags {
            let dot1 = option.dotImage
            let dot2 = option.dotImage
            assert(!dot1.isTemplate, "Tag dot image must be non-template to preserve color")
            assert(dot1.size == NSSize(width: 10, height: 10))
            assert(dot1 === dot2, "Tag dot image should be cached and reused")
        }
    }

    private static func testFinderTagReadWriteRoundTrip() {
        let fm = FileManager.default
        let tempDir = makeTempDir("finder-tags")
        defer { try? fm.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("sample.txt")
        assert(fm.createFile(atPath: fileURL.path, contents: Data("hello".utf8)))

        assert(FileInspectorService.readTags(for: fileURL).isEmpty)

        try! FileInspectorService.writeTags(["红色", "项目"], for: fileURL)
        assert(FileInspectorService.readTags(for: fileURL) == ["红色", "项目"])

        let updated = FileInspectorService.updatingTags(
            FileInspectorService.readTags(for: fileURL),
            tagName: "蓝色",
            enabled: true
        )
        try! FileInspectorService.writeTags(updated, for: fileURL)
        assert(FileInspectorService.readTags(for: fileURL) == ["红色", "项目", "蓝色"])

        let removed = FileInspectorService.updatingTags(
            FileInspectorService.readTags(for: fileURL),
            tagName: "红色",
            enabled: false
        )
        try! FileInspectorService.writeTags(removed, for: fileURL)
        assert(FileInspectorService.readTags(for: fileURL) == ["项目", "蓝色"])

        try! FileInspectorService.writeTags([], for: fileURL)
        assert(FileInspectorService.readTags(for: fileURL).isEmpty)
    }

    @MainActor
    private static func testFinderTagThrowingReadAndSerialization() {
        let missing = URL(fileURLWithPath: "/tmp/filemanage-missing-tag-\(UUID().uuidString).txt")
        var didThrow = false
        do {
            _ = try FileInspectorService.readTagsThrowing(for: missing)
        } catch {
            didThrow = true
        }
        assert(didThrow, "readTagsThrowing must throw for missing file")

        // 连续快速调用 setFinderTag（串行队列）不应丢失先写入的标签
        let fm = FileManager.default
        let tempDir = makeTempDir("finder-tags-serial")
        defer { try? fm.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("serial.txt")
        assert(fm.createFile(atPath: fileURL.path, contents: Data("x".utf8)))

        let browser = BrowserModel()
        let actions = FileActions(browser: browser, preview: PreviewManager())
        var errors: [String] = []
        actions.presentError = { errors.append($0) }

        actions.setFinderTag("红色", enabled: true, for: [fileURL], in: browser)
        actions.setFinderTag("蓝色", enabled: true, for: [fileURL], in: browser)
        actions.setFinderTag("红色", enabled: false, for: [fileURL], in: browser)
        actions.setFinderTag("绿色", enabled: true, for: [missing], in: browser)

        let deadline = Date().addingTimeInterval(5.0)
        while (FileInspectorService.readTags(for: fileURL) != ["蓝色"] || errors.isEmpty) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        assert(FileInspectorService.readTags(for: fileURL) == ["蓝色"],
               "Serialized tag writes must end with [\"蓝色\"], got \(FileInspectorService.readTags(for: fileURL))")
        assert(errors.count == 1, "Missing file tag write must report error via presentError")
    }

    // MARK: - New Folder With Selection Planning & Dangling Symlink Undo

    private static func testNewFolderWithSelectionPlanning() {
        let fm = FileManager.default
        let tempDir = makeTempDir("new-folder-plan")
        defer { try? fm.removeItem(at: tempDir) }

        let canonicalTemp = FileActions.canonicalItemURL(for: tempDir).path
        let rawTmpPath = canonicalTemp.hasPrefix("/private/tmp/")
            ? String(canonicalTemp.dropFirst("/private".count))
            : canonicalTemp

        // 1. 同目录多选
        let sameDirPlan = FileActions.planNewFolderWithSelection(
            targets: [
                URL(fileURLWithPath: "\(rawTmpPath)/a.txt"),
                URL(fileURLWithPath: "\(canonicalTemp)/b.txt")
            ],
            anchorURL: URL(fileURLWithPath: "\(rawTmpPath)/a.txt")
        )!
        assert(sameDirPlan.destinationParent.path == canonicalTemp)
        assert(sameDirPlan.itemsToMove.map(\.path) == ["\(canonicalTemp)/a.txt", "\(canonicalTemp)/b.txt"])

        // 2. 跨目录多选求最深公共祖先（含 /tmp vs /private/tmp 混合路径）
        let crossDirPlan = FileActions.planNewFolderWithSelection(
            targets: [
                URL(fileURLWithPath: "\(rawTmpPath)/dirA/1.txt"),
                URL(fileURLWithPath: "\(canonicalTemp)/dirB/sub/2.txt")
            ],
            anchorURL: URL(fileURLWithPath: "\(rawTmpPath)/dirA/1.txt")
        )!
        assert(crossDirPlan.destinationParent.path == canonicalTemp)
        assert(crossDirPlan.itemsToMove.map(\.path) == [
            "\(canonicalTemp)/dirA/1.txt",
            "\(canonicalTemp)/dirB/sub/2.txt"
        ])

        // 3. /var 与 /private/var 路径统一去重（Foundation resolvingSymlinksInPath 统一为 /var）
        let varPlan = FileActions.planNewFolderWithSelection(
            targets: [
                URL(fileURLWithPath: "/var/filemanage-var-test/a.txt"),
                URL(fileURLWithPath: "/private/var/filemanage-var-test/a.txt"),
                URL(fileURLWithPath: "/private/var/filemanage-var-test/b.txt")
            ],
            anchorURL: URL(fileURLWithPath: "/var/filemanage-var-test/a.txt")
        )!
        assert(varPlan.destinationParent.path == "/var/filemanage-var-test",
               "Expected unified /var/filemanage-var-test, got \(varPlan.destinationParent.path)")
        assert(varPlan.itemsToMove.map(\.path) == [
            "/var/filemanage-var-test/a.txt",
            "/var/filemanage-var-test/b.txt"
        ])

        // 4. 同时选中父目录与后代项（含乱序）：自动剔除后代项
        let nestedPlan = FileActions.planNewFolderWithSelection(
            targets: [
                URL(fileURLWithPath: "\(canonicalTemp)/parent/child/file.txt"),
                URL(fileURLWithPath: "\(canonicalTemp)/parent"),
                URL(fileURLWithPath: "\(canonicalTemp)/parent/direct.txt"),
                URL(fileURLWithPath: "\(canonicalTemp)/sibling.txt")
            ],
            anchorURL: URL(fileURLWithPath: "\(canonicalTemp)/parent/child/file.txt")
        )!
        assert(nestedPlan.destinationParent.path == canonicalTemp)
        assert(nestedPlan.itemsToMove.map(\.path) == [
            "\(canonicalTemp)/parent",
            "\(canonicalTemp)/sibling.txt"
        ])

        // 5. 相似前缀兄弟目录不能误判为祖先/后代
        let prefixPlan = FileActions.planNewFolderWithSelection(
            targets: [
                URL(fileURLWithPath: "\(canonicalTemp)/foo"),
                URL(fileURLWithPath: "\(canonicalTemp)/foobar")
            ],
            anchorURL: URL(fileURLWithPath: "\(canonicalTemp)/foo")
        )!
        assert(prefixPlan.itemsToMove.map(\.path) == [
            "\(canonicalTemp)/foo",
            "\(canonicalTemp)/foobar"
        ])

        // 6. 指向根目录或父目录的符号链接不能导致目标目录逃逸到 /
        let workDir = tempDir.appendingPathComponent("sym-work", isDirectory: true)
        try! fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        let rootSymlink = workDir.appendingPathComponent("link-to-root")
        try! fm.createSymbolicLink(atPath: rootSymlink.path, withDestinationPath: "/")
        let symlinkPlan = FileActions.planNewFolderWithSelection(
            targets: [rootSymlink],
            anchorURL: rootSymlink
        )!
        assert(symlinkPlan.destinationParent.path == FileActions.canonicalItemURL(for: workDir).path,
               "Symlink to / must not make destinationParent escape, got \(symlinkPlan.destinationParent.path)")
        assert(symlinkPlan.itemsToMove.map(\.path) == [FileActions.canonicalItemURL(for: rootSymlink).path])

        // 7. 去重、过滤非 file URL、排除根目录
        let filteredPlan = FileActions.planNewFolderWithSelection(
            targets: [
                URL(string: "https://example.com/file.txt")!,
                URL(fileURLWithPath: "/"),
                URL(fileURLWithPath: "\(rawTmpPath)/a.txt"),
                URL(fileURLWithPath: "\(canonicalTemp)/sub/../a.txt"),
                URL(fileURLWithPath: "\(rawTmpPath)/b.txt")
            ],
            anchorURL: URL(fileURLWithPath: "\(rawTmpPath)/a.txt")
        )!
        assert(filteredPlan.destinationParent.path == canonicalTemp)
        assert(filteredPlan.itemsToMove.map(\.path) == ["\(canonicalTemp)/a.txt", "\(canonicalTemp)/b.txt"])

        // 8. 空或仅含非 file URL 返回 nil
        assert(FileActions.planNewFolderWithSelection(targets: [], anchorURL: URL(fileURLWithPath: "/tmp")) == nil)
        assert(FileActions.planNewFolderWithSelection(
            targets: [URL(string: "https://example.com/a.png")!],
            anchorURL: URL(fileURLWithPath: "/tmp")
        ) == nil)
    }

    @MainActor
    private static func testSymlinkExistenceAndUndoDanglingSymlink() {
        let fm = FileManager.default
        let tempDir = makeTempDir("dangling-symlink")
        defer { try? fm.removeItem(at: tempDir) }

        let dangling = tempDir.appendingPathComponent("broken-link")
        try! fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "does-not-exist-relative.txt")
        assert(!fm.fileExists(atPath: dangling.path), "Precondition: fileExists returns false for dangling symlink")
        assert(FileActions.itemExistsWithoutFollowingSymlink(at: dangling),
               "itemExistsWithoutFollowingSymlink must detect dangling symlink via lstat")

        // 验证用悬空相对符号链接新建文件夹并撤销时，符号链接回到原位且空文件夹被移除
        let browser = BrowserModel()
        let undoHistory = UndoHistory()
        let actions = FileActions(browserProvider: { browser }, preview: PreviewManager(), undoHistory: undoHistory)
        let entry = FileEntry(url: dangling, name: dangling.lastPathComponent, isDirectory: false, isPackage: false, isHidden: false)

        var createdFolderURL: URL?
        actions.createFolderWithSelection([entry], anchorEntry: entry, in: browser) { folder in
            createdFolderURL = folder.url
        }

        let createDeadline = Date().addingTimeInterval(5.0)
        while createdFolderURL == nil && Date() < createDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        guard let folderURL = createdFolderURL else {
            assertionFailure("createFolderWithSelection should create folder for dangling symlink")
            return
        }
        let movedLink = folderURL.appendingPathComponent(dangling.lastPathComponent)
        assert(FileActions.itemExistsWithoutFollowingSymlink(at: movedLink), "Dangling symlink should be moved into new folder")
        assert(!FileActions.itemExistsWithoutFollowingSymlink(at: dangling))

        undoHistory.undo()
        let undoDeadline = Date().addingTimeInterval(5.0)
        while FileActions.itemExistsWithoutFollowingSymlink(at: folderURL) && Date() < undoDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        assert(FileActions.itemExistsWithoutFollowingSymlink(at: dangling),
               "Undo must restore dangling symlink back to its original path")
        assert(!FileActions.itemExistsWithoutFollowingSymlink(at: folderURL),
               "Empty created folder must be removed after undo")
    }

    // MARK: - ThumbnailProvider invalidation

    @MainActor
    private static func testThumbnailProviderInvalidationAliases() {
        let dummy = NSImage(size: NSSize(width: 8, height: 8))
        let name = "thumb-alias-\(UUID().uuidString).png"
        let tmpURL = URL(fileURLWithPath: "/tmp/\(name)")
        let privateTmpURL = URL(fileURLWithPath: "/private/tmp/\(name)")

        for size: CGFloat in [64, 128, 1024] {
            ThumbnailProvider.storeForTesting(dummy, for: tmpURL, size: size)
            assert(ThumbnailProvider.cachedImage(for: privateTmpURL, size: size) === dummy,
                   "Cache key must unify /tmp and /private/tmp")
        }
        ThumbnailProvider.invalidate(urls: [privateTmpURL])
        for size: CGFloat in [64, 128, 1024] {
            assert(ThumbnailProvider.cachedImage(for: tmpURL, size: size) == nil,
                   "Invalidating /private/tmp must clear /tmp cache for tier \(size)")
            assert(ThumbnailProvider.cachedImage(for: privateTmpURL, size: size) == nil)
        }
    }

    // MARK: - Quick Actions Type Detection

    private static func makeEntry(_ name: String, isDir: Bool = false, isPackage: Bool = false, contentType: UTType? = nil) -> FileEntry {
        FileEntry(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            name: name,
            isDirectory: isDir,
            isPackage: isPackage,
            isHidden: false,
            contentType: contentType
        )
    }

    private static func testQuickActionTypeDetection() {
        let png = makeEntry("photo.png", contentType: .png)
        let jpeg = makeEntry("photo.jpg", contentType: .jpeg)
        let heic = makeEntry("photo.heic", contentType: .heic)
        let pngNoType = makeEntry("fallback.png", contentType: nil)
        let svg = makeEntry("vector.svg", contentType: .svg)
        let icns = makeEntry("app.icns", contentType: .icns)
        let pdf = makeEntry("doc.pdf", contentType: .pdf)
        let psdExplicit = makeEntry("layers.psd", contentType: UTType("com.adobe.photoshop-image"))
        let psdNoType = makeEntry("layers-fallback.psd", contentType: nil)
        let rawExplicit = makeEntry("shot.dng", contentType: .rawImage)
        let rawNoType = makeEntry("shot.cr2", contentType: nil)
        let txt = makeEntry("note.txt", contentType: .plainText)
        let folder = makeEntry("folder", isDir: true, contentType: .folder)
        let package = makeEntry("bundle.photoslibrary", isDir: true, isPackage: true)
        let remoteImage = FileEntry(
            url: URL(string: "https://example.com/photo.png")!,
            name: "photo.png",
            isDirectory: false,
            isPackage: false,
            isHidden: false,
            contentType: .png
        )

        assert(QuickActionService.availableCategories(for: [png]) == [.image])
        assert(QuickActionService.availableCategories(for: [png, jpeg, heic, pngNoType]) == [.image])
        assert(QuickActionService.availableCategories(for: [svg]).isEmpty)
        assert(QuickActionService.availableCategories(for: [icns]).isEmpty)
        assert(QuickActionService.availableCategories(for: [pdf]).isEmpty)
        assert(!QuickActionService.isSupportedRasterImage(psdExplicit), "PSD must be excluded")
        assert(!QuickActionService.isSupportedRasterImage(psdNoType), "PSD (extension fallback) must be excluded")
        assert(!QuickActionService.isSupportedRasterImage(rawExplicit), "RAW must be excluded")
        assert(!QuickActionService.isSupportedRasterImage(rawNoType), "RAW (extension fallback) must be excluded")
        assert(QuickActionService.availableCategories(for: [folder]).isEmpty)
        assert(QuickActionService.availableCategories(for: [package]).isEmpty)
        assert(QuickActionService.availableCategories(for: [remoteImage]).isEmpty)
        assert(QuickActionService.availableCategories(for: [png, txt]).isEmpty, "Mixed selection must return []")
        assert(QuickActionService.availableCategories(for: [png, folder]).isEmpty, "Mixed selection must return []")
        assert(QuickActionService.availableCategories(for: []).isEmpty)

        let supportedIDs = QuickActionService.supportedDestinationTypeIdentifiers()
        assert(ImageExportFormat.supportedFormats.contains(.png))
        assert(ImageExportFormat.supportedFormats.contains(.jpeg))
        assert(ImageExportFormat.supportedFormats.allSatisfy { supportedIDs.contains($0.utType.identifier) })
    }

    // MARK: - Quick Actions Real Image Processing

    private static func testQuickActionImageProcessingRoundTrip() {
        let fm = FileManager.default
        let tempDir = makeTempDir("quick-actions")
        defer { try? fm.removeItem(at: tempDir) }

        // 1. 旋转 90° CW / CCW：80×40 PNG 左上角为纯红，CW 后变 40×80 且红色移至右上角
        let rotateURL = tempDir.appendingPathComponent("rect.png")
        let rectImage = makeSolidQuadrantImage(width: 80, height: 40)
        writeImage(rectImage, to: rotateURL, type: .png, properties: nil)

        try! QuickActionService.rotateImage(at: rotateURL, clockwise: true)
        let cwProps = imageProperties(at: rotateURL)
        assert((cwProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 40)
        assert((cwProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 80)
        assert(pixelRGBA(at: rotateURL, x: 35, y: 5).r > 200, "Top-left red pixel should move to top-right after CW rotation")
        assert(pixelRGBA(at: rotateURL, x: 5, y: 5).b > 200, "Bottom-left blue pixel should move to top-left after CW rotation")

        try! QuickActionService.rotateImage(at: rotateURL, clockwise: false)
        let ccwProps = imageProperties(at: rotateURL)
        assert((ccwProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 80)
        assert((ccwProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 40)
        assert(pixelRGBA(at: rotateURL, x: 5, y: 5).r > 200, "CCW rotation should return red pixel to top-left")

        // 2. 带透明通道 PNG 转 JPEG：白底合成而非变黑，且不覆盖原图
        let alphaURL = tempDir.appendingPathComponent("transparent.png")
        writeImage(makeTransparentBorderImage(width: 32, height: 32), to: alphaURL, type: .png, properties: nil)
        let convertedURL = try! QuickActionService.convertImage(at: alphaURL, to: .jpeg)
        assert(convertedURL.pathExtension.lowercased() == "jpg")
        assert(fm.fileExists(atPath: alphaURL.path), "Original PNG must remain intact")
        assert(fm.fileExists(atPath: convertedURL.path), "Converted JPEG must exist")
        let jpegProps = imageProperties(at: convertedURL)
        assert((jpegProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 32)
        assert((jpegProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 32)
        let corner = pixelRGBA(at: convertedURL, x: 1, y: 1)
        let center = pixelRGBA(at: convertedURL, x: 16, y: 16)
        assert(corner.r > 240 && corner.g > 240 && corner.b > 240,
               "Transparent corner should be composited onto white background, got \(corner)")
        assert(center.r > 200 && center.g < 60 && center.b < 60,
               "Opaque red center should stay red, got \(center)")

        // 3. 多帧动图保护：旋转与清除元数据都应拒绝动图
        let gifURL = tempDir.appendingPathComponent("anim.gif")
        writeTwoFrameGIF(to: gifURL)
        var rotateRejected = false
        do {
            try QuickActionService.rotateImage(at: gifURL, clockwise: true)
        } catch QuickActionError.animatedImageUnsupported {
            rotateRejected = true
        } catch {
            assertionFailure("Unexpected error for animated GIF rotate: \(error)")
        }
        assert(rotateRejected, "Animated GIF rotate must throw animatedImageUnsupported")

        var stripRejected = false
        do {
            try QuickActionService.stripMetadata(at: gifURL)
        } catch QuickActionError.animatedImageUnsupported {
            stripRejected = true
        } catch {
            assertionFailure("Unexpected error for animated GIF strip: \(error)")
        }
        assert(stripRejected, "Animated GIF stripMetadata must throw animatedImageUnsupported")
    }

    private static func testStripMetadataAcrossFormatsAndDisplayP3() {
        let fm = FileManager.default
        let tempDir = makeTempDir("strip-formats")
        defer { try? fm.removeItem(at: tempDir) }

        let supportedIDs = QuickActionService.supportedDestinationTypeIdentifiers()
        let richMeta: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 37.7749,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.4194,
                kCGImagePropertyGPSLongitudeRef: "W"
            ] as [CFString: Any],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:12:24 10:00:00",
                kCGImagePropertyExifUserComment: "secret-note"
            ] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "AcmeCam",
                kCGImagePropertyTIFFModel: "X1"
            ] as [CFString: Any]
        ]

        // PNG (Display P3), JPEG, TIFF, and HEIC (if supported on host)
        let cases: [(name: String, type: UTType, useDisplayP3: Bool)] = [
            ("sample-p3.png", .png, true),
            ("sample.jpg", .jpeg, false),
            ("sample.tiff", .tiff, false),
            ("sample.heic", .heic, true)
        ]

        for item in cases where supportedIDs.contains(item.type.identifier) {
            let url = tempDir.appendingPathComponent(item.name)
            let space = item.useDisplayP3
                ? CGColorSpace(name: CGColorSpace.displayP3)!
                : CGColorSpace(name: CGColorSpace.sRGB)!
            let img = makeUniformImage(width: 48, height: 24, r: 0.3, g: 0.7, b: 0.4, a: 1.0, colorSpace: space)
            writeImage(img, to: url, type: item.type, properties: richMeta)

            let before = imageProperties(at: url)
            assert(before[kCGImagePropertyGPSDictionary] != nil || before[kCGImagePropertyExifDictionary] != nil || before[kCGImagePropertyTIFFDictionary] != nil,
                   "Precondition: \(item.name) should carry metadata before stripping")

            try! QuickActionService.stripMetadata(at: url)
            let after = imageProperties(at: url)
            assert((after[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 48, "\(item.name) width changed")
            assert((after[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 24, "\(item.name) height changed")
            assert(after[kCGImagePropertyGPSDictionary] == nil, "\(item.name) GPS must be stripped")
            if let exif = after[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                assert(exif[kCGImagePropertyExifDateTimeOriginal] == nil, "\(item.name) EXIF DateTimeOriginal must be stripped")
                assert(exif[kCGImagePropertyExifUserComment] == nil, "\(item.name) EXIF UserComment must be stripped")
            }
            if let tiff = after[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                assert(tiff[kCGImagePropertyTIFFMake] == nil, "\(item.name) TIFF Make must be stripped")
                assert(tiff[kCGImagePropertyTIFFModel] == nil, "\(item.name) TIFF Model must be stripped")
            }

            if item.type == .png && item.useDisplayP3 {
                let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
                let strippedImage = CGImageSourceCreateImageAtIndex(source, 0, nil)!
                let spaceName = strippedImage.colorSpace?.name as String? ?? ""
                assert(spaceName == (CGColorSpace.displayP3 as String)
                       || (after[kCGImagePropertyProfileName] as? String)?.contains("P3") == true,
                       "Display P3 PNG must retain P3 color profile after stripMetadata, got space=\(spaceName), profile=\(String(describing: after[kCGImagePropertyProfileName]))")
            }
        }
    }

    private static func testAllExifOrientationsRotateAndStrip() {
        let fm = FileManager.default
        let tempDir = makeTempDir("exif-orientations")
        defer { try? fm.removeItem(at: tempDir) }

        // 非对称四象限标准正向图（40×20）：左上红、右上绿、左下蓝、右下黄
        let upright = makeSolidQuadrantImage(width: 40, height: 20)

        for orientation in Int32(1)...Int32(8) {
            let raw = encodeRawForExifOrientation(upright, orientation: orientation)

            // 1) stripMetadata：应恢复 40×20 正向图（orientation=1），且四象限像素位置完全准确
            let stripURL = tempDir.appendingPathComponent("strip-\(orientation).jpg")
            writeImage(raw, to: stripURL, type: .jpeg, properties: [
                kCGImagePropertyOrientation: orientation,
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 31.2304,
                    kCGImagePropertyGPSLatitudeRef: "N"
                ] as [CFString: Any]
            ])
            try! QuickActionService.stripMetadata(at: stripURL)
            let stripProps = imageProperties(at: stripURL)
            assert((stripProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 40, "orientation \(orientation) strip width")
            assert((stripProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 20, "orientation \(orientation) strip height")
            assert(((stripProps[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) == 1)
            assert(stripProps[kCGImagePropertyGPSDictionary] == nil)
            assertQuadrant(at: stripURL, x: 5, y: 5, expected: .red, label: "strip o=\(orientation) TL")
            assertQuadrant(at: stripURL, x: 35, y: 5, expected: .green, label: "strip o=\(orientation) TR")
            assertQuadrant(at: stripURL, x: 5, y: 15, expected: .blue, label: "strip o=\(orientation) BL")
            assertQuadrant(at: stripURL, x: 35, y: 15, expected: .yellow, label: "strip o=\(orientation) BR")

            // 2) rotateImage(clockwise: true)：应变为 20×40（orientation=1），左上蓝、右上红、左下黄、右下绿
            let rotateURL = tempDir.appendingPathComponent("rotate-\(orientation).jpg")
            writeImage(raw, to: rotateURL, type: .jpeg, properties: [
                kCGImagePropertyOrientation: orientation
            ])
            try! QuickActionService.rotateImage(at: rotateURL, clockwise: true)
            let rotateProps = imageProperties(at: rotateURL)
            assert((rotateProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 20, "orientation \(orientation) rotate width")
            assert((rotateProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 40, "orientation \(orientation) rotate height")
            assert(((rotateProps[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) == 1)
            assertQuadrant(at: rotateURL, x: 5, y: 5, expected: .blue, label: "rotateCW o=\(orientation) TL")
            assertQuadrant(at: rotateURL, x: 15, y: 5, expected: .red, label: "rotateCW o=\(orientation) TR")
            assertQuadrant(at: rotateURL, x: 5, y: 35, expected: .yellow, label: "rotateCW o=\(orientation) BL")
            assertQuadrant(at: rotateURL, x: 15, y: 35, expected: .green, label: "rotateCW o=\(orientation) BR")
        }
    }

    private static func testSymlinkImageRejected() {
        let fm = FileManager.default
        let tempDir = makeTempDir("symlink-image")
        defer { try? fm.removeItem(at: tempDir) }

        let targetURL = tempDir.appendingPathComponent("real.png")
        writeImage(makeSolidQuadrantImage(width: 24, height: 12), to: targetURL, type: .png, properties: nil)
        let linkURL = tempDir.appendingPathComponent("link.png")
        try! fm.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)
        let danglingURL = tempDir.appendingPathComponent("dangling.png")
        try! fm.createSymbolicLink(atPath: danglingURL.path, withDestinationPath: "missing.png")

        for candidate in [linkURL, danglingURL] {
            var rotateThrew = false
            do {
                try QuickActionService.rotateImage(at: candidate, clockwise: true)
            } catch QuickActionError.symbolicLinkUnsupported {
                rotateThrew = true
            } catch {
                assertionFailure("Expected symbolicLinkUnsupported for rotate on \(candidate.lastPathComponent), got \(error)")
            }
            assert(rotateThrew)

            var stripThrew = false
            do {
                try QuickActionService.stripMetadata(at: candidate)
            } catch QuickActionError.symbolicLinkUnsupported {
                stripThrew = true
            } catch {
                assertionFailure("Expected symbolicLinkUnsupported for strip on \(candidate.lastPathComponent), got \(error)")
            }
            assert(stripThrew)
        }

        // 原图未受影响
        let realProps = imageProperties(at: targetURL)
        assert((realProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 24)
        assert((realProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 12)
    }

    // MARK: - Helpers

    private enum QuadrantColor {
        case red, green, blue, yellow
    }

    private static func assertQuadrant(at url: URL, x: Int, y: Int, expected: QuadrantColor, label: String) {
        let p = pixelRGBA(at: url, x: x, y: y)
        let ok: Bool
        switch expected {
        case .red: ok = p.r > 180 && p.g < 80 && p.b < 80
        case .green: ok = p.g > 180 && p.r < 80 && p.b < 80
        case .blue: ok = p.b > 180 && p.r < 80 && p.g < 80
        case .yellow: ok = p.r > 180 && p.g > 180 && p.b < 80
        }
        assert(ok, "\(label): expected \(expected), got rgba(\(p.r),\(p.g),\(p.b),\(p.a))")
    }

    /// 将正向图按 EXIF orientation 的逆变换渲染为原始存储像素。
    private static func encodeRawForExifOrientation(_ upright: CGImage, orientation: Int32) -> CGImage {
        let w = CGFloat(upright.width)
        let h = CGFloat(upright.height)
        let (rawSize, transform): (CGSize, CGAffineTransform) = {
            switch orientation {
            case 1: return (CGSize(width: w, height: h), .identity)
            case 2: return (CGSize(width: w, height: h), CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0))
            case 3: return (CGSize(width: w, height: h), CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h))
            case 4: return (CGSize(width: w, height: h), CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h))
            case 5: return (CGSize(width: h, height: w), CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w))
            case 6: return (CGSize(width: h, height: w), CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0))
            case 7: return (CGSize(width: h, height: w), CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0))
            case 8: return (CGSize(width: h, height: w), CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w))
            default: return (CGSize(width: w, height: h), .identity)
            }
        }()
        let ctx = CGContext(
            data: nil,
            width: Int(rawSize.width),
            height: Int(rawSize.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.concatenate(transform)
        ctx.draw(upright, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    private static func makeTempDir(_ prefix: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("filemanage-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 顶部左半为红、顶部右半为绿、底部左半为蓝、底部右半为黄。
    private static func makeSolidQuadrantImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let hw = CGFloat(width) / 2
        let hh = CGFloat(height) / 2
        // CoreGraphics 原点在左下角
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: hw, height: hh))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: hw, y: 0, width: hw, height: hh))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: hh, width: hw, height: hh))
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: hw, y: hh, width: hw, height: hh))
        return ctx.makeImage()!
    }

    private static func makeUniformImage(
        width: Int,
        height: Int,
        r: CGFloat,
        g: CGFloat,
        b: CGFloat,
        a: CGFloat,
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    ) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [r, g, b, a])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private static func makeTransparentBorderImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        return ctx.makeImage()!
    }

    private static func writeImage(_ image: CGImage, to url: URL, type: UTType, properties: [CFString: Any]?) {
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, properties as CFDictionary?)
        assert(CGImageDestinationFinalize(destination))
    }

    private static func writeTwoFrameGIF(to url: URL) {
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil)!
        let frame1 = makeUniformImage(width: 16, height: 16, r: 1, g: 0, b: 0, a: 1)
        let frame2 = makeUniformImage(width: 16, height: 16, r: 0, g: 0, b: 1, a: 1)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
        CGImageDestinationAddImage(destination, frame1, frameProps)
        CGImageDestinationAddImage(destination, frame2, frameProps)
        assert(CGImageDestinationFinalize(destination))
    }

    private static func imageProperties(at url: URL) -> [CFString: Any] {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        return (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
    }

    /// 按左上角为 (0, 0) 读取像素 RGBA（与显示器上视觉方向一致）。
    private static func pixelRGBA(at url: URL, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        let width = image.width
        let height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let offset = (y * width + x) * 4
        return (buffer[offset], buffer[offset + 1], buffer[offset + 2], buffer[offset + 3])
    }
}
