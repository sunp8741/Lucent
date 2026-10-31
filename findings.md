# Findings

## Environment / API facts (verified)

- macOS 27.0, Xcode 27.2, Swift 6.4.2, SDK MacOSX27.2.sdk（2026-10-31）
- `SwiftUICore`：`glassEffect(_:in:)`、`Glass.regular/.clear/.identity`、`.interactive()`、`GlassEffectContainer`、`glassEffectID`；`PrimitiveButtonStyle.glass/.glassProminent`，均 macOS 26+
- 避免 `ArrangementViewStyle.overlay`（标记 anyAppleOS 27.1，本机 27.0 不可用）
- 无 xcodegen/tuist → 手写 pbxproj，`PBXFileSystemSynchronizedRootGroup` 自动收集 `FileManage/` 下源文件与资源
- 应用未沙盒、ad-hoc 签名；`xcodebuild` 直接产出可运行 app
- 中文本地化：`developmentRegion = zh-Hans` + `zh-Hans.lproj/InfoPlist.strings` 后，AppKit 标准菜单与菜单栏应用名变为中文
- 应用图标：asset catalog 的 `AppIcon.appiconset` + `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`；生成 1024 底图后用 `sips` 导出各尺寸

## Implementation notes

- 列浏览：每列一个 SwiftUI `List(selection:)`，NSTableView 支撑虚拟化与键盘；`@FocusState<UUID?>` 标记活动列
- 目录读取：`Task.detached(priority: .userInitiated)` + `FileManager.contentsOfDirectory`；仅取 `isDirectory/isPackage` 两个 key
- 缓存：`NSCache<NSURL, Box>`，countLimit 128；隐藏文件在视图层过滤，切换不重读目录
- 图标：`NSWorkspace.shared.icon(forFile:)` 由系统缓存，外层再包 `NSCache`
- Quick Look：`QLPreviewPanel.shared()` + dataSource；`NSURL` 直接作为 `QLPreviewItem`
- 玻璃快捷条：`GlassEffectContainer` 包住胶囊信息条与 `.buttonStyle(.glass)` 图标按钮
- 菜单命令通过 `FocusedValues` 暴露给 `Commands`；窗口失焦时菜单项自动禁用（原生行为）

## Bugs / pitfalls discovered

1. **目录 URL 尾斜杠**：`contentsOfDirectory` 返回的 URL 与 `appendingPathComponent` 构造的 URL 可能不相等，即使路径看起来一致。程序化选中必须用 `standardizedFileURL.path` 比较。日志证据：`match=false` 但路径字符串相同。
2. **List 回写 nil**：数据刷新/焦点变化时 SwiftUI List 会调用 selection binding 的 setter 传入 nil，清空模型选中。文件管理器中“点空白保持选中”是访达习惯，因此忽略 nil，只在业务上显式清空。
3. **异步加载乱序**：快速刷新可能导致旧结果覆盖新结果，给每列加 `loadGeneration` 丢弃过期结果。
4. **自动化测试坐标**：全屏截图需按 `屏幕点数/显示宽度` 换算；宿主应用会抢占前台，鼠标操作前需 `set frontmost`。
5. **打印缓冲**：从终端启动并把 stdout 重定向到文件时 `print` 不即时可见；调试用直接写文件。

## Preview iteration (2026-10-31)

- 系统能力验证：`NSAttributedString(url:)` 可直接读取 docx（含表格排版）；`PDFDocument`/PDFKit 渲染 PDF；`NSImage` 渲染图片；`QLPreviewView` 可作为未知格式兜底并展示 zip 内容。
- xlsx 无系统文本读取能力（`NSAttributedString` 返回 0 长度），采用 `/usr/bin/unzip -p` + `XMLParser` 解析 workbook / sharedStrings / worksheet，重建二维表格；unzip 只读不落盘。
- 空格预览 bug 根因：按键处理器位于每列视图，读的是该列的渲染快照；点击深列后焦点/快照可能仍是父列，于是预览了文件夹。改为全局 `activeSelection` 并在 selection binding 写入时同步聚焦该列。
- 自定义 NSPanel 关闭后主窗口没有第一响应者，键盘失效；通过 `BrowserModel.focusRequest` 让列视图重新落焦点。
- `NSEvent.addLocalMonitorForEvents` 在 Swift 6.4 下触发 NSEvent Sendable 警告；改为 `NSPanel.sendEvent` 拦截空格/Esc，可靠且无警告。
- `QLPreviewView(frame:style:)` 在 Swift 中为可选初始化，兜底视图安全降级。
- 预览面板：`.floating` + `hidesOnDeactivate`、可缩放、记忆窗口位置；文本视图支持选择与 ⌘F 查找。

## Performance evidence

- 20,000 个文件目录：首次加载约 1 秒（后台），列表立即出现首屏；End/PageDown 可滚动至最后一项
- 2 万项目录下状态栏计数正确，选择/快速条响应正常
- 列表使用 SwiftUI `List` 原生虚拟化，未一次性创建 2 万个行视图

## Open questions / risks

- 未接入 FSEvents：外部修改目录后需 ⌘R 刷新（已写入 README 限制）
- 「显示简介」依赖访达自动化授权；未在测试中触发 TCC 弹窗
- 未启用沙盒/Hardened Runtime，适用于本地使用；分发需另行签名与权限设计
