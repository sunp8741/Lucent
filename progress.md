# Progress Log

## Session 1 — 2026-10-31

### 环境
- macOS 27.0 / Xcode 27.2 / Swift 6.4.2 / SDK 27.2
- 工作目录初始为空，从零搭建

### 构建
- Debug：`xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build` → BUILD SUCCEEDED
- Release：同命令 `-configuration Release -derivedDataPath build-release` → BUILD SUCCEEDED
- 自有代码 0 warning；仅 xcodebuild 的 CoreSimulator / AppIntents 系统提示
- 产物：`dist/FileManage.app`（universal x86_64+arm64，ad-hoc 签名）

### 功能验证（实际操作 + 截图）

1. 启动：默认主目录，32 个项目；路径栏 Macintosh HD › Users › sunpeng
2. 边栏：点击「下载」→ 标题 Downloads，加载 114 个项目；点击「文稿」等同样生效
3. 多栏：键盘 ↓ 选中 115 → 自动打开第二列；嵌套 A/B/C 用 → 连按展开 4 列，横向自动滚动到活动列；← 回到 B 列，活动列标题同步
4. Quick Look：空格预览文件夹（系统文件列表预览）与 image.png（图片面板）；Esc 关闭后键盘操作恢复
5. 设置：⌘, 或工具栏齿轮打开；通用/边栏/右键菜单三页正常
   - 边栏关闭「应用程序」→ 边栏即时隐藏
   - 右键菜单关闭「显示简介」→ 文件右键菜单立即缺少该项
   - 拖拽「移到废纸篓」到第 2 位 → 菜单顺序立即变化
   - `defaults export` 解码 `settings.contextMenuItems` 确认顺序与开关写入 UserDefaults
6. 文件操作（在 ~/FileManageTest 内）：
   - ⌘⇧N 新建「未命名文件夹」→ 磁盘存在且 UI 自动选中
   - 菜单「重新命名」→ sheet 预填名称，改名「测试文件夹」→ 磁盘改名且 UI 选中新名称
   - 「复制副本」→ 磁盘出现「测试文件夹 副本」，UI 选中副本
   - ⌘⌫ → 副本进入废纸篓，UI 刷新为 2 个项目
   - 切换隐藏文件 → `.hidden-test.txt` 显示/隐藏，计数 2 ↔ 3
7. 导航：面包屑点击 FileManageTest → 标题变化；⌘[ 返回 子文件夹；⌘] 前进
8. 大目录：生成 20,000 个文件，重启后正常加载；End/PageDown 滚动至 19999，界面可交互
9. 持久化：重启后恢复到上次目录；右键菜单配置持久化
10. 中文化 + 图标：菜单栏显示「文件管理器 文件 编辑 显示 浏览 窗口 帮助」；Dock 显示自绘蓝色文件夹图标

### 修复记录
- URL 尾斜杠差异导致程序化选中匹配失败 → 统一按 `standardizedFileURL.path` 比较
- SwiftUI List 在数据刷新时回写 nil 选中 → 忽略 nil，仅由业务显式清空
- 增加每列加载代际，丢弃过期异步结果
- 移除临时调试日志、未使用的方法（selectProgrammatically、icon(for:size:)、FileActionError.unknown）

### 清理
- 删除测试目录 ~/FileManageTest；重置应用偏好（`defaults delete dev.sunpeng.FileManage`）
- 测试时废纸篓中的「测试文件夹 副本」因系统权限未能由脚本删除，留在废纸篓，属于测试残留

### 测试结果
全部通过。五项完成标准均可实际操作复现。


## Session 2 — 2026-10-31（预览改造）

### 需求
- 反馈：选中的是文件，空格弹出的却是文件夹内容列表；要求图片/Word/PDF/Excel 直接显示内容，txt/json 显示文本。

### 实现
- 新增 `PreviewManager` + `PreviewPanelView`：独立 NSPanel 内容预览，空格/Esc 关闭，关闭后恢复列表焦点
- `PreviewLoader` 按类型分派：
  - 图片 → NSImage
  - PDF → PDFKit
  - Word/RTF → NSAttributedString（保留表格、字体）
  - xlsx/xlsm → `XLSXLoader`（unzip + XMLParser）表格
  - txt/json/md/csv/代码/plist → NSTextView（JSON 格式化、2 MB 截断提示）
  - 文件夹 → 摘要（图标/项目数/路径/操作）
  - 其他 → QLPreviewView 兜底
- 修复预览目标：空格/Return 使用 `app.browser.activeSelection`；selection binding 写入时聚焦所在列
- 删除旧的 QuickLookManager 引用

### 验证（截图）
- 文件夹：摘要面板，无文件列表
- Word：合成 docx 与含表格的真实 docx 均正确显示
- Excel：合成 xlsx（月份/销售额）与真实计划表（多列文本/数值）均显示为表格，列宽自适应
- JSON：格式化等宽文本
- 图片：按比例缩放
- PDF：PDFKit 正文
- txt：文本内容
- zip：QLPreviewView 展示归档内容
- 点击第二列 a.txt → 空格 → 面板标题 a.txt（原 bug 已修复）
- 关闭面板后 ↓ 可继续选择，焦点恢复
- Release 构建通过，dist 已更新


## Session 3 — 2026-10-31（多标签页 Multi-Tab）

### 需求
- 给文件管理器添加多 Tab 功能，每个 Tab 是独立的显示。
- 确认设计：右侧浏览区顶部常驻 macOS Finder 风格分段标签栏、各标签独立列状态与历史、末位保护（仅剩 1 个不可关闭）、切标签关闭预览、新标签默认路径可在设置中配置。

### 实现
- 新增 `NewTabDefaultLocation` 及 `AppSettings` 持久化，`SettingsView` 通用页提供 Picker 与自定义文件夹选择。
- 新增 `TabItem` 与 `TabManager`：
  - 维护独立的 `BrowserModel` 实例；
  - 动态派生标签标题与文件夹/磁盘 SF Symbol；
  - 内置末位保护（`canCloseActiveTab == tabs.count > 1`）、自动激活邻近标签、⌘1~9 直达与 ⌘⇧] / ⌘⇧[ 循环轮转。
- 改造 `FileActions`：解耦目标 `BrowserModel` 绑定，重命名/副本/删除/新建文件夹异步完成后精确刷新操作发起时的标签。
- 改造 `AppState`：集成 `TabManager`，`browser` 改为活动标签的动态代理，切标签自动调用 `preview.close()` 关闭快速查看并回还焦点。
- 新增 `TabBarView`：macOS 原生 Finder 紧凑分段标签栏，集成关闭按钮、悬停高光与新建「+」按钮，嵌入 `DetailView` 顶部常驻。
- 菜单与快捷键联动：`FileManageCommands` 接入 ⌘T、⌘W（主窗口多标签时关闭）、⌘1~9、⌘⇧] / ⌘⇧[，并在切换活动标签时同步更新边栏高亮和上次位置持久化。

### 验证
- 单元与集成测试：
  - `Tests/SettingsTabTests.swift`：默认位置解析与 fallback 通过；
  - `Tests/TabManagerTests.swift`：多标签生命周期、末位保护、循环轮转全部通过；
  - `Tests/AppStateTabIntegrationTests.swift`：动态代理与切标签关闭预览通过；
  - `Tests/E2EVerificationScript.swift`：4 标签并发、物理隔离、⌘1直达、循环切换、末位保护全部通过。
- 全量 Release 构建通过，产物已导出至 `dist/FileManage.app`（5.3 MB 通用二进制，代码签名正常）。

