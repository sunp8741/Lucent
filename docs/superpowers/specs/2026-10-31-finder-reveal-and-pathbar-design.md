# 接管“在访达中显示”与可编辑路径栏

日期：2026-10-31
状态：待批准

## 意图

FileManage 目前只能作为独立文件管理器使用。两块体验补齐：

1. 其他应用调用“在访达中显示 / Show in Finder / Open in Finder”时，转到 FileManage，并在设置中可开关。
2. 底部路径栏点击右侧空白区域，整条切换为可编辑的路径输入框，便于全选复制路径、输入路径跳转。

## 已确认的事实

- QSpace Pro 的「“在访达中显示”使用」只写全局偏好
  `NSFileViewer = <bundle id>`，不修改 `public.folder` 的默认处理应用，因此访达本身不受影响。
- 本机 `NSFileViewer` 当前值为 `com.jinghaoshe.qspace.pro`（QSpace Pro 正在使用该功能）。
- QSpace 同时在 Info.plist 声明了 `public.folder`、`public.volume` 等文档类型（Role = Editor，Rank = Alternate），用于接收转发过来的打开事件。
- 本工程使用 `GENERATE_INFOPLIST_FILE = YES`，无法声明 `CFBundleDocumentTypes`；需要迁移为自定义 Info.plist。
- `NSWorkspace.setDefaultApplication` 可把应用设为文件夹默认打开应用，但本次**不使用**。

## 目标

- 第三方应用 reveal 时由 FileManage 打开目标所在目录并选中目标。
- 设置中提供开关，默认关闭；关闭后删除全局偏好，恢复 Finder。
- 路径栏点击空白进入编辑态，自动全选，回车跳转，Esc 取消。

## 非目标

- 不修改 `public.folder` 的默认处理应用，不影响双击文件夹与访达正常使用。
- 不接管桌面、打开/保存面板、⌘⇧R 之外的 Finder 内部行为。
- 不新增地址栏历史、自动补全等扩展功能。

## 方案

### 接管 reveal

**选定：精确接管（NSFileViewer）**

| 方案 | 说明 | 取舍 |
|---|---|---|
| 精确接管（选定） | 只写 `NSFileViewer`，仅 reveal 类请求改道 | 与 QSpace 行为一致，访达不受影响 |
| 完整接管 | 同时把 `public.folder` 默认处理器设为 FileManage | 双击文件夹也进 FileManage，全局影响大 |

实现要点：

- 新增 `FileRevealIntegration`（`Services/`）：
  - 读取 `CFPreferencesCopyValue("NSFileViewer", kCFPreferencesAnyApplication, ...)`。
  - 开启：写入本应用 bundle id；关闭：仅当当前值是本应用时删除该键。
  - 写入后 `CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)`。
  - 暴露当前接管者 bundle id，供设置页提示“当前由其他应用接管”。
- Info.plist（`FileManage/Info.plist`）：
  - 声明 `CFBundleDocumentTypes`：`public.folder`、`public.volume`（Role = Viewer，Rank = Alternate）。
  - 迁移原 `INFOPLIST_KEY_*` 对应的键：显示名、应用分类、Apple Events 用途说明等。
  - 工程设置改为 `GENERATE_INFOPLIST_FILE = NO` 与 `INFOPLIST_FILE = FileManage/Info.plist`。
- 接收打开事件：
  - 新增 `AppDelegate`，通过 `@NSApplicationDelegateAdaptor` 挂到 `FileManageApp`。
  - `application(_:open:)` → `AppState.handleExternalOpen(urls)`。
  - 目录：在当前活动标签导航进入；文件：导航到父目录并选中该文件。
- 设置页：
  - 「打开方式」页顶部新增「访达」Section，包含开关与说明。
  - 说明文字：只影响第三方应用的“在访达中显示”，已运行的应用需重启后生效。
  - 开关不进入 `AppSettings`，直接读写系统偏好；设置页出现时读取真实状态。

### 路径栏编辑

**选定：整条切换为输入框**

| 方案 | 说明 | 取舍 |
|---|---|---|
| 整条切换（选定） | 点击空白后面包屑整体替换为输入框 | 空间充足，复制一整条路径最方便 |
| 右侧内联 | 保留面包屑，仅右侧出现输入框 | 长路径可用宽度不足 |

实现要点：

- `PathBar` 增加编辑状态与草稿路径。
- 非编辑态：保留现有面包屑，整条路径栏可点击空白进入编辑。
- 编辑态：`TextField` 显示完整路径，自动聚焦并全选，回车提交，Esc 取消，失焦取消。
- 提交规则：
  - 展开 `~`；
  - 目录 → 导航；
  - 文件 → 导航到其父目录；
  - 不存在的路径 → 保持编辑态，不导航。
- 路径变化（其他方式导航）时退出编辑态。

## 需要改动的位置

- 新增：`FileManage/Services/FileRevealIntegration.swift`
- 新增：`FileManage/App/AppDelegate.swift`（若放入现有文件更合适，则就近）
- 新增：`FileManage/Info.plist`
- 修改：`FileManage/App/FileManageApp.swift`、`FileManage/App/AppState.swift`
- 修改：`FileManage/Models/BrowserModel.swift`（`navigate` 支持传入待选中项）
- 修改：`FileManage/Views/PathBar.swift`、`FileManage/Views/SettingsView.swift`
- 修改：`FileManage.xcodeproj/project.pbxproj`
- 测试：新增路径输入解析与开关读写的单元测试

## 手动验证

1. 开启开关后 `defaults read -g NSFileViewer` 为本应用 bundle id；关闭后该键消失。
2. 在文本编辑器中对一个文件选择“在访达中显示”，FileManage 打开父目录并选中该文件。
3. 访达内双击文件夹行为不变。
4. 路径栏点击空白 → 全选 → ⌘C 得到完整路径；输入 `~/Code/fileManage` 回车可跳转；Esc 取消。
5. Debug 与 Release 构建通过。

## 已知限制

- 已运行的第三方应用可能缓存了原设置，需要重启应用或系统后生效。
- 与 QSpace 等同类工具互斥：同一时间只有一个应用占据 `NSFileViewer`。
- macOS 26.4 及更高版本上该机制在部分应用中可能失效（QSpace 官方也标注了同样的问题）。
