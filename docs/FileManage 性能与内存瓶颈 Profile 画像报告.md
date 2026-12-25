# FileManage 性能与内存瓶颈画像（Profile）分析报告

- **任务**：查看当前软件（FileManage，macOS 原生 SwiftUI 文件管理器）存在的性能、内存问题并解决。
- **当前阶段**：工作流「Performance optimization」第 2 步 **Profile**（仅执行真实 Profiler/内存图采样与源码热点定位，**未修改任何项目文件**，仓库工作区保持完全干净）。
- **前置基线**：参见 Baseline 报告 [FileManage 性能与内存 Baseline 基线测量报告](kettu://artifact/art_01MAKMDR2GP6VVHP6Z58MAYXQQ)（提交 `5f7835d` / `e9e202a`）。
- **分析工具与采样方法**：
  - **CPU 采样**：`xctrace record --template 'Time Profiler'`（1 kHz，完整 DWARF `.dSYM` 符号化）覆盖 5 个核心组件场景（`selection-main-thread`、`search-ingest`、`dir-sort-load`、`search-scan`、`browser-nav`）及真实隔离 Release 应用 `app-launch-20k`（bundle ID `dev.sunpeng.FileManage.Bench`，全程未触碰用户 `/Applications/FileManage.app`）。
  - **堆内存与 VM 区域画像**：对运行态真实 App（`app-launch-20k` vs `app-launch-1k`）及组件进程（125,000 条 `DirectoryLoader` 缓存、`syntax-markdown` 渲染后）执行 `vmmap -summary`、`vmmap` 与 `heap --sortBySize`。
  - **泄漏与引用链追踪**：在 `MallocStackLogging=lite` 下运行真实 App `app-window-churn`，使用 `leaks --outputGraph` 导出完整 21.68 MB `.memgraph`，离线执行 `heap`、`leaks --traceTree`、`leaks --trace` 与 `malloc_history` 定位所有根引用链与精确分配调用栈。

---

## 1. 瓶颈优先级总览（按实测成本占比与用户影响排序）

本轮通过真实 Profiler 与 `.memgraph` 证实了 **7 项核心瓶颈**，其中包含 **3 项仅凭静态读代码极难准确预判的重大根因发现**：
1. **`app-launch-20k` 635 MB 内存与 4.8 s 启动耗时**：**92.5% 主线程 CPU 与 +532 MB 内存中的 ~85%** 均来自 `FileListView` 中 SwiftUI `List` 虚拟化彻底失效（`ForEachList.appendViewIDs` 同步物化全部 **20,200 行**视图树、`AttributeGraph` 子图、观察者与 `NSImage`）。
2. **`app-window-churn` 100% 窗口泄漏存在第二条隐蔽强引用链**：除已知的 `AppWindows.shared.entries` 外，`.memgraph` + `malloc_history` 揪出 `FileListView.swift:237` 的 **`ListAnchorReader.AnchorView` 闭包自循环**（`AnchorView` → `onWindowReady` → `FileListView` 闭包上下文 → `@State StoredLocation<NSView?>` → `AnchorView`，且同时强持有 `AppState` 与 `BrowserModel`）。**若只修 `AppWindows.swift`，8/8 窗口仍将 100% 泄漏！**
3. **`DirectoryLoader` 缓存 1,307 B/项与冷加载 489 ms**：堆中 **62% 内存（~100 MB / 162 MB）** 被 `contentsOfDirectory` 挂在每个 `NSURL` 上未释放的 `_FileCache` + 3 个 `CFDictionary` + 缓存字符串吞噬；冷加载 **51.8% CPU** 消耗在 `.tagNamesKey` 逐文件查询 DesktopServices / Metadata 扩展属性；`visibleRows` 154 ms 卡顿源于 `BrowserModel.swift:295` 在判断 `expandedDirectories` 之前就对全部 20,200 项调用 `standardizedFileURL`。

| 排名 | 瓶颈模块 | 主导指标与基线中位数 | 实测成本占比（Profiler / Heap 证据） | 目标值 | 预计优化后 |
|---:|---|---|---|---|---|
| **#1** | `FileListView` 列表虚拟化失效 + 图标按 URL 缓存 | 20k 启动 **4,797 ms** / 驻留 **634.1 MB** | 占 `app-launch-20k` 主线程 CPU **92.5%**；占 20k 相对 1k 内存增量（+532 MB）的 **~85%+**（20,200 行全量物化） | <1,500 ms / <200 MB | ~600–900 ms / ~110–150 MB |
| **#2** | `SearchSession` 每 64 条在主线程全量重排 | 搜索墙钟 **15,433 ms** / 主线程停滞 **14,675 ms** | `SearchSession.resort()` 占全进程 CPU **72.0%**、占主线程 CPU **96.5%**（313 批全量排序） | <3,000 ms / <1,000 ms | ~1.2–1.8 s / <50 ms |
| **#3** | 选中派生 O(N·S) 与 `visibleRows` 无条件 `standardizedFileURL` | 单选 body 读取 **1,685 ms** / 10 选 **2.8–3.3 s** / `visibleRows` **154 ms** | `URL.standardizedFileURL` 独占 `selection-main-thread` **75.8% CPU**（其中 `hasSameFileLocation` 占 **70.4%**） | <20 ms / <15 ms / <10 ms | <1 ms / <1 ms / <1 ms |
| **#4** | 「种类」排序与行格式化反复查 `UTType.localizedDescription` | `sort_kind` **8,286 ms** / 20k 行格式化 **359 ms** | `UTType.localizedDescription` 占 `dir-sort-load` **74.3% CPU**、占 `row_text_format` **63.5% CPU**（LaunchServices + ICU 语言回退） | <200 ms / <100 ms | ~40–80 ms / ~30–60 ms |
| **#5** | 窗口关闭双强引用链泄漏（`AnchorView` 闭环 + `AppWindows`） | 关 8 窗后 **8/8 `AppState`**、**16/16 `BrowserModel`** 存活，净增 **+161 MB** | `.memgraph` 证实全部 9 个关闭窗口（含初始窗）被 `AnchorView` 闭包自环 + `AppWindows.entries` 双重锚定 | 0 / 0 / <40 MB | **0 / 0** / <25 MB |
| **#6** | `DirectoryLoader` `_FileCache` 驻留、`.tagNamesKey` 冷加载与导航强制失效 | 30 目录缓存 **151.9 MB**（申报 11 MB）；冷加载 **489 ms**；缓存导航 **460 ms** | `_FileCache`+字典+缓存串占堆 **>62%**；`.tagNamesKey` 占冷加载 **51.8% CPU**；强刷重读盘占 `browser-nav` **89.2% CPU** | ≤96 MB / <300 ms / <200 ms | ≤85 MB / ~120–180 ms / <15 ms |
| **#7** | `SearchEngine` 遍历每项 `standardizedFileURL` 与无条件预取 `contentTypeKey` | 纯扫描吞吐 **39,095 files/s**（1,706 ms） | `standardizedFileURL`（**27.6%**）+ `contentTypeKey` LaunchServices（**12.9%**）+ `String` 哈希（**11.0%**） | ≥50,000 files/s | ~65,000–85,000 files/s |

---

## 2. 逐项深度画像证据与优化方案

### 瓶颈 #1：`FileListView` SwiftUI `List` 虚拟化失效导致 20,200 行全量物化（CPU 92.5% + 内存 ~85%）

#### 2.1 Profiler 实测证据

**1）CPU 采样（`app-launch-20k.trace`，主线程占 99.9% / 3,888 ms 样本权重）**

```
99.9% (3,883 ms) Main Thread -> NSRunLoop.flushObservers
 └─ 92.5% (3,595 ms) OutlineListCoordinator.diffRows(of:to:transaction:)
     └─ 92.1% (3,579 ms) ForEachState.forEachItem(from:style:do:)
         └─ 92.0% (3,576 ms) ForEachList.appendViewIDs(into:)          <-- 关键罪证！
             ├─ 52.5% (2,042 ms) FileListView.rowView(_:index:) -> entryRow(...)
             │   ├─ 18.5% (720 ms) IconProvider.icon(for: entry.url)  [NSWorkspace × 20,200]
             │   ├─ 13.2% (514 ms) listKindText(for:)                 [UTType.localizedDescription × 20,200]
             │   ├─ 12.0% (468 ms) SwiftUI View 树构造与 Modifier 包装
             │   ├─  6.4% (248 ms) listSizeText(for:)                 [ByteCountFormatter × 20,200]
             │   ├─  2.4% ( 92 ms) listDateText(_:style:)             [Date.formatted × 20,200]
             │   └─  1.7% ( 65 ms) FileItemInteractionModifier.body   [× 20,200]
             └─ 38.3% (1,488 ms) AttributeGraph 子图构建与属性更新 (AG::Graph::UpdateStack::update)
4.3% (167 ms) FileListView.rows / BrowserModel.visibleRows
```

**2）内存与堆对比（`app-launch-1k` 1,040 项 vs `app-launch-20k` 20,200 项，条目数比 19.42×）**

| 内存区域 / 堆对象类别 | `app-launch-1k`（1,040 项） | `app-launch-20k`（20,200 项） | 增量 / 倍率 |
|---|---:|---:|---:|
| **进程 `phys_footprint`** | 106.3 MB | **635.1 MB** | **+528.8 MB**（6.0×） |
| `DefaultMallocZone`（Dirty + Swapped） | 68.7 MB（403k 节点） | **328.0 MB**（2.93M 节点） | **+259.3 MB** |
| `AttributeGraph graph data`（Dirty + Swapped） | 9.3 MB（13k 节点） | **149.5 MB**（166k 节点） | **+140.2 MB**（16.1×） |
| `shared memory`（AttributeGraph Slab，Dirty + Swapped） | 7.5 MB | **140.7 MB** | **+133.2 MB**（18.8×） |
| `ModifiedContent<...IDView<entryRow>...FileItemInteractionModifier>` | 1,040 个（2.13 MB） | **20,200 个（41.37 MB）** | **19.42×**（100% 全量物化） |
| `_ConditionalContent<loading, entryRow>` | 1,040 个（2.13 MB） | **20,200 个（41.37 MB）** | **19.42×** |
| `entryRow` `HStack` + `_TagTraitWritingModifier<URL>` | 1,040 个（1.60 MB） | **20,200 个（31.03 MB）** | **19.42×** |
| `FileItemInteractionModifier`（2 层包裹，含拖拽/放置/双击） | 1,040×2（1.33 MB） | **20,200×2（25.86 MB）** | **19.42×** |
| `Closure context`（2 类合计） | 41,625 个（3.75 MB） | **539,894 个（45.82 MB）** | 每行约 **27 个闭包** |
| `ViewTraitCollection` + `PropertyList.Element` + `ListModifier` | — | **58.54 MB**（355k 节点） | — |
| `ObservationTracking.Id` / `ObservationEntry` / `AnyKeyPath` / `Registrar` | ~1.5 MB | **32.52 MB**（20,302 份） | 每行独立注册观察 |
| `NSImage`（图标对象） | ~1k | **20,241 个（3.24 MB）** | 击穿 1,000 缓存上限 20 次 |
| **底层数据模型 `ContiguousArrayStorage<FileEntry>`** | 0.18 MB | **3.57 MB**（仅 2 份数组） | 数据模型本身总计仅 ~25 MB |

**3）代码根因追踪**
- `FileListView.swift:230-340`：
  1. `ForEach(Array(rows.enumerated()), id: \.element.id)` 使用 `String` 作为 `ForEach` ID，而 `List(selection:)` 使用 `Set<URL>`，且每行内部显式写了 `.tag(entry.url)` 和 `.id(entry.url)`（产生 `IDView`）。
  2. `rowView(_:index:)` 用 `switch row.content` 返回 `_ConditionalContent`；同时 `.fileItemInteraction(...)`（`FileItemActions.swift:294`）内部又写 `if isRenaming { content } else { ... }` 返回第二层 `_ConditionalContent`。
  3. 这三层动态视图结构（`_ConditionalContent` × 2 + `IDView`）导致 SwiftUI 为每一行生成 `DynamicViewList`，无法静态确认每项恒定产出 1 个列表行及其 Tag，于是 `ForEachList.appendViewIDs(into:)` 被迫在主线程同步求值全部 20,200 个 `rowView`/`entryRow` 并为每行建 `AGSubgraph`！
  4. `entryRow` 直接调用 `IconProvider.icon(for: entry.url)`（`IconProvider.swift:13` 按 `NSURL` 缓存，上限 1,000），20,200 个文件仅 15 种扩展名却触发 20,200 次 `NSWorkspace.shared.icon(forFile:)`。
- **同类风险**：`BrowserColumnView.swift:162-186` 同样在 `ForEach` 内使用了 `.id(entry.url)` 与 `fileItemInteraction`（含 `if isRenaming`），分栏视图在大目录下会触发完全相同的退化。
- **AppKit 重入警告定位**：`WARNING: Application performed a reentrant operation in its NSTableView delegate` 在 1k/20k 中各出现 1 次、8 窗 churn 中恰好出现 9 次（每窗 1 次），时间点与 `OutlineListCoordinator.diffRows` 完成 diff 后写回 `selectionBinding` 精确重合。

#### 2.2 优化方案、预期收益与风险

- **首选方案（彻底根治）**：将 `FileListView` 的列表核心替换为基于 AppKit `NSTableView`（`NSViewRepresentable` + `Coordinator`）的真正按需复用实现，只为屏幕可见的 ~35–50 行实例化单元格视图；配合同步优化 `IconProvider`（普通非包文件按 `UTType`/扩展名缓存 `NSWorkspace.shared.icon(for:)`，仅包/自定义图标文件夹/符号链接回退 `icon(forFile:)`，避免滚动时高频调 `NSWorkspace`）。对 `BrowserColumnView` 移除 `ForEach` 内的 `.id(entry.url)` 并消除 `FileItemInteractionModifier` 的 `if isRenaming` 分支切换（改为固定 modifier 树内判断 `isRenaming` 禁用手势/拖拽），或按需一并采用 `NSTableView`。
- **备选方案（纯 SwiftUI 改造，须严格验证）**：移除 `ForEach` 内的 `enumerated()`、`switch` `_ConditionalContent`、`.id(entry.url)` 与 `FileItemInteractionModifier` 的 `if` 分支，将行提取为独立 `Equatable` 视图且让 `ForEach` ID 与 `List(selection:)` 同为 `URL`（或包装稳定 Row ID）。**前提**：在 Optimize 阶段必须用 `heap` 实测确认 20k 目录下行视图实例从 20,200 降至 < 100，若 SwiftUI `List` 因 `.listRowBackground` / `.contextMenu` / `.onDrag` 仍退化为全量物化，则立即切回首选方案 `NSTableView`。
- **预期收益**：
  - `app-launch-20k` `settled_phys_footprint_mb`：**634.1 MB → ~110–150 MB**（↓ 76%–83%，达标 <200 MB）；
  - `process_start_to_dir_loaded_ms`：**4,797 ms → ~600–900 ms**（↓ 81%–87%，达标 <1,500 ms）；
  - `NSTableView delegate` 重入警告彻底消除。
- **风险与缓解**：`NSTableView` 方案需完整保留现有全部交互（展开树缩进/旋转箭头、行内重命名、列宽拖拽、双栏焦点强调色、多选/右键菜单 `FileContextMenu`、拖拽与放置、`TypeAhead`、`scrollRequest` 滚动），需为上述交互补充专项测试与人工/自动化核验。

---

### 瓶颈 #2：`SearchSession` 每 64 条批次在主线程全量重排（占 `search-ingest` 72.0% 进程 CPU / 96.5% 主线程）

#### 2.1 Profiler 实测证据

`xctrace Time Profiler`（`search-ingest.trace`，总采样 CPU 4,613 ms）：

| 线程 / 调用路径 | 采样权重 | 占总 CPU | 说明 |
|---|---:|---:|---|
| **Main Thread 合计** | **3,442 ms** | **74.6%** | 实时搜索墙钟 15.43 s 中主线程累计停滞 14.67 s（95%） |
| └ `SearchSession.resort()`（`SearchSession.swift:286`） | **3,321 ms** | **72.0%** | 占主线程 **96.5%**；313 批次每次全量 `results.sorted` |
| &emsp;├ `SearchSession.compare(_:_:)`（`CFStringCompareWithOptionsAndLocale`） | 1,081 ms | 23.4% | 每次比较调用 CoreFoundation 本地化比较 |
| &emsp;└ `closure #1` tiebreak（`lhs.url.path < rhs.url.path`）+ 归并排序拷贝 `SearchHit` | ~2,240 ms | ~48.6% | 同名文件反复 `NSURL → String` + `initializeWithCopy`/`destroy` ARC |
| **Worker Thread：`SearchEngine.run`**（`SearchEngine.swift:146`） | 1,135 ms | 24.6% | 后台磁盘扫描本身仅需 ~1.71 s |

代码根因：`SearchSession.swift:270-272` 在 `for await event in SearchEngine.search(request)` 的每个 `.batch(let hits)`（`SearchEngine.swift:12` 每 64 条发一批）都执行 `self.results.append(contentsOf: hits); self.resort()`。20,000 命中产生 313 个批次，导致主线程做了 313 次 O(N log N) 全量重排并触发 313 次 `displayed` 全量数组替换与 SwiftUI 重绘。

#### 2.2 优化方案、预期收益与风险

- **优化方案**：
  1. **节流 + 后台排序**：主线程收到 `.batch` 后先仅追加至 `results`（或合并多批缓冲），按时间节流（例如首个批次立即展示保证首屏响应，后续每 ~150 ms 最多触发一次后台排序；收到 `.finished` 时保证执行最后一次完整排序）。排序本身放入 `Task.detached(priority: .userInitiated)` 对快照排序，携带单调 `sortGeneration`，回到 `@MainActor` 校验 generation 未过期后一次性赋值 `displayed = sorted`（主线程 O(1) 交换）。
  2. **排序键预提取与索引排序**：在 `SearchHit` 初始化时直接保存 `let path: String`（避免排序比较器内反复调用 `lhs.url.path`）；对大结果集先提取轻量键（或对索引数组排序再重排），减少 `SearchHit`（含 `URL`/`String`/`UTType`）在归并过程中的 ARC retain/release 拷贝。
  3. **自适应批次大小**：`SearchEngine` 首批用 64 条保首显，随后动态增大至 512–1,024 条，减少 `AsyncStream` 跨 actor 唤醒次数。
- **预期收益**：
  - `session_total_wall_ms`：**15,433 ms → ~1,200–1,800 ms**（↓ ~90%，达标 <3,000 ms）；
  - `session_main_thread_stall_ms`：**14,675 ms → < 50 ms**（↓ >99%，达标 <1,000 ms）；
  - `session_max_main_stall_ms`：**127.25 ms → < 10 ms**（达标 <16.7 ms）。
- **风险与缓解**：排序移至后台后，用户中途改排序键/改搜索词/取消搜索可能与在途排序任务并发。必须通过 `searchGeneration` + `sortGeneration` + `Task.isCancelled` 严格丢弃旧快照，且确保 `.finished` 仅在最终排序完成后才置 `isSearching = false`，保证基准校验与 UI 状态完全一致。

---

### 瓶颈 #3：选中派生 O(N·S) 与 `visibleRows` 无条件 `standardizedFileURL`（占 `selection-main-thread` 75.8% CPU）

#### 2.1 Profiler 实测证据

`xctrace Time Profiler`（`selection-main-thread.trace`，总采样 CPU 6,285 ms，主线程占 **95.6%**）：

| 热点符号 / 源码位置 | 采样权重 | 占总 CPU | 根因说明 |
|---|---:|---:|---|
| **`URL.standardizedFileURL.getter`**（Foundation） | **4,762 ms** | **75.8%** | 绝大多数时间花在路径分解/缓存查表/`NSURL` 重建 |
| └ `URL.hasSameFileLocation(as:)`（`FileEntry.swift:61`） | **4,423 ms** | **70.4%** | 每次比较对左右 URL 各做 1 次 `standardizedFileURL.path` |
| &emsp;├ `BrowserModel.activeSelection`（`BrowserModel.swift:63-64`） | 2,563 ms | 40.8% | `visibleEntries.first { selected.contains { hasSameFileLocation } }` |
| &emsp;├ `BrowserModel.activeSelectionEntries`（`BrowserModel.swift:74-76`） | 1,486 ms | 23.6% | `visibleEntries.filter { selected.contains { hasSameFileLocation } }` |
| &emsp;└ `BrowserModel.targetEntries`（`BrowserModel.swift:98`） | ~1,450 ms | ~23.1% | 右键菜单解析同样做 O(N·S) 嵌套比较 |
| **意外热点：`BrowserModel.appendChildren`**（`BrowserModel.swift:295`） | ~350+ ms | ~5.6%+ | 导致单次 `visibleRows` 重建 **154 ms**！ |

**关键代码定位**：
1. `BrowserModel.swift:294-296`：
   ```swift
   private func appendChildren(of entry: FileEntry, depth: Int, into rows: inout [VisibleRow]) {
       let key = entry.url.standardizedFileURL
       guard entry.isBrowsableDirectory, expandedDirectories.contains(key) else { return }
   ```
   **即便 `expandedDirectories` 为空、且条目是普通文件，第 295 行仍先执行了 20,200 次 `entry.url.standardizedFileURL`！** 且 `visibleEntries`（第 288 行）每次都调 `visibleRows.compactMap`，`activeSelection` / `activeSelectionEntries` / `targetEntries` 每次访问都重建一遍 `visibleEntries` 再做 O(N·S) 嵌套扫描！
2. `BrowserModel.swift:352-361`（`pruneSelectionToVisibleEntries`）与 `547-557`（`load` 中 `candidates.contains`）同样为 O(N·S) 嵌套 `hasSameFileLocation`。
3. `FileItemActions.swift:17-19, 63`（`FileContextMenu`）每个菜单项都会重新求值 `targets`（重复调用 `targetEntries`）。

#### 2.2 优化方案、预期收益与风险

- **优化方案**：
  1. **预计算规范路径**：给 `FileEntry` 增加 `let canonicalPath: String`（在 `DirectoryLoader.load` 中已知父目录已标准化，直接用父路径拼 `name` 即可，零 `standardizedFileURL` 调用；其他构造器默认计算一次）。
  2. **O(1) 选区查表**：将 `selected: Set<URL>` 一次性映射为 `selectedPaths: Set<String>`（规模仅 S，或由 `Column` 同步维护 `selectionPaths: Set<String>`），外层按 `selectedPaths.contains(entry.canonicalPath)` 做 O(1) 查表，彻底消除 O(N·S) 与循环内 `standardizedFileURL`；当 `selection.count == 1` 且无重复路径时，配合每列可选的 `[String: Int]` 索引字典甚至可做到 O(1) 定位 `activeSelection`。
  3. **`visibleRows` / `visibleEntries` 快路径与缓存**：
     - 修正 `appendChildren`：在 `visibleRows` 入口处若 `expandedDirectories.isEmpty`，直接 `column.entries.map { VisibleRow(content: .entry($0), depth: 0) }`，且 `visibleEntries` 直接 **O(1) 返回 `column.entries`**（零分配、零 `standardizedFileURL`！）。
     - 进一步在 `BrowserModel` 缓存 `cachedVisibleRows`（仅在 `columns`/`activeColumnID`/`expandedDirectories`/`childEntries`/`loadingExpansions` 变更时失效），使高频读取 `visibleRows` 变为 O(1)。
  4. **同样优化选区修剪与右键菜单**：`pruneSelectionToVisibleEntries` / `load` 改为先建 `Set<String>` 再 O(N+S) 过滤；`FileContextMenu.body` 仅计算一次 `let resolvedTargets = targets` 传给 `menuItem`。
- **预期收益**：
  - `active_selection_single_avg_ms`：**418.2 ms → < 0.2 ms**（↓ >99.9%，达标 <3 ms）；
  - `contentview_selection_reads_single_ms`：**1,684.9 ms → < 1 ms**（达标 <20 ms）；
  - 10 项多选三大指标：**2,825 / 3,238 / 3,263 ms → < 1 ms**（达标 <15 ms）；
  - `visible_rows_rebuild_avg_ms`：**154.0 ms → < 1 ms**（达标 <10 ms）。
- **风险与缓解**：外部传入 URL（如 `/var` vs `/private/var`、目录尾斜杠 `/`）必须统一经过同一规范化函数，确保 `canonicalPath` 与原 `URL.hasSameFileLocation` 在符号链接、根目录 `"/"`、中文 NFC/NFD 路径上等价；补充单元测试覆盖这些边界。

---

### 瓶颈 #4：「种类」排序与行格式化在热循环中反复查询 `UTType.localizedDescription`（占 `dir-sort-load` 74.3% CPU）

#### 2.1 Profiler 实测证据

`xctrace Time Profiler`（`dir-sort-load.trace`，总采样 CPU 7,727 ms，主线程占 **96.7%**）：
- **全局总占比**：**74.3%（5,741 ms）** 消耗在 `FileSorting.swift:32` `kindText` → `UTType.localizedDescription` → `-[UTTypeRecord localizedDescription]` → `-[_LSLocalizedStringRecord stringValueWithPreferredLocalizations:]` → `CFBundleCopyLocalizationsForPreferences` → ICU `ulocimp_getSubtags` / `ualoc_localizationsToUse` / `bsearch` / `_platform_strcmp`。20,200 项 `sortFileEntries(.kind)` 触发约 50–60 万次比较，每次比较查询 2 次 LaunchServices + ICU 语言回退链，稳定耗时 **8.29 s**。
- **`row_text_format` 专项切片（1,750 ms / 5 轮）**：
  - **`listKindText(for:)` → `UTType.localizedDescription`**：**63.5%（1,111 ms）**（完全相同的 ICU 本地化瓶颈）；
  - 其余 **36.5%（639 ms）**：`listSizeText`（每次调用 `ByteCountFormatter.string(fromByteCount:countStyle:)` 内部构造格式器）与 `listDateText`（每次读取 `Calendar.current` 并通过 Swift `Date.FormatStyle` 格式化）。

#### 2.2 优化方案、预期收益与风险

- **优化方案**：
  1. **进程级 `UTType` 本地化描述缓存**：按 `UTType.identifier`（`String`）缓存 `localizedDescription`（带锁或并发安全容器，监听 `NSLocale.currentLocaleDidChangeNotification` 自动清空）。20,200 个文件通常仅 ~15–50 个不同 `UTType`，LaunchServices/ICU 调用从 60 万次降为 ~15 次！
  2. **Schwartzian Transform 预计算排序键**：`sortFileEntries` 按 `.kind` 排序时先一次遍历生成 `(index, isDir, kindKey, name)`（或仅存 `kindKey` 数组按索引排序），避免比较器内重复构造字符串；按 `.name` 排序时也可复用缓存。
  3. **优化 `FileListFormatting.swift`**：复用静态 `@MainActor`（或线程隔离）`ByteCountFormatter` 与 `DateFormatter`（配 `Calendar.autoupdatingCurrent`），避免每行重建 `Date.FormatStyle`；在相对日期模式下预计算当天/昨天起止时间戳以 O(1) 比较替代每次 `calendar.isDate(_:inSameDayAs:)` + `date(byAdding:)`。
- **预期收益**：
  - `sort_kind_ms`：**8,286 ms → ~40–80 ms**（↓ **>99%**，远优于 <200 ms 目标）；
  - `row_text_format_20k_median_ms`：**358.9 ms → ~30–60 ms**（↓ ~85%，达标 <100 ms）。
- **风险与缓解**：`DateFormatter` / `ByteCountFormatter` 非线程安全，需限定 `@MainActor` 或加锁/线程局部；相对日期缓存的「今天/昨天」边界需结合 `now` 参数校验（`listDateText` 接收 `now: Date = .now`），避免跨午夜或自定义 `now` 单测出错。

---

### 瓶颈 #5：窗口关闭 100% 对象泄漏——双独立强引用链（`AnchorView` 自环 + `AppWindows`）

#### 2.1 `.memgraph` 实测证据

对 `app-window-churn` 关闭 8 个窗口并排空 3 秒后的进程（`MallocStackLogging=lite`）导出 `app-churn.memgraph`（21.68 MB，`phys_footprint = 342.3 MB`，净增 **+162.7 MB**）：

**1）堆存活对象统计（`heap app-churn.memgraph`）**

| 类名 | 存活实例数 | 影响 |
|---|---:|---|
| `FileManage.AppState` | **9**（8 churn 窗 + 1 已关初始窗） | 100% 未释放 |
| `FileManage.BrowserModel` | **18**（每窗左右各 1 个） | 持有的 1,040×18 `FileEntry` 全部常驻 |
| `FileManage.ClipboardWatcher` | **9** | **9 个 600ms 后台轮询 `Task` + 9 个激活通知观察者永久空转** |
| `FileManage.LocationsProvider` | **9** | **27 个 `NSWorkspace` 磁盘挂载通知观察者永久残留** |
| `FileManage.TabManager` / `TabItem` / `PreviewManager` / `FileActions` / `UndoHistory` / `FileTransferManager` | 各 **9** | 整套窗口对象图完全未析构 |
| **`ListAnchorReader.AnchorView`** | **9** | **关键循环引用源头（每窗 1 个，全部存活！）** |

**2）两条独立强引用链完整取证（`leaks --traceTree` + `malloc_history`）**

`leaks` 报告 `0 unreachable leaks`（说明对象全部从全局根可达，属强持有/自环挂根型泄漏）。对全部 9 个 `AppState` 地址逐一执行 `leaks --traceTree`，发现**所有 8 个 churn 窗口（`#1–#8`）均同时被以下两条独立强引用链钉死**：

- **强引用链 A — `AppWindows.shared.entries`（代码 `AppWindows.swift:11-29`）**：
  ```
  static AppWindows.shared (0x7c620d7900)
   └─ entries: ContiguousArrayStorage<AppWindows.Entry> (0x7c6609f600)
       └─ +56, +72, +88, +104, +120, +136, +152, +168: Entry.appState (强引用 let)
           └─ 8 个已关闭窗口的 AppState
  ```
  `AppWindows` 从未监听窗口关闭，仅在下一次调用 `register` 开新窗时才按 `$0.window == nil` 顺带清理。

- **强引用链 B — `ListAnchorReader.AnchorView` 闭包循环引用（重大新发现！代码 `FileListView.swift:237` + `ListScrollHelper.swift:100-124`）**：
  `malloc_history 0x7c58904780` 精确指向分配栈：`FileListView.list.getter (FileListView.swift:237)`，对应代码 `.background(ListAnchorReader { view in anchorView = view })`：
  ```
  NSNotificationCenter (_antialiasThresholdChangedNotificationObserver)
   └─ ListAnchorReader.AnchorView (0x7c5175c000, 640 B)
       └─ +544 onWindowReady (strong) -> Closure context (0x7c58904780, 384 B)
           ├─ +16: FileListView._app (@Environment) -> AppState (0x7c682e4400)  <-- 强持有整个 AppState！
           └─ +280: FileListView._anchorView (@State) -> StoredLocation<NSView?>
               └─ +24: currentValue -> ListAnchorReader.AnchorView (0x7c5175c000) <-- 自循环闭环！
  ```
  因为 `AnchorView` 继承自 `NSView`，在 `_commonAwake` 时向 `NSNotificationCenter` 注册了内部字体抗锯齿通知且仅在 `dealloc` 中注销；闭环导致 `AnchorView` 永不 `dealloc`，通知中心又让它持续从根可达！**即便完全修复链 A（`AppWindows`），只要链 B 存在，所有窗口仍 100% 泄漏！**

- **同类隐患排查**：
  1. `BrowserColumnView.swift:197` 使用了完全相同的 `@State private var anchorView: NSView?` + `ListAnchorReader { view in anchorView = view }` 写法，进入分栏视图后必触发同一闭环。
  2. `WindowReader.WindowCaptureView`（`AppWindows.swift:75-93`）+ `WindowRootView`（`FileManageApp.swift:30-42`）：`WindowRootView` 用 `@State private var window: NSWindow?` 强持有了 `NSWindow`，`WindowCaptureView` 也未在 `dismantleNSView` / `viewWillMove(toWindow: nil)` 中置空 `onWindowChange`，同样构成 `NSWindow → WindowCaptureView → onWindowChange → StoredLocation<NSWindow?> → NSWindow` 闭环（这正是初始关闭的 `WindowGroup` 窗 `AppState #0` 及其 `WindowCaptureView`、`CommandPaletteWindowMonitor`、`1,040` 行视图同样全存活的原因！）。

#### 2.2 优化方案、预期收益与风险

- **优化方案**：
  1. **打断 `ListAnchorReader` 与 `WindowReader` 循环引用**：
     - 将 `FileListView` 和 `BrowserColumnView` 中的 `@State private var anchorView: NSView?` 改为弱引用容器（如 `@State private var anchorBox = WeakNSViewBox()`，`weak var view: NSView?`），并在 `ListAnchorReader` 实现 `static func dismantleNSView` 置空 `onWindowReady = nil`，同时在 `AnchorView.viewWillMove(toWindow: nil)` 时置空 `onWindowReady = nil`（若主列表迁移至 `NSTableView`，`FileListView` 可直接通过 `Coordinator` 持弱引用 `NSTableView`，彻底移除 `ListAnchorReader`）。
     - 同理为 `WindowReader` 添加 `dismantleNSView` + `viewWillMove(toWindow: nil)` 置空 `onWindowChange = nil`，并将 `WindowRootView` 中的 `@State private var window: NSWindow?` 改为弱引用容器。
  2. **修复 `AppWindows` 生命周期管理**：
     - 将 `AppWindows.Entry.appState` 改为 `weak var appState: AppState?`，并监听 `NSWindow.willCloseNotification`：窗口关闭时立即从 `entries` 移除对应条目、停止该 `AppState` 的 `stopWatchingDirectories()`、并关闭挂在该 `AppState` 上的独立搜索窗（`SearchWindowManager`）。
- **预期收益**：
  - `retained_app_states_after_close`：**8 → 0**；`retained_browsers_after_close`：**16 → 0**；
  - `footprint_retained_delta_mb`：**161.0 MB → < 25 MB**（达标 <40 MB）；
  - 彻底消除关闭窗口后的后台 `ClipboardWatcher` 轮询与 `LocationsProvider` 观察者累积。
- **风险与缓解**：`AppWindows.Entry.appState` 改 `weak` 后，若仅剩最小化或隐藏窗口（窗口本身仍由 AppKit/SwiftUI 持有）不会提前释放；若全部窗口已关闭，`appState(for:)` 返回 `nil` 并通过 `openNewWindow?()` 重开新窗，与既有设计一致。需验证关闭所有窗后外部唤起 URL 的行为。

---

### 瓶颈 #6：`DirectoryLoader` 缓存内存低估 13.6×、`.tagNamesKey` 冷加载与缓存命中强刷

#### 2.1 Profiler 实测证据

**1）缓存内存构成（`cache_heap_probe` 读取 35 目录 / 125,000 项后的 `heap --sortBySize`，总 `phys_footprint = 162.0 MB`，均值 ~1,307 B/项）**

| 堆分配类型 | 实例数 | 总字节数 | 占总堆比例 | 单 `FileEntry` 摊销 | 根因说明 |
|---|---:|---:|---:|---:|---|
| **`CFString`** | 471,163 | **53.44 MB** | **32.7%** | 427 B | `NSURL` 内部资源缓存串 + 完整路径串 + `name` |
| **`_FileCache`**（CoreServicesInternal） | **125,035** | **40.01 MB** | **24.5%** | **320 B** | `contentsOfDirectory` 给每个 `NSURL` 附带的重型属性缓存对象！ |
| **`CFDictionary` + Key/Value Storage** | 375,032 | **24.01 MB** | **14.7%** | **192 B** | `_FileCache` 内部 3 个哈希表存储，从未释放！ |
| `NSURL` + `NSPathStore2` + `_BridgedURL` | 379,112 | **18.34 MB** | **11.2%** | 147 B | 文件 URL 桥接对象群 |
| LaunchServices 分离 `UTType` / `NSDictionary` / `NSData` | ~60k+ | **~11.6 MB** | **~7.1%** | ~93 B | `.contentTypeKey` 为非内置类型逐文件创建 detached `LSRecord` |
| **`ContiguousArrayStorage<FileEntry>`** | 35 | **11.30 MB** | **6.9%** | **90 B** | `MemoryLayout<FileEntry>.stride == 88 B` 本身仅占 6.9%！ |
| **合计（125,000 项）** | 1.58M 节点 | **163.35 MB** | **100%** | **~1,307 B** | 代码 `cost: entries.count * 96` **低估 13.6×**！ |

**2）冷加载与缓存导航 CPU 证据**
- **`dir_cold_load` 切片（`dir-sort-load.trace`，515 ms）**：
  - **51.8%（267 ms）** 消耗在 **`.tagNamesKey`**（`DS_CFURLGetTagProperty` → `NodeCopyTagsAndAttributes` → `TFSInfo::CopyTagsForPath` → `_MDItemCopyExAttrWithURL`，对全部 20,200 个文件逐一查询扩展属性！）；
  - 其余主要在 `contentsOfDirectory` 的 `.contentTypeKey`（LaunchServices `prepareTypeIdentifierAndObjectValue`）及 `DirectoryLoader.load` 末尾排序。
- **`browser-nav.trace`（1,625 ms，缓存命中下 5 次 `navigate`）**：
  - **89.2%（1,450 ms）** 消耗在 `DirectoryLoader.load`（其中 `contentsOfDirectory` 45.1%、LaunchServices `prepareTypeIdentifierAndObjectValue` 22.5%、`DirectoryLoader.load` 内部排序 25.1%）。根因是 `BrowserModel.swift:166-167` 在读取缓存展示后**立即调用 `loader.invalidate(target)`** 强制重扫磁盘，且 `BrowserModel.load`（第 531 行）回来后又按 `sortDescriptor` **再次全量排序一遍**（双重排序）。

#### 2.2 优化方案、预期收益与风险

- **优化方案**：
  1. **剥离 `_FileCache` 并按真实字节计费**：
     - `DirectoryLoader.load` 提取完属性后，用干净路径构造无缓存 `URL`（或 `fileURL.removeAllCachedResourceValues()`，Optimize 阶段用 `heap` 确认哪种能 100% 释放 `_FileCache` + 3 `CFDictionary`，预计单条立减 ~500–700 B）。
     - 将 `cache.setObject(..., cost:)` 从 `entries.count * 96` 改为实测校准值（如剥离 `_FileCache` 后约 `entries.count * 640` 或计入路径字节长度），使 `totalCostLimit = 96 MB` 真正触发 LRU 淘汰。
  2. **大幅削减冷加载系统调用（`.tagNamesKey` + `.contentTypeKey` + 消除双重排序）**：
     - **移除 `contentsOfDirectory` 中的 `.tagNamesKey`**：改用轻量 `getxattr(cPath, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0)` 快速探测——99%+ 无标签文件一次微秒级 syscall 返回 `-1` 直接跳过 DesktopServices/Metadata 整条重链路；仅 `size > 0` 时读取并解析 plist 标签名。
     - **移除 `contentsOfDirectory` 中的 `.contentTypeKey`**：普通非包文件按小写扩展名查线程安全 `[String: UTType]` 字典（基于 `UTType(filenameExtension:)`，零 LaunchServices 数据库查询且共享单一 `UTType` 实例，一并消除 11.6 MB detached `LSRecord` 内存）；仅无扩展名/包/目录走按需判定（目录固定 `.folder`）。
     - **消除双重排序**：`DirectoryLoader.load` 保持默认按名称升序排序（并记录或约定缓存已按 `(.name, ascending: true)` 排序），`BrowserModel.load` 当目标 `sortDescriptor == FileSortDescriptor(key: .name, ascending: true)` 时直接复用，零二次排序；非默认排序直接在后台线程排好再回主线程。
  3. **缓存命中校验替代盲目 `invalidate`**：在 `DirectoryLoader` 缓存条目中一并记录目录自身的 `mtime`（`contentModificationDate`）。`BrowserModel.navigate` 命中缓存后，不再立刻 `loader.invalidate(target)`，而是异步做一次轻量的目录 `stat` 校验 `mtime`（耗时 < 0.05 ms）：仅当 `mtime` 变化（有增删改名）或由 FSEvents `DirectoryWatcher` 触发失效时才重新全量扫盘。
- **预期收益**：
  - `footprint_delta_30dirs_mb`：**151.9 MB → ≤ 85 MB**（达标 ≤96 MB）；
  - `dir_cold_load_ms`：**489.1 ms → ~120–180 ms**（↓ 63%–75%，达标 <300 ms）；
  - `nav_until_loaded_median_ms`：**459.9 ms → < 15 ms**（↓ >96%，达标 <200 ms）。
- **风险与缓解**：
  - `getxattr` 解析 `com.apple.metadata:_kMDItemUserTags` plist（格式为 `"Red\n6"`，需截去 `\n` 后颜色编号）必须与 `URLResourceValues.tagNames` 做对照单测，确保中文/带标签文件显示 100% 一致。
  - `mtime` 校验法不捕获目录内已有文件的原地内容修改（文件大小/修改时间变化但不改变目录项），该场景已有 `DirectoryWatcher`（FSEvents）兜底并在变化时调用 `invalidate`；显式「刷新」（⌘R）和 `reveal` 继续强制 `invalidate`。

---

### 瓶颈 #7：`SearchEngine` 文件系统扫描每项 `standardizedFileURL` 与无条件预取 `contentTypeKey`

#### 2.1 Profiler 实测证据

`xctrace Time Profiler`（`search-scan.trace`，总采样 CPU 1,214 ms，后台扫描线程占 **96.5%**）：
- **`URL.standardizedFileURL.getter`**：**27.6%（335 ms）** — `SearchEngine.swift:153` 每枚举一个文件就调用 `skippedSystemPaths.contains(url.standardizedFileURL.path)`，命中后第 209 行 `seenPaths.insert(url.canonicalFilePath)` 再次调用。
- **`_FSURLCacheResourcePropertiesForKeys`**：**16.4%（199 ms）**，其中 **`LaunchServices::prepareTypeIdentifierAndObjectValue` 占 12.9%（156 ms）** — `SearchEngine.swift:117` 无条件把 `.contentTypeKey` 加入 `keys`，即使 `request.kind == .all && !request.matchesContent` 也会对全部 12 万文件做 LaunchServices UTI 查询。
- **`String` Unicode 规范化哈希与比较**（`Set.contains` / `Set.insert`）：**11.0%（134 ms）**。
- **`_URLEnumeratorGetNextURL` / `_GetDirectoryURLs`**（内核遍历本身）：**22.4%（272 ms）**。

#### 2.2 优化方案、预期收益与风险

- **优化方案**：
  1. **去除逐项 `standardizedFileURL`**：`normalizedRoots` 已对扫描根路径完成标准化，遍历内部直接用 `url.path`；仅当 `request.isGlobalScope` 或根目录是系统路径前缀时才检查 `skippedSystemPaths`；单根目录扫描时（`roots.count == 1`）无需维护 `seenPaths` 哈希集合（`FileManager.enumerator` 单树天然无重复）。
  2. **按需获取重属性 + 名称先过滤**：
     - 仅在 `request.kind != .all || request.matchesContent` 时请求 `.contentTypeKey`（或普通文件改用扩展名 UTType 缓存）；
     - 仅做名称搜索且无大小/日期/类型过滤时，先用 `name` 做子串匹配（同时保留目录的 `isDirectory` + `ignoredDevDirectoryNames` 剪枝），未命中的 ~70% 文件不再读取/构造 `fileSize`、`modDate`、`contentType`！
- **预期收益**：消除约 **40%–50%** 的扫描 CPU 开销，`scan_files_per_sec` 从 **39,095 → ~65,000–85,000 files/s**（远超 ≥50,000 files/s 目标），同时进一步缩短端到端搜索时间。
- **风险与缓解**：必须在名称剪枝之前先判定 `isDirectory && ignoredDevDirectoryNames.contains(name)` 以保证 `.git` / `node_modules` 等开发目录被正确 `skipDescendants()`；多根路径（如工作区搜索）保留 `seenPaths` 去重。

---

## 3. Baseline 阶段其他待核实项的闭环结论（无需额外优化）

1. **`syntax_after_work_retained_footprint_mb`（~18 MB，Baseline 第 5 节待查）**：
   - 经独立探针 `syntax_heap_probe` 执行 5 轮 250 KB Swift 高亮 + 1 MB Markdown 渲染并排空后，执行 `vmmap -summary` 与 `heap --sortBySize` 实测：`phys_footprint` 19.0 MB，但**全部存活堆对象合计仅 1.12 MB**（主要为 `icu::UnicodeSet` 91 KB 与字体/属性字典缓存），其余 **14.1 MB（`93% FRAG`）** 均为 `DefaultMallocZone` 刚释放后尚未归还 OS 的空闲页。**结论：无对象泄漏，属正常内存分配器高水位滞留，无需修改。**
2. **护栏模块复核**：图片预览（18.9 ms）、PDF（2.75 ms）、xlsx（30.2 ms）基线已很优秀，保持现状并由基准护栏持续防回退。
3. **搜索结果窗附带收益**：`SearchWindowView.swift:318` 的 `ForEach(session.displayed)` 虽不含 `_ConditionalContent`/`.id()`，但行内直接调用 `IconProvider.icon(for: hit.url)` 与 `listSizeText` / `listDateText`。落实瓶颈 #1 的图标按 `UTType` 缓存与瓶颈 #4 的格式化优化后，搜索窗口也将直接受益。

---

## 4. 建议的 Optimize 阶段实施顺序

为保证每次改动都能通过 `Benchmarks/run_benchmarks.py --compare Benchmarks/baseline-results.json` 获得清晰、可验证的收益阶梯，建议按以下顺序分批推进并验证：

1. **第 1 批（核心模型与算法，低风险、立竿见影）**：
   - 瓶颈 #3：`FileEntry.canonicalPath` + `BrowserModel` O(1) 选区查表 + `visibleRows` 快路径/缓存（修复 `BrowserModel.swift:295`）。
   - 瓶颈 #4：`UTType.localizedDescription` 缓存 + `sortFileEntries` 预提取键 + `FileListFormatting` 复用格式器。
   - 瓶颈 #2：`SearchSession` 节流后台排序 + `SearchHit.path` 预存；瓶颈 #7：`SearchEngine` 去 `standardizedFileURL` 与按需属性。
   - *验证命令*：`python3 Benchmarks/run_benchmarks.py --only selection-main-thread,dir-sort-load,search-scan,search-ingest --compare Benchmarks/baseline-results.json`
2. **第 2 批（目录缓存与冷加载）**：
   - 瓶颈 #6：`DirectoryLoader` 剥离 `_FileCache` + 校准 `NSCache` cost + `getxattr` 标签快路径 + 扩展名 `UTType` 缓存 + 消除双重排序 + `BrowserModel.navigate` 缓存命中 `mtime` 校验。
   - *验证命令*：`python3 Benchmarks/run_benchmarks.py --only dir-sort-load,browser-nav,dir-cache-footprint --compare Benchmarks/baseline-results.json`
3. **第 3 批（窗口生命周期泄漏修复）**：
   - 瓶颈 #5：`ListAnchorReader` / `WindowReader` 弱引用盒子 + `dismantleNSView` + `AppWindows` `weak appState` 与 `willCloseNotification` 清理。
   - *验证命令*：`python3 Benchmarks/run_benchmarks.py --only app-window-churn --compare Benchmarks/baseline-results.json`（确认 0/8 与 0/16）
4. **第 4 批（大目录列表虚拟化与图标缓存）**：
   - 瓶颈 #1：`FileListView` 真正按需虚拟化（首选 `NSTableView` 方案）+ `IconProvider` 按 `UTType`/扩展名缓存 + `BrowserColumnView` 消除动态视图退化。
   - *验证命令*：完整全量重跑 `python3 Benchmarks/run_benchmarks.py --compare Benchmarks/baseline-results.json` + 用 `heap` 复核 20k 目录下行视图实例数与 `NSTableView delegate` 重入警告清零。
