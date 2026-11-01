# 访达式视图模式与排序 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 FileManage 从"只有多列分栏"改造成访达式四视图浏览（图标 / 列表 / 分栏 / 画廊），默认列表，支持列头排序与文件夹就地展开。

**Architecture:** 保留 `BrowserModel` 作为唯一目录状态机，新增 `viewMode`、`sortDescriptor`、展开树三块状态；非分栏视图只渲染第一列，分栏视图渲染全部列。视图层新增列表/图标/画廊三个视图文件，右键菜单与拖放抽成四视图共用组件，缩略图独立成服务。

**Tech Stack:** Swift 5 / SwiftUI / AppKit / QuickLookThumbnailing，部署目标 macOS 26.0。

**Spec:** `docs/superpowers/specs/2026-11-01-view-modes-design.md`

## Global Constraints

- 部署目标 `MACOSX_DEPLOYMENT_TARGET = 26.0`，Swift 5.0。
- UI 文案一律简体中文。
- Xcode 工程使用 `PBXFileSystemSynchronizedRootGroup`，`FileManage/` 下新增 `.swift` 文件会自动进入 target，**不要手改 `project.pbxproj`**。
- 测试位于 `Tests/`，不在 Xcode target 内；每个测试文件是独立 `@main` 可执行文件，用 `assert` 断言，通过 `swiftc -parse-as-library` 编译。
- 每个测试文件必须自带 `defer` 清理临时目录。
- 不改动 `FileClipboard`、`UndoHistory`、`BatchRename`、`ArchiveExtractor` 的既有逻辑。
- `BrowserModel` 的 `@Observable` 属性变更必须发生在主线程（`@MainActor` 已保证）。
- 视图与排序记忆绑定 `BrowserModel.rootURL`；展开状态不持久化。
- 文件夹在一切排序中始终排在文件之前。
- 双栏时不提供 `.columns` 视图。

## Review Focus

以下五类输入/失败模式是使用者最容易撞上的，spec 没有逐条展开。每一类都在对应任务的测试里被钉住。

1. **空目录与无选中项**：四种视图都不能崩、不能卡在 loading。列表显示"文件夹为空"，画廊显示"未选择项目"。
2. **无权限 / 已被删除的目录**：`DirectoryLoader` 返回 `.failure`，四种视图都要显示错误与重试，而不是空白。
3. **非 ASCII 与超长名称**：排序用 `localizedStandardCompare` 而不是 `<`；名称在列表、图标、画廊里都中间截断，不撑破布局。
4. **快速连续切换视图或排序**：异步加载必须靠 `loadGeneration` 丢弃过期结果，不能出现旧目录条目覆盖新目录。
5. **展开节点在外部被删除**：FSEvents 刷新后不能留悬空的 loading 行，选中项若已消失必须从 selection 中移除。

---

### Task 1: 文件元数据读取

**Files:**
- Modify: `FileManage/Models/FileEntry.swift`
- Modify: `FileManage/Models/DirectoryLoader.swift:51-89`
- Test: `Tests/FileMetadataTests.swift`

**Interfaces:**
- Consumes: 无
- Produces: `FileEntry(url:name:isDirectory:isPackage:isHidden:fileSize:modificationDate:contentType:)`，其中后三个参数默认 `nil`；`fileSize` 对目录为 `nil`。

- [ ] **Step 1: 写失败测试**

创建 `Tests/FileMetadataTests.swift`：

```swift
import Foundation
import UniformTypeIdentifiers

@main
enum FileMetadataTests {
    static func main() async {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileMetadataTests-\(UUID().uuidString)", isDirectory: true)
        let sub = base.appendingPathComponent("sub", isDirectory: true)
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let text = base.appendingPathComponent("a.txt")
        try? "hello".write(to: text, atomically: true, encoding: .utf8)

        guard case .success(let entries) = await DirectoryLoader.shared.entries(for: base) else {
            fatalError("读取目录失败")
        }

        guard let file = entries.first(where: { $0.name == "a.txt" }) else {
            fatalError("缺少 a.txt")
        }
        assert(file.fileSize == 5, "文件大小应为 5，实际 \(String(describing: file.fileSize))")
        assert(file.modificationDate != nil, "文件应有修改日期")
        assert(file.contentType?.conforms(to: .plainText) == true, "txt 的 UTType 应兼容纯文本")

        guard let folder = entries.first(where: { $0.name == "sub" }) else {
            fatalError("缺少 sub")
        }
        assert(folder.fileSize == nil, "目录大小应为 nil")
        assert(folder.modificationDate != nil, "目录也应有修改日期")

        // 不存在的目录必须返回 failure，而不是空列表
        let missing = base.appendingPathComponent("missing-\(UUID())", isDirectory: true)
        if case .success = await DirectoryLoader.shared.entries(for: missing) {
            fatalError("不存在的目录应返回 failure")
        } else {
            print("  · 不存在的目录返回 failure ✓")
        }

        print("FileMetadataTests passed")
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:

```bash
cd /Users/sunpeng/Code/fileManage
swiftc -parse-as-library -o /tmp/file-metadata-tests \
  FileManage/Models/FileEntry.swift \
  FileManage/Models/DirectoryLoader.swift \
  Tests/FileMetadataTests.swift
```

Expected: 编译失败，`extra arguments at positions #6, #7, #8` 或 `value of type 'FileEntry' has no member 'fileSize'`。

- [ ] **Step 3: 给 FileEntry 加字段**

在 `FileEntry` 的 `isHidden` 之后加入（保持 `init` 由 memberwise 生成，默认值让现有调用无需改动）：

```swift
let fileSize: Int64?
let modificationDate: Date?
let contentType: UTType?
```

文件顶部 `import Foundation` 后加 `import UniformTypeIdentifiers`。

字段声明时给默认值 `= nil`，保证 `FileEntry(url:name:isDirectory:isPackage:isHidden:)` 仍然编译。

- [ ] **Step 4: DirectoryLoader 读取新 key**

把 `keys` 改为：

```swift
let keys: Set<URLResourceKey> = [
    .isDirectoryKey, .isPackageKey,
    .fileSizeKey, .contentModificationDateKey, .contentTypeKey
]
```

构造 `FileEntry` 时：

```swift
let isDirectory = values?.isDirectory ?? false
entries.append(
    FileEntry(
        url: fileURL,
        name: name,
        isDirectory: isDirectory,
        isPackage: values?.isPackage ?? false,
        isHidden: name.hasPrefix("."),
        fileSize: isDirectory ? nil : Int64(values?.fileSize ?? 0),
        modificationDate: values?.contentModificationDate,
        contentType: values?.contentType
    )
)
```

保留原有的排序代码不动。

- [ ] **Step 5: 运行测试确认通过**

Run: 同 Step 2 的编译命令，然后 `/tmp/file-metadata-tests`

Expected: `FileMetadataTests passed`

- [ ] **Step 6: 编译整个应用**

Run:

```bash
xcodebuild -project FileManage.xcodeproj -scheme FileManage \
  -configuration Debug -derivedDataPath build build
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 7: 提交**

```bash
git add FileManage/Models/FileEntry.swift FileManage/Models/DirectoryLoader.swift Tests/FileMetadataTests.swift
git commit -m "feat: read file size, modification date and content type"
```

---

### Task 2: 排序类型与排序函数

**Files:**
- Create: `FileManage/Models/ViewMode.swift`
- Create: `FileManage/Models/FileSorting.swift`
- Test: `Tests/ViewModeTests.swift`

**Interfaces:**
- Consumes: `FileEntry` 的 `fileSize` / `modificationDate` / `contentType`
- Produces:
  - `enum ViewMode: String, CaseIterable, Codable, Sendable { case icons, list, columns, gallery }`
  - `enum FileSortKey: String, CaseIterable, Codable, Sendable { case name, modificationDate, size, kind }`
  - `struct FileSortDescriptor: Codable, Equatable, Sendable { var key: FileSortKey; var ascending: Bool }`
  - `struct DirectoryViewState: Codable, Equatable, Sendable { var viewMode; var sortKey; var sortAscending; var lastUsed }`
  - `func sortFileEntries(_ entries: [FileEntry], by descriptor: FileSortDescriptor) -> [FileEntry]`

- [ ] **Step 1: 写失败测试**

创建 `Tests/ViewModeTests.swift`：

```swift
import Foundation
import UniformTypeIdentifiers

@main
enum ViewModeTests {
    static func main() {
        testSortByName()
        testSortByNameDescending()
        testSortByDate()
        testSortBySize()
        testSortByKind()
        testFoldersAlwaysFirst()
        testTieBreakIsStable()
        print("ViewModeTests passed")
    }

    static func entry(
        _ name: String,
        dir: Bool = false,
        size: Int64? = nil,
        date: Date? = nil,
        type: UTType? = nil
    ) -> FileEntry {
        FileEntry(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            name: name,
            isDirectory: dir,
            isPackage: false,
            isHidden: false,
            fileSize: dir ? nil : size,
            modificationDate: date,
            contentType: dir ? .folder : type
        )
    }

    static func testSortByName() {
        let items = [entry("b.txt"), entry("A.txt"), entry("c.txt")]
        let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .name, ascending: true))
        assert(sorted.map(\.name) == ["A.txt", "b.txt", "c.txt"], "名称升序错误：\(sorted.map(\.name))")

        // 中文与数字混排必须走本地化比较，而不是码位比较
        let mixed = [entry("文件10.txt"), entry("文件2.txt"), entry("文件1.txt")]
        let sortedMixed = sortFileEntries(mixed, by: FileSortDescriptor(key: .name, ascending: true))
        assert(sortedMixed.map(\.name) == ["文件1.txt", "文件2.txt", "文件10.txt"],
               "本地化名称排序错误：\(sortedMixed.map(\.name))")
    }

    static func testSortByNameDescending() {
        let items = [entry("b.txt"), entry("A.txt"), entry("c.txt")]
        let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .name, ascending: false))
        assert(sorted.map(\.name) == ["c.txt", "b.txt", "A.txt"], "名称降序错误：\(sorted.map(\.name))")
    }

    static func testSortByDate() {
        let old = Date(timeIntervalSince1970: 1000)
        let new = Date(timeIntervalSince1970: 2000)
        let items = [entry("new", date: new), entry("old", date: old)]
        let asc = sortFileEntries(items, by: FileSortDescriptor(key: .modificationDate, ascending: true))
        assert(asc.map(\.name) == ["old", "new"], "日期升序应为旧在前")
        let desc = sortFileEntries(items, by: FileSortDescriptor(key: .modificationDate, ascending: false))
        assert(desc.map(\.name) == ["new", "old"], "日期降序应为新在前")
    }

    static func testSortBySize() {
        let items = [entry("big", size: 900), entry("small", size: 10), entry("mid", size: 100)]
        let asc = sortFileEntries(items, by: FileSortDescriptor(key: .size, ascending: true))
        assert(asc.map(\.name) == ["small", "mid", "big"], "大小升序错误：\(asc.map(\.name))")
    }

    static func testSortByKind() {
        // 不依赖系统本地化的 UTType 描述：显式传 nil，走扩展名回退
        let items = [
            entry("a.txt", type: nil),
            entry("b.md", type: nil)
        ]
        let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .kind, ascending: true))
        assert(sorted.map(\.name) == ["b.md", "a.txt"], "种类升序应按种类文本 MD < TXT，实际 \(sorted.map(\.name))")
    }

    static func testFoldersAlwaysFirst() {
        let items = [
            entry("a-file.txt", size: 1),
            entry("z-folder", dir: true),
            entry("b-file.txt", size: 2)
        ]
        for ascending in [true, false] {
            let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .name, ascending: ascending))
            assert(sorted.first?.isDirectory == true, "文件夹必须始终在前（ascending=\(ascending)）")
        }
    }

    static func testTieBreakIsStable() {
        let date = Date(timeIntervalSince1970: 1000)
        let items = [
            entry("b.txt", date: date),
            entry("a.txt", date: date)
        ]
        let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .modificationDate, ascending: true))
        assert(sorted.map(\.name) == ["a.txt", "b.txt"], "主键相等时应按名称升序兜底")
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:

```bash
cd /Users/sunpeng/Code/fileManage
swiftc -parse-as-library -o /tmp/view-mode-tests \
  FileManage/Models/FileEntry.swift \
  FileManage/Models/ViewMode.swift \
  FileManage/Models/FileSorting.swift \
  Tests/ViewModeTests.swift
```

Expected: 编译失败，`cannot find 'ViewMode' in scope` / `cannot find 'sortFileEntries' in scope`。

- [ ] **Step 3: 实现类型与排序**

`FileManage/Models/ViewMode.swift`：

```swift
import Foundation

enum ViewMode: String, CaseIterable, Codable, Sendable {
    case icons, list, columns, gallery

    var title: String {
        switch self {
        case .icons: "图标视图"
        case .list: "列表视图"
        case .columns: "分栏视图"
        case .gallery: "画廊视图"
        }
    }

    var symbolName: String {
        switch self {
        case .icons: "square.grid.2x2"
        case .list: "list.bullet"
        case .columns: "rectangle.split.3x1"
        case .gallery: "rectangle.on.rectangle"
        }
    }
}

enum FileSortKey: String, CaseIterable, Codable, Sendable {
    case name, modificationDate, size, kind

    var title: String {
        switch self {
        case .name: "名称"
        case .modificationDate: "修改日期"
        case .size: "大小"
        case .kind: "种类"
        }
    }
}

struct FileSortDescriptor: Codable, Equatable, Sendable {
    var key: FileSortKey = .name
    var ascending: Bool = true
}

struct DirectoryViewState: Codable, Equatable, Sendable {
    var viewMode: ViewMode = .list
    var sortKey: FileSortKey = .name
    var sortAscending: Bool = true
    var lastUsed: Date = .now
}
```

`FileManage/Models/FileSorting.swift`：

```swift
import Foundation

func sortFileEntries(_ entries: [FileEntry], by descriptor: FileSortDescriptor) -> [FileEntry] {
    entries.sorted { lhs, rhs in
        if lhs.isBrowsableDirectory != rhs.isBrowsableDirectory {
            return lhs.isBrowsableDirectory
        }
        let ordered = compare(lhs, rhs, by: descriptor.key)
        if ordered != .orderedSame {
            return descriptor.ascending ? ordered == .orderedAscending : ordered == .orderedDescending
        }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
}

private func compare(_ lhs: FileEntry, _ rhs: FileEntry, by key: FileSortKey) -> ComparisonResult {
    switch key {
    case .name:
        return lhs.name.localizedStandardCompare(rhs.name)
    case .modificationDate:
        return compareValues(lhs.modificationDate ?? .distantPast, rhs.modificationDate ?? .distantPast)
    case .size:
        return compareValues(lhs.fileSize ?? 0, rhs.fileSize ?? 0)
    case .kind:
        return kindText(lhs).localizedStandardCompare(kindText(rhs))
    }
}

private func kindText(_ entry: FileEntry) -> String {
    entry.contentType?.localizedDescription ?? entry.url.pathExtension.uppercased()
}

private func compareValues<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
    if lhs == rhs { return .orderedSame }
    return lhs < rhs ? .orderedAscending : .orderedDescending
}
```

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2，然后 `/tmp/view-mode-tests`

Expected: `ViewModeTests passed`

- [ ] **Step 5: 提交**

```bash
git add FileManage/Models/ViewMode.swift FileManage/Models/FileSorting.swift Tests/ViewModeTests.swift
git commit -m "feat: add view mode types and sortable file ordering"
```

---

### Task 3: 视图状态持久化

**Files:**
- Modify: `FileManage/Models/AppSettings.swift`
- Test: `Tests/DirectoryViewStateTests.swift`

**Interfaces:**
- Consumes: `DirectoryViewState`、`ViewMode`、`FileSortKey`
- Produces:
  - `func viewState(for url: URL) -> DirectoryViewState`
  - `func updateViewState(for url: URL, _ mutate: (inout DirectoryViewState) -> Void)`
  - 存储上限 `maxDirectoryStates = 500`，超出时淘汰 `lastUsed` 最早的一条。

- [ ] **Step 1: 写失败测试**

创建 `Tests/DirectoryViewStateTests.swift`：

```swift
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
```

- [ ] **Step 2: 运行测试确认失败**

Run:

```bash
cd /Users/sunpeng/Code/fileManage
swiftc -parse-as-library -o /tmp/view-state-tests \
  FileManage/Models/FileEntry.swift \
  FileManage/Models/ViewMode.swift \
  FileManage/Models/AppSettings.swift \
  FileManage/Models/ContextMenuItem.swift \
  Tests/DirectoryViewStateTests.swift
```

Expected: 编译失败，`value of type 'AppSettings' has no member 'viewState'`。

- [ ] **Step 3: 实现存储**

在 `Keys` 中加 `static let directoryViewStates = "settings.directoryViewStates"`。

在 `AppSettings` 内加入：

```swift
static let maxDirectoryStates = 500

@ObservationIgnored private var directoryStates: [String: DirectoryViewState]

func viewState(for url: URL) -> DirectoryViewState {
    directoryStates[url.standardizedFileURL.path] ?? DirectoryViewState()
}

func updateViewState(for url: URL, _ mutate: (inout DirectoryViewState) -> Void) {
    let key = url.standardizedFileURL.path
    var state = directoryStates[key] ?? DirectoryViewState()
    mutate(&state)
    state.lastUsed = .now
    directoryStates[key] = state
    trimDirectoryStatesIfNeeded()
    saveJSON(directoryStates, forKey: Keys.directoryViewStates)
}

private func trimDirectoryStatesIfNeeded() {
    guard directoryStates.count > Self.maxDirectoryStates else { return }
    let overflow = directoryStates.count - Self.maxDirectoryStates
    let oldest = directoryStates
        .sorted { $0.value.lastUsed < $1.value.lastUsed }
        .prefix(overflow)
        .map(\.key)
    for key in oldest { directoryStates.removeValue(forKey: key) }
}
```

`init` 中在 `openCommands` 之后加入：

```swift
self.directoryStates = Self.loadJSON(
    [String: DirectoryViewState].self,
    from: defaults,
    forKey: Keys.directoryViewStates
) ?? [:]
```

注意 `@ObservationIgnored private var` 必须在 `init` 中初始化。

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2，然后 `/tmp/view-state-tests`

Expected: `DirectoryViewStateTests passed`

- [ ] **Step 5: 提交**

```bash
git add FileManage/Models/AppSettings.swift Tests/DirectoryViewStateTests.swift
git commit -m "feat: persist per-directory view mode and sort order"
```

---

### Task 4: BrowserModel 接入视图模式与排序

**Files:**
- Modify: `FileManage/Models/BrowserModel.swift`
- Modify: `FileManage/Models/TabItem.swift:16-32`
- Test: `Tests/BrowserModelViewTests.swift`

**Interfaces:**
- Consumes: `ViewMode`、`FileSortDescriptor`、`sortFileEntries`、`AppSettings.viewState(for:)` / `updateViewState(for:_:)`
- Produces:
  - `BrowserModel.init(loader:settings:)`
  - `var viewMode: ViewMode`
  - `var sortDescriptor: FileSortDescriptor`
  - `func setViewMode(_ mode: ViewMode)`
  - `func setSortKey(_ key: FileSortKey)`
  - `func setSortAscending(_ ascending: Bool)`
  - `func toggleSortDirection()`

- [ ] **Step 1: 写失败测试**

创建 `Tests/BrowserModelViewTests.swift`：

```swift
import Foundation

@main
enum BrowserModelViewTests {
    @MainActor
    static func main() async {
        await testDefaultsToList()
        await testListModeDoesNotAppendColumn()
        await testColumnsModeAppendsColumn()
        await testSortAppliesToEntries()
        await testSwitchFromColumnsUsesActiveColumn()
        await testViewStatePersists()
        await testRapidNavigationKeepsLastResult()
        print("BrowserModelViewTests passed")
    }

    static func makeBrowser(_ settings: AppSettings) -> BrowserModel {
        BrowserModel(settings: settings)
    }

    @MainActor
    static func waitUntilLoaded(_ browser: BrowserModel) async {
        for _ in 0..<200 {
            if browser.columns.first?.isLoading == false { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    static func makeFolder(_ name: String, fileCount: Int) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for index in 0..<fileCount {
            let url = dir.appendingPathComponent("f\(index).txt")
            try? String(repeating: "x", count: (index + 1) * 10)
                .write(to: url, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.createDirectory(
            at: dir.appendingPathComponent("folder", isDirectory: true),
            withIntermediateDirectories: true
        )
        return dir
    }

    @MainActor
    static func testDefaultsToList() async {
        let suite = "test.defaults.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("defaults", fileCount: 2)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)

        assert(browser.viewMode == .list, "默认应为列表视图，实际 \(browser.viewMode)")
        assert(browser.sortDescriptor == FileSortDescriptor(), "默认排序应为名称升序")
    }

    @MainActor
    static func testListModeDoesNotAppendColumn() async {
        let suite = "test.list.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("list", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)

        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: browser.columns[0].id)
        assert(browser.columns.count == 1, "列表视图下选中文件夹不应追加列")
    }

    @MainActor
    static func testColumnsModeAppendsColumn() async {
        let suite = "test.columns.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("columns", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setViewMode(.columns)

        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: browser.columns[0].id)
        assert(browser.columns.count == 2, "分栏视图下选中文件夹应追加列")
    }

    @MainActor
    static func testSortAppliesToEntries() async {
        let suite = "test.sort.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("sort", fileCount: 3)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setSortKey(.size)
        browser.setSortAscending(false)

        let files = browser.columns[0].entries.filter { !$0.isDirectory }
        let sizes = files.compactMap(\.fileSize)
        assert(sizes == sizes.sorted(by: >), "应按大小降序，实际 \(sizes)")
        assert(browser.columns[0].entries.first?.isDirectory == true, "文件夹仍应排最前")
    }

    @MainActor
    static func testSwitchFromColumnsUsesActiveColumn() async {
        let suite = "test.switch.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("switch", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setViewMode(.columns)

        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: browser.columns[0].id)
        await waitUntilLoaded(browser)
        assert(browser.columns.count == 2, "前置条件：应有两列")

        let historyCount = browser.history.count
        let activeURL = browser.activeColumn!.url
        browser.setViewMode(.list)

        assert(browser.rootURL?.standardizedFileURL == activeURL.standardizedFileURL,
               "切换后根目录应为活动列")
        assert(browser.columns.count == 1, "切换后应只剩一列")
        assert(browser.history.count == historyCount, "切换视图不应新增历史记录")
        assert(browser.history[browser.historyIndex].standardizedFileURL == activeURL.standardizedFileURL,
               "历史当前位置应改写为活动列")
    }

    @MainActor
    static func testViewStatePersists() async {
        let suite = "test.persist.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let dir = makeFolder("persist", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = makeBrowser(settings)
        first.navigate(to: dir)
        await waitUntilLoaded(first)
        first.setViewMode(.icons)
        first.setSortKey(.kind)

        let second = makeBrowser(settings)
        second.navigate(to: dir)
        await waitUntilLoaded(second)
        assert(second.viewMode == .icons, "新实例应恢复记住的视图模式")
        assert(second.sortDescriptor.key == .kind, "新实例应恢复记住的排序键")
    }

    @MainActor
    static func testRapidNavigationKeepsLastResult() async {
        let suite = "test.rapid.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let first = makeFolder("rapidA", fileCount: 1)
        let second = makeFolder("rapidB", fileCount: 5)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }

        // 连续导航，不等待第一次加载完成
        browser.navigate(to: first)
        browser.navigate(to: second)
        await waitUntilLoaded(browser)
        try? await Task.sleep(for: .milliseconds(100))

        assert(browser.columns[0].url.standardizedFileURL == second.standardizedFileURL,
               "应停留在最后一次导航的目录")
        assert(browser.columns[0].entries.contains { $0.name == "f4.txt" },
               "过期目录的加载结果不能覆盖当前目录")
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:

```bash
cd /Users/sunpeng/Code/fileManage
swiftc -parse-as-library -o /tmp/browser-view-tests \
  FileManage/Models/FileEntry.swift FileManage/Models/DirectoryLoader.swift \
  FileManage/Models/ViewMode.swift FileManage/Models/FileSorting.swift \
  FileManage/Models/AppSettings.swift FileManage/Models/ContextMenuItem.swift \
  FileManage/Models/BrowserModel.swift Tests/BrowserModelViewTests.swift
```

Expected: 编译失败，`extra argument 'settings' in call` / `value of type 'BrowserModel' has no member 'viewMode'`。

- [ ] **Step 3: 改造 BrowserModel**

新增存储属性与构造参数：

```swift
var viewMode: ViewMode = .list
var sortDescriptor = FileSortDescriptor()

@ObservationIgnored private let settings: AppSettings

init(loader: DirectoryLoader = .shared, settings: AppSettings = .shared) {
    self.loader = loader
    self.settings = settings
}
```

`navigate(to:recordHistory:selecting:)` 在 `rootURL = target` 之后、创建 `Column` 之前加入：

```swift
applyStoredState(for: target)
```

```swift
private func applyStoredState(for url: URL) {
    let state = settings.viewState(for: url)
    viewMode = state.viewMode
    sortDescriptor = FileSortDescriptor(key: state.sortKey, ascending: state.sortAscending)
}
```

`load` 的 success 分支把 `entries` 排序后再赋值：

```swift
case .success(let entries):
    let sorted = sortFileEntries(entries, by: self.sortDescriptor)
    self.columns[index].entries = sorted
    ...
```

（后续 `entries.first(where:)`、`valid` 过滤也要改用 `sorted`。）

`updateSelection` 的展开 guard 改为：

```swift
guard allowsColumnExpansion, viewMode == .columns else { return }
```

新增方法：

```swift
func setViewMode(_ mode: ViewMode) {
    guard mode != viewMode else { return }

    if viewMode == .columns, mode != .columns, columns.count > 1,
       let active = activeColumn {
        let target = active.url.standardizedFileURL
        rootURL = target
        if historyIndex >= 0, historyIndex < history.count {
            history[historyIndex] = target
        }
        var column = Column(url: target)
        column.selection = active.selection
        columns = [column]
        activeColumnID = column.id
        load(column)
    }

    viewMode = mode
    persistViewState()
}
```

> `load(_:)` 需要能接受一个临时的 `Column` 值并通过 id 找回 —— 现有实现正是这样做的（`columns.firstIndex(where: { $0.id == columnID })`），无需改动。

```swift
func setSortKey(_ key: FileSortKey) {
    guard key != sortDescriptor.key else { return }
    sortDescriptor = FileSortDescriptor(key: key, ascending: true)
    resortAllColumns()
    persistViewState()
}

func setSortAscending(_ ascending: Bool) {
    guard ascending != sortDescriptor.ascending else { return }
    sortDescriptor.ascending = ascending
    resortAllColumns()
    persistViewState()
}

func toggleSortDirection() {
    sortDescriptor.ascending.toggle()
    resortAllColumns()
    persistViewState()
}

private func resortAllColumns() {
    for index in columns.indices {
        columns[index].entries = sortFileEntries(columns[index].entries, by: sortDescriptor)
    }
}

private func persistViewState() {
    guard let rootURL else { return }
    settings.updateViewState(for: rootURL) { state in
        state.viewMode = viewMode
        state.sortKey = sortDescriptor.key
        state.sortAscending = sortDescriptor.ascending
    }
}
```

`TabItem.isDualPane` 的 `didSet` 中，开启双栏时若某栏为 `.columns`，改为 `.list`：

```swift
if isDualPane {
    leftBrowser.allowsColumnExpansion = false
    rightBrowser.allowsColumnExpansion = false
    leftBrowser.collapseToActiveColumn()
    ...
    rightBrowser.collapseToActiveColumn()
    if leftBrowser.viewMode == .columns { leftBrowser.setViewMode(.list) }
    if rightBrowser.viewMode == .columns { rightBrowser.setViewMode(.list) }
}
```

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2，然后 `/tmp/browser-view-tests`

Expected: `BrowserModelViewTests passed`

- [ ] **Step 5: 编译整个应用**

Run: `xcodebuild ... -configuration Debug -derivedDataPath build build`

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 6: 提交**

```bash
git add FileManage/Models/BrowserModel.swift FileManage/Models/TabItem.swift Tests/BrowserModelViewTests.swift
git commit -m "feat: add view mode and sorting to the browser model"
```

---

### Task 5: 列表展开树与"展开子项一等公民"

**Files:**
- Modify: `FileManage/Models/BrowserModel.swift`
- Modify: `FileManage/App/AppState.swift:113-127`
- Test: `Tests/BrowserTreeTests.swift`

**Interfaces:**
- Consumes: Task 4 的 `BrowserModel`
- Produces:
  - `struct BrowserModel.VisibleRow: Identifiable { enum Content { case entry(FileEntry); case loading(URL) }; let content: Content; let depth: Int; var id: String }`
  - `var visibleRows: [VisibleRow]`
  - `var visibleEntries: [FileEntry]`
  - `var expandedDirectories: Set<URL>`
  - `func toggleExpanded(_ url: URL)`
  - `func isExpanded(_ url: URL) -> Bool`
  - `func reloadExpandedSubtree(_ url: URL)`

- [ ] **Step 1: 写失败测试**

创建 `Tests/BrowserTreeTests.swift`：

```swift
import Foundation

@main
enum BrowserTreeTests {
    @MainActor
    static func main() async {
        await testExpandAndCollapse()
        await testExpandedChildIsSelectable()
        await testCollapseRestoresRows()
        await testNavigateClearsTree()
        await testReloadDropsMissingNode()
        await testEmptyDirectoryHasNoRows()
        print("BrowserTreeTests passed")
    }

    @MainActor
    static func waitUntilLoaded(_ browser: BrowserModel) async {
        for _ in 0..<200 {
            if browser.columns.first?.isLoading == false { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    static func waitUntilChildLoaded(_ browser: BrowserModel, _ url: URL) async {
        for _ in 0..<200 {
            if browser.children(of: url) != nil { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    static func makeTree() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tree-\(UUID().uuidString)", isDirectory: true)
        let inner = root.appendingPathComponent("inner", isDirectory: true)
        let deep = inner.appendingPathComponent("deep", isDirectory: true)
        try? FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try? "a".write(to: inner.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? "b".write(to: deep.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try? "z".write(to: root.appendingPathComponent("z.txt"), atomically: true, encoding: .utf8)
        return root
    }

    static func makeBrowser() -> BrowserModel {
        let suite = "test.tree.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        return BrowserModel(settings: AppSettings(defaults: defaults))
    }

    @MainActor
    static func testExpandAndCollapse() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        assert(browser.visibleRows.count == 2, "初始应有 inner 与 z.txt 两行")

        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)

        let rows = browser.visibleRows
        assert(rows.count == 3, "展开后应有 3 行，实际 \(rows.count)")
        assert(rows[1].depth == 1, "子项深度应为 1")
        guard case .entry(let child) = rows[1].content else {
            fatalError("第二行应为真实条目")
        }
        assert(child.name == "a.txt", "子项顺序应按名称排序，实际 \(child.name)")

        browser.toggleExpanded(inner)
        assert(browser.visibleRows.count == 2, "折叠后应恢复 2 行")
    }

    @MainActor
    static func testExpandedChildIsSelectable() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)

        let childURL = inner.appendingPathComponent("a.txt")
        browser.updateSelection([childURL], in: browser.columns[0].id)

        assert(browser.activeSelection?.url.hasSameFileLocation(as: childURL) == true,
               "展开的子项必须能被 activeSelection 解析")
        assert(browser.activeSelectionURLs.count == 1, "展开的子项必须计入 activeSelectionURLs")
    }

    @MainActor
    static func testCollapseRestoresRows() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        let deep = inner.appendingPathComponent("deep", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)
        browser.toggleExpanded(deep)
        await waitUntilChildLoaded(browser, deep)
        assert(browser.visibleRows.count == 4, "两级展开应有 4 行")

        browser.toggleExpanded(inner)
        assert(browser.visibleRows.count == 2, "折叠父节点应同时隐藏子树")
    }

    @MainActor
    static func testNavigateClearsTree() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)

        browser.navigate(to: inner)
        await waitUntilLoaded(browser)
        assert(browser.expandedDirectories.isEmpty, "导航后应清空展开状态")
        assert(browser.visibleRows.count == browser.columns[0].entries.count, "导航后不应残留子项")
    }

    @MainActor
    static func testReloadDropsMissingNode() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)
        assert(browser.expandedDirectories.contains(inner), "前置条件：节点应已展开")

        try? FileManager.default.removeItem(at: inner)
        browser.reloadExpandedSubtree(inner)
        await waitUntilLoaded(browser)
        try? await Task.sleep(for: .milliseconds(100))

        assert(!browser.expandedDirectories.contains(inner), "被删除的展开节点应自动移除")
        let hasLoading = browser.visibleRows.contains {
            if case .loading = $0.content { return true }
            return false
        }
        assert(!hasLoading, "不应残留 loading 行")
    }

    @MainActor
    static func testEmptyDirectoryHasNoRows() async {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("empty-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }

        let browser = makeBrowser()
        browser.navigate(to: empty)
        await waitUntilLoaded(browser)

        assert(browser.visibleRows.isEmpty, "空目录不应有任何行")
        assert(browser.visibleEntries.isEmpty, "空目录不应有可见条目")
        assert(browser.activeSelection == nil, "空目录不应有选中项")
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:

```bash
cd /Users/sunpeng/Code/fileManage
swiftc -parse-as-library -o /tmp/browser-tree-tests \
  FileManage/Models/FileEntry.swift FileManage/Models/DirectoryLoader.swift \
  FileManage/Models/ViewMode.swift FileManage/Models/FileSorting.swift \
  FileManage/Models/AppSettings.swift FileManage/Models/ContextMenuItem.swift \
  FileManage/Models/BrowserModel.swift Tests/BrowserTreeTests.swift
```

Expected: 编译失败，`value of type 'BrowserModel' has no member 'visibleRows'`。

- [ ] **Step 3: 实现展开树**

在 `BrowserModel` 内加入：

```swift
struct VisibleRow: Identifiable {
    enum Content {
        case entry(FileEntry)
        case loading(URL)
    }
    let content: Content
    let depth: Int

    var id: String {
        switch content {
        case .entry(let entry): entry.url.path
        case .loading(let url): "loading:" + url.path
        }
    }
}

private(set) var expandedDirectories: Set<URL> = []
@ObservationIgnored private var childEntries: [URL: [FileEntry]] = [:]
@ObservationIgnored private var loadingExpansions: Set<URL> = []
```

```swift
var visibleRows: [VisibleRow] {
    guard let column = activeColumn else { return [] }
    var rows: [VisibleRow] = []
    for entry in column.entries {
        rows.append(VisibleRow(content: .entry(entry), depth: 0))
        appendChildren(of: entry, depth: 1, into: &rows)
    }
    return rows
}
```

> 隐藏文件过滤由视图层负责（与现有 `BrowserColumnView.visibleEntries` 一致），模型层不做过滤。

```swift
private func appendChildren(of entry: FileEntry, depth: Int, into rows: inout [VisibleRow]) {
    guard entry.isBrowsableDirectory, expandedDirectories.contains(entry.url) else { return }
    if let children = childEntries[entry.url] {
        for child in children {
            rows.append(VisibleRow(content: .entry(child), depth: depth))
            appendChildren(of: child, depth: depth + 1, into: &rows)
        }
    } else if loadingExpansions.contains(entry.url) {
        rows.append(VisibleRow(content: .loading(entry.url), depth: depth))
    }
}

var visibleEntries: [FileEntry] {
    visibleRows.compactMap { row in
        if case .entry(let entry) = row.content { return entry }
        return nil
    }
}

func isExpanded(_ url: URL) -> Bool {
    expandedDirectories.contains(url.standardizedFileURL)
}

func children(of url: URL) -> [FileEntry]? {
    childEntries[url.standardizedFileURL]
}

func toggleExpanded(_ url: URL) {
    let target = url.standardizedFileURL
    if expandedDirectories.contains(target) {
        expandedDirectories.remove(target)
        return
    }
    expandedDirectories.insert(target)
    guard childEntries[target] == nil, !loadingExpansions.contains(target) else { return }

    loadingExpansions.insert(target)
    let loader = loader
    Task { [weak self] in
        let result = await loader.entries(for: target)
        guard let self else { return }
        self.loadingExpansions.remove(target)
        guard self.expandedDirectories.contains(target) else { return }
        if case .success(let entries) = result {
            self.childEntries[target] = sortFileEntries(entries, by: self.sortDescriptor)
        } else {
            self.childEntries[target] = []
            self.expandedDirectories.remove(target)
        }
    }
}

func reloadExpandedSubtree(_ url: URL) {
    let target = url.standardizedFileURL
    let affected = childEntries.keys.filter { $0.path.hasPrefix(target.path) }
    for key in affected { childEntries.removeValue(forKey: key) }

    guard expandedDirectories.contains(where: { $0.path.hasPrefix(target.path) }) else { return }

    let loader = loader
    for directory in expandedDirectories where directory.path.hasPrefix(target.path) {
        childEntries[directory] = nil
        loadingExpansions.insert(directory)
        Task { [weak self] in
            let result = await loader.entries(for: directory)
            guard let self else { return }
            self.loadingExpansions.remove(directory)
            guard self.expandedDirectories.contains(directory) else { return }
            if case .success(let entries) = result {
                self.childEntries[directory] = sortFileEntries(entries, by: self.sortDescriptor)
            } else {
                self.childEntries[directory] = nil
                self.expandedDirectories.remove(directory)
            }
        }
    }
}
```

`navigate` 中清空树：

```swift
expandedDirectories.removeAll()
childEntries.removeAll()
loadingExpansions.removeAll()
```

`activeSelection` 与 `activeSelectionURLs` 改走 `visibleEntries`：

```swift
var activeSelection: FileEntry? {
    guard let column = activeColumn, !column.selection.isEmpty else { return nil }
    return visibleEntries.first { column.selection.contains($0.url) }
        ?? column.entries.first { column.selection.contains($0.url) }
}

var activeSelectionURLs: [URL] {
    guard let column = activeColumn else { return [] }
    return visibleEntries.map(\.url).filter { column.selection.contains($0) }
}
```

`load` 的 success 分支在更新 `entries` 后，若该目录有展开的子节点，调用 `reloadExpandedSubtree`；并对 `childEntries` 重新排序：

```swift
for (key, value) in self.childEntries {
    self.childEntries[key] = sortFileEntries(value, by: self.sortDescriptor)
}
```

**同时把现有的选中有效性校验从 `entries` 改为"列条目 + 展开子项"**，否则展开子项一被选中，下一次刷新就会被清掉：

```swift
// 原有：entries.contains { $0.url.hasSameFileLocation(as: selected) }
let candidates = self.columns[index].entries + self.childEntries.values.flatMap { $0 }
let valid = self.columns[index].selection.filter { selected in
    candidates.contains { $0.url.hasSameFileLocation(as: selected) }
}
```

`resortAllColumns()` 末尾同样重排 `childEntries`。

`AppState.beginRenaming` 中 `column.entries.filter` 改为 `target.visibleEntries.filter`。

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2，然后 `/tmp/browser-tree-tests`

Expected: `BrowserTreeTests passed`

- [ ] **Step 5: 编译整个应用**

Run: `xcodebuild ... -configuration Debug -derivedDataPath build build`

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 6: 提交**

```bash
git add FileManage/Models/BrowserModel.swift FileManage/App/AppState.swift Tests/BrowserTreeTests.swift
git commit -m "feat: add expandable directory tree to list browsing"
```

---

### Task 6: 缩略图服务

**Files:**
- Create: `FileManage/Services/ThumbnailProvider.swift`
- Test: `Tests/ThumbnailProviderTests.swift`

**Interfaces:**
- Consumes: 无
- Produces:
  - `@MainActor enum ThumbnailProvider { static func thumbnail(for url: URL, size: CGFloat) async -> NSImage? }`
  - `static func normalizedSize(_ size: CGFloat) -> CGFloat`，归一到 64 / 128 / 1024 三档。
  - `static func cacheKey(for url: URL, size: CGFloat) -> String`

- [ ] **Step 1: 写失败测试**

创建 `Tests/ThumbnailProviderTests.swift`：

```swift
import AppKit
import Foundation

@main
enum ThumbnailProviderTests {
    @MainActor
    static func main() async {
        testSizeNormalization()
        await testFolderReturnsNil()
        await testMissingFileReturnsNil()
        print("ThumbnailProviderTests passed")
    }

    @MainActor
    static func testSizeNormalization() {
        assert(ThumbnailProvider.normalizedSize(16) == 64, "小尺寸应归一到 64")
        assert(ThumbnailProvider.normalizedSize(96) == 128, "中尺寸应归一到 128")
        assert(ThumbnailProvider.normalizedSize(512) == 1024, "大尺寸应归一到 1024")
        let a = ThumbnailProvider.cacheKey(for: URL(fileURLWithPath: "/tmp/a.png"), size: 64)
        let b = ThumbnailProvider.cacheKey(for: URL(fileURLWithPath: "/tmp/a.png"), size: 70)
        assert(a == b, "同一归一档位应共用缓存 key")
    }

    @MainActor
    static func testFolderReturnsNil() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("thumb-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = await ThumbnailProvider.thumbnail(for: dir, size: 128)
        assert(image == nil, "目录不生成缩略图")
    }

    @MainActor
    static func testMissingFileReturnsNil() async {
        let url = URL(fileURLWithPath: "/tmp/definitely-missing-\(UUID()).png")
        let image = await ThumbnailProvider.thumbnail(for: url, size: 128)
        assert(image == nil, "不存在的文件返回 nil")
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:

```bash
cd /Users/sunpeng/Code/fileManage
swiftc -parse-as-library -o /tmp/thumbnail-tests \
  FileManage/Services/ThumbnailProvider.swift Tests/ThumbnailProviderTests.swift
```

Expected: 编译失败，`cannot find 'ThumbnailProvider' in scope`。

- [ ] **Step 3: 实现 ThumbnailProvider**

```swift
import AppKit
import QuickLookThumbnailing

@MainActor
enum ThumbnailProvider {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 2000
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    static func normalizedSize(_ size: CGFloat) -> CGFloat {
        switch size {
        case ..<96: 64
        case ..<384: 128
        default: 1024
        }
    }

    static func cacheKey(for url: URL, size: CGFloat) -> String {
        "\(url.standardizedFileURL.path)|\(Int(normalizedSize(size)))"
    }

    static func thumbnail(for url: URL, size: CGFloat) async -> NSImage? {
        let key = cacheKey(for: url, size: size) as NSString
        if let cached = cache.object(forKey: key) { return cached }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return nil }

        let target = normalizedSize(size)
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: target, height: target),
            scale: 1,
            representationTypes: .thumbnail
        )

        let image: NSImage? = await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                if let representation {
                    continuation.resume(returning: NSImage(
                        cgImage: representation.cgImage,
                        size: representation.cgImage.size
                    ))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }

        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}
```

缓存上限在类型初始化时设置（`countLimit = 2000`、`totalCostLimit = 128MB`，见上方的闭包初始化）。

并发限制：`QLThumbnailGenerator` 自带队列管理，本轮不额外加 semaphore；若实测卡顿，再加 `actor` 限流。

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2，然后 `/tmp/thumbnail-tests`

Expected: `ThumbnailProviderTests passed`

- [ ] **Step 5: 提交**

```bash
git add FileManage/Services/ThumbnailProvider.swift Tests/ThumbnailProviderTests.swift
git commit -m "feat: add cached quick look thumbnail provider"
```

---

### Task 7: 抽出共用的文件项交互组件

**Files:**
- Create: `FileManage/Views/FileItemActions.swift`
- Modify: `FileManage/Views/BrowserColumnView.swift`

**Interfaces:**
- Consumes: `FileEntry`、`BrowserModel`、`AppState`
- Produces:
  - `struct FileContextMenu: View`，`init(entry:browser:tab:pane:)`
  - `FileItemInteractionModifier: ViewModifier`，通过 `View.fileItemInteraction(entry:browser:acceptsDrop:onActivate:)` 使用，负责双击、拖拽、放置。

- [ ] **Step 1: 抽出右键菜单**

把 `BrowserColumnView` 的 `contextMenu(for:)`、`menuItem(_:entry:)`、`chooseApplication(for:)`、`copySelectionToOtherPane(for:from:)` 整体搬进 `FileManage/Views/FileItemActions.swift`，改造成：

```swift
struct FileContextMenu: View {
    @Environment(AppState.self) private var app
    let entry: FileEntry
    let browser: BrowserModel
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil

    var body: some View { ... }   // 内容与原 contextMenu(for:) 相同，把 effectiveBrowser 换成 browser
}
```

`BrowserColumnView` 的 `contextMenu { contextMenu(for: entry) }` 改为 `contextMenu { FileContextMenu(entry: entry, browser: effectiveBrowser, tab: tab, pane: pane) }`，删除已搬走的私有方法。

- [ ] **Step 2: 抽出拖拽与放置**

在 `FileItemActions.swift` 中新增（`AppState` 必须从环境取，不能用 `.shared` —— 应用是多窗口的，每个窗口一个 `AppState`）：

```swift
struct FileItemInteractionModifier: ViewModifier {
    @Environment(AppState.self) private var app
    let entry: FileEntry
    let browser: BrowserModel
    let acceptsDrop: Bool
    let onActivate: () -> Void

    func body(content: Content) -> some View {
        content
            .onDrag { FileDragItem.provider(for: draggedURLs(for: entry, browser: browser)) }
            .onDrop(of: Self.dropTypes, isTargeted: nil) { providers in
                guard acceptsDrop, entry.isBrowsableDirectory else { return false }
                return acceptDrop(providers, into: entry.url, app: app, browser: browser)
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded(onActivate))
    }

    static let dropTypes: [UTType] = [
        .fileURL,
        UTType(importedAs: FileDragItem.multiFileType)
    ]
}

extension View {
    func fileItemInteraction(
        entry: FileEntry,
        browser: BrowserModel,
        acceptsDrop: Bool = true,
        onActivate: @escaping () -> Void
    ) -> some View {
        modifier(FileItemInteractionModifier(
            entry: entry,
            browser: browser,
            acceptsDrop: acceptsDrop,
            onActivate: onActivate
        ))
    }
}
```

`draggedURLs(for:browser:)` 与 `acceptDrop(_:into:app:browser:)` 从 `BrowserColumnView` 搬成同文件的自由函数，逻辑不变，只把 `app` 从方法内的环境变量改成显式参数。

- [ ] **Step 3: BrowserColumnView 改用新组件**

- 删除 `draggedURLs(for:)`、`acceptDrop(_:into:)`、`contextMenu(for:)`、`menuItem(_:entry:)`、`copySelectionToOtherPane`、`chooseApplication`、`dropContentTypes`。
- 行修饰改为：

```swift
.fileItemInteraction(entry: entry, browser: effectiveBrowser, acceptsDrop: true) {
    app.actions.open(entry, in: effectiveBrowser)
}
```

- 列表整体的 `.onDrop` 改为 `acceptDrop(providers, into: column.url, app: app, browser: effectiveBrowser)`。
- `.contextMenu { backgroundMenu }` 与 `contextMenu { FileContextMenu(...) }` 保持不变。

- [ ] **Step 4: 编译并手动回归分栏视图**

Run: `xcodebuild ... -configuration Debug -derivedDataPath build build`
Expected: `** BUILD SUCCEEDED **`

启动应用，切到分栏视图（此时代码里暂时只能通过把 `viewMode` 默认值改成 `.columns` 来验证；改完记得改回 `.list` 再提交），确认：右键菜单项完整、拖拽文件到文件夹可用、从访达拖入可用、双击进入文件夹。

- [ ] **Step 5: 提交**

```bash
git add FileManage/Views/FileItemActions.swift FileManage/Views/BrowserColumnView.swift
git commit -m "refactor: share file item menu and drag handling across views"
```

---

### Task 8: 列表视图

**Files:**
- Create: `FileManage/Views/FileListFormatting.swift`
- Create: `FileManage/Views/FileListView.swift`
- Test: `Tests/FileListFormattingTests.swift`

**Interfaces:**
- Consumes: `BrowserModel.visibleRows`、`BrowserModel.toggleExpanded(_:)`、`FileContextMenu`、`fileItemInteraction`
- Produces:
  - `func listSizeText(for entry: FileEntry) -> String`
  - `func listKindText(for entry: FileEntry) -> String`
  - `func listDateText(_ date: Date?, now: Date) -> String`
  - `struct FileListView: View`，`init(browser: BrowserModel, tab: TabItem? = nil, pane: TabItem.Pane? = nil)`

- [ ] **Step 1: 写失败测试**

创建 `Tests/FileListFormattingTests.swift`：

```swift
import Foundation
import UniformTypeIdentifiers

@main
enum FileListFormattingTests {
    static func main() {
        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12, minute: 0))!

        assert(listDateText(nil, now: now) == "--", "无日期显示 --")
        assert(listDateText(now, now: now).hasPrefix("今天"), "当天应显示今天")
        assert(listDateText(cal.date(byAdding: .day, value: -1, to: now)!, now: now).hasPrefix("昨天"),
               "前一天应显示昨天")
        let old = cal.date(from: DateComponents(year: 2025, month: 3, day: 4))!
        assert(listDateText(old, now: now).contains("2025"), "更早应显示年份")

        let folder = FileEntry(
            url: URL(fileURLWithPath: "/tmp/dir"),
            name: "dir", isDirectory: true, isPackage: false, isHidden: false,
            fileSize: nil, modificationDate: nil, contentType: .folder
        )
        assert(listSizeText(for: folder) == "--", "文件夹大小显示 --")

        let file = FileEntry(
            url: URL(fileURLWithPath: "/tmp/a.txt"),
            name: "a.txt", isDirectory: false, isPackage: false, isHidden: false,
            fileSize: 2048, modificationDate: nil, contentType: .plainText
        )
        assert(!listSizeText(for: file).isEmpty, "文件应有大小文本")
        assert(listSizeText(for: file) != "--", "文件不显示 --")
        assert(!listKindText(for: file).isEmpty, "文件应有种类文本")

        print("FileListFormattingTests passed")
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:

```bash
cd /Users/sunpeng/Code/fileManage
swiftc -parse-as-library -o /tmp/list-format-tests \
  FileManage/Models/FileEntry.swift \
  FileManage/Views/FileListFormatting.swift \
  Tests/FileListFormattingTests.swift
```

Expected: 编译失败，`cannot find 'listDateText' in scope`。

- [ ] **Step 3: 实现格式化函数**

`FileManage/Views/FileListFormatting.swift`：

```swift
import Foundation

func listSizeText(for entry: FileEntry) -> String {
    guard !entry.isDirectory, let size = entry.fileSize else { return "--" }
    return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
}

func listKindText(for entry: FileEntry) -> String {
    if entry.isBrowsableDirectory { return "文件夹" }
    if let description = entry.contentType?.localizedDescription { return description }
    let ext = entry.url.pathExtension
    return ext.isEmpty ? "文件" : ext.uppercased()
}

func listDateText(_ date: Date?, now: Date = .now) -> String {
    guard let date else { return "--" }
    let calendar = Calendar.current
    let time = date.formatted(.dateTime.hour().minute())
    if calendar.isDate(date, inSameDayAs: now) { return "今天 \(time)" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(date, inSameDayAs: yesterday) {
        return "昨天 \(time)"
    }
    return date.formatted(.dateTime.year().month().day())
}
```

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2，然后 `/tmp/list-format-tests`

Expected: `FileListFormattingTests passed`

- [ ] **Step 5: 实现列表视图**

`FileManage/Views/FileListView.swift` 的骨架（列头是自绘 `HStack`，行用 `List`）：

```swift
struct FileListView: View {
    @Environment(AppState.self) private var app
    let browser: BrowserModel
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil

    @FocusState private var isFocused: Bool
    private static let dateWidth: CGFloat = 130
    private static let sizeWidth: CGFloat = 90
    private static let kindWidth: CGFloat = 110

    private var rows: [BrowserModel.VisibleRow] {
        let all = browser.visibleRows
        guard !app.settings.showHiddenFiles else { return all }
        return all.filter { row in
            if case .entry(let entry) = row.content { return !entry.isHidden }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            columnHeader
            Divider()
            list
        }
        .background(...)
    }
}
```

- `columnHeader`：`HStack` 固定 `dateWidth/sizeWidth/kindWidth`，名称列弹性；每个列头是 `Button`，点击调用 `browser.setSortKey(_:)` 或 `browser.toggleSortDirection()`，右侧显示 `chevron.up` / `chevron.down`。名称列与日期列之间、日期与大小之间各放一个 6pt 宽的拖拽手柄，`DragGesture` 调整对应固定列的宽度（会话内 `@State`，不持久化）。
- `list`：`List(selection:) { ForEach(rows) { ... } }`，每行按 `row.depth` 加 `padding(.leading, CGFloat(depth) * 16)`；文件夹在最左显示三角按钮（`chevron.right` / `chevron.down`），调用 `browser.toggleExpanded(entry.url)`；`loading` 行显示 `ProgressView().controlSize(.mini)`。
- 行内容：缩略图（`ThumbnailProvider` 64 档，`@State` + `.task(id:)`）回退 `IconProvider` 图标，加名称、日期、大小、种类。
- 每行挂 `.contextMenu { FileContextMenu(...) }` 与 `.fileItemInteraction(...)`。
- `selectionBinding` 复用 `BrowserColumnView` 的写法。
- 空状态、错误状态、`ProgressView` 与 `BrowserColumnView` 保持一致。
- 键盘：`.onKeyPress(.space)`、`.onKeyPress(.return)`、`.onKeyPress(.leftArrow)`（展开则折叠，否则回上级）、`.onKeyPress(.rightArrow)`（文件夹则展开/进入）。

- [ ] **Step 6: 编译**

Run: `xcodebuild ... -configuration Debug -derivedDataPath build build`
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 7: 提交**

```bash
git add FileManage/Views/FileListFormatting.swift FileManage/Views/FileListView.swift Tests/FileListFormattingTests.swift
git commit -m "feat: add finder-style list view with sortable columns"
```

---

### Task 9: 图标视图

**Files:**
- Create: `FileManage/Views/IconGridView.swift`
- Test: `Tests/FileListFormattingTests.swift`（追加一个网格列数用例）

**Interfaces:**
- Consumes: `ThumbnailProvider`、`FileContextMenu`、`fileItemInteraction`
- Produces: `func iconCellSize(for size: IconSize) -> CGFloat`（88 / 112 / 144）、`struct IconGridView: View`

- [ ] **Step 1: 追加失败测试**

在 `Tests/FileListFormattingTests.swift` 的 `main()` 末尾加入：

```swift
assert(iconCellSize(for: .small) == 88, "小图标单元格 88")
assert(iconCellSize(for: .medium) == 112, "中图标单元格 112")
assert(iconCellSize(for: .large) == 144, "大图标单元格 144")
```

并在编译命令中加入 `FileManage/Models/AppSettings.swift FileManage/Models/ContextMenuItem.swift FileManage/Views/FileListFormatting.swift`。

- [ ] **Step 2: 运行确认失败**

Run:

```bash
cd /Users/sunpeng/Code/fileManage
swiftc -parse-as-library -o /tmp/list-format-tests \
  FileManage/Models/FileEntry.swift \
  FileManage/Models/AppSettings.swift \
  FileManage/Models/ContextMenuItem.swift \
  FileManage/Views/FileListFormatting.swift \
  Tests/FileListFormattingTests.swift
```

Expected: 编译失败，`cannot find 'iconCellSize' in scope`。

- [ ] **Step 3: 实现单元格尺寸与网格视图**

在 `FileListFormatting.swift` 加：

```swift
func iconCellSize(for size: IconSize) -> CGFloat {
    switch size {
    case .small: 88
    case .medium: 112
    case .large: 144
    }
}
```

`IconGridView.swift`：

- `ScrollView` + `LazyVGrid(columns: [GridItem(.adaptive(minimum: iconCellSize(for: app.settings.iconSize)), spacing: 12)], spacing: 12)`。
- 单元格：正方形缩略图区（`ThumbnailProvider` 128 档，回退 `IconProvider`），下方名称两行居中、`.truncationMode(.middle)`。
- 单击选中（`browser.updateSelection([entry.url], in: columnID)`），双击 `app.actions.open(entry, in: browser)`。
- 方向键：按当前网格列数换算索引；上/下 ±列数，左/右 ±1，边界忽略。
- 空状态/错误状态与列表一致。

- [ ] **Step 4: 运行测试与编译**

Run: 测试命令，然后 `xcodebuild ... build`
Expected: `FileListFormattingTests passed`、`** BUILD SUCCEEDED **`

- [ ] **Step 5: 提交**

```bash
git add FileManage/Views/IconGridView.swift FileManage/Views/FileListFormatting.swift Tests/FileListFormattingTests.swift
git commit -m "feat: add icon grid view with content thumbnails"
```

---

### Task 10: 画廊视图

**Files:**
- Create: `FileManage/Views/GalleryView.swift`

**Interfaces:**
- Consumes: `ThumbnailProvider`（1024 档）、`FileContextMenu`
- Produces: `struct GalleryView: View`

- [ ] **Step 1: 实现画廊视图**

结构：

```swift
VStack(spacing: 0) {
    previewArea          // 弹性高度，1024 档缩略图或大号系统图标
    infoBar              // 名称 · 大小 · 修改日期
    Divider()
    thumbnailStrip       // 高 96，横向 ScrollView
}
```

- 预览区：有选中项时显示缩略图（`aspectRatio(contentMode: .fit)`），无缩略图回退 `IconProvider` 图标放大到 96；无选中项显示"未选择项目"。
- 信息条：`listSizeText` / `listDateText` / `listKindText` 复用 Task 8 的函数。
- 缩略图条：`ScrollViewReader` + `LazyHStack`，单元格 96×72，当前项 `RoundedRectangle` 描边 `Color.accentColor`；`.onChange(of: selection)` 时 `proxy.scrollTo(url, anchor: .center)`。
- 键盘：左右方向键切换选中项（在当前 `browser.columns[0].entries` 的可见顺序里移动），空格快速查看。
- 空目录/错误状态与列表一致。

- [ ] **Step 2: 编译**

Run: `xcodebuild ... -configuration Debug -derivedDataPath build build`
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 3: 提交**

```bash
git add FileManage/Views/GalleryView.swift
git commit -m "feat: add gallery view with large preview and thumbnail strip"
```

---

### Task 11: 视图分发、工具栏与菜单

**Files:**
- Create: `FileManage/Views/ViewModeMenu.swift`
- Create: `FileManage/Views/DirectoryContentView.swift`
- Modify: `FileManage/Views/DetailView.swift`
- Modify: `FileManage/Views/DualPaneBrowserView.swift:56-112`
- Modify: `FileManage/App/FileManageCommands.swift`
- Modify: `FileManage/Views/ContentView.swift:85-125`
- Test: `Tests/ViewModeTests.swift`（追加可用视图过滤用例）

**Interfaces:**
- Consumes: Task 4 的 `BrowserModel.setViewMode(_:)` / `setSortKey(_:)` / `toggleSortDirection()`
- Produces:
  - `func availableViewModes(isDualPane: Bool) -> [ViewMode]`（放在 `Models/ViewMode.swift`，纯函数、无 UI 依赖，供菜单与测试共用）
  - `func modeShortcutIndex(_ mode: ViewMode) -> Int`（同上：icons=1、list=2、columns=3、gallery=4，双栏隐藏分栏时其余编号不变）
  - `struct ViewModeMenu: View`
  - `struct DirectoryContentView: View`，`init(browser:tab:pane:)`
  - `BrowserCommandActions` 新增 `setViewMode: (ViewMode) -> Void`、`setSortKey: (FileSortKey) -> Void`、`toggleSortDirection: () -> Void`、`currentViewMode: ViewMode`、`currentSortKey: FileSortKey`、`currentSortAscending: Bool`、`isDualPane: Bool`

- [ ] **Step 1: 追加失败测试**

在 `Tests/ViewModeTests.swift` 的 `main()` 末尾加：

```swift
assert(availableViewModes(isDualPane: false) == [.icons, .list, .columns, .gallery],
       "非双栏应提供四种视图")
assert(availableViewModes(isDualPane: true) == [.icons, .list, .gallery],
       "双栏应隐藏分栏视图")
```

- [ ] **Step 2: 运行确认失败**

Run: 同 Task 2 Step 2 的命令，另加 `FileManage/Models/ViewMode.swift`（已包含）。
Expected: 编译失败，`cannot find 'availableViewModes' in scope`。

- [ ] **Step 3: 实现视图分发与菜单**

在 `Models/ViewMode.swift` 追加（纯函数，便于 `ViewModeTests` 直接编译）：

```swift
func availableViewModes(isDualPane: Bool) -> [ViewMode] {
    isDualPane ? [.icons, .list, .gallery] : ViewMode.allCases
}

func modeShortcutIndex(_ mode: ViewMode) -> Int {
    switch mode {
    case .icons: 1
    case .list: 2
    case .columns: 3
    case .gallery: 4
    }
}
```

`Views/ViewModeMenu.swift`：

```swift
struct ViewModeMenu: View {
    @Environment(AppState.self) private var app

    private var tab: TabItem { app.tabManager.activeTab }
    private var browser: BrowserModel { app.browser }

    var body: some View {
        Menu {
            ForEach(availableViewModes(isDualPane: tab.isDualPane), id: \.self) { mode in
                Button {
                    browser.setViewMode(mode)
                } label: {
                    Label(mode.title, systemImage: mode.symbolName)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: browser.viewMode.symbolName)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换视图")
    }
}
```

`DirectoryContentView.swift`：

```swift
struct DirectoryContentView: View {
    @Environment(AppState.self) private var app
    let browser: BrowserModel
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil

    var body: some View {
        switch browser.viewMode {
        case .list:
            FileListView(browser: browser, tab: tab, pane: pane)
        case .icons:
            IconGridView(browser: browser, tab: tab, pane: pane)
        case .columns:
            ColumnBrowserView(browser: browser)
        case .gallery:
            GalleryView(browser: browser, tab: tab, pane: pane)
        }
    }
}
```

`DetailView`：`ColumnBrowserView` 换成 `DirectoryContentView(browser: app.tabManager.activeTab.leftBrowser)`；工具栏 `primaryAction` 最前面插入 `ViewModeMenu()`。

`DualPaneBrowserView.PaneView` 中把 `BrowserColumnView(...)` 换成 `DirectoryContentView(browser: browser, tab: tab, pane: pane)`（保留 `paneBanner` 与焦点边框）。

`FileManageCommands`：用 `CommandGroup(before: .sidebar)` 插入视图与排序：

```swift
CommandGroup(before: .sidebar) {
    ForEach(availableViewModes(isDualPane: actions?.isDualPane ?? false), id: \.self) { mode in
        Toggle(mode.title, isOn: Binding(
            get: { actions?.currentViewMode == mode },
            set: { _ in actions?.setViewMode(mode) }
        ))
        .keyboardShortcut(KeyEquivalent(Character("\(modeShortcutIndex(mode))")), modifiers: [.command, .option])
        .disabled(actions == nil)
    }
    Divider()
    Picker("排序方式", selection: Binding(
        get: { actions?.currentSortKey ?? .name },
        set: { key in actions?.setSortKey(key) }
    )) {
        ForEach(FileSortKey.allCases, id: \.self) { key in
            Text(key.title).tag(key)
        }
    }
    .disabled(actions == nil)

    Toggle("升序", isOn: Binding(
        get: { actions?.currentSortAscending ?? true },
        set: { _ in actions?.toggleSortDirection() }
    ))
    .disabled(actions == nil)
    Divider()
}
```

`modeShortcutIndex`：icons=1、list=2、columns=3、gallery=4。注意双栏时 `columns` 不出现，但其余三项的快捷键编号保持不变。

`ContentView.commandActions` 补：

```swift
result.setViewMode = { mode in
    guard mode != .columns || !app.tabManager.activeTab.isDualPane else { return }
    app.browser.setViewMode(mode)
}
result.setSortKey = { app.browser.setSortKey($0) }
result.toggleSortDirection = { app.browser.toggleSortDirection() }
result.currentViewMode = app.browser.viewMode
result.currentSortKey = app.browser.sortDescriptor.key
result.currentSortAscending = app.browser.sortDescriptor.ascending
result.isDualPane = app.tabManager.activeTab.isDualPane
```

- [ ] **Step 4: 运行测试与编译**

Run: 测试命令，然后 `xcodebuild ... build`
Expected: `ViewModeTests passed`、`** BUILD SUCCEEDED **`

- [ ] **Step 5: 提交**

```bash
git add FileManage/Views/ViewModeMenu.swift FileManage/Views/DirectoryContentView.swift \
  FileManage/Views/DetailView.swift FileManage/Views/DualPaneBrowserView.swift \
  FileManage/App/FileManageCommands.swift FileManage/Views/ContentView.swift \
  Tests/ViewModeTests.swift
git commit -m "feat: wire view switching into toolbar, menu and dual pane"
```

---

### Task 12: 实时刷新覆盖展开树

**Files:**
- Modify: `FileManage/Views/ContentView.swift:70-81`
- Modify: `FileManage/App/AppState.swift:167-179`

**Interfaces:**
- Consumes: `BrowserModel.expandedDirectories`、`BrowserModel.reloadExpandedSubtree(_:)`
- Produces: 无新接口

- [ ] **Step 1: 把展开目录纳入监听**

`ContentView.watchedDirectories` 的内层循环后加入：

```swift
for directory in browser.expandedDirectories {
    paths.insert(directory.path)
}
```

- [ ] **Step 2: 变化时刷新展开节点**

`AppState.directoriesDidChange` 的列循环之后加入：

```swift
for directory in browser.expandedDirectories {
    let resolved = directory.resolvingSymlinksInPath().canonicalFilePath
    guard changedDirectories.contains(resolved) else { continue }
    DirectoryLoader.shared.invalidate(directory)
    browser.reloadExpandedSubtree(directory)
}
```

- [ ] **Step 3: 编译**

Run: `xcodebuild ... -configuration Debug -derivedDataPath build build`
Expected: `** BUILD SUCCEEDED **`

> 被删除的展开节点在 Task 5 的 `reloadExpandedSubtree` 失败分支中已经会自我移除，这里只需触发刷新。

- [ ] **Step 4: 手动验证**

1. 列表视图展开一个子目录。
2. 在访达里往该子目录拖入一个新文件。
3. 回到应用，展开节点应在 1 秒内出现新文件。
4. 删除展开的子目录本身，该节点应从树中消失，不残留 loading 行。

- [ ] **Step 5: 提交**

```bash
git add FileManage/Views/ContentView.swift FileManage/App/AppState.swift FileManage/Models/BrowserModel.swift
git commit -m "feat: refresh expanded directory tree on file system changes"
```

---

### Task 13: 文档与全量验证

**Files:**
- Modify: `README.md`

- [ ] **Step 1: 更新 README**

功能列表加入：四种视图模式（图标 / 列表 / 分栏 / 画廊）、列头排序、文件夹就地展开、缩略图。
快捷键表加入：`⌥⌘1` 图标视图、`⌥⌘2` 列表视图、`⌥⌘3` 分栏视图、`⌥⌘4` 画廊视图。
已知限制更新：删除任何与"只有分栏视图"相关的表述。

- [ ] **Step 2: 全量构建**

Run:

```bash
xcodebuild -project FileManage.xcodeproj -scheme FileManage \
  -configuration Release -derivedDataPath build-release build
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 3: 运行全部独立测试**

对以下文件逐个编译运行（依赖集见各任务）：

- `Tests/FileMetadataTests.swift`
- `Tests/ViewModeTests.swift`
- `Tests/DirectoryViewStateTests.swift`
- `Tests/BrowserModelViewTests.swift`
- `Tests/BrowserTreeTests.swift`
- `Tests/ThumbnailProviderTests.swift`
- `Tests/FileListFormattingTests.swift`

Expected: 每个都打印 `... passed`。

- [ ] **Step 4: 手动验收清单**

- 四种视图切换；每种视图下选中、双击、右键、空格、Return 正常。
- 列表四列排序 × 升降序；文件夹始终在前。
- 列表三角展开两级，展开项可 ⌘C、可空格预览、可拖拽。
- 同一文件夹切走再回来，视图与排序保持；不同文件夹互不影响。
- 双栏左右分别设为列表与画廊；双栏下菜单里没有"分栏视图"。
- 空目录、无权限目录、超长中文文件名显示正常。
- 外部新增/删除文件后，根目录与展开节点均自动刷新。

- [ ] **Step 5: 提交**

```bash
git add README.md
git commit -m "docs: document view modes and sorting"
```
