# 全局快速跳转面板（Command Palette / Jump to Anything）Implementation Plan

> **For agentic workers:** Follow tasks in order, run each task's verification commands immediately after implementation, and finish with a full `xcodebuild` check and independent read-only review.

**Goal:** 为 macOS 原生文件管理器实现类似 Raycast / VS Code 的窗口内居中全局快速跳转面板（默认 `⌘K`，支持在设置页编辑快捷键），支持高频目录（Frecency）、收藏、工作区、已打开标签与常用操作的毫秒级模糊搜索与键盘直达。

**Architecture:** 在 `AppSettings` 层新增基于频次与时间衰减的 `DirectoryVisitRecord`（Frecency）及可持久化、可冲突检测的 `KeyboardShortcutBinding`；在 `Services/` 中构建纯 Swift 零 UI 依赖的 `FuzzyMatcher` 与 `CommandPaletteEngine`；在 `ContentView` 顶层叠加窗口内悬浮卡片 `CommandPaletteView`（macOS 26 `.glassEffect` + 旧系统 `.regularMaterial`）并配合窗口级 `NSEvent` 本地按键监听与菜单栏同步绑定，同时在设置页「快捷键与关于」中提供可视化 `ShortcutRecorderView`。

**Tech Stack:** Swift 5, SwiftUI, AppKit (`NSEvent`, `NSWindow`, `NSTextField`), Observation (`@Observable`), `UserDefaults` JSON persistence, macOS 15.0+ (with `#available(macOS 26.0, *)` glass branches).

**Spec:** `docs/superpowers/specs/2026-12-15-command-palette-design.md`

## Global Constraints
- macOS 原生 SwiftUI + AppKit，Deployment Target `15.0`，凡用 macOS 26 `.glassEffect` 必须提供 `#available(macOS 26.0, *)` 及其 `.regularMaterial` 回退分支。
- 无第三方依赖、无网络请求、无数据库；持久化统一使用 `AppSettings` + `UserDefaults` + `JSONEncoder/JSONDecoder`（`settings.*` 前缀）。
- 界面文案全部简体中文，贴合现有设计语言（SF Symbols、系统语义色、`.snappy` 动效）。
- 工程采用 `PBXFileSystemSynchronizedRootGroup`，在 `FileManage/` 下新增 `.swift` 文件自动纳入 Xcode target，无需手动修改 `.pbxproj`。
- 独立测试位于 `Tests/`，使用 `@main` + `assert` 通过 `swiftc -parse-as-library` 编译运行。

## Review Focus
1. **多窗口隔离与 `NSEvent` monitor 生命周期**：每个窗口独立注册/注销本地 `NSEvent` monitor（防止内存泄漏与重复触发），仅处理 `event.window == hostingWindow`，打开面板后仅影响当前窗口 `AppState`。
2. **IME 中文输入法组字期间误提交**：在中文/日文输入法 `hasMarkedText` 状态下按 `Return` / `Esc` / 方向键不得提前提交或关闭面板。
3. **快捷键防重入与录制态隔离**：按自定义快捷键（默认 `⌘K`）时，若本地 monitor 已消费事件则返回 `nil` 避免与菜单栏 `.keyboardShortcut` 双触发；设置页正在录制快捷键（`settings.isRecordingShortcut == true`）时不得呼出面板；面板已打开时再按 `⌘K` 应关闭面板而非落入 `NSTextView`。
4. **模态层级与底层快捷键静音**：`app.isCommandPalettePresented` 纳入 `ContentView.hasActiveOverlay`；已有模态 Sheet（前往文件夹/批量重命名/冲突/工作区/压缩包）打开时不叠加呼出面板；行内重命名激活时呼出前先取消重命名。
5. **分栏视图埋点与冷启动数据**：分栏视图中划过兄弟文件夹不记录访问，仅在焦点切换进入子列（`index > 0`）或真实 `navigate(to:recordHistory:true, recordVisit:true)` 时记录；工作区恢复/双栏初始化传 `recordVisit: false`；旧版 `recentPaths` 自动迁移为初始 `directoryVisits`。

---

## File Map

**新增文件：**
- `FileManage/Models/DirectoryVisitRecord.swift` — Frecency 访问记录模型与纯评分函数。
- `FileManage/Models/KeyboardShortcutBinding.swift` — 自定义快捷键模型、显示格式化、事件匹配、合法性校验与 `BuiltInShortcutCatalog` 冲突检测目录。
- `FileManage/Services/FuzzyMatcher.swift` — 模糊匹配、分词匹配与高亮区间评分算法。
- `FileManage/Models/CommandPaletteItem.swift` — 面板分类枚举、条目模型、动作 ID、快捷前缀解析与分组结果模型。
- `FileManage/Services/CommandPaletteEngine.swift` — 五类数据源聚合、收藏/高频去重、空输入智能分组、查询排序与打开期路径存在性快照。
- `FileManage/Views/CommandPaletteView.swift` — 居中悬浮卡片 UI、分类胶囊、高亮结果行、键盘拦截、窗口级快捷键监听与动作执行桥接。
- `FileManage/Views/ShortcutRecorderView.swift` — 设置页交互式快捷键录制按钮、冲突提示与重置默认控件。
- `Tests/CommandPaletteTests.swift` — 覆盖 Frecency、快捷键校验与冲突、FuzzyMatcher、CommandPaletteEngine 的独立单元测试。

**修改文件：**
- `FileManage/Models/AppSettings.swift` — 新增 `directoryVisits`、`commandPaletteShortcut`、`isRecordingShortcut`、冷启动迁移、`recordDirectoryVisit`、`resetCommandPaletteShortcut`。
- `FileManage/Models/BrowserModel.swift` — `navigate(to:recordHistory:selecting:recordVisit:)` 统一埋点；分栏视图切入子列埋点。
- `FileManage/Models/TabItem.swift` — `init(url:loader:recordVisit:)` 默认 `false`；双栏初始化右栏传 `recordVisit: false`。
- `FileManage/Models/TabManager.swift` — `newTab(url:selectImmediately:recordVisit:)`；`applyWorkspace` 恢复右栏传 `recordVisit: false`。
- `FileManage/App/AppState.swift` — 新增 `isCommandPalettePresented`、`toggleCommandPalette()`、`presentCommandPalette()`、`dismissCommandPalette(restoreFocus:)`；调整 `navigateToFolder` 避免双计、`createNewTab(url:)` 显式 URL 时记录访问。
- `FileManage/App/FileManageCommands.swift` — `BrowserCommandActions` 增加 `toggleCommandPalette`；「前往」菜单顶部增加动态快捷键项「快速跳转…」。
- `FileManage/Views/ContentView.swift` — 挂载 `CommandPaletteOverlay` 与窗口级快捷键监听；`hasActiveOverlay` 纳入 `isCommandPalettePresented`；补充 `commandActions.toggleCommandPalette`。
- `FileManage/Views/SettingsView.swift` — 「快捷键与关于」顶部增加「全局快速跳转」快捷键录制分组，下方只读快捷键改由 `BuiltInShortcutCatalog` 驱动。

---

### Task 1: Frecency 数据模型、快捷键模型与 AppSettings 持久化

**Files:**
- Create: `FileManage/Models/DirectoryVisitRecord.swift`
- Create: `FileManage/Models/KeyboardShortcutBinding.swift`
- Modify: `FileManage/Models/AppSettings.swift`
- Modify: `FileManage/Models/BrowserModel.swift`
- Modify: `FileManage/Models/TabItem.swift`
- Modify: `FileManage/Models/TabManager.swift`
- Modify: `FileManage/App/AppState.swift`

**Interfaces:**
- Produces `DirectoryVisitRecord(path: String, visitCount: Int, lastVisitedAt: Date)` with `func frecencyScore(at now: Date = .now) -> Double` and `static func recencyMultiplier(age: TimeInterval) -> Double`.
- Produces `KeyboardShortcutBinding(key: String, modifiersRawValue: UInt)` with:
  - `static let defaultCommandPalette: KeyboardShortcutBinding` (`⌘K`)
  - `var isValid: Bool`
  - `var displayString: String` (canonical `⌃⌥⇧⌘` + uppercase key)
  - `var swiftUIKeyEquivalent: KeyEquivalent` / `var swiftUIModifiers: EventModifiers`
  - `func matches(_ event: NSEvent) -> Bool`
  - `static func from(event: NSEvent) -> KeyboardShortcutBinding?`
- Produces `BuiltInShortcutCatalog`:
  - `struct Entry: Identifiable, Sendable { let id: String; let group: Group; let title: String; let displayKeys: String; let bindings: [KeyboardShortcutBinding] }`
  - `static let entries: [Entry]` (navigation / workspace / file groups matching `FileManageCommands`)
  - `static func conflictMessage(for candidate: KeyboardShortcutBinding) -> String?` (covers built-in entries + macOS system reserved `⌘Q`, `⌘H`, `⌘M`, `⌘,`, `⌘W`, `⌘N`)
- Produces on `AppSettings`:
  - `static let maxDirectoryVisits = 120`
  - `var directoryVisits: [DirectoryVisitRecord]` (persisted at `settings.directoryVisits`, migrated from `recentPaths` when key absent)
  - `var commandPaletteShortcut: KeyboardShortcutBinding` (persisted at `settings.commandPaletteShortcut`, fallback `.defaultCommandPalette`)
  - `@ObservationIgnored var isRecordingShortcut: Bool = false` (or `@Observable` non-persisted flag so UI can react if needed)
  - `func recordDirectoryVisit(_ path: String, at now: Date = .now)` (updates `directoryVisits` + prunes by lowest frecency beyond 120 + syncs `recordRecentPath`)
  - `func removeDirectoryVisit(_ path: String)`
  - `func resetCommandPaletteShortcut()`
- Produces on `BrowserModel`:
  - `func navigate(to url: URL, recordHistory: Bool = true, selecting: URL? = nil, recordVisit: Bool = true)`
  - In `updateSelection(_:in:)`: when `activeColumnID` transitions from a different column to `index > 0`, calls `settings.recordDirectoryVisit(columns[index].url.path)`.
- Produces on `AppState`:
  - `var isCommandPalettePresented = false`
  - `func toggleCommandPalette()` / `func presentCommandPalette()` / `func dismissCommandPalette(restoreFocus: Bool = true)`

- [ ] **Step 1: Implement `DirectoryVisitRecord.swift` and `KeyboardShortcutBinding.swift`**
- [ ] **Step 2: Extend `AppSettings.swift` with `directoryVisits`, migration from `recentPaths`, `commandPaletteShortcut`, and `isRecordingShortcut`**
- [ ] **Step 3: Wire unified visit recording in `BrowserModel.swift`, `TabItem.swift`, `TabManager.swift`, and `AppState.swift`**
- [ ] **Step 4: Run existing tests (`AppSettingsFavoritesTests`, `TabManagerTests`, `DualPaneTests`) to verify zero regression**

---

### Task 2: 模糊匹配与 Command Palette 聚合排序引擎

**Files:**
- Create: `FileManage/Services/FuzzyMatcher.swift`
- Create: `FileManage/Models/CommandPaletteItem.swift`
- Create: `FileManage/Services/CommandPaletteEngine.swift`
- Test: `Tests/CommandPaletteTests.swift`

**Interfaces:**
- Consumes: `DirectoryVisitRecord`, `FavoriteLocation`, `WorkspacePreset`, `KeyboardShortcutBinding`, `BuiltInShortcutCatalog`, `AppSettings`.
- Produces `FuzzyMatchResult(score: Double, matchedRanges: [Range<String.Index>])` and `FuzzyMatcher.match(query: String, in target: String) -> FuzzyMatchResult?` (case-insensitive, supports whitespace-separated multi-token queries, exact/prefix/boundary/consecutive bonuses, returns merged non-overlapping ranges in `target`).
- Produces `CommandPaletteCategory` (`.all`, `.openTab`, `.frequentFolder`, `.favorite`, `.workspace`, `.action`), `CommandPaletteActionID` (enum of built-in actions), `CommandPalettePayload` (`.switchTab(UUID)`, `.openFolder(URL)`, `.applyWorkspace(WorkspacePreset)`, `.runAction(CommandPaletteActionID)`), `CommandPaletteItem`, `CommandPaletteSection`, `CommandPaletteSnapshot` (pure value snapshot capturing tabs, visits, favorites, workspaces, current UI state, and one-shot path existence dictionary so filtering performs zero disk I/O).
- Produces `CommandPaletteEngine`:
  - `static func parseQuery(_ raw: String, selectedCategory: CommandPaletteCategory) -> (effectiveCategory: CommandPaletteCategory, searchText: String, prefixMatched: Bool)` (handles `>`, `@`, `#`, `*`)
  - `static func results(for rawQuery: String, category: CommandPaletteCategory, snapshot: CommandPaletteSnapshot, now: Date = .now) -> [CommandPaletteSection]`
    - Empty searchText: grouped sections (Open Tabs max 4 with non-active first → Frequent Folders max 6 → Favorites deduplicated max 6 → Workspaces max 4 → Actions top 6; single category filter shows all items of that category without tight cap).
    - Non-empty searchText: single flat section sorted by `fuzzyScore + frecencyBoost + categoryPriority`, with title/subtitle matched ranges attached; deduplicates identical favorite + frequent folder paths only in `.all` mode while preserving favorite badge and max frecency score.

- [ ] **Step 1: Implement `FuzzyMatcher.swift`, `CommandPaletteItem.swift`, and `CommandPaletteEngine.swift`**
- [ ] **Step 2: Write comprehensive `Tests/CommandPaletteTests.swift` covering Task 1 + Task 2 + Review Focus items**
- [ ] **Step 3: Compile and run `Tests/CommandPaletteTests.swift` via `swiftc -parse-as-library` and verify all assertions pass**

---

### Task 3: Command Palette 浮窗 UI、快捷键监听、菜单集成与设置页录制器

**Files:**
- Create: `FileManage/Views/CommandPaletteView.swift`
- Create: `FileManage/Views/ShortcutRecorderView.swift`
- Modify: `FileManage/App/FileManageCommands.swift`
- Modify: `FileManage/Views/ContentView.swift`
- Modify: `FileManage/Views/SettingsView.swift`

**Interfaces:**
- Consumes: `CommandPaletteEngine`, `CommandPaletteSnapshot`, `CommandPaletteItem`, `CommandPaletteCategory`, `KeyboardShortcutBinding`, `BuiltInShortcutCatalog`, `AppState`, `AppSettings`.
- Produces:
  - `CommandPaletteOverlay`: Top-level in-window scrim + centered floating card (`min(620, max(440, w - 48))`, top offset ~11% clamped 44...88pt, macOS 26 `.glassEffect` / `.regularMaterial` fallback, `.snappy(duration: 0.16)`), search header with IME-safe `NSTextField` or SwiftUI input + local keyboard navigation (`↑/↓/⌃N/⌃P/↩/⌘↩/Tab/⇧Tab/Esc`), category pill bar, highlighted result rows (`ScrollViewReader`), missing-path inline toast, context-aware footer hint bar, mouse-movement-aware hover selection.
  - `CommandPaletteWindowMonitor`: NSViewRepresentable attached to `ContentView` that grabs its `NSWindow`, installs/removes an `NSEvent.addLocalMonitorForEvents(matching: .keyDown)` safely on attach/detach/deinit, guards against `settings.isRecordingShortcut` and modal sheets (`hasBlockingModalSheet`), cancels inline rename before opening, and returns `nil` when consumed to prevent menu double-fire.
  - `ShortcutRecorderView`: Interactive macOS-native shortcut capture button in Settings → 「快捷键与关于」 with recording highlight ring, `Esc` cancel, conflict validation via `BuiltInShortcutCatalog.conflictMessage`, inline error display, and one-click `"恢复默认"` button.
  - `FileManageCommands`: Adds `toggleCommandPalette` to `BrowserCommandActions` and `Button("快速跳转…")` in `CommandMenu("前往")` bound to `AppSettings.shared.commandPaletteShortcut`.
  - `SettingsView`: Adds `"全局快速跳转"` section with `ShortcutRecorderView`, and renders the 3 built-in shortcut sections from `BuiltInShortcutCatalog.entries`.

- [ ] **Step 1: Implement `ShortcutRecorderView.swift` and integrate into `SettingsView.swift`**
- [ ] **Step 2: Implement `CommandPaletteView.swift` (including overlay card, IME-safe search field, keyboard handler, action dispatcher, and window-scoped shortcut monitor)**
- [ ] **Step 3: Wire `FileManageCommands.swift` and `ContentView.swift` (`overlay`, `hasActiveOverlay`, `commandActions`, window monitor)**

---

### Task 4: 全量编译、单元测试与回归验证

- [ ] **Step 1: Run `Tests/CommandPaletteTests.swift` and existing affected tests (`AppSettingsFavoritesTests`, `TabManagerTests`, `DualPaneTests`, `Phase2UISettingsTests`, `SettingsTabTests`)**
- [ ] **Step 2: Run full Xcode Debug & Release build (`xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build`)**
- [ ] **Step 3: Independent read-only review covering all Review Focus points, fix any findings, and re-verify**
