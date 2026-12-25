import AppKit
import Foundation

@main
enum ContextMenuSharingTests {
    @MainActor
    static func main() async {
        testDefaultsCompletenessAndOrder()
        testMergedWithDefaultsUpgradeAndEdgeCases()
        testAppSettingsUpgradeAndFallbacks()
        testShareableFileURLs()
        testClampedAnchorRect()
        testSharingServiceValidationAndCanAirDrop()
        await testSharingServiceRetentionAndDelegateCallbacks()
        print("ContextMenuSharingTests passed")
    }

    private static func makeDummyService(_ title: String) -> NSSharingService {
        NSSharingService(title: title, image: NSImage(), alternateImage: nil, handler: {})
    }

    private static func testDefaultsCompletenessAndOrder() {
        let defaults = ContextMenuEntry.defaults
        let defaultIDs = defaults.map(\.id)
        assert(defaultIDs.count == ContextMenuItemID.allCases.count,
               "defaults count must match ContextMenuItemID.allCases")
        assert(Set(defaultIDs) == Set(ContextMenuItemID.allCases),
               "defaults must correspond 1-to-1 with ContextMenuItemID.allCases")

        let unzipIndex = defaults.firstIndex { $0.id == .unzip }
        let shareIndex = defaults.firstIndex { $0.id == .share }
        let airDropIndex = defaults.firstIndex { $0.id == .airDrop }
        let firstDestructiveIndex = defaults.firstIndex { $0.id.isDestructive }

        assert(unzipIndex != nil && shareIndex != nil && airDropIndex != nil && firstDestructiveIndex != nil,
               "defaults must include unzip, share, airDrop, and destructive items")
        assert(shareIndex! == unzipIndex! + 1, "share should appear right after unzip")
        assert(airDropIndex! == shareIndex! + 1, "airDrop should appear right after share")
        assert(airDropIndex! < firstDestructiveIndex!, "share and airDrop must appear before destructive items")
        assert(defaults.allSatisfy(\.isEnabled), "all default entries should be enabled")
        assert(zip(defaults, defaults.dropFirst()).allSatisfy { $0.id.section.rawValue <= $1.id.section.rawValue },
               "defaults must be ordered by ContextMenuSection")
        assert(ContextMenuItemID.copyPath.symbolName == "link", "copyPath icon should not duplicate copy icon")
        assert(ContextMenuItemID.copy.title == "拷贝")
        assert(ContextMenuItemID.copy.symbolName == "doc.on.doc")
        assert(ContextMenuItemID.cut.title == "剪切")
        assert(ContextMenuItemID.cut.symbolName == "scissors")
        assert(ContextMenuItemID.newFolderWithSelection.title == "用所选项目新建文件夹")
        assert(ContextMenuItemID.newFolderWithSelection.symbolName == "folder.badge.plus")
        assert(ContextMenuItemID.finderTags.title == "标签")
        assert(ContextMenuItemID.finderTags.symbolName == "tag")
        assert(ContextMenuItemID.quickActions.title == "快捷操作")
        assert(ContextMenuItemID.quickActions.symbolName == "wand.and.stars")
        assert(ContextMenuItemID.share.title == "共享…")
        assert(ContextMenuItemID.share.symbolName == "square.and.arrow.up")
        assert(ContextMenuItemID.airDrop.title == "隔空投送")
        assert(ContextMenuItemID.airDrop.symbolName == "dot.radiowaves.left.and.right")
        assert(ContextMenuItemID.moveToTrash.isDestructive)
        assert(ContextMenuItemID.deleteImmediately.isDestructive)
        assert(!ContextMenuItemID.share.isDestructive)
        assert(!ContextMenuItemID.airDrop.isDestructive)
    }

    private static func testMergedWithDefaultsUpgradeAndEdgeCases() {
        // 空配置回退默认值
        assert(ContextMenuEntry.mergedWithDefaults([]) == ContextMenuEntry.defaults,
               "Empty decoded array should fall back to defaults")

        // 缺失 addToFavorites / share / airDrop，保留自定义顺序、禁用状态并去重
        let custom: [ContextMenuEntry] = [
            .init(id: .copyPath, isEnabled: false),
            .init(id: .open, isEnabled: true),
            .init(id: .copyPath, isEnabled: true), // 重复项应丢弃，保留首个（disabled）
            .init(id: .deleteImmediately, isEnabled: true),
            .init(id: .moveToTrash, isEnabled: true),
            .init(id: .rename, isEnabled: false)
        ]
        let merged = ContextMenuEntry.mergedWithDefaults(custom)
        assert(merged.map(\.id).count == ContextMenuEntry.defaults.count,
               "Merged result must contain every default item exactly once")
        assert(Set(merged.map(\.id)).count == merged.count,
               "Merged result must not contain duplicate IDs")
        assert(merged[0].id == .copyPath && !merged[0].isEnabled,
               "Should preserve original order and disabled state from first occurrence")
        assert(merged[1].id == .open && merged[1].isEnabled,
               "Should preserve original order")

        let firstDestructiveIndex = merged.firstIndex { $0.id.isDestructive }!
        assert(merged[firstDestructiveIndex].id == .deleteImmediately,
               "First destructive item order from user config should be preserved")

        let addFavIndex = merged.firstIndex { $0.id == .addToFavorites }!
        let openIndex = merged.firstIndex { $0.id == .open }!
        let renameIndex = merged.firstIndex { $0.id == .rename }!
        let copyIndex = merged.firstIndex { $0.id == .copy }!
        let quickActionsIndex = merged.firstIndex { $0.id == .quickActions }!
        let shareIndex = merged.firstIndex { $0.id == .share }!
        let airDropIndex = merged.firstIndex { $0.id == .airDrop }!
        assert(openIndex < addFavIndex, "Missing open-section item must be inserted after existing open items")
        assert(renameIndex < copyIndex, "Missing organize-section item must be inserted after last existing organize item")
        assert(quickActionsIndex < shareIndex && shareIndex < airDropIndex && airDropIndex < firstDestructiveIndex,
               "Missing actions-section items must be inserted in default relative order before destructive items")

        // 仅含破坏性项时：缺失的非破坏性项按默认顺序插入在首个破坏性项之前
        let onlyDestructive: [ContextMenuEntry] = [
            .init(id: .deleteImmediately, isEnabled: true),
            .init(id: .moveToTrash, isEnabled: true)
        ]
        let mergedOnlyDestructive = ContextMenuEntry.mergedWithDefaults(onlyDestructive)
        assert(mergedOnlyDestructive.count == ContextMenuEntry.defaults.count)
        assert(mergedOnlyDestructive.suffix(2).map(\.id) == [.deleteImmediately, .moveToTrash],
               "Existing destructive items should stay at the tail in their original order")
        let expectedNonDestructiveOrder = ContextMenuEntry.defaults
            .map(\.id)
            .filter { !$0.isDestructive }
        assert(mergedOnlyDestructive.dropLast(2).map(\.id) == expectedNonDestructiveOrder,
               "Missing non-destructive items should keep default order before destructive items")

        // 仅含单个破坏性项且缺失另一破坏性项时：非破坏性项插在该项之前，缺失的破坏性项追加末尾
        let singleDestructive: [ContextMenuEntry] = [
            .init(id: .open, isEnabled: true),
            .init(id: .moveToTrash, isEnabled: true)
        ]
        let mergedSingleDestructive = ContextMenuEntry.mergedWithDefaults(singleDestructive)
        assert(mergedSingleDestructive.count == ContextMenuEntry.defaults.count)
        assert(mergedSingleDestructive.last?.id == .deleteImmediately,
               "Missing destructive item must be appended at the end")
        let trashIndex = mergedSingleDestructive.firstIndex { $0.id == .moveToTrash }!
        let deleteIndex = mergedSingleDestructive.firstIndex { $0.id == .deleteImmediately }!
        assert(trashIndex == mergedSingleDestructive.count - 2 && deleteIndex == mergedSingleDestructive.count - 1)
        assert(mergedSingleDestructive.firstIndex { $0.id == .share }! < trashIndex)
        assert(mergedSingleDestructive.firstIndex { $0.id == .airDrop }! < trashIndex)

        // 无破坏性项时：缺失同组项插在最后同组项之后，其余分组按默认顺序补齐
        let noDestructive: [ContextMenuEntry] = [
            .init(id: .open, isEnabled: true),
            .init(id: .quickLook, isEnabled: false)
        ]
        let mergedNoDestructive = ContextMenuEntry.mergedWithDefaults(noDestructive)
        assert(mergedNoDestructive.prefix(2).map(\.id) == [.open, .quickLook],
               "Existing items should remain at the front when there is no destructive item")
        assert(mergedNoDestructive.count == ContextMenuEntry.defaults.count)
        let trailingShare = mergedNoDestructive.firstIndex { $0.id == .share }!
        let trailingAirDrop = mergedNoDestructive.firstIndex { $0.id == .airDrop }!
        let trailingTrash = mergedNoDestructive.firstIndex { $0.id == .moveToTrash }!
        let trailingDelete = mergedNoDestructive.firstIndex { $0.id == .deleteImmediately }!
        assert(trailingShare < trailingAirDrop && trailingAirDrop < trailingTrash && trailingTrash < trailingDelete,
               "Missing items should append in default order when no destructive item exists")
    }

    @MainActor
    private static func testAppSettingsUpgradeAndFallbacks() {
        let suite = "dev.sunpeng.FileManage.ContextMenuSharingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // 旧配置升级：补齐缺失项到破坏性项之前
        let legacy = ContextMenuEntry.defaults.filter {
            $0.id != .addToFavorites && $0.id != .share && $0.id != .airDrop
        }
        defaults.set(try! JSONEncoder().encode(legacy), forKey: "settings.contextMenuItems")
        let upgraded = AppSettings(defaults: defaults)
        let ids = upgraded.contextMenuItems.map(\.id)
        let firstDestructive = ids.firstIndex { $0.isDestructive }!
        assert(ids.firstIndex(of: .addToFavorites)! < ids.firstIndex(of: .share)!
               && ids.firstIndex(of: .share)! < ids.firstIndex(of: .airDrop)!
               && ids.firstIndex(of: .airDrop)! < firstDestructive,
               "Upgraded AppSettings must place missing non-destructive items before first destructive item")

        // 用户禁用 .share / .airDrop 并调整顺序后重载，应保持禁用状态与顺序
        var customized = upgraded.contextMenuItems
        customized.removeAll { $0.id == .share || $0.id == .airDrop }
        customized.insert(.init(id: .airDrop, isEnabled: false), at: 0)
        customized.insert(.init(id: .share, isEnabled: false), at: 1)
        upgraded.contextMenuItems = customized
        let reloaded = AppSettings(defaults: defaults)
        assert(reloaded.contextMenuItems[0] == .init(id: .airDrop, isEnabled: false),
               "Disabled airDrop and its custom order should persist")
        assert(reloaded.contextMenuItems[1] == .init(id: .share, isEnabled: false),
               "Disabled share and its custom order should persist")

        // 损坏 JSON 回退默认配置
        defaults.set(Data("{invalid-json".utf8), forKey: "settings.contextMenuItems")
        let fromCorrupt = AppSettings(defaults: defaults)
        assert(fromCorrupt.contextMenuItems == ContextMenuEntry.defaults,
               "Corrupted JSON should fall back to defaults")

        // 空数组 JSON [] 回退默认配置
        defaults.set(Data("[]".utf8), forKey: "settings.contextMenuItems")
        let fromEmpty = AppSettings(defaults: defaults)
        assert(fromEmpty.contextMenuItems == ContextMenuEntry.defaults,
               "Empty JSON array should fall back to defaults")
    }

    @MainActor
    private static func testShareableFileURLs() {
        let existingPaths: Set<String> = [
            "/tmp/alpha.txt",
            "/tmp/beta.txt",
            "/tmp/dir"
        ]
        let inputs: [URL] = [
            URL(string: "https://example.com/file.txt")!,
            URL(fileURLWithPath: "/tmp/missing.txt"),
            URL(fileURLWithPath: "/tmp/alpha.txt"),
            URL(fileURLWithPath: "/tmp/sub/../alpha.txt"), // 标准化后与 alpha.txt 相同
            URL(fileURLWithPath: "/tmp/beta.txt"),
            URL(fileURLWithPath: "/tmp/dir/")
        ]

        let result = FileSharingService.shareableFileURLs(from: inputs) { path in
            let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
            return existingPaths.contains(normalized)
        }
        assert(result.map { $0.standardizedFileURL.path } == [
            "/tmp/alpha.txt",
            "/tmp/beta.txt",
            "/tmp/dir"
        ], "Should filter non-file URLs, missing paths, and deduplicate by standardized path preserving order")
    }

    @MainActor
    private static func testClampedAnchorRect() {
        let bounds = NSRect(x: 10, y: 20, width: 200, height: 100)

        let inside = FileSharingService.clampedAnchorRect(for: NSPoint(x: 50, y: 60), in: bounds)
        assert(inside == NSRect(x: 50, y: 60, width: 1, height: 1))

        let belowMin = FileSharingService.clampedAnchorRect(for: NSPoint(x: -30, y: 0), in: bounds)
        assert(belowMin == NSRect(x: 10, y: 20, width: 1, height: 1))

        let aboveMax = FileSharingService.clampedAnchorRect(for: NSPoint(x: 500, y: 300), in: bounds)
        assert(aboveMax == NSRect(x: 209, y: 119, width: 1, height: 1))

        let emptyBounds = NSRect(x: 15, y: 25, width: 0, height: 0)
        let clampedEmpty = FileSharingService.clampedAnchorRect(for: NSPoint(x: 100, y: -5), in: emptyBounds)
        assert(clampedEmpty == NSRect(x: 15, y: 25, width: 1, height: 1))
    }

    @MainActor
    private static func testSharingServiceValidationAndCanAirDrop() {
        let sharing = FileSharingService()
        var errors: [String] = []
        sharing.presentError = { errors.append($0) }

        let missingURL = URL(fileURLWithPath: "/tmp/filemanage-does-not-exist-\(UUID().uuidString).txt")

        sharing.showSharePicker(for: [])
        sharing.showSharePicker(for: [missingURL])
        sharing.sendViaAirDrop([])
        sharing.sendViaAirDrop([missingURL])
        assert(errors.count == 4, "All empty/missing share and AirDrop calls must report error, got \(errors.count)")

        assert(!FileSharingService.canAirDrop([]), "canAirDrop([]) must be false")
        assert(!FileSharingService.canAirDrop([URL(string: "https://example.com/a.txt")!]),
               "canAirDrop with non-file URL must be false")
    }

    @MainActor
    private static func testSharingServiceRetentionAndDelegateCallbacks() async {
        // 1. 正常回调释放 + didFailToShareItems 区分取消与普通错误
        let sharing = FileSharingService(maxActiveServices: 2, serviceRetentionTimeout: 60)
        var errors: [String] = []
        sharing.presentError = { errors.append($0) }

        let dummyPicker = NSSharingServicePicker(items: [])
        let svc1 = makeDummyService("S1")
        let svc2 = makeDummyService("S2")
        let svc3 = makeDummyService("S3")

        sharing.sharingServicePicker(dummyPicker, didChoose: svc1)
        assert(sharing.activeServiceCount == 1, "Chosen service should be retained")
        sharing.sharingService(svc1, didShareItems: [])
        assert(sharing.activeServiceCount == 0, "didShareItems must release retained service")

        sharing.sharingServicePicker(dummyPicker, didChoose: svc1)
        let cancelError = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        sharing.sharingService(svc1, didFailToShareItems: [], error: cancelError)
        assert(sharing.activeServiceCount == 0, "didFailToShareItems(cancel) must release service")
        assert(errors.isEmpty, "NSUserCancelledError must be silently ignored")

        sharing.sharingServicePicker(dummyPicker, didChoose: svc1)
        let realError = NSError(domain: "dev.sunpeng.FileManage.Test", code: 42, userInfo: [
            NSLocalizedDescriptionKey: "测试失败"
        ])
        sharing.sharingService(svc1, didFailToShareItems: [], error: realError)
        assert(sharing.activeServiceCount == 0, "didFailToShareItems(error) must release service")
        assert(errors.count == 1 && errors[0].contains("测试失败"),
               "Non-cancel error must be forwarded via presentError")

        // 2. 有界淘汰：上限为 2，连续加入 3 个应淘汰最早的 svc1
        sharing.sharingServicePicker(dummyPicker, didChoose: svc1)
        sharing.sharingServicePicker(dummyPicker, didChoose: svc2)
        assert(sharing.activeServiceCount == 2)
        sharing.sharingServicePicker(dummyPicker, didChoose: svc3)
        assert(sharing.activeServiceCount == 2, "activeServices must stay bounded by maxActiveServices")
        // 释放 svc1 应无影响（已被淘汰），释放 svc2/svc3 后归零
        sharing.sharingService(svc1, didShareItems: [])
        assert(sharing.activeServiceCount == 2, "Evicted earliest service should already be removed")
        sharing.sharingService(svc2, didShareItems: [])
        sharing.sharingService(svc3, didShareItems: [])
        assert(sharing.activeServiceCount == 0)

        // 3. 超时兜底释放
        let timeoutSharing = FileSharingService(maxActiveServices: 2, serviceRetentionTimeout: 0.05)
        let timeoutSvc = makeDummyService("Timeout")
        timeoutSharing.sharingServicePicker(dummyPicker, didChoose: timeoutSvc)
        assert(timeoutSharing.activeServiceCount == 1)
        let deadline = Date().addingTimeInterval(1.0)
        while timeoutSharing.activeServiceCount > 0 && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        assert(timeoutSharing.activeServiceCount == 0, "Service must be released after retention timeout")
    }
}
