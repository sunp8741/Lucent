# Task Plan: macOS 文件管理器（FileManage）

## Goal

开发一个可编译运行的 macOS 原生文件管理器 SwiftUI 应用，初版实现：
1. 左侧边栏显示盘符与常用目录，点击切换。
2. 右侧多栏（列）浏览，可逐级展开目录。
3. 空格键 Quick Look 预览选中文件。
4. 设置页面集中管理偏好。
5. 右键菜单可配置（显示/隐藏、顺序）。

技术约束：SwiftUI 为主，使用 macOS 26+ Liquid Glass（`glassEffect`）等新特性；优先系统原生能力；大目录懒加载、后台 IO、滚动流畅。

**完成标准：`xcodebuild` Debug/Release 均通过；应用可启动；五项功能已逐项实际操作验证。**

## Environment (verified)

- macOS 27.0（Build 26A428），Xcode 27.2，Swift 6.4.2
- macOS 27.2 SDK；`SwiftUICore.glassEffect` 标注 macOS 26.0+
- 无 xcodegen / tuist → 手写 `.xcodeproj`，使用 Xcode 16+ 文件系统同步组
- 部署目标 macOS 26.0；Swift 5 语言模式

## Key Decisions

| 决策 | 选择 | 理由 |
|------|------|------|
| 工程形式 | 手写 Xcode 工程 + 同步文件组 | 可直接用 Xcode 打开；新增文件免改工程 |
| 主窗口 | SwiftUI `Window` 单窗口 + `NavigationSplitView` | 文件管理器单窗口语义 |
| 多栏浏览 | 自定义横向列视图 + 每列 SwiftUI `List` | 原生虚拟化/选择/键盘，比自绘更稳 |
| 目录读取 | `Task.detached` 读取 + `NSCache` | 不阻塞主线程；回退目录秒开 |
| URL 比较 | 统一 `standardizedFileURL.path` | 目录 URL 可能带尾斜杠，直接 `==` 不可靠 |
| Quick Look | `QLPreviewPanel`（Quartz） | 系统原生预览面板 |
| 设置 | `Settings` scene + `TabView` | 原生 ⌘, 设置窗口 |
| 持久化 | `@Observable AppSettings` + UserDefaults | 设置/菜单/上下文单一数据源 |
| 沙盒 | 关闭 App Sandbox | 文件管理器需遍历任意目录 |
| 签名 | ad-hoc | 本地构建即可运行 |

## Phases

### Phase 1: 工程脚手架 — complete
- 手写 `FileManage.xcodeproj`（objectVersion 77、`PBXFileSystemSynchronizedRootGroup`）与共享 scheme
- **Verify:** `xcodebuild ... Debug build` 成功；应用启动并截图成功

### Phase 2: 数据层 — complete
- `FileEntry`、`DirectoryLoader`（后台读取、NSCache、失效、加载代际校验）
- `BrowserModel`（列状态、选择、历史、刷新、程序化选中）
- 文件夹优先 + `localizedStandardCompare` 排序；隐藏文件标记；包（.app）按文件处理
- **Verify:** 编译通过；2 万项目录后台加载，UI 可交互

### Phase 3: 主界面：边栏 + 多栏浏览 — complete
- `NavigationSplitView`、常用目录/磁盘（挂载通知刷新）
- 列视图逐级展开、列头、加载/错误/空态、横向自动滚动
- 上下选择、左右切列、双击打开、路径面包屑、状态栏
- **Verify:** 截图为证；2/4 列展开、左右键焦点切换、面包屑与前进后退均可用

### Phase 4: Quick Look — complete
- `QuickLookManager`（QLPreviewPanel dataSource/delegate），空格切换，选中变化同步面板
- **Verify:** 文件夹与 PNG 文件均弹出系统 Quick Look 面板（截图）

### Phase 5: 设置 + 右键菜单配置 — complete
- 通用 / 边栏 / 右键菜单三个设置页
- 右键菜单项显示开关 + 拖拽排序 + 恢复默认，配置 JSON 存 UserDefaults
- 右键动作已实现：打开、打开方式、快速查看、访达显示、显示简介、重命名、复制副本、拷贝路径、终端打开、废纸篓；空白区菜单提供新建文件夹/刷新/终端/隐藏文件
- **Verify:** 菜单即时增减与重排；`defaults` 解码确认持久化；边栏项隐藏即时生效

### Phase 6: 文件操作与菜单命令 — complete
- 新建文件夹、重命名 sheet、复制副本、废纸篓、拷贝路径、访达/终端、刷新
- 主菜单与快捷键（空格、⌘⌫、⌘⇧N、⌘I、⌥⌘C、⌘R、⌘[ / ⌘]）
- **Verify:** 在临时目录实际操作并核对磁盘结果与 UI 刷新

### Phase 7: 打磨与性能 — complete
- Liquid Glass 快捷操作条（`GlassEffectContainer` + `glassEffect` + `.buttonStyle(.glass)`）
- 应用图标（生成 1024 底图并导出全套尺寸）、zh-Hans 本地化（菜单栏/标准菜单中文）
- 大目录 20,000 项加载与滚动验证；移除调试日志与死代码
- **Verify:** Debug/Release 构建均无自有代码警告

### Phase 8: 最终验收 — complete
- Debug、Release 构建成功；Release 包导出至 `dist/FileManage.app`
- 五项功能逐项验证通过（见 progress.md）
- 测试数据清理，偏好恢复默认

### Phase 9: 预览改造（内容直出）— complete
- 用自绘 `NSPanel` 替换系统 Quick Look 面板：图片 / PDF / Word / Excel / 文本 / 文件夹摘要分别渲染
- 修复空格预览取错目标：改为使用全局 `activeSelection`，并让点击的列获得键盘焦点
- 关闭预览后自动恢复文件列表焦点；面板内空格 / Esc 关闭
- Excel：解析 xlsx（unzip + XML），逐工作表表格呈现，列宽按内容自适应
- 其他格式回退 `QLPreviewView`（系统生成器），不引入第三方依赖
- **Verify:** 见下方验证矩阵与 progress.md

## Verification Matrix

| 功能 | 结果 | 证据 |
|------|------|------|
| 边栏常用目录点击切换 | ✅ | 点击「下载」窗口标题变 Downloads |
| 边栏磁盘列表 | ✅ | Macintosh HD / CloudDrive 显示 |
| 边栏项目显隐设置 | ✅ | 关闭「应用程序」后边栏即时消失 |
| 多栏逐级展开 | ✅ | 嵌套 A/B/C 展开 4 列并横向滚动 |
| 左右键列间移动 | ✅ | 活动列标题 C → B |
| 双击文件夹设为根 | ✅ | 标题 子文件夹 |
| 空格 Quick Look | ✅ | 文件夹列表预览、PNG 图片预览 |
| 设置页 | ✅ | 三个标签页、控件可用 |
| 右键菜单显隐 | ✅ | 关闭「显示简介」后菜单项消失 |
| 右键菜单排序 | ✅ | 拖拽「移到废纸篓」到第 2 位，菜单同步；UserDefaults 持久化 |
| 新建文件夹 | ✅ | 磁盘创建 + UI 自动选中 |
| 重命名 | ✅ | 磁盘改名 + UI 选中新名称 |
| 复制副本 / 废纸篓 | ✅ | 磁盘出现「测试文件夹 副本」，随后被移除 |
| 隐藏文件 | ✅ | `.hidden-test.txt` 随开关出现/消失 |
| 面包屑 / 后退 / 前进 | ✅ | 标题与路径栏同步变化 |
| 大目录性能 | ✅ | 20,000 项加载、滚动到底部 |
| 恢复上次位置 | ✅ | 重启后直接打开上次目录 |
| 中文菜单与图标 | ✅ | 菜单栏「文件管理器 / 文件 / 编辑 / 显示…」；Dock 图标生效 |
| 预览目标正确 | ✅ | 第二列点击 a.txt 后空格 → 面板标题 a.txt（原为文件夹） |
| 图片预览 | ✅ | PNG 内容按比例显示 |
| PDF 预览 | ✅ | PDFKit 连续分页显示 PDF 正文 |
| Word 预览 | ✅ | docx 含表格的真实文档完整呈现表格与文字 |
| Excel 预览 | ✅ | 自研 xlsx 解析：工作表名、列号、行号、文本/数值、自适应列宽 |
| 文本 / JSON | ✅ | txt 直出；JSON 自动格式化并等宽显示 |
| 文件夹预览 | ✅ | 显示图标、项目数、路径与操作按钮，不再列文件清单 |
| 其他格式 | ✅ | zip 回退 QLPreviewView，展示归档内容 |
| 关闭预览恢复焦点 | ✅ | 空格关闭后 ↓ 可继续选择下一项 |

## Errors Encountered

| 预览面板取错目标 | 1 | 空格处理使用列快照而非全局选中，且点击深列后焦点未迁移；改为读取 `activeSelection` 并在选择时设置焦点 |
| 关闭预览后键盘失效 | 1 | NSPanel 关闭后主窗口无第一响应者；关闭回调触发 `focusRequest` 恢复活动列焦点 |
| NSEvent 本地监听触发 Sendable 警告 | 1 | 改为 `PreviewPanel.sendEvent` 拦截空格 / Esc，同时保证文本视图聚焦时也能关闭 |
| QLPreviewView 初始化返回可选 | 1 | 兜底视图返回 NSView 并安全降级，避免强解包 |

| Error | Attempt | Resolution |
|-------|---------|------------|
| 新建后程序化选中立即丢失 | 1 | 延迟重设选中 —— 无效 |
| 新建后程序化选中立即丢失 | 2 | 文件日志定位到 URL 不相等（目录 URL 尾斜杠差异）；改为规范化路径比较，并忽略 List 回写的 nil 选中 |
| print 日志重定向无输出 | 1 | 改为直接写文件日志，定位完成后移除 |
| 标准菜单为英文 | 1 | 项目 developmentRegion 改为 zh-Hans，增加 zh-Hans.lproj/InfoPlist.strings，菜单栏中文化 |
| QLPreviewPanelDataSource 并发警告 | 1 | dataSource 协议加 `@preconcurrency`（delegate 加无效，已移除） |
| 自动化点击未生效 | 1 | 宿主应用抢占前台；每次鼠标操作前显式 `set frontmost`，并按全屏截图换算坐标 |

## Next Step

预览改造已完成。可选后续：xlsx 日期/合并单元格/单元格底色还原、预览内上下键切换文件、FSEvents 自动刷新、多选与拖拽移动、搜索过滤。
