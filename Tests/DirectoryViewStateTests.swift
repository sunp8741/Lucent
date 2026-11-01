import Foundation

@main
struct DirectoryViewStateTests {
    @MainActor
    static func main() {
        let suite = "dev.sunpeng.FileManage.ViewStateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let folder = URL(fileURLWithPath: "/tmp/demo", isDirectory: true)

        // 默认值
        let initial = settings.viewState(for: folder)
        assert(initial.viewMode == .list, "新目录默认应为列表视图")
        assert(initial.sortKey == .name, "新目录默认按名称排序")
        assert(initial.sortAscending, "新目录默认升序")

        // 写入
        settings.updateViewState(for: folder) { state in
            state.viewMode = .icons
            state.sortKey = .size
            state.sortAscending = false
        }

        // 路径尾斜杠不影响 key
        let sameFolder = URL(fileURLWithPath: "/tmp/demo/", isDirectory: true)
        let updated = settings.viewState(for: sameFolder)
        assert(updated.viewMode == .icons, "视图模式应被记住")
        assert(updated.sortKey == .size, "排序键应被记住")
        assert(!updated.sortAscending, "排序方向应被记住")

        // 持久化
        let reloaded = AppSettings(defaults: defaults)
        assert(reloaded.viewState(for: folder).viewMode == .icons, "重启后应保持视图模式")

        // 上限淘汰：写入 520 条后总数必须收敛到 500，且最后写入的一定保留
        for index in 0..<520 {
            let url = URL(fileURLWithPath: "/tmp/bulk-\(index)", isDirectory: true)
            reloaded.updateViewState(for: url) { $0.viewMode = .gallery }
        }
        let newest = reloaded.viewState(for: URL(fileURLWithPath: "/tmp/bulk-519", isDirectory: true))
        assert(newest.viewMode == .gallery, "最新写入必须保留")

        guard let data = defaults.data(forKey: "settings.directoryViewStates"),
              let stored = try? JSONDecoder().decode([String: DirectoryViewState].self, from: data)
        else {
            fatalError("无法读取持久化状态")
        }
        assert(stored.count == 500, "状态数量应收敛到 500，实际 \(stored.count)")

        print("DirectoryViewStateTests passed")
    }
}
