# 剪贴板内容粘贴为文件（Paste as File）设计文档

## 意图与背景

在任意目录中，用户经常需要将截图、浏览器复制的图片、或一段文本/JSON 快速保存为当前目录下的文件。过去必须先打开外部编辑器再另存为，路径长且打断浏览节奏。本功能让用户在任意目录直接按 `⌘V` 或右键「将剪贴板内容粘贴为文件」一步落盘。

## 目标与非目标

**目标：**
- 在任意目录按 `⌘V`，当剪贴板无应用内剪切文件且无系统文件 URL 时，自动将剪贴板中的图片或文本粘贴为文件。
- 目录空白处右键菜单在剪贴板无文件 URL 且存在可粘贴图片/文本时，显示「将剪贴板内容粘贴为文件」；工具栏「更多」菜单同步提供该入口（无内容时置灰）。
- 剪贴板为位图图片 → 编码为 PNG，命名为 `剪贴板图片 yyyy-MM-dd.png`（重名自动按 ` 2`、` 3` 递增），落盘后刷新目录并选中，不进入行内重命名。
- 剪贴板为非空文本 → 自动识别合法 JSON 对象 `{...}` / 数组 `[...]` 存 `.json`，其余存 `.txt`，原文 UTF-8 写入；默认命名为 `剪贴板文本 yyyy-MM-dd.json/.txt`（重名自动递增），创建后立即进入行内重命名（选中主文件名不含扩展名）。
- 粘贴落盘写入撤销栈，支持 `⌘Z` 移入废纸篓；不改写系统剪贴板内容（不破坏用户剪贴板与剪切态）。

**非目标：**
- 不引入大文件传输进度弹窗或覆盖冲突对话框（直接防重名递增原子写入）。
- 不格式化/重写 JSON 文本内容，保持剪贴板原文 UTF-8 字节。
- 不将独立搜索窗口、压缩包浏览窗口纳入右键粘贴范围。
- 不修改「将项目移动到此处」（`⌥⌘V`）的行为，该动作继续仅对文件 URL 生效。

## 约束

- macOS 26 / SwiftUI + AppKit 单进程架构，不引入第三方依赖。
- 全工程 UI 文案硬编码中文，不引入 i18n 框架。
- 输入框（重命名框、路径栏、搜索框等 `NSTextView`）聚焦时 `⌘V` 继续放行原生粘贴；存在叠层弹窗/重命名上下文（`hasActiveOverlay`）时拦截目录级 `⌘V`。
- 禁止使用 ICU 周历年 `YYYY`，日期统一使用本地时区公历 `yyyy-MM-dd`（`en_US_POSIX`）。
- 独立测试沿用 `Tests/` 下的 `@main` + `swiftc -parse-as-library` 脚本模式。

## 方案选型（Approaches）

考虑了两种实现思路：
1. **扩展现有 `FileClipboard` / `ClipboardWatcher` + 复用 `FileActions` / `AppState` 新建文件与行内重命名管线（已采纳）**：在 `FileClipboard` 增加图片/文本探查与读取，经由 `ClipboardFileContent` 封装纯逻辑（JSON 识别、命名、PNG 编码），在 `FileActions.paste` 末尾回落到 `pasteClipboardAsFile`，并复用 `uniqueFileURL`、`undoHistory` 与 `AppState` 的行内重命名触发机制。轻量、与双栏/多视图天然兼容、不破坏系统剪贴板。
2. **先写入临时文件再写入 `NSPasteboard` 复用 `FileTransferEngine` 拷贝流（已放弃）**：会改写系统剪贴板并破坏剪切态，且会触发多余的传输进度与冲突弹窗，背离轻量即时体验。

## 关键行为设计

1. **剪贴板优先级**：`应用内剪切文件 (activeCutURLs)` > `系统文件 URL (readFileURLs)` > `位图图片 (PNG/TIFF/JPEG/HEIC/GIF/WebP/BMP)` > `非空纯文本 (.string)`。
2. **防止误判**：
   - 当剪贴板包含文件 URL 时（如访达复制文件同时携带图标 TIFF 与文件名文本），`hasPasteableContent` 与 `readPasteableContent` 一律返回 `false` / `nil`。
   - 仅识别常见位图类型，排除 `.pdf` / `.rtf` / `.html`，避免从 Word/Pages/Xcode 复制富文本时被附带的 PDF 预览误存为 PNG。
   - JSON 判定仅接受去首尾空白后首尾为 `{...}` 或 `[...]` 且 `JSONSerialization` 解析为字典/数组的文本，避免 `123` / `true` / `null` 误存为 `.json`。
3. **落盘与行内重命名**：
   - 使用 `Data.write(to: destination, options: .withoutOverwriting)` 写入，失败通过 `presentError` 展示本地化错误详情。
   - `AppState` 抽取共享辅助方法 `beginInlineRenameWhenVisible`，同时检测 `visibleEntries` 与 `activeColumn?.entries`，在列表/图标/画廊/分栏四视图下均能稳定进入行内重命名。
