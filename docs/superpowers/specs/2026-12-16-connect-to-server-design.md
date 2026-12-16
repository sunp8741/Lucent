# 「连接服务器」功能设计文档

- **日期**：2026-12-16
- **状态**：待确认
- **目标范围**：在 FileManage 中实现仿 macOS 访达的「连接服务器」弹窗（默认快捷键 `⌘E`），通过 macOS 原生 `NetFS` 挂载支持 **SMB、WebDAV、FTP（只读）** 三种文件服务器协议，并配套收藏/历史管理、局域网 Bonjour 发现与侧边栏网络卷识别/断开能力。

---

## 1. 背景与目标

### 为什么做这个功能
用户在 macOS 上经常需要连接局域网 NAS 或远程文件服务器（SMB 共享、WebDAV 网盘、FTP 站点）。当前 FileManage 只能浏览已挂载到 `/Volumes` 的卷，必须切回访达按 `⌘K` 连接后再回来，流程割裂。本次在应用内提供与访达交互习惯一致的「连接服务器」弹窗与挂载闭环，同时保持项目**纯原生 SwiftUI/AppKit、零第三方依赖**的架构原则。

### 目标（Goals）
1. **快捷键与菜单入口**：在「前往」菜单新增「连接服务器…」，默认快捷键 **`⌘E`**；「快速跳转」命令面板继续保留默认 **`⌘K`**，不影响现有用户习惯。
2. **仿访达「连接服务器」弹窗**：
   - 服务器地址输入框（带最近连接下拉菜单，打开时默认回填并全选最近一次成功连接的地址）；
   - 「个人收藏服务器：」列表（支持单击回填、双击立即连接）；
   - 底部左侧操作组：`+`（添加收藏）、`-`（移除所选收藏）、`...`（更多操作菜单）与 `?`（协议格式帮助弹窗）；
   - 底部右侧操作：`浏览`（局域网 Bonjour 服务器发现）、`取消`、`连接`（含连接中状态与取消挂载）。
3. **三协议原生挂载**：
   - **SMB**（`smb://`，兼容 `cifs://`）：读写挂载；不指定共享名（如 `smb://192.168.1.10`）时复用 macOS 原生共享选择器；
   - **WebDAV**（`http://`、`https://`，兼容 `webdav://`、`dav://`、`webdavs://`、`davs://` 自动规范化）：读写挂载；
   - **FTP**（`ftp://`）：只读挂载，支持浏览与下载（与访达原生行为一致）。
4. **挂载后无缝体验**：挂载成功后自动刷新卷列表并直接跳转到新挂载卷（单共享在当前标签页打开；若用户在系统共享选择器中一次勾选多个共享，首个在当前标签页打开，其余在新标签页打开）。
5. **侧边栏网络卷增强**：在侧边栏「位置」区分网络卷图标与「断开连接」操作，断开前若当前或其它标签页正位于该卷内则自动退回主目录，避免挂载点占用导致卸载失败。

### 非目标（Non-Goals）
- 不实现 FTP 写入（上传、新建、重命名、删除）及 FTPS / SFTP / AFP / NFS 协议。
- 不构建应用内虚拟文件系统（VFS）或引入第三方挂载框架（如 macFUSE / rclone / 第三方 Swift 网络库）。
- 不在应用内自建用户名/密码输入表单或自管 Keychain 存储密码（认证与密码记忆统一委托给 macOS 原生 NetFS 认证面板与系统钥匙串）。
- 不做开机自动重连或后台常驻重连守护。

### 反目标（Anti-Goals）
- **绝不明文持久化任何密码**：用户即使在地址栏输入 `smb://user:pass@host/share`，保存到收藏或最近记录前必须剥离密码部分。
- **绝不静默切走焦点去打开访达窗口**：挂载完成后必须留在 FileManage 内打开目录。
- **绝不在应用启动时触发局域网隐私权限弹窗**：Bonjour 发现必须仅在用户点击「浏览」时才启动，关闭即停。
- **绝不破坏现有 `⌘K` 快速跳转与快捷键冲突校验体系**。

---

## 2. 架构约束

- **平台与工具链**：纯原生 macOS（部署目标 macOS 15.0，使用 macOS 26 SDK 构建），无 App Sandbox，零第三方依赖，UI 文案全部为简体中文。
- **文件系统模型**：应用内浏览、预览、拖拽、复制/移动、双栏与标签页全部基于本地 POSIX `URL`，挂载到 `/Volumes` 后可零改造复用现有全部文件能力。
- **持久化方式**：沿用 `AppSettings` + `UserDefaults`（JSON 编码，键前缀 `settings.*`），仅存非敏感元数据。
- **测试体系**：`Tests/` 下独立 Swift 可执行测试脚本（`swiftc -parse-as-library` 编译运行），核心纯逻辑需可脱离真实网络与 NetFS 运行单元测试。

---

## 3. 技术方案对比与选型

| 方案 | 做法 | 优点 | 取舍 |
| --- | --- | --- | --- |
| **方案 A（已选定）**：`NetFS.framework` 原生异步挂载 | 自绘「连接服务器」弹窗；调用 `NetFSMountURLAsync` / `NetFSMountURLCancel` 挂载三协议；认证/共享选择/钥匙串交给系统 NetFS 面板；Bonjour `NWBrowser` 支持「浏览」 | 零第三方依赖；挂载回调精确返回 `/Volumes/...` 路径可直接跳入；支持取消与错误码映射；原生支持 `smb://host` 共享选择器和系统钥匙串，规避 ad-hoc 签名下自管 Keychain 反复弹授权问题 | 需封装少量 C API；FTP 遵循 macOS 系统限制只读（符合本次需求） |
| **方案 B**：自建认证表单 + `/sbin/mount_*` 子进程 | 应用内收集账密存自管 Keychain，拉起 `mount_smbfs` / `mount_webdav` / `mount_ftp` 挂到自建目录 | 认证界面完全可控 | ad-hoc 签名每次重编译都会触发 Keychain 授权弹窗；`mount_smbfs` 不支持无共享名弹窗选择共享；挂载点创建与异常残留清理脆弱 |
| **方案 C**：弹窗 + `NSWorkspace.shared.open(url)` | 弹窗管收藏/历史，点连接交给系统打开 URL | 挂载代码最少 | 焦点会切给访达并常直接弹出访达窗口；拿不到挂载回调与错误结果，无法自动在应用内跳转 |

**最终选择**：采用 **方案 A**，在零依赖的前提下获得最接近访达且留在应用内闭环的原生体验。

---

## 4. 详细设计

### 4.1 协议解析与地址规范化（`ServerAddress`）

新建纯模型与解析器 `FileManage/Models/ServerAddress.swift`，无系统 UI 或网络依赖，便于完整单元测试。

#### 支持的协议枚举 `ServerProtocol`
- `.smb`：输入 scheme 支持 `smb`、`cifs` → 挂载规范化为 `smb`。
- `.webdav`：输入 scheme 支持 `http`、`https`、`webdav`（→ `http`）、`dav`（→ `http`）、`webdavs`（→ `https`）、`davs`（→ `https`）。
- `.ftp`：输入 scheme 支持 `ftp` → 挂载规范化为 `ftp`，标记 `isReadOnly == true`。

#### 解析与校验规则（`ServerAddress.parse(_ raw: String) -> Result<ParsedServerAddress, ServerAddressError>`）
1. 去除首尾空白与换行；为空则返回 `.empty`。
2. 要求包含明确协议前缀（`scheme://`）；未填写协议前缀时返回 `.missingScheme`（明确提示用户输入 `smb://`、`http://`、`https://`、`webdav://` 或 `ftp://`，避免把原本要连 WebDAV/FTP 的主机名静默当成 SMB；*此项为设计默认决定*）。
3. `scheme` 大小写不敏感；不属于支持列表的协议（如 `sftp://`、`afp://`、`nfs://`、`file://`）返回 `.unsupportedScheme(scheme)`。
4. 通过 `URLComponents` 解析：
   - `host` 非空，否则返回 `.missingHost`；
   - 若指定 `port`，必须在 `1...65535`，否则返回 `.invalidPort`；
   - 保留合法路径与查询参数（WebDAV 常见子路径，SMB 常见共享名与子目录）；路径含中文/空格时做恰当百分比编码用于 `NetFS` URL。
5. **SMB 共享根与子路径拆分（*设计默认决定*）**：
   - 对于 **SMB**（`smb://host/share/subdir/...`），将路径首段识别为共享名（`share`），其余段作为共享内相对子路径 `smbSubpath: String?`（例如 `subdir/...`）；`mountURL` 仅保留到共享根 `smb://host/share`（不指定共享名时为 `smb://host`，交由 macOS 原生共享选择器处理）。
   - 对于 **WebDAV** 与 **FTP**（无 SMB 共享点概念），`mountURL` 保留完整路径，`smbSubpath` 为 `nil`。
   - 这样挂载 SMB 子目录时复用同一个 `/Volumes/<share>` 挂载点，避免重复挂载多个子目录卷，侧边栏展示真实共享名且支持 `⌘↑` 返回共享根目录（与访达行为一致）。
6. **敏感信息剥离（强制约束）**：
   - `ParsedServerAddress` 区分：
     - `mountURL: URL`：已规范化 scheme（SMB 已截断至共享根）、供 `NetFS` 使用（不把密码拼进展示/持久化字符串）；
     - `smbSubpath: String?`：仅 SMB URL 带共享内子路径时非空（已去除首尾 `/`），挂载成功后用于拼接 `mountpoint.appendingPathComponent(smbSubpath)` 并校验导航；
     - `embeddedUsername: String?`、`embeddedPassword: String?`：仅当用户本次手工在输入框中写了 `user:pass@` 时提取出来直接传给 `NetFSMountURLAsync` 的 `user` / `passwd` 参数，用后即弃，不落盘；
     - `sanitizedDisplayAddress: String`：保留规范化 scheme、可选 `user@`（不含密码）、host、非默认或显式端口与完整路径（含 SMB 子路径），用于界面展示、收藏与历史持久化；
     - `canonicalKey: String`：小写 scheme + 小写 host + 有效端口（省略协议默认端口：SMB 445、HTTP 80、HTTPS 443、FTP 21）+ 规范化完整路径（去除非根末尾 `/`）+ 可选用户名，用于收藏与最近记录去重。

### 4.2 持久化数据模型（`AppSettings`）

在 `FileManage/Models/AppSettings.swift` 中新增两组独立于本地 `favoriteLocations` / `recentPaths` 的配置项：

```swift
struct ServerBookmark: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var address: String          // 已经过脱敏规范化，绝不含密码
    var addedAt: Date
}

struct RecentServer: Codable, Identifiable, Hashable, Sendable {
    var id: String { address }
    let address: String          // 已经过脱敏规范化，绝不含密码
    let lastConnectedAt: Date
}
```

- 存储键：
  - `settings.favoriteServers`：`[ServerBookmark]`，保持用户添加顺序，按 `canonicalKey` 去重。
  - `settings.recentServers`：`[RecentServer]`，按 `lastConnectedAt` 降序，上限 20 条，按 `canonicalKey` 去重；仅在**挂载成功**后写入。
- 提供方法：
  - `addFavoriteServer(_ address: String) -> ServerBookmark?`
  - `removeFavoriteServer(id: UUID)`
  - `clearFavoriteServers()`
  - `isFavoriteServer(_ address: String) -> Bool`
  - `recordRecentServer(_ address: String)`
  - `clearRecentServers()`

### 4.3 原生挂载服务（`NetworkMountService`）

新建 `FileManage/Services/NetworkMountService.swift`：

- 定义可注入协议 `NetworkMounting`（便于对连接会话状态机编写无网络单元测试）：
  ```swift
  protocol NetworkMounting: Sendable {
      func startMount(
          request: NetworkMountRequest,
          completion: @escaping @Sendable (Result<[URL], NetworkMountError>) -> Void
      ) -> NetworkMountCancellation?
  }
  ```
- 默认实现 `NetFSNetworkMounter`：
  - `import NetFS`
  - 调用 `NetFSMountURLAsync(mountURL as CFURL, nil, user as CFString?, password as CFString?, openOptions, nil, &requestID, queue) { status, _, mountpoints in ... }`
  - `openOptions` 设置 `kNetFSAllowLoopbackKey: true`（允许本机/端口转发测试场景）；不设置 `kNAUIOptionKey` 抑制键，确保需要认证或 SMB 未指定共享名时由 macOS 弹出原生认证窗与共享选择器。
  - 返回的取消句柄持有 `AsyncRequestID`，调用 `cancel()` 时触发 `NetFSMountURLCancel(requestID)`，且通过原子/锁保护确保只取消一次。
  - 完成回调处理：
    - `status == 0`：将 `mountpoints`（`CFArray` of `CFString`）转换为 `[URL(fileURLWithPath: ..., isDirectory: true)]` 返回；若数组为空返回 `.emptyMountPoints`。
    - 取消态识别：`status == ECANCELED` 或 `status == Int32(userCanceledErr)`（`-128`）映射为 `.cancelled`（界面静默恢复，不弹红字报错）。
    - 错误映射：将常见 errno / OSStatus（认证失败 `EAUTH`/`EACCES`、主机不可达 `EHOSTUNREACH`/`ENETUNREACH`、拒绝连接 `ECONNREFUSED`、超时 `ETIMEDOUT`、域名无法解析/路径不存在 `ENOENT`/`ENXIO`、不支持协议 `EPROTONOSUPPORT`）映射为易懂的中文提示，其余保留系统错误说明与错误码便于排查。
- 新建 `@MainActor @Observable final class ConnectToServerViewModel`（驱动弹窗连接生命周期）：
  - 管理 `inputAddress`、`selectedFavoriteID`、`isConnecting`、`statusMessage`、`errorMessage`、`isHelpPopoverPresented`、`isBrowsePopoverPresented`。
  - 并发防护：同一时刻最多一个进行中的挂载请求；提交前校验地址；点击取消或弹窗关闭时若仍在挂载，自动调用取消句柄并丢弃过期回调（用自增 `attemptToken` 防止竞态）。
  - 挂载成功后：
    1. 记录 `settings.recordRecentServer(parsed.sanitizedDisplayAddress)`；
    2. 调用 `locations.refresh()` 立即同步侧边栏卷列表；
    3. 目标导航解析：
       - 若 `parsed.smbSubpath` 非空且仅返回单个挂载点 `firstURL`：拼接 `target = firstURL.appendingPathComponent(subpath)`。若 `target` 存在且为目录则直接导航到 `target`；若存在且为普通文件则导航到其父目录；若不存在则导航到 `firstURL` 并在主窗口提示 `"已连接共享，但未找到子路径“\(subpath)”"`；
       - 否则首个挂载点在当前标签页导航（`app.browser.navigate(to: firstURL)`），若一次挂载返回多个共享点则其余通过 `app.createNewTab(url:)` 在新标签页打开；
    4. 关闭「连接服务器」弹窗。

### 4.4 局域网服务器发现（`NetworkDiscoveryService`）

新建 `FileManage/Services/NetworkDiscoveryService.swift`（支撑弹窗「浏览」按钮）：

- 数据模型 `DiscoveredServer: Identifiable, Hashable, Sendable`：
  - `id: String`（`"\(protocolType.rawValue):\(name).\(domain)"`）
  - `name: String`（Bonjour 服务展示名）
  - `protocolType: ServerProtocol`（`.smb` / `.webdav` / `.ftp`）
  - `resolvedAddress: String?`（解析完成后得到的可连接地址，如 `smb://My-NAS.local`、`https://nas.local:5006/dav`、`ftp://nas.local`）
  - `isResolving: Bool`
- 发现范围：并行浏览 4 个 Bonjour 服务类型：
  - `_smb._tcp` → `.smb`
  - `_webdav._tcp` → `.webdav`（`http://`）
  - `_webdavs._tcp` → `.webdav`（`https://`）
  - `_ftp._tcp` → `.ftp`
- 生命周期（严格按需）：
  - 仅当用户点击「浏览」打开浏览浮层时调用 `start()`；
  - 浮层关闭或「连接服务器」弹窗关闭时立即调用 `stop()` 取消所有 `NWBrowser` 及解析任务；
  - WebDAV 服务若 TXT 记录含 `path` 字段则拼入地址；默认端口（SMB 445、HTTP 80、HTTPS 443、FTP 21）自动省略，非默认端口显式保留。
- `Info.plist` 新增权限声明：
  - `NSLocalNetworkUsageDescription`：`用于在“连接服务器”中发现局域网内的 SMB、WebDAV 和 FTP 文件服务器。`
  - `NSBonjourServices`：`["_smb._tcp", "_webdav._tcp", "_webdavs._tcp", "_ftp._tcp"]`
- 权限拒绝/空状态：扫描中展示进度指示器；若浏览器返回权限/策略错误，展示中文引导提示用户在「系统设置 → 隐私与安全性 → 本地网络」中允许 FileManage 访问本地网络。

### 4.5 弹窗交互与视觉设计（`ConnectToServerSheet`）

新建 `FileManage/Views/ConnectToServerSheet.swift`，以原生 macOS `.sheet` 形式挂载于 `ContentView`，宽度 `480pt`，风格与 `GoToFolderSheet` 保持统一，布局对照访达「连接服务器」：

```text
┌───────────────────────────────────────────────────────────┐
│ 连接服务器                                                 │
│                                                           │
│ ┌───────────────────────────────────────────────────┬───┐ │
│ │ smb://192.168.110.67/sunp                         │ ⌄ │ │
│ └───────────────────────────────────────────────────┴───┘ │
│ (可选一行：FTP 只读提示 / 连接中进度 / 红色错误提示)         │
│                                                           │
│ 个人收藏服务器：                                           │
│ ┌───────────────────────────────────────────────────────┐ │
│ │ smb://192.168.110.67/sunp                   (斑马纹)  │ │
│ │ https://dav.example.com/files                         │ │
│ │ ftp://192.168.110.20                                  │ │
│ │                                                       │ │
│ └───────────────────────────────────────────────────────┘ │
│                                                           │
│ [ + | - | ⋯ ⌄ ]  (?)                 [ 浏览 ] [取消] [连接] │
└───────────────────────────────────────────────────────────┘
```

关键交互细节：
- **打开初始状态**：地址栏预填 `settings.recentServers.first?.address ?? ""`，自动聚焦并全选文字（方便直接回车重连或直接键入覆盖，与访达一致）。
- **右侧下拉菜单（`⌄`）**：展示 `settings.recentServers`（最多 20 条），点选立即填入地址栏；列表非空时底部附分隔线与「清除最近使用的服务器」；无历史时显示禁用的「无最近连接记录」。
- **个人收藏列表**：
  - 固定高度 `148pt`，圆角细边框 + 斑马纹交替行背景；
  - 单击选中行并把地址填入输入框；
  - 双击行直接填入并触发连接；
  - 支持方向键上下切换与 Delete 键移除所选收藏（当列表获焦时，或点击 `-` 按钮）；
  - 空白时展示柔和提示文案。
- **左下操作组 `[ + | - | ⋯ ⌄ ]`**：
  - `+`：校验当前输入地址合法（自动脱敏去密码）后加入「个人收藏服务器」并选中该项；地址为空、格式无效或已在收藏中时禁用。
  - `-`：移除当前选中的收藏项；未选中时禁用。
  - `⋯ ⌄` 菜单：
    - 「将当前地址添加到个人收藏」
    - 「移除所选收藏服务器」
    - 「拷贝所选服务器地址」
    - 分隔线
    - 「清除最近使用的服务器」
    - 「清空个人收藏服务器」
- **`?` 帮助按钮**：弹出 `.popover`，简明列出三种协议的地址写法示例与说明：
  - SMB：`smb://192.168.1.10/共享名` 或 `smb://nas.local`
  - WebDAV：`https://dav.example.com/路径`（支持 `http://`、`webdav://`、`davs://`）
  - FTP：`ftp://192.168.1.20`（macOS 原生只读挂载，支持浏览与下载）
- **`浏览` 按钮**：弹出 `.popover`（宽 `340pt`、高 `260pt`），实时展示 Bonjour 发现的局域网服务器（每行显示协议徽标 `SMB` / `WebDAV` / `FTP` + 名称 + 已解析地址，顶部带刷新按钮）。单击将解析地址填入主输入框并关闭浮层；双击填入并立即发起连接。
- **`取消` / `连接` 按钮**：
  - `连接` 为主操作按钮（`.borderedProminent`，响应回车键 `Return`），输入为空或连接中时禁用；
  - `取消` 响应 `Esc`：若正在连接则先取消当前 NetFS 请求并停留在弹窗内（便于用户改地址再连）；若空闲则关闭弹窗。

### 4.6 快捷键、菜单与模态互斥集成

1. **`FileManage/App/FileManageCommands.swift`**：
   - `BrowserCommandActions` 新增 `let connectToServer: () -> Void`；
   - `CommandMenu("前往")` 在「编辑位置栏」之后新增分隔与 `Button("连接服务器…") { actions?.connectToServer() }.keyboardShortcut("e", modifiers: [.command]).disabled(actions == nil)`。
2. **`FileManage/Models/KeyboardShortcutBinding.swift`**：
   - `defaultCommandPalette` **保持 `⌘K` 不变**；
   - `BuiltInShortcutCatalog.entries` 的 `.navigation` 分组新增：
     - `id: "nav.connectToServer"`、`title: "连接服务器"`、`displayKeys: "⌘E"`、`specs: [BindingSpec(binding: .init(key: "e", modifiers: .command), label: "连接服务器")]`。
   - 如此一来，设置页「快捷键一览」自动列出 `⌘E`，且用户在快捷键录制器中尝试把「快速跳转」改成 `⌘E` 时会被自动拦截并提示冲突。
   - *默认决定*：若极少数老用户此前已自行把「快速跳转」改绑成 `⌘E`，不强制篡改其现有配置，仅阻止新录制冲突。
3. **`FileManage/App/AppState.swift` & `FileManage/Views/ContentView.swift`**：
   - `AppState` 新增 `var isConnectToServerPresented = false` 与 `func presentConnectToServer()`（若已存在其他阻断弹窗则忽略；关闭快速跳转面板与行内重命名后置为 `true`）。
   - `AppState.hasBlockingModalSheet` 与 `ContentView.hasActiveOverlay` 均纳入 `isConnectToServerPresented`，防止连接弹窗打开时 `⌘K` 叠加或底层文件快捷键穿透。
   - `ContentView` 挂载 `.sheet(isPresented: $app.isConnectToServerPresented)` 展示 `ConnectToServerSheet`。

### 4.7 侧边栏网络卷识别与安全断开

1. **`FileManage/Models/LocationsProvider.swift`**：
   - `Volume` 新增 `let isNetwork: Bool`（来自 `values.volumeIsLocal == false`）。
   - `symbolName` 更新为：
     - `isNetwork` → `"externaldrive.connected.to.line.below"`
     - `isInternal` → `"internaldrive"`
     - 其他外置卷 → `"externaldrive"`
   - `isEjectable` 更新为：
     `!isBootVolume && !isInternal && (isNetwork || (values.volumeIsEjectable ?? false) || (values.volumeIsRemovable ?? false))`
     （关键修复：macOS 对 SMB/WebDAV/FTP 挂载卷往往将 `volumeIsEjectable` 和 `volumeIsRemovable` 都报为 `false`，必须把 `isNetwork` 纳入判断，否则侧边栏无法断开网络服务器）。
   - 排序优先级：内置磁盘 → 外置本地卷 → 网络卷（同类按 `localizedStandardCompare` 升序）。
2. **`FileManage/Views/SidebarView.swift`**：
   - 卷行悬停提示：网络卷显示 `"断开连接“\(volume.name)”"`，本地可推出卷保持 `"推出“\(volume.name)”"`。
   - 为卷行补充右键菜单：「打开」+（当 `volume.isEjectable` 时）「断开连接」/「推出」。
3. **`FileManage/Services/FileActions.swift` & `AppState`**：
   - `ejectVolume(_ volume:onSuccess:)` 在触发 `NSWorkspace.shared.unmountAndEjectDevice(at:)` 之前，由调用方（`ContentView` / `AppState`）先检查当前窗口所有标签页（含双栏左右面板），若任意面板正处于该卷路径或其子目录下，先自动切回主目录，避免目录句柄占用导致「资源正忙」卸载失败；失败提示文案按 `volume.isNetwork` 区分 `"无法断开“\(name)”：..."` 与 `"无法推出“\(name)”：..."`。

---

## 5. 测试与验收范围

1. **纯逻辑单元测试（新增 `Tests/ConnectToServerTests.swift`，通过 `swiftc -parse-as-library` 运行）**：
   - `ServerAddress.parse` 覆盖：SMB / CIFS / HTTP / HTTPS / WebDAV / DAV / DAVS / FTP 规范化、SMB 共享根与子路径拆分、大小写、端口边界、缺失协议报错、不支持协议报错、中文路径编码、**密码剥离脱敏**、`canonicalKey` 去重一致性；
   - `AppSettings` 收藏与最近连接：增删清空、去重、顺序、最近记录 20 条上限、确保不持久化密码；
   - `ConnectToServerViewModel` 状态机（注入 mock `NetworkMounting`）：成功跳转单共享、SMB 子路径存在/不存在降级与多共享、失败展示中文错误、连接中按取消触发 cancel 且忽略迟到回调、静默处理系统取消（`ECANCELED` / `-128`）；
   - `BuiltInShortcutCatalog.conflictMessage` 校验：`⌘E` 与「连接服务器」冲突，`⌘K` 仍保持为快速跳转默认且不冲突。
2. **构建验证**：
   - `xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build` 编译零错误通过；
   - 所有新增 Swift 文件正确加入 `FileManage.xcodeproj/project.pbxproj` 的 App Target 编译源。
3. **手工实测清单（供开发完成后真机验证）**：
   - `⌘E` 呼出「连接服务器」弹窗，`⌘K` 仍正常呼出「快速跳转」；
   - 弹窗内 `+` / `-` / `⋯` / `?` / 历史下拉 / 双击收藏均正常；
   - 点击「浏览」弹出局域网权限提示（首次）并扫描到局域网 SMB/WebDAV/FTP 服务，点击回填地址；
   - 连接真实 SMB（带共享名与不带共享名）、WebDAV、FTP（验证只读浏览与复制下载）并确认自动跳转、侧边栏显示网络图标与断开按钮、点击断开后标签页安全退回主目录。

---

## 6. 留给实现阶段决定的细节

- Bonjour 服务到 `host:port` 与 TXT `path` 的具体解析实现（如使用 `DNSServiceResolve` 或 `NetService.resolve(withTimeout:)` 配合 `NWBrowser`），只要保证能稳定产出可连接地址并在关闭浮层时彻底释放资源即可。
- 除文档列出的核心错误码外，其余 NetFS/POSIX 错误码的细化中文文案。
- 弹窗内精细间距、图标尺寸与 macOS 26 `.glassEffect` / 低版本 `.regularMaterial` 适配细节（遵循现有 `GoToFolderSheet` / `CommandPaletteView` 视觉规范）。
- `FileManage.xcodeproj/project.pbxproj` 中新文件的分组与引用 ID 生成。
