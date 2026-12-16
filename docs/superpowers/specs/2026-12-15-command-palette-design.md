# 全局快速跳转面板（Command Palette / Jump to Anything）设计方案

- **日期**：2026-12-15
- **状态**：待确认
- **目标平台**：macOS 原生 SwiftUI + AppKit（Deployment Target macOS 15.0，支持 macOS 26 液态玻璃并向下兼容 `.regularMaterial`）

---

## 1. 背景与目标

### 1.1 痛点与动机
日常使用文件管理器时，高频访问的目录往往集中在十几个路径中。每次通过侧边栏查找或逐层双击进入目录操作链过长、打断心流。

### 1.2 核心目标
- **极速呼出与直达**：按下可自定义快捷键（默认 `⌘K`），在当前窗口中上部弹出居中浮窗，输入 2~3 个字母即可模糊匹配并实时排序，回车 0.2 秒内直达目标。
- **统一五类数据源**：
  1. **历史高频目录**（基于访问频次 + 最近时间的 Frecency 排序，而非仅 15 条的纯最近列表）
  2. **收藏**（`AppSettings.favoriteLocations`）
  3. **工作区**（`AppSettings.workspaces`）
  4. **当前窗口已打开标签**（`AppState.tabManager.tabs`）
  5. **常用操作**（内置高频文件/视图/窗口/导航命令）
- **快捷键可编辑**：支持在「设置 → 快捷键与关于」中通过交互式录制器编辑「快速跳转面板」的呼出快捷键，附带冲突检测与一键重置默认 `⌘K`，并同步更新菜单栏显示。
- **友好、快捷、美观、符合直觉**：贴合 macOS 原生质感与现有设计语言（SF Symbols、系统语义色、macOS 26 `.glassEffect` / 旧系统 `.regularMaterial`、`.snappy` 动效），全程键盘零阻力操作，同时支持鼠标悬停与点击。

### 1.3 非目标（Non-Goals）
- **不做全应用快捷键自定义编辑器**：仅「快速跳转面板」的呼出快捷键可编辑，其余内置快捷键保持原有原生绑定（但统一收口到同一份内置快捷键目录中，既用于设置页展示也用于冲突检测）。
- **不做跨全盘实时文件搜索**：文件内容与深层目录扫描仍归属现有独立搜索窗口（`⌘F` / `SearchWindowManager`），面板专注瞬时零延迟跳转。
- **不做系统级全局热键**：快捷键仅在 `FileManage` 应用处于前台时生效，不引入 Carbon `RegisterEventHotKey` 或辅助功能权限。
- **不做跨窗口标签页聚合**：每个窗口拥有独立 `AppState` 与 `TabManager`，面板的「已打开标签」仅展示当前窗口标签。

### 1.4 反目标（Anti-Goals）
- 呼出或输入时产生磁盘 I/O 卡顿（存在性检查在面板打开时做一次快照缓存，按键过滤纯内存计算 < 1ms）。
- 面板打开时底层列表/窗口快捷键误触发（如 `Tab` 切双栏、`Space` 触发预览、`Esc` 取消剪切）。
- 录制快捷键时意外呼出面板或允许保存无修饰键的普通字母导致无法打字。
- 点击不存在的失效历史路径静默跳错目录或报错崩溃。

---

## 2. 方案对比与决策

### 方案 A：窗口内居中悬浮卡片（In-Window Floating Overlay）— **已选定**
在 `ContentView` 最顶层以半透明轻遮罩 + 居中偏上浮窗卡片实现（类似 VS Code Command Palette）。
- **优点**：天然绑定当前活动窗口的 `AppState`（多窗口绝对不串台）；弹出与关闭零窗口焦点切换闪烁；与全屏 Space、双栏焦点恢复、`@FocusedValue` 菜单状态完全一致；维护边界清晰。
- **取舍**：浮窗视觉范围受当前窗口尺寸约束（窄窗口下宽度自适应收缩）。

### 方案 B：独立无边框悬浮 `NSPanel`（类 Raycast / Spotlight）
参考 `PreviewPanel` 创建独立浮动 `NSPanel` 居中悬浮。
- **优点**：即便主窗口缩得很小，面板仍可保持固定宽度并超出主窗口边界。
- **取舍**：面板获焦会导致主窗口失焦，需通过 `AppWindows` 反向追踪目标 `AppState`，并额外处理失焦自动关闭、焦点精确归还原活动栏、全屏 Space 跟随与 `@FocusedValue` 失效等 AppKit 细节。

**决策结论**：选定 **方案 A**。以最低的窗口焦点风险换取最稳的多窗口隔离与最快响应速度。

---

## 3. 架构与模块设计

### 3.1 数据层：高频目录访问统计（Frecency）

#### 数据模型（`FileManage/Models/DirectoryVisitRecord.swift`）
```swift
struct DirectoryVisitRecord: Codable, Hashable, Sendable {
    var path: String          // standardizedFileURL.path
    var visitCount: Int       // 累计访问次数（>= 1）
    var lastVisitedAt: Date   // 最近一次访问时间
}
```
- **持久化**：在 `AppSettings` 新增 `directoryVisits: [DirectoryVisitRecord]`，使用现有 `saveJSON` / `loadJSON` 机制存入 `UserDefaults`（key: `settings.directoryVisits`）。
- **容量上限**：`AppSettings.maxDirectoryVisits = 120`。超过上限时按 Frecency 分数淘汰最低分条目。
- **平滑冷启动迁移**：初始化 `AppSettings` 时，若 `settings.directoryVisits` 尚无数据而旧版 `recentPaths` 非空，则将 `recentPaths` 按顺序初始化为 `DirectoryVisitRecord`（`visitCount = 1`，时间按索引递减 1 分钟），确保老用户升级后打开面板即刻有数据。
- **Frecency 评分公式（纯函数，便于单测）**：
  ```text
  age = max(0, now - lastVisitedAt)
  multiplier:
    < 1 小时   -> 4.0
    < 24 小时  -> 2.5
    < 7 天     -> 1.5
    < 30 天    -> 1.0
    >= 30 天   -> 0.5
  score = Double(visitCount) * multiplier
  ```
  同分时按 `lastVisitedAt` 降序，再按路径升序保证确定性。
- **统一埋点（消除记录遗漏）**：
  - 在 `AppSettings` 提供 `recordDirectoryVisit(_ path: String, at now: Date = .now)`，同时维护 `directoryVisits`（累加计数与更新时间）并同步调用 `recordRecentPath(path)`，保证旧 `GoToFolderSheet` 的最近列表也获得完整更新。
  - 在 `BrowserModel.navigate(to:recordHistory:selecting:)` 新增默认参数 `recordVisit: Bool = true`（调用方无需改动即可生效）：仅当 `recordHistory && recordVisit` 时记录访问。
  - **分栏视图（Column View）子目录埋点（设计决策）**：在分栏视图中，在父列单击/方向键划过文件夹仅会展开下一列预览，不改变 `activeColumnID`，此时**不记录**（避免划过兄弟目录污染历史）；只有当用户真正把焦点/选中切入更深子列（`updateSelection(_:in:)` 使 `activeColumnID` 从其他列切换到 `index > 0` 的列）或双击进入目录时，才对该子列目录记录一次访问。
  - 这样侧边栏点击、双击进文件夹、分栏切入子列、上级目录、路径栏跳转、搜索结果跳转、Command Palette 跳转全部自动记入高频；前进/后退（`recordHistory: false`）与工作区批量恢复/双栏初始化（传 `recordVisit: false`）不虚增频次。
  - `AppState.navigateToFolder(_:)` 不再单独重复调用 `recordRecentPath`，避免重复计数。
  - 同一目录在 `AppSettings.recordDirectoryVisit` 中不强制节流，因为 `BrowserModel.navigate` 在目标与当前目录相同时已直接早退（`BrowserModel.swift:136-144`）。

---

### 3.2 快捷键配置与录制层

#### 快捷键模型（`FileManage/Models/KeyboardShortcutBinding.swift`）
```swift
struct KeyboardShortcutBinding: Codable, Hashable, Sendable {
    var key: String               // 规范化键名，如 "k", "p", "space", "/", "return"
    var modifiersRawValue: UInt   // 仅保留 command / option / shift / control 四位掩码
}
```
- **默认值**：`KeyboardShortcutBinding.defaultCommandPalette` = `⌘K`（`key: "k"`, modifiers: `.command`）。
- **合法性校验（`isValid`）**：
  - 必须至少包含 `⌘`（Command）、`⌃`（Control）或 `⌥`（Option）之一（禁止纯字母或仅 `⇧+字母`，防止劫持正常打字输入）。
  - 禁止单独修饰键或保留键（`Esc`、`Delete`、`Tab` 无修饰键等）。
- **展示与转换**：
  - `displayString`：严格遵循 macOS 菜单顺序 `⌃` → `⌥` → `⇧` → `⌘` + 大写键名（如 `⌘K`、`⌥⌘P`、`⇧⌘Space`）。
  - `swiftUIKeyEquivalent: KeyEquivalent` 与 `swiftUIModifiers: EventModifiers`：供 SwiftUI `Commands` 绑定。
  - `matches(_ event: NSEvent) -> Bool`：按规范化 `charactersIgnoringModifiers`（或特殊 keyCode 如 Space=49）+ 四位修饰键掩码精确匹配，不受输入法全角/中文状态影响。
- **内置快捷键目录与冲突检测（`BuiltInShortcutCatalog`）**：
  - 抽离结构化内置快捷键清单（覆盖导航、标签/双栏/视图、文件操作三组），同时作为 **冲突检测数据源** 与 **设置页只读列表数据源**（消除之前两份文案漂移的问题）。
  - `conflictDescription(for candidate: KeyboardShortcutBinding) -> String?`：若候选快捷键与内置快捷键冲突，返回明确提示（例如 `"与「聚焦搜索」(⌘F) 冲突，请换一个组合键"`）；同样拒绝系统保留快捷键（如 `⌘Q` 退出、`⌘H` 隐藏、`⌘M` 最小化、`⌘,` 设置）。
- **持久化与录制态**：
  - `AppSettings.commandPaletteShortcut: KeyboardShortcutBinding`（UserDefaults key: `settings.commandPaletteShortcut`，解码失败回退 `⌘K`）。
  - `AppSettings.resetCommandPaletteShortcut()`：恢复默认 `⌘K`。
  - `AppSettings.isRecordingShortcut: Bool`（仅内存运行时状态，不持久化）：录制框激活时置 `true`，录制完成/取消/视图消失时置 `false`。

#### 双保险触发与防重入机制
1. **菜单栏集成（`FileManageCommands.swift`）**：
   - 在「前往」菜单顶部添加 `Button("快速跳转…")` 并绑定 `.keyboardShortcut(settings.commandPaletteShortcut.swiftUIKeyEquivalent, modifiers: settings.commandPaletteShortcut.swiftUIModifiers)`，同时在 `BrowserCommandActions` 增加 `toggleCommandPalette: () -> Void`。
   - 菜单栏点击始终可用，且菜单右侧实时显示用户当前自定义的快捷键符号。
2. **窗口级 `NSEvent` 本地按键监听（`CommandPaletteShortcutMonitor`）**：
   - 为什么需要：
     - 面板已打开且搜索框（`NSTextView`）聚焦时，再按一次呼出快捷键（如 `⌘K`）应能直接关闭面板，而不是落到 `NSTextView` 的系统文本编辑动作。
     - 某些自定义快捷键在列表或特殊焦点下可能被局部视图吞掉。
   - 防重入规则：
     - 仅当 `event.window == hostingWindow` 且 `!app.settings.isRecordingShortcut` 时处理；
     - 命中 `app.settings.commandPaletteShortcut.matches(event)` 时直接调用 `app.toggleCommandPalette()` 并返回 `nil` 消费该事件（从而避免与 SwiftUI 菜单快捷键二次触发造成“打开又立刻关闭”的闪烁）；
     - 菜单项点击走鼠标路径不经过 `keyDown` monitor，两者互不冲突。
   - 若当前窗口正处于文件重命名、Sheet 弹窗（如前往文件夹、批量重命名、保存工作区、冲突弹窗）中：
     - 若面板未打开，不强制打断模态 Sheet（Sheet 存在时忽略）；若正在行内重命名，先取消行内重命名或允许用户呼出（默认：模态 Sheet 打开时不呼出，行内重命名时先取消重命名再呼出，符合直觉）。

---

### 3.3 搜索、聚合与排序引擎（纯 Swift 模块）

新增纯逻辑模块（不依赖 SwiftUI 视图，100% 单元测试覆盖）：
- `FileManage/Services/FuzzyMatcher.swift`
- `FileManage/Models/CommandPaletteItem.swift`
- `FileManage/Services/CommandPaletteEngine.swift`

#### 模糊匹配算法（`FuzzyMatcher`）
- 支持**大小写不敏感**子序列匹配与多词空格分词匹配（如敲 `fm vw` 命中 `FileManage/Views`，敲 `dl` 命中 `Downloads`，敲 `双栏` 或 `dual` 命中「开启/关闭双栏模式」）。
- 计分维度：
  - 完整相等 > 前缀匹配 > 词/路径段边界匹配（`/`、`-`、`_`、空格、驼峰大写后首字符）> 连续字符命中加分 > 越靠近末尾路径名权重越高 > 较短标题略优。
- 返回 `FuzzyMatchResult(score: Double, matchedRanges: [Range<String.Index>])`，支持前端精准高亮标题中的命中字符。

#### 五类条目模型（`CommandPaletteItem`）
```swift
enum CommandPaletteCategory: String, CaseIterable, Identifiable, Sendable {
    case all            // 全部（仅用于筛选胶囊）
    case openTab        // 已打开标签
    case frequentFolder // 高频目录
    case favorite       // 收藏
    case workspace      // 工作区
    case action         // 常用操作
}
```
条目包含：`id`, `category`, `title`, `subtitle`, `iconName`, `tint`, `keywords`, `shortcutHint`, `badge`, `isAvailable`（失效路径为 `false`）, `supportsOpenInNewTab`（目录/收藏为 `true`）, `payload`（强类型枚举：`switchTab(UUID)` / `openFolder(URL)` / `applyWorkspace(WorkspacePreset)` / `runAction(CommandPaletteActionID)`）。

#### 去重与排序策略
- **收藏与高频目录合并去重（仅在「全部」视图）**：若某收藏目录同时在高频访问记录中，只展示一条（保留收藏标识与更高的 Frecency 加权分），避免同一目录连出现两行；切换到「目录」或「收藏」单分类胶囊时各自完整展示。
- **已打开标签**：展示当前窗口所有标签，当前激活标签标注 `"当前"` 徽章；未输入关键字时非当前标签优先排在当前标签前面，方便一键切回其他标签。
- **内置常用操作清单（首批精选高价值操作，附中英文检索关键词）**：
  - 新建标签页（`new tab`, `xj`, `⌘T`）
  - 关闭当前标签页（`close tab`, `⌘W`，仅 `canCloseActiveTab` 时启用）
  - 开启 / 关闭双栏模式（`dual pane`, `split`, `⌥⌘D`，文案随当前状态动态显示）
  - 切换隐藏文件显示（`hidden`, `dotfile`, `⌘⇧.`，文案随当前状态动态显示）
  - 新建文件夹（`new folder`, `mkdir`, `⌘⇧N`）
  - 新建文本文件 / 新建 Markdown 文件（`new file`, `txt`, `md`）
  - 切换视图：图标 / 列表 / 分栏 / 画廊（`view`, `icon`, `list`, `column`, `gallery`，双栏下自动禁用分栏视图）
  - 聚焦搜索窗口（`search`, `find`, `⌘F`）
  - 前往文件夹（`go to folder`, `path`, `⌘⇧G`）
  - 编辑路径栏（`edit path`, `location`, `⌘L`）
  - 在终端中打开当前目录（`terminal`, `shell`）
  - 保存当前布局为工作区（`save workspace`, `⌘⇧S`）
  - 显示 / 隐藏简介检查器（`inspector`, `info`, `⌘I`）
  - 显示 / 隐藏路径栏（`path bar`）
  - 显示 / 隐藏状态栏（`status bar`）
  - 刷新当前目录（`refresh`, `reload`, `⌘R`）
  - 打开偏好设置（`settings`, `preferences`, `⌘,`）
- **快捷前缀语法（与顶部分类胶囊联动）**：
  - `>` 开头：聚焦「操作」
  - `@` 开头：聚焦「标签」
  - `#` 开头：聚焦「工作区」
  - `*` 开头：聚焦「收藏」
  - 其余输入：在当前选定分类（默认「全部」）中按 `fuzzyScore + frecencyBoost + categoryPriority` 扁平排序，最相关结果永远位于第 1 行，敲完即回车。
- **空输入默认视图（分组展示）**：
  - 按「已打开标签（最多 4）→ 高频目录（最多 6）→ 收藏（去重后最多 6）→ 工作区（最多 4）→ 常用操作（精选 6）」展示，一屏之内直觉呈现最常用入口。

#### 执行语义（多栏 / 多标签 / 工作区 / 失效路径）
- **目录 / 收藏**：
  - `↩`（或单击）：在**当前标签的活动栏**（`app.browser`）直达并记录访问；若路径已不存在，不关闭面板，在底部状态区温和提示 `"该目录已不存在或已被移动"`。
  - `⌘↩`（或 `⌘+单击`）：在**新标签页**打开该目录并立即切换过去。
- **已打开标签**：`↩` 立即调用 `app.tabManager.selectTab(id:)` 切换过去。
- **工作区**：`↩` 调用 `app.applyWorkspace(preset)` 恢复布局；列表行明确展示 `"N 个标签 · 替换当前标签"` 副标题/提示，避免用户误解。
- **常用操作**：先关闭面板，再在下一轮主线程 tick（或立刻）执行对应动作（确保需要弹 Sheet/聚焦搜索/聚焦路径栏的动作焦点不被面板关闭覆盖）。
- **关闭与焦点恢复**：无论执行跳转还是 `Esc`/点击遮罩关闭，统一将焦点归还给 `app.browser.requestFocusForActiveColumn()`（除非执行的是打开设置、搜索窗口、前往文件夹、编辑路径栏等自带焦点的动作）。

---

### 3.4 界面与视觉体验

#### 快速跳转面板（`FileManage/Views/CommandPaletteView.swift`）
- **定位与尺寸**：
  - 挂在 `ContentView` 顶层 `.overlay` 中，全窗口微暗遮罩（浅色模式 `black 0.16` / 深色模式 `black 0.34`），点击外部即关闭。
  - 卡片顶部留白约窗口高度的 `11%`（最小 44pt，最大 88pt），水平居中；宽度 `min(620, max(440, windowWidth - 48))`，最大高度 `min(470, max(280, windowHeight - 96))`。
  - 材质与边框：macOS 26 使用 `.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))` 配合柔阴影；旧系统使用 `.regularMaterial` + `0.5pt` 高光描边 + `shadow(color: .black.opacity(0.24), radius: 28, y: 12)`。
  - 动效：`.snappy(duration: 0.16)`，配合轻微缩放 `0.975 → 1.0` + 透明度过渡。
- **三段式清晰结构**：
  1. **搜索栏**：左侧放大镜（或当前前缀对应的分类图标）+ 16pt 无边框输入框 + 清空按钮 + 右侧当前呼出快捷键胶囊（如 `⌘K`）。
  2. **分类胶囊栏**：`全部` / `高频目录` / `收藏` / `工作区` / `标签` / `操作` 一字排开，点击或按 `Tab` / `⇧Tab` 切换；当前选中胶囊高亮，视觉轻盈不喧宾夺主。
  3. **结果列表**：
     - 选中行带柔和圆角高亮背景（accent 色浅 tint 或系统强调色）；
     - 左侧 28×28 圆角图标徽章（按类别柔和区分色彩：目录蓝、收藏琥珀、标签青、工作区紫、操作靛蓝）；
     - 中间主标题（命中字符加粗 + accent 高亮）+ 次行精简路径（主目录自动折叠为 `~`）或操作说明；
     - 右侧元数据：类别轻标签 / 快捷键 keycap / 访问频次提示 / 失效目录 `"不存在"` 灰标；选中目录行时额外浮现轻提示 `⌘↩ 新标签`；
     - 空结果态：友好的居中图标 + `"没有匹配「xxx」的结果"` + 提示切换分类或清空输入。
  4. **底部快捷键提示栏**：极窄分割线底部条，动态展示当前选中项可用快捷键（`↑↓ 选择` · `↩ 打开` · `⌘↩ 新标签` · `Tab 分类` · `Esc 关闭`），零学习成本；若触发失效路径提示，则在底部条右侧临时展示警示文案 2.5 秒。
- **键盘导航零冲突实现**：
  - 输入框使用原生自动聚焦 `TextField`（或封装 `NSSearchField`/`NSTextField` 避免 `↑/↓/Tab/Esc/↩` 触发系统提示音），并在面板打开期间通过局部键盘拦截准确接管 `↑`、`↓`、`⌃N`、`⌃P`、`↩`、`⌘↩`、`Tab`、`⇧Tab`、`Esc`；
  - `ContentView.hasActiveOverlay` 纳入 `app.isCommandPalettePresented`，确保底层双栏 `Tab` 切栏与列表快捷键彻底静音；
  - 仅在鼠标真实移动时更新悬停/选中，避免键盘滚动时静止鼠标指针抢走选中项。

#### 设置页快捷键录制器（`FileManage/Views/ShortcutRecorderView.swift` + `SettingsView.swift`）
- 在「设置 → 快捷键与关于」中新增 **「全局快速跳转」** 分组（位于「关于」下方、内置快捷键上方）：
  - 行项：`呼出快速跳转面板`
  - 右侧控件：可点击的圆角快捷键按钮（显示当前如 `⌘K`）。
    - 点击进入录制态：边框亮起强调色，文案变为 `"按下新快捷键…"`，此时 `appSettings.isRecordingShortcut = true`。
    - 按 `Esc` 取消录制；按下合法组合键立即校验冲突：
      - 无冲突 → 立即保存并退出录制态；
      - 与内置/系统快捷键冲突或缺少修饰键 → 保持当前快捷键不变，在行下方以红色小字清晰提示原因（如 `"与「聚焦搜索」(⌘F) 冲突，请换一个组合键"`）。
  - 当当前快捷键不是默认 `⌘K` 时，右侧出现 `"恢复默认"` 小按钮一键还原。
- 下方三组内置快捷键列表统一从 `BuiltInShortcutCatalog` 读取，确保与冲突检测始终同步。

---

## 4. 边界情况与约束

| 边界场景 | 预期行为 |
| --- | --- |
| 多窗口同时打开 | 每窗口独立 `isCommandPalettePresented` 状态，快捷键仅在当前 key window 生效，标签页仅展示当前窗口标签 |
| 双栏模式 | 回车在当前活动栏（`leftBrowser` 或 `rightBrowser`）打开目录；`⌘↩` 新建标签打开 |
| 失效路径（目录已删除/外接盘拔出） | 面板打开时一次快照检查存在性；失效项灰显标注 `"路径不存在"`；回车不跳错目录并给出轻提示 |
| 模态 Sheet 打开期间按 `⌘K` | 不叠加在 Sheet 上方（忽略触发），保持模态层级干净 |
| 正在录制新快捷键时按当前 `⌘K` | 因 `isRecordingShortcut == true`，不会呼出面板，而是由录制器正常捕获 |
| 中文输入法（IME）开启时 | 快捷键匹配基于 `charactersIgnoringModifiers` / keyCode，不受中文输入法状态干扰；搜索输入正常支持 IME 组字（`hasMarkedText` 期间不误提交回车） |
| 窗口尺寸很小 | 卡片宽度自适应 `windowWidth - 48`（最小 440pt），高度自适应 `windowHeight - 96` |

---

## 5. 验证策略

遵循项目现有测试模式（`Tests/*.swift` 独立可执行测试 + `xcodebuild` 全量编译）：
1. **新增单元测试 `Tests/CommandPaletteTests.swift`**：
   - `FuzzyMatcher`：精确/前缀/子序列/分词/边界加分/大小写不敏感/高亮范围准确性测试。
   - `DirectoryVisitRecord` & `AppSettings`：Frecency 时间衰减计分、频次累加、120 条上限淘汰、旧 `recentPaths` 冷启动迁移、`recentPaths` 同步一致性。
   - `KeyboardShortcutBinding` & `BuiltInShortcutCatalog`：合法性校验、显示字符串排序（`⌃⌥⇧⌘`）、Codable 往返、内置与系统快捷键冲突检测、恢复默认。
   - `CommandPaletteEngine`：五类数据源聚合、空输入分组与上限、收藏与高频去重、前缀过滤（`>`/`@`/`#`/`*`）、无效路径标记。
2. **回归测试**：运行现有 `Tests/TabManagerTests.swift`、`Tests/AppSettingsFavoritesTests.swift`、`Tests/DualPaneTests.swift` 等相关单测确认零回归。
3. **Xcode 构建验收**：运行 `xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build` 验证编译零错误零新增警告。
4. **独立只读审查**：代码实现与测试通过后，按团队规范发起独立只读审查，核查状态生命周期、事件拦截、多窗口隔离与内存泄漏（`NSEvent` monitor 释放）。

---

## 6. 留给实现的细节（Builder Discretion）
- 具体 SF Symbol 图标选型、分类胶囊微调间距与行高细节。
- 空结果/空历史提示文案润色。
- `NSSearchField` / `NSTextField` 包装或 SwiftUI + `NSEvent` 本地键盘处理在 IME 组字期间回车判定的具体桥接写法。
