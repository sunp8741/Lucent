# 访达式视图模式与排序 设计文档

日期：2026-11-01
状态：待批准

## 1. 背景与意图

FileManage 目前只有一种浏览形态：横向多列逐级展开（`ColumnBrowserView`），双栏模式只是把每栏压成一列。用户希望在保留这一特色的同时，把默认体验改成与访达一致：单窗格浏览，通过工具栏下拉在**图标 / 列表 / 分栏 / 画廊**四种视图间切换，并且文件夹内容可以按名称、修改日期、大小、种类排序。

关键诉求（用户原话归纳）：

1. 视图切换做成访达式的下拉（图 1 的胶囊按钮 + 图 2 的四种选项）。
2. **多层级展开的分栏不再是默认行为**，降级为四种视图之一。
3. 列表视图带列头，点击列头排序（图 3，QSpace 形态）。
4. 列表视图的文件夹支持三角就地展开（用户明确要求保留）。
5. 默认视图为**列表**。
6. 图标视图与画廊视图使用**文件内容缩略图**，不是统一系统图标。
7. 视图模式与排序**按文件夹记忆**：同一个文件夹下次打开保持上次的样子，新文件夹用默认值。

## 2. 目标

- 打开应用看到的默认形态是单窗格列表，双击进入文件夹，`⌘↑` 回上级，路径栏可跳转。
- 四种视图可从工具栏、菜单、快捷键切换。
- 列表视图：列头排序、三角就地展开、多选、拖拽、右键菜单与现有功能完全一致。
- 图标视图：自适应网格、内容缩略图、双击进入、方向键导航。
- 画廊视图：上方大预览、下方缩略图条、左右键切换。
- 分栏视图：现有行为完整保留（单击文件夹向右追加一列）。
- 排序对所有视图生效；分栏视图内各列共用同一排序规则。
- 双栏模式下左右两栏各自独立记忆视图与排序。
- 外部文件变化时，展开的子目录也会自动刷新。

## 3. 非目标

- 不做"排列方式"（Arrange by，把文件夹混入文件流）——只做"排序方式"。
- 不做视图选项面板（访达的「显示视图选项」浮层）。
- 不做标签页级的独立视图切换历史。
- 不做分栏视图内每一列各自排序。
- 不改动现有的文件操作、剪贴板、撤销、批量重命名、解压缩逻辑。

## 4. 反目标

- 视图切换引入两套并行的目录状态模型（详见方案 B）。
- 为支持新视图而重写 `FileActions`、`UndoHistory`、`FileClipboard`。
- 新视图与分栏视图在选中、拖拽、右键菜单上出现行为差异。

## 5. 约束

- 部署目标 macOS 26.0，Swift 5，SwiftUI。
- `DirectoryLoader` 是唯一目录读取入口，带 `NSCache`（128 项）。
- 选中状态只存在于 `BrowserModel.Column.selection`（`Set<URL>`）。
- `AppState.browser` 是从活动标签的活动栏派生的计算属性；双栏下活动栏由 `TabItem.activePane` 决定。
- 菜单动作通过 `FocusedValue` 的 `BrowserCommandActions` 传递。
- `⌘1`～`⌘9` 已被"选择标签页 1～9"占用，视图快捷键必须避让。
- 现有 `DirectoryLoader.load` 的排序是硬编码的"文件夹优先 + 本地化名称"。

## 6. 方案

### A. 在现有模型上加一层（已选）

`BrowserModel` 继续做唯一目录状态，新增 `viewMode`、`sortDescriptor`、展开树状态。非分栏视图只渲染第一列；分栏视图渲染全部列。新增三个视图文件，缩略图独立成服务。

- 代价：单视图时 `columns` 的多列语义冗余。
- 收益：导航、历史、选中、刷新、文件操作、拖拽、撤销、FSEvents 全部原样复用，回归面最小。

### B. 抽统一的目录模型

把"目录内容 + 排序 + 选中"抽成独立 ViewModel，四种视图平级消费，`BrowserModel` 退化为列容器。

- 代价：导航、历史、选中、刷新、文件操作全部重写，几千行交互细节重新验证。
- 结论：长期干净，但对当前功能量不划算，不选。

### C. 先做三种视图，画廊后置

同样走 A 的架构，本轮只交付列表 + 图标 + 分栏。

- 收益：提前一轮可用。
- 代价：画廊与列表/图标共用同一套选中与导航状态，拆轮要两次改工具栏与状态层。
- 结论：用户选择一次做完，不选。

## 7. 设计

### 7.1 视图模式

新增 `ViewMode`（`Models/ViewMode.swift`）：

```swift
enum ViewMode: String, CaseIterable, Codable, Sendable {
    case icons, list, columns, gallery
}
```

顺序即菜单顺序：图标、列表、分栏、画廊。新目录默认 `.list`。

`BrowserModel` 新增：

```swift
var viewMode: ViewMode
var sortDescriptor: FileSortDescriptor
```

`BrowserModel` 持有 `AppSettings`（构造参数，默认 `.shared`），在 `navigate` 时按目标路径读取持久化状态；用户切换视图或排序时写回。

**从分栏视图切出的语义（已决定）**：以**活动列**为准。当 `viewMode == .columns` 且 `columns.count > 1` 时切换到其他视图，把活动列当作新的当前目录：

1. `rootURL` 设为活动列的 URL，`columns` 重置为以该 URL 的单个 `Column`（保留当前选中项）。
2. **不新增历史记录**：把 `history[historyIndex]` 就地改写为新目录，而不是 append。这样 `⌘[` 仍回到切换前的上一站，`⌘]` 回到切换后的目录。
3. 视图与排序记忆改按新目录读写。

切回分栏视图时从该目录重新开始，原来的列栈不保留。

列展开条件改为：

```swift
// updateSelection 中
guard allowsColumnExpansion, viewMode == .columns else { return }
```

`allowsColumnExpansion` 保留，继续只由双栏模式控制（双栏时 `false`）。

`TabItem` 的 `browser` 计算属性、`AppState.browser`、`ContentView` 的动作分发均不需要改动。

### 7.2 视图与排序的记忆

新增 `DirectoryViewState`（`Models/ViewMode.swift`）：

```swift
struct DirectoryViewState: Codable, Equatable, Sendable {
    var viewMode: ViewMode = .list
    var sortKey: FileSortKey = .name
    var sortAscending: Bool = true
    var lastUsed: Date = .now
}
```

`AppSettings` 新增：

```swift
private(set) var directoryStates: [String: DirectoryViewState]   // key: 标准路径
func viewState(for url: URL) -> DirectoryViewState
func updateViewState(for url: URL, _ mutate: (inout DirectoryViewState) -> Void)
```

- 存储：`UserDefaults` JSON，key `settings.directoryViewStates`。
- 上限 500 条；超出时按 `lastUsed` 淘汰最旧的。
- **记忆粒度是 `BrowserModel.rootURL`**（标签的根目录），不是分栏视图里的每一列。
- 展开状态**不持久化**：关闭标签或重启后折叠，与访达一致。

**冲突规则（已决定）：会话内独立，跨启动共享最后写入。**

- `BrowserModel` 只在 `navigate` 时读取一次该路径的状态并应用到自身，之后**不订阅**其他实例的修改。
- 用户修改视图或排序时写回 `AppSettings`，覆盖该路径的旧记录。
- 因此双栏左右、两个标签、两个窗口同时打开同一文件夹时，各自保持自己的视图，互不干扰；关闭重开后以最后一次写入为准。
- 实现要求：`AppSettings.directoryStates` 必须是 `@ObservationIgnored` 并通过方法读写，不能让 `BrowserModel` 对全局状态建立可观察依赖，否则另一栏的写入会触发本栏重绘。

### 7.3 数据层

`FileEntry` 新增字段：

```swift
let fileSize: Int64?          // 目录为 nil
let modificationDate: Date?
let contentType: UTType?
```

`DirectoryLoader.load` 的 `resourceKeys` 增加 `.fileSizeKey`、`.contentModificationDateKey`、`.contentTypeKey`。读取后仍按"文件夹优先 + 本地化名称"排序作为缓存中的确定顺序，排序在 `BrowserModel` 侧应用，缓存与排序解耦。

性能：`resourceValues` 已经是逐条调用，增加三个 key 不会改变调用次数；单次目录读取开销增加约 10%～20%，可接受。

### 7.4 排序

`Models/FileSorting.swift`：

```swift
enum FileSortKey: String, CaseIterable, Codable, Sendable {
    case name, modificationDate, size, kind
}

struct FileSortDescriptor: Codable, Equatable, Sendable {
    var key: FileSortKey = .name
    var ascending: Bool = true
}

func sortFileEntries(_ entries: [FileEntry], by descriptor: FileSortDescriptor) -> [FileEntry]
```

规则：

1. **文件夹始终排在文件之前**，排序方向只作用于同一分组内。
2. `name`：`localizedStandardCompare`。
3. `modificationDate`：早 → 晚（升序）。
4. `size`：小 → 大；目录无大小，已在分组内隔离。
5. `kind`：`contentType.localizedDescription`，其次扩展名，**其次名称**。
6. 主键相等时一律按名称升序兜底，保证顺序稳定。

列头交互：点击未排序列 → 该列升序；点击当前排序列 → 反转方向。名称列默认升序。

`BrowserModel` 在 `load` 完成、`refreshDirectory` 完成、以及排序变化时对 `columns[i].entries` 就地重排（不重新读盘）。

### 7.5 列表视图（`Views/FileListView.swift`）

结构：

```
VStack(spacing: 0)
├─ 列头行（自绘，可点击排序，列宽可拖拽）
└─ List（扁平行数组）
```

- 列头：名称（弹性，最小 160）、修改日期（130）、大小（90）、种类（110）。列宽可拖拽调整，宽度状态仅会话内保存。
- 行内容：三角（仅文件夹）＋ 缩略图/系统图标（16/20/24，沿用 `IconSize`）＋ 名称 ＋ 修改日期 ＋ 大小 ＋ 种类。
- 修改日期显示为 `今天 12:03` / `昨天` / `2026年10月31日` 风格；大小用 `ByteCountFormatter`，文件夹显示 `--`；种类用 `UTType.localizedDescription`。
- 选中：`List(selection:)` 绑定到 `BrowserModel.Column.selection`，多选、拖拽、右键菜单均复用现有逻辑（见 7.7）。
- 三角展开：点击后调用 `browser.toggleExpanded(url)`。

#### 展开树

`BrowserModel` 新增：

```swift
private(set) var expandedDirectories: Set<URL>       // 可观察，用于 FSEvents 监听
@ObservationIgnored private var childEntries: [URL: [FileEntry]]
@ObservationIgnored private var expandedEntriesIndex: [URL: FileEntry]

func toggleExpanded(_ url: URL)
func isExpanded(_ url: URL) -> Bool
func children(of url: URL) -> [FileEntry]?
func reloadExpandedDescendants(under path: String)
```

**扁平化在模型层完成，不在视图层。** `BrowserModel` 提供：

```swift
struct VisibleRow: Identifiable {
    enum Content { case entry(FileEntry); case loading(URL) }
    let content: Content
    let depth: Int
    var id: String   // entry 用 URL.path，loading 用 "loading:" + URL.path
}

var visibleRows: [VisibleRow]       // root entries + 所有展开节点的子项，按展开顺序
var visibleEntries: [FileEntry]     // 只含已加载的条目，供选中解析与操作使用
```

列表视图直接渲染 `visibleRows`。

**展开出来的子项是一等公民（已决定）。** 这意味着模型里所有"当前可见条目"的解析都要走 `visibleEntries`，而不是 `columns[i].entries`：

| 位置 | 现状 | 改为 |
|------|------|------|
| `activeSelection` | 只在 `column.entries` 里找 | 找不到时回退到 `expandedEntriesIndex` |
| `activeSelectionURLs` | 按 `column.entries` 顺序 | 按 `visibleEntries` 顺序 |
| 拖拽 `draggedURLs` | 用 `column.entries` 过滤选中项 | 用 `visibleEntries` 过滤 |
| `AppState.beginRenaming` 的批量判定 | 用 `column.entries` 过滤 | 用 `visibleEntries` 过滤 |
| 状态栏、QuickActionBar、空格/Return、⌘C | 依赖 `activeSelection` | 自动跟随，无需改动 |

- 展开时若子目录未加载，`toggleExpanded` 触发异步读取并先插入一个 `isLoading` 占位行（`FileEntry` 之外的独立行类型，仅在 `visibleRows` 中出现）。
- 子目录数据复用 `DirectoryLoader`；若出现缓存挤压再拆分独立缓存。
- 折叠时保留已加载数据，下次展开即时显示；`FSEvents` 触发刷新时清除该节点及其子树缓存并重新读取。
- 进入另一个目录（`navigate`）时清空 `expandedDirectories`、`childEntries` 与 `expandedEntriesIndex`。
- 图标视图与画廊视图不渲染展开树，`visibleRows` 在这些视图下退化为 `column.entries`。

#### 键盘

- `↑ / ↓`：移动选中项（List 原生支持）。
- `→`：文件夹展开；已展开或无子项时进入文件夹。
- `←`：已展开则折叠；否则回上级目录。
- `空格`：快速查看；`Return`：打开。沿用现有行为。

### 7.6 图标视图（`Views/IconGridView.swift`）

- `ScrollView` + `LazyVGrid(columns: [GridItem(.adaptive(minimum: cellSize))])`。
- 单元格尺寸：小 88、中 112、大 144（含名称两行）。
- 缩略图区域：正方形，圆角 6；内容为 `ThumbnailProvider` 结果，未就绪时回退 `IconProvider` 系统图标。
- 名称：两行，居中，`lineLimit(2)`。
- 选中：单击选中（`⌘` 切换多选，`⇧` 范围选择），双击进入文件夹或打开文件。
- 键盘方向键：按网格列数计算上下左右，`onKeyPress` 自行实现。
- 拖拽、右键菜单、`空格`/`Return` 同列表视图。

### 7.7 交互一致性

新增一个共用修饰器 `fileItemActions(entry:browser:)`（`Views/`），把以下逻辑一次性挂到列表行、图标格、画廊缩略图、分栏行：

- 右键菜单（复用 `BrowserColumnView` 现有的 `contextMenu(for:)`，抽成独立的 `FileContextMenu` 视图）
- 拖拽（`FileDragItem.provider`）
- 放置（`acceptDrop`）
- 双击打开
- 快捷键（空格、Return）

分栏视图改为使用同一套 `FileContextMenu`，消除两套菜单代码。

**我的决定：把 `BrowserColumnView` 里的右键菜单与拖放逻辑抽到 `Views/FileItemActions.swift`，四个视图共用。**

### 7.8 分栏视图

- 保留 `ColumnBrowserView` 与 `BrowserColumnView`。
- 显示条件由 `viewMode == .columns` 决定。
- 排序：所有列的 `entries` 按同一 `sortDescriptor` 排。
- 列宽、焦点、方向键行为不变。

### 7.9 画廊视图（`Views/GalleryView.swift`）

- 上方大预览区（`VStack` 弹性高度）：`ThumbnailProvider` 的 1024px 缩略图，居中，`aspectRatio(.fit)`；不可预览类型显示大号系统图标 + 文件名。
- 文件信息条：名称、大小、修改日期，一行。
- 下方缩略图条：高 96，横向 `ScrollView`，单元格 96×72，当前项描边高亮；滚动时自动把当前项滚入视野。
- 左右方向键切换选中项，空格快速查看。
- 空白区域（无选中项）显示"未选择项目"。

### 7.10 缩略图服务（`Services/ThumbnailProvider.swift`）

```swift
@MainActor
enum ThumbnailProvider {
    static func thumbnail(for url: URL, size: CGFloat) async -> NSImage?
}
```

- 底层 `QLThumbnailGenerator`（`QuickLookThumbnailing`）。
- 缓存：`NSCache<NSString, NSImage>`，key 为 `路径|尺寸`，`countLimit = 2000`，`totalCostLimit = 128MB`。
- 并发生成上限 4，超出排队；用 `actor ThumbnailQueue` 控制。
- 文件夹、包、不可预览类型直接返回 `nil`，视图回退系统图标。
- 尺寸归一到三档：64（列表）、128（图标）、1024（画廊），避免缓存碎片。
- 视图侧使用 `@State` + `.task(id: url)` 加载，避免列表滚动时的重复请求。

### 7.11 工具栏与菜单

**工具栏**（`DetailView`）：

- 在 `primaryAction` 组最前面插入 `ViewModeMenu`。
- 外观：胶囊背景 + 当前视图图标 + `chevron.up.chevron.down`（图 1 形态），点击展开 `Menu`（图 2 形态）。
- 菜单项：图标视图、列表视图、分栏视图、画廊视图，当前项打勾。
- 双栏时按钮作用于 `app.browser`（活动栏）。

**菜单**（`FileManageCommands`）：使用 `CommandGroup(before: .sidebar)` 把视图切换与排序插入**系统已有的「显示」菜单**顶部。不要新建 `CommandMenu("显示")`——那会产生两个同名顶级菜单。

- 图标视图 `⌥⌘1`
- 列表视图 `⌥⌘2`
- 分栏视图 `⌥⌘3`
- 画廊视图 `⌥⌘4`
- 分隔线
- 排序方式 ▸ 名称 / 修改日期 / 大小 / 种类（当前项打勾）
- 升序 / 降序
- 分隔线

`BrowserCommandActions` 新增 `setViewMode: (ViewMode) -> Void`、`setSortKey: (FileSortKey) -> Void`、`toggleSortDirection: () -> Void`、`currentViewMode`、`currentSortKey`、`currentSortAscending`、`canChangeView`。

**我的决定：视图快捷键使用 ⌥⌘1～⌥⌘4，标签页的 ⌘1～⌘9 保持不变。**

### 7.12 双栏

- `DualPaneBrowserView.PaneView` 按 `browser.viewMode` 分发到四种视图，`columns` 模式下维持现状。
- 左/右栏各自持有 `viewMode` 与排序，互不影响。
- **双栏时不提供分栏视图（已决定）**：`ViewModeMenu` 与「显示」菜单在 `tab.isDualPane` 时过滤掉 `.columns`；`setViewMode(.columns)` 在双栏下直接忽略。
- 开启双栏时，若任一栏当前是 `.columns`，自动切到 `.list`，走 7.1 的切换语义（以该栏的活动列为准）。
- 关闭双栏时不做反向切换：两栏都停留在各自当前的视图。
- 拖动复制、跨栏复制、活动栏高亮不变。

### 7.13 实时刷新

`ContentView.watchedDirectories` 在原有"每个标签、每栏、每列"的基础上，追加 `browser.expandedDirectories`。

`AppState.directoriesDidChange` 处理时：

- 命中 `columns` 中的目录 → 现有逻辑（失效缓存 + `refreshDirectory`）。
- 命中展开树中的目录 → 清除该节点及其子树缓存并重新读取。

### 7.14 设置

本轮不新增设置项。`IconSize` 继续控制列表行与图标网格的图标尺寸。排序与视图记忆无需用户配置。

## 8. 兼容与迁移

- 已有 `UserDefaults` 不含 `directoryViewStates`，首次读取返回默认 `.list` + 名称升序。
- `BrowserModel.Column` 结构不变，`FileEntry` 新增字段全部为可选，现有测试构造 `FileEntry` 的地方需要补参数（提供默认值以减小改动面）。
- 双栏状态仍不跨进程持久化（现状），本轮不改变。
- 菜单："浏览"菜单里的"切换双栏模式"保持不动。

## 9. 测试

新增 `Tests/ViewModeTests.swift`：

1. 排序：名称/日期/大小/种类 × 升/降序，文件夹优先；相等时名称兜底。
2. `AppSettings.viewState(for:)` 读写与上限淘汰。
3. 展开树扁平化：多级展开后的行顺序、深度、折叠后回退。
4. `viewMode != .columns` 时选中文件夹不追加列。
5. 视图切换后 `sortDescriptor` 保持。

需要同步更新的现有测试：所有构造 `FileEntry` 的测试文件（若新增参数无默认值）。

手动验证清单：

- 四种视图切换、各视图的选中/双击/拖拽/右键/空格预览。
- 列表列头排序（四列 × 双向）、展开多级子目录、外部新增文件后展开节点自动刷新。
- 同一文件夹切走再回来保持视图与排序；不同文件夹各自独立。
- 双栏左右不同视图、跨栏复制。
- 默认新文件夹为列表视图。

## 10. 留给建造者

- 列表列头的拖拽列宽实现方式（自绘 `HStack` + 拖拽手势，或 `Table`）。
- 图标视图方向键导航的具体索引计算。
- 画廊缩略图条的滚动动画与选中同步细节。
- `childEntries` 缓存是复用 `DirectoryLoader` 还是独立缓存（默认先复用）。
- 视图切换是否需要过渡动画（默认不加）。
- 无选中项时画廊视图的占位文案。

## 11. 我的决定（请一并确认）

| 决定 | 理由 |
|------|------|
| 视图快捷键用 ⌥⌘1～⌥⌘4 | ⌘1～⌘9 已被标签页占用 |
| 展开状态不跨启动持久化 | 访达同样不保留，且免去状态膨胀 |
| 文件夹在所有排序中始终排最前 | 与现有行为一致，避免用户困惑 |
| 排序与视图记忆绑定 `rootURL` | 分栏视图内多列共享一套排序，避免每列一套的复杂度 |
| 右键菜单与拖放抽成共用组件 | 四视图行为一致，避免复制粘贴 |
| 缩略图尺寸归一到 64/128/1024 | 控制缓存碎片 |
| 视图菜单并入系统「显示」菜单 | 避免两个同名顶级菜单 |
| 从分栏切出以活动列为准，不新增历史 | 你在看什么就继续看什么；`⌘[` 仍能回到切换前 |
| 展开子项与普通行完全同权 | 否则会出现"展开的文件复制不了"的半残状态 |
| 双栏隐藏分栏选项 | 半屏宽下分栏退化成单列，是无意义的选项 |
| 记忆冲突用「会话内独立、跨启动共享」 | 双栏互不干扰，又不必给状态加窗格标识 |
