# 「连接服务器」实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 FileManage 中实现仿 macOS 访达的「连接服务器」弹窗（默认快捷键 `⌘E`，保留快速跳转 `⌘K`），通过 macOS 原生 `NetFS` 挂载支持 SMB、WebDAV、FTP（只读），并提供收藏/历史管理、局域网 Bonjour 发现与侧边栏网络卷识别和断开能力。

**Architecture:** 复用应用现有基于本地 POSIX `URL` 与 `/Volumes` 挂载卷的浏览/预览/传输栈，新增无 UI 依赖的协议地址解析层（`ServerAddress`）、`AppSettings` 服务器收藏/历史持久化、可注入协议的 `NetFS` 异步挂载服务与状态机（`NetworkMountService` / `ConnectToServerViewModel`）、按需启动的 Bonjour 发现服务（`NetworkDiscoveryService`）、仿访达弹窗界面（`ConnectToServerSheet`），以及 `LocationsProvider` / `SidebarView` / `FileManageCommands` / `AppState` / `ContentView` 的集成。工程使用 `PBXFileSystemSynchronizedRootGroup`，新增到 `FileManage/` 下的 Swift 文件会自动纳入编译。

**Tech Stack:** Swift 5 / SwiftUI / AppKit / Observation / NetFS (`NetFSMountURLAsync`, `NetFSMountURLCancel`) / Network (`NWBrowser`) / Foundation (`NetService`)，零第三方依赖。

**Spec:** [docs/superpowers/specs/2026-12-16-connect-to-server-design.md](file:///Users/sunpeng/Code/fileManage/docs/superpowers/specs/2026-12-16-connect-to-server-design.md)

## Global Constraints

- 部署目标 macOS 15.0，使用 macOS 26 SDK 构建（`xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build`）。
- 零第三方依赖，仅使用系统框架（Foundation / SwiftUI / AppKit / Observation / NetFS / Network）。
- 界面与提示文案全部使用简体中文。
- 绝不在 `UserDefaults`、收藏或最近连接记录中持久化任何密码。
- 「连接服务器」默认快捷键为 `⌘E`，「快速跳转」命令面板默认快捷键保持 `⌘K` 不变，且 `BuiltInShortcutCatalog` 必须收录 `⌘E`。
- Bonjour 局域网扫描仅在用户打开「浏览」浮层时启动，关闭即停，不得在应用启动时触发本地网络权限请求。
- 所有新增 `.swift` 文件放在 `FileManage/` 对应目录；`Tests/ConnectToServerTests.swift` 采用现有 `@main` + `assert` 独立可执行测试模式（`swiftc -parse-as-library` 运行）。

## Review Focus

1. **含内嵌凭据的 URL（如 `smb://alice:s3cr3t@192.168.1.10/share`）**：仅在本次挂载时提取 `embeddedUsername` / `embeddedPassword` 传给 NetFS，`sanitizedDisplayAddress`、`canonicalKey`、收藏与最近连接记录必须彻底剥离密码。（Task 1、Task 2 测试覆盖）
2. **含中文与空格的 SMB 共享名/子路径（如 `smb://192.168.1.10/公共共享/项目 文档`）**：`mountURL` 必须正确百分比编码到共享根，`smbSubpath` 保持解码后的相对路径用于拼接挂载点，`sanitizedDisplayAddress` 保持人类可读。（Task 1 测试覆盖）
3. **取消连接或重连后的迟到 NetFS 回调**：点击取消或重新发起新连接后，前一次请求的迟到回调必须被 `attemptToken` 丢弃，不能覆写当前状态或误导航。（Task 3 测试覆盖）
4. **SMB 共享根存在但子路径缺失或指向普通文件**：挂载成功后若子路径不存在则导航到共享根并上报非致命提示；若子路径指向文件则导航到其父目录；无论哪种情况都正常记录历史并关闭弹窗。（Task 3 测试覆盖）
5. **IPv6 字面量主机与默认端口去重（如 `smb://[::1]:445/share` 与 `smb://[::1]/share`、`webdav://host:80/dav` 与 `http://host/dav/`）**：必须正常解析，且归一化为同一 `canonicalKey` 防止重复收藏/历史。（Task 1、Task 2 测试覆盖）

---

## File Structure

- Create: `FileManage/Models/ServerAddress.swift` — `ServerProtocol`、`ServerAddressError`、`ParsedServerAddress`、`ServerAddress.parse(_:)`（协议规范化、SMB 共享根与子路径拆分、密码剥离、`canonicalKey`）。
- Create: `FileManage/Services/NetworkMountService.swift` — `NetworkMountRequest`、`NetworkMountError`、`NetworkMountCancellation`、`NetworkMounting`、`NetFSNetworkMounter`（`NetFSMountURLAsync` / `NetFSMountURLCancel` 封装与错误码映射）。
- Create: `FileManage/Models/ConnectToServerViewModel.swift` — `@MainActor @Observable` 弹窗连接状态机（地址校验、取消防护、SMB 子路径解析、单/多共享跳转、收藏与历史联动）。
- Create: `FileManage/Services/NetworkDiscoveryService.swift` — `DiscoveredServer`、`NetworkDiscoveryService`（按需 Bonjour 发现 `_smb._tcp` / `_webdav._tcp` / `_webdavs._tcp` / `_ftp._tcp` 与地址拼装）。
- Create: `FileManage/Views/ConnectToServerSheet.swift` — 仿访达「连接服务器」弹窗、`?` 协议帮助浮层、`浏览` 局域网发现浮层。
- Create: `Tests/ConnectToServerTests.swift` — 覆盖地址解析、持久化、快捷键冲突、挂载状态机与 Bonjour 地址拼装的独立单元测试。
- Modify: `FileManage/Models/AppSettings.swift` — 新增 `ServerBookmark`、`RecentServer` 与 `favoriteServers` / `recentServers` 持久化及 CRUD 方法。
- Modify: `FileManage/Models/KeyboardShortcutBinding.swift` — `BuiltInShortcutCatalog` 新增 `nav.connectToServer`（`⌘E`）。
- Modify: `Info.plist` — 新增 `NSLocalNetworkUsageDescription` 与 `NSBonjourServices`。
- Modify: `FileManage/App/FileManageCommands.swift` — `BrowserCommandActions.connectToServer` 与「前往」菜单「连接服务器…」(`⌘E`)。
- Modify: `FileManage/App/AppState.swift` — `isConnectToServerPresented`、`presentConnectToServer()`、`hasBlockingModalSheet`、网络卷断开前先撤出活动标签页与预览。
- Modify: `FileManage/Views/ContentView.swift` — `hasActiveOverlay`、挂载 `.sheet` 展示 `ConnectToServerSheet`、绑定 `commandActions.connectToServer`。
- Modify: `FileManage/Models/LocationsProvider.swift` — `Volume.isNetwork`、网络磁盘 SF Symbol、`isEjectable` 包含网络卷、排序（内置 → 外置 → 网络）。
- Modify: `FileManage/Views/SidebarView.swift` — 网络卷悬停提示「断开连接」与卷右键菜单。
- Modify: `FileManage/Services/FileActions.swift` — `ejectVolume` 按 `volume.isNetwork` 区分「无法断开」与「无法推出」错误文案。

---

### Task 1: 协议解析与地址规范化（`ServerAddress`）

**Files:**
- Create: `FileManage/Models/ServerAddress.swift`
- Create: `Tests/ConnectToServerTests.swift`

**Interfaces:**
- Produces:
  - `enum ServerProtocol: String, Codable, CaseIterable, Hashable, Sendable { case smb, webdav, ftp }`
    - `var displayName: String`（`"SMB"` / `"WebDAV"` / `"FTP"`）
    - `var isReadOnly: Bool`（仅 `.ftp` 为 `true`）
  - `enum ServerAddressError: LocalizedError, Equatable, Sendable { case empty, missingScheme, unsupportedScheme(String), missingHost, invalidPort, invalidFormat }`
  - `struct ParsedServerAddress: Equatable, Sendable`:
    - `let protocolType: ServerProtocol`
    - `let mountURL: URL`
    - `let smbSubpath: String?`
    - `let embeddedUsername: String?`
    - `let embeddedPassword: String?`
    - `let sanitizedDisplayAddress: String`
    - `let canonicalKey: String`
  - `enum ServerAddress`:
    - `static func parse(_ raw: String) -> Result<ParsedServerAddress, ServerAddressError>`
    - `static func canonicalKey(for raw: String) -> String?`

- [ ] **Step 1: Write failing tests in `Tests/ConnectToServerTests.swift`**

编写 `Tests/ConnectToServerTests.swift`，覆盖：
- `smb://192.168.110.67/sunp`、`cifs://192.168.1.10/Share` 规范化为 `smb`；
- `smb://192.168.1.10`（无共享名）`mountURL == smb://192.168.1.10`、`smbSubpath == nil`；
- `smb://192.168.1.10/share/a/b/`：`mountURL` 截断至 `smb://192.168.1.10/share`，`smbSubpath == "a/b"`，`sanitizedDisplayAddress == "smb://192.168.1.10/share/a/b"`；
- `smb://192.168.1.10/公共共享/项目 文档`：`mountURL.absoluteString` 含百分比编码，`smbSubpath == "项目 文档"`，`sanitizedDisplayAddress` 保留可读中文；
- `webdav://dav.example.com/files` → `http://...`，`dav://` → `http://...`，`webdavs://` / `davs://` → `https://...`，`http://` / `https://` 均识别为 `.webdav` 且 `smbSubpath == nil`；
- `ftp://192.168.1.20/pub` 识别为 `.ftp` 且 `protocolType.isReadOnly == true`；
- 密码剥离：`smb://alice:s3cr3t@192.168.1.10/sunp` 提取 `embeddedUsername == "alice"`、`embeddedPassword == "s3cr3t"`，而 `sanitizedDisplayAddress == "smb://alice@192.168.1.10/sunp"`、`mountURL.password == nil`、`!canonicalKey.contains("s3cr3t")`；
- IPv6 与默认端口去重：`smb://[::1]:445/share` 与 `smb://[::1]/share/` 产生相同 `canonicalKey`；`webdav://host:80/dav/` 与 `http://host/dav` 产生相同 `canonicalKey`；
- 错误分支：空串 `.empty`、无协议 `192.168.1.1/share` `.missingScheme`、`sftp://host` `.unsupportedScheme("sftp")`、`smb://` `.missingHost`、`smb://host:99999/s` `.invalidPort`。

- [ ] **Step 2: Run test to verify it fails**

Run:
```bash
swiftc -parse-as-library -sdk "$(xcrun --show-sdk-path)" Tests/ConnectToServerTests.swift -o /tmp/ConnectToServerTests
```
Expected: 编译失败（找不到 `ServerAddress` / `ServerProtocol`）。

- [ ] **Step 3: Implement `FileManage/Models/ServerAddress.swift`**

按接口定义实现：
- Scheme 映射：`smb`/`cifs` → `(protocol: .smb, normalizedScheme: "smb", defaultPort: 445)`；`http`/`webdav`/`dav` → `(.webdav, "http", 80)`；`https`/`webdavs`/`davs` → `(.webdav, "https", 443)`；`ftp` → `(.ftp, "ftp", 21)`。
- 检测 `://` 前缀区分 `.missingScheme` 与 `.unsupportedScheme`。
- 含非 ASCII 字符或空格路径时先对路径段做安全编码再交给 `URLComponents` 解析，避免 `URLComponents(string:)` 返回 `nil`；显式校验原始端口字符串在 `1...65535` 范围内（防止 `URLComponents` 吞掉超界端口）。
- 构造 `mountURL` 时不写入 `password`（`components.password = nil`），对于 `.smb` 仅保留首段路径作为共享根，其余解码段拼为 `smbSubpath`；对于 `.webdav` / `.ftp` 保留完整路径。
- 构造 `sanitizedDisplayAddress`（不含密码，保留用户、主机、非默认或显式端口、人类可读解码路径，去除非根末尾 `/`）与 `canonicalKey`（小写 scheme + 小写 host + 省略默认端口 + 规范化路径 + 可选用户名）。

- [ ] **Step 4: Run test to verify it passes**

Run:
```bash
swiftc -parse-as-library -sdk "$(xcrun --show-sdk-path)" FileManage/Models/ServerAddress.swift Tests/ConnectToServerTests.swift -o /tmp/ConnectToServerTests && /tmp/ConnectToServerTests
```
Expected: 输出测试通过信息且退出码为 `0`。

- [ ] **Step 5: Commit**

```bash
git add FileManage/Models/ServerAddress.swift Tests/ConnectToServerTests.swift
git commit -m "feat(server): add ServerAddress parser and normalizer for SMB/WebDAV/FTP"
```

---

### Task 2: 服务器收藏/历史持久化（`AppSettings`）与快捷键目录（`KeyboardShortcutBinding`）

**Files:**
- Modify: `FileManage/Models/AppSettings.swift`
- Modify: `FileManage/Models/KeyboardShortcutBinding.swift`
- Modify: `Tests/ConnectToServerTests.swift`

**Interfaces:**
- Consumes: `ServerAddress.parse(_:)`, `ServerAddress.canonicalKey(for:)`
- Produces:
  - `struct ServerBookmark: Codable, Identifiable, Hashable, Sendable { let id: UUID; var address: String; var addedAt: Date }`
  - `struct RecentServer: Codable, Identifiable, Hashable, Sendable { var id: String { address }; let address: String; let lastConnectedAt: Date }`
  - `AppSettings` 新增属性与方法：
    - `var favoriteServers: [ServerBookmark]`（持久化键 `settings.favoriteServers`）
    - `var recentServers: [RecentServer]`（持久化键 `settings.recentServers`，上限 `20`）
    - `@discardableResult func addFavoriteServer(_ rawAddress: String) -> ServerBookmark?`
    - `func removeFavoriteServer(id: UUID)`
    - `func clearFavoriteServers()`
    - `func isFavoriteServer(_ rawAddress: String) -> Bool`
    - `func recordRecentServer(_ rawAddress: String)`
    - `func clearRecentServers()`
  - `BuiltInShortcutCatalog.entries` 新增 `id: "nav.connectToServer"`（`title: "连接服务器"`、`displayKeys: "⌘E"`、`key: "e", modifiers: .command`）。

- [ ] **Step 1: Add failing tests for server bookmarks/history and `⌘E` shortcut conflict in `Tests/ConnectToServerTests.swift`**

补充断言：
- 独立 `UserDefaults(suiteName:)` 构造 `AppSettings(defaults:)`：
  - `addFavoriteServer("smb://alice:secret@192.168.1.10/share")` 存入 `"smb://alice@192.168.1.10/share"`（不含 `secret`），再次添加 `"smb://alice@192.168.1.10:445/share/"` 按 `canonicalKey` 去重不重复追加；
  - `isFavoriteServer("smb://alice@192.168.1.10/share")` 为 `true`；
  - 重新加载 `AppSettings(defaults:)` 后收藏持久化保持；`removeFavoriteServer(id:)` 与 `clearFavoriteServers()` 生效；
  - `recordRecentServer` 写入超过 20 条（如 25 条）时保留最近 20 条且按最新时间排首位；重复记录已存在地址时更新到首位且不重复；含密码输入同样被脱敏；`clearRecentServers()` 清空；
- `KeyboardShortcutBinding.defaultCommandPalette == KeyboardShortcutBinding(key: "k", modifiers: .command)`；
- `BuiltInShortcutCatalog.conflictMessage(for: KeyboardShortcutBinding(key: "e", modifiers: .command))` 返回非空且包含 `"连接服务器"`；
- `BuiltInShortcutCatalog.conflictMessage(for: .defaultCommandPalette)` 仍返回 `nil`。

- [ ] **Step 2: Run test to verify it fails**

Run:
```bash
swiftc -parse-as-library -sdk "$(xcrun --show-sdk-path)" FileManage/Models/ServerAddress.swift FileManage/Models/KeyboardShortcutBinding.swift FileManage/Models/AppSettings.swift FileManage/Models/FileEntry.swift FileManage/Models/TabItem.swift FileManage/Models/WorkspacePreset.swift FileManage/Models/DirectoryViewState.swift Tests/ConnectToServerTests.swift -o /tmp/ConnectToServerTests
```
（如 `AppSettings.swift` 依赖其他模型文件则一并传入，见实际报错补齐）
Expected: 编译失败（`favoriteServers` / `addFavoriteServer` 尚未定义）。

- [ ] **Step 3: Update `FileManage/Models/AppSettings.swift` and `FileManage/Models/KeyboardShortcutBinding.swift`**

- 在 `AppSettings.swift` 定义 `ServerBookmark`、`RecentServer`，新增 `Keys.favoriteServers = "settings.favoriteServers"`、`Keys.recentServers = "settings.recentServers"`、`maxRecentServers = 20`，在 `init(defaults:)` 读取 JSON（解码时也过滤掉非法条目），并实现上述 6 个方法（所有入口均先经 `ServerAddress.parse` 脱敏再存储，拒绝非法地址）。
- 在 `KeyboardShortcutBinding.swift` 的 `BuiltInShortcutCatalog.entries` `.navigation` 分组（紧跟 `nav.editLocation`）新增 `nav.connectToServer`（`⌘E`）。

- [ ] **Step 4: Run test to verify it passes**

Run: 编译并运行 `/tmp/ConnectToServerTests`（含 `AppSettings` 与 `KeyboardShortcutBinding`），同时运行已有 `Tests/AppSettingsFavoritesTests.swift` 与 `Tests/CommandPaletteTests.swift` 确认无回归。
Expected: 全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add FileManage/Models/AppSettings.swift FileManage/Models/KeyboardShortcutBinding.swift Tests/ConnectToServerTests.swift
git commit -m "feat(server): persist favorite/recent servers and reserve Cmd+E shortcut"
```

---

### Task 3: 原生 NetFS 挂载服务与弹窗连接状态机（`NetworkMountService` + `ConnectToServerViewModel`）

**Files:**
- Create: `FileManage/Services/NetworkMountService.swift`
- Create: `FileManage/Models/ConnectToServerViewModel.swift`
- Modify: `Tests/ConnectToServerTests.swift`

**Interfaces:**
- Consumes: `ServerAddress`, `ParsedServerAddress`, `AppSettings`
- Produces:
  - `struct NetworkMountRequest: Equatable, Sendable { let parsed: ParsedServerAddress }`
  - `enum NetworkMountError: LocalizedError, Equatable, Sendable { case cancelled, authenticationFailed, hostUnreachable, connectionRefused, timedOut, notFound, unsupportedProtocol, emptyMountPoints, systemError(code: Int32, message: String) }`
  - `final class NetworkMountCancellation: @unchecked Sendable { init(cancelHandler: @escaping @Sendable () -> Void); func cancel() }`（幂等、线程安全）
  - `protocol NetworkMounting: Sendable { func startMount(request: NetworkMountRequest, completion: @escaping @Sendable (Result<[URL], NetworkMountError>) -> Void) -> NetworkMountCancellation? }`
  - `final class NetFSNetworkMounter: NetworkMounting`（调用 `NetFSMountURLAsync` / `NetFSMountURLCancel`，含静态纯函数 `static func mapStatusError(_ status: Int32) -> NetworkMountError`）
  - `struct ConnectMountOutcome: Equatable, Sendable { let primaryURL: URL; let additionalTabURLs: [URL]; let noticeMessage: String? }`
  - `@MainActor @Observable final class ConnectToServerViewModel`:
    - 状态：`var inputAddress: String`、`var selectedFavoriteID: UUID?`、`private(set) var isConnecting: Bool`、`private(set) var errorMessage: String?`、`var isHelpPopoverPresented: Bool`、`var isBrowsePopoverPresented: Bool`
    - 派生：`var parsedPreview: ParsedServerAddress?`、`var showsFTPReadOnlyHint: Bool`、`var canAddCurrentToFavorites: Bool`、`var canConnect: Bool`
    - 方法：
      - `init(settings: AppSettings, mounter: any NetworkMounting = NetFSNetworkMounter(), onDidConnect: @escaping (ConnectMountOutcome) -> Void, onDismiss: @escaping () -> Void)`
      - `func prepareOnAppear()`（回填最近地址）
      - `func connect()` / `func connect(address: String)`
      - `func cancelOrDismiss()`（连接中仅取消请求并停留在弹窗；空闲则调 `onDismiss()`）
      - `func cancelActiveMountIfNeeded()`（弹窗关闭 `onDisappear` 清理）
      - `func selectFavorite(_ bookmark: ServerBookmark)`
      - `func addCurrentAddressToFavorites()`
      - `func removeSelectedFavorite()`
      - `func clearFavorites()` / `func clearRecentServers()`
      - `static func resolveMountOutcome(mountPoints: [URL], smbSubpath: String?, fileManager: FileManager = .default) -> ConnectMountOutcome?`

- [ ] **Step 1: Add failing tests for `NetworkMountError` mapping and `ConnectToServerViewModel` state machine**

在 `Tests/ConnectToServerTests.swift` 中编写 mock `NetworkMounting` 测试：
- `NetFSNetworkMounter.mapStatusError`：`ECANCELED` 与 `-128`（`userCanceledErr`）→ `.cancelled`；`EAUTH`/`EACCES` → `.authenticationFailed`；`EHOSTUNREACH`/`ENETUNREACH` → `.hostUnreachable`；`ECONNREFUSED` → `.connectionRefused`；`ETIMEDOUT` → `.timedOut`；
- 单共享挂载成功：记录 `settings.recentServers`（脱敏地址）、调用 `onDidConnect(primaryURL: firstURL, additionalTabURLs: [], noticeMessage: nil)` 与 `onDismiss()`；
- 多共享挂载成功（mock 返回 2 个 URL）：`primaryURL == url1`、`additionalTabURLs == [url2]`；
- SMB 子路径解析（使用临时目录模拟挂载点）：
  - 子目录存在 → `primaryURL == mountPoint/subpath`、`noticeMessage == nil`；
  - 子路径指向文件 → `primaryURL == file.deletingLastPathComponent()`、`noticeMessage == nil`；
  - 子路径不存在 → `primaryURL == mountPoint`、`noticeMessage` 包含未找到子路径提示；
- 连接中调用 `cancelOrDismiss()`：触发 mock cancel 回调、`isConnecting == false`、不关闭弹窗；之后 mock 触发前一次迟到成功或失败回调，必须被 `attemptToken` 忽略（不调用 `onDidConnect`、不设 `errorMessage`）；
- mock 返回 `.cancelled`（用户在系统认证窗点取消）：`isConnecting == false`、`errorMessage == nil`、停留在弹窗内；
- mock 返回 `.authenticationFailed`：`isConnecting == false`、`errorMessage` 非空中文错误、不记录 recentServers、不关闭弹窗。

- [ ] **Step 2: Run test to verify it fails**

Run: 编译 `Tests/ConnectToServerTests.swift`
Expected: 编译失败（`NetworkMountService` / `ConnectToServerViewModel` 未定义）。

- [ ] **Step 3: Implement `FileManage/Services/NetworkMountService.swift` and `FileManage/Models/ConnectToServerViewModel.swift`**

- `NetworkMountService.swift`：`import NetFS`，`NetFSNetworkMounter.startMount` 构造 `openOptions`（设 `kNetFSAllowLoopbackKey: true`），调用 `NetFSMountURLAsync`，用 `NSLock` 保护的 `NetworkMountCancellation` 封装 `NetFSMountURLCancel(requestID)`，在指定队列把回调结果映射到 `Result<[URL], NetworkMountError>`。
- `ConnectToServerViewModel.swift`：用 `attemptToken: UInt64` 防止取消/重连竞态；收到成功回调后通过 `resolveMountOutcome` 计算跳转目标并依次记录历史、触发 `onDidConnect` 与 `onDismiss`。

- [ ] **Step 4: Run test to verify it passes**

Run: 使用 `swiftc -parse-as-library -framework NetFS ...` 编译并执行 `/tmp/ConnectToServerTests`。
Expected: 全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add FileManage/Services/NetworkMountService.swift FileManage/Models/ConnectToServerViewModel.swift Tests/ConnectToServerTests.swift
git commit -m "feat(server): add NetFS mounting service and ConnectToServerViewModel"
```

---

### Task 4: 局域网 Bonjour 服务器发现（`NetworkDiscoveryService`）与 `Info.plist` 权限

**Files:**
- Create: `FileManage/Services/NetworkDiscoveryService.swift`
- Modify: `Info.plist`
- Modify: `Tests/ConnectToServerTests.swift`

**Interfaces:**
- Consumes: `ServerProtocol`
- Produces:
  - `struct DiscoveredServer: Identifiable, Hashable, Sendable`:
    - `let id: String`
    - `let name: String`
    - `let protocolType: ServerProtocol`
    - `let resolvedAddress: String?`
    - `let isResolving: Bool`
  - `@MainActor @Observable final class NetworkDiscoveryService`:
    - `private(set) var servers: [DiscoveredServer]`
    - `private(set) var isScanning: Bool`
    - `private(set) var statusErrorMessage: String?`
    - `func start()` / `func stop()` / `func restart()`
    - `static func formatDiscoveredAddress(protocolType: ServerProtocol, isSecureWebDAV: Bool, hostName: String, port: Int, txtPath: String?) -> String?`

- [ ] **Step 1: Add failing tests for `NetworkDiscoveryService.formatDiscoveredAddress`**

在 `Tests/ConnectToServerTests.swift` 中断言：
- SMB 默认端口 445：`hostName: "My-NAS.local."`, `port: 445` → `"smb://My-NAS.local"`（去除末尾点号与默认端口）；
- SMB 自定义端口 1445 → `"smb://My-NAS.local:1445"`；
- WebDAV HTTP + TXT `path = "/dav/files"` + port 80 → `"http://nas.local/dav/files"`；
- WebDAV HTTPS + TXT `path = "remote.php/dav"`（无前导斜杠）+ port 5006 → `"https://nas.local:5006/remote.php/dav"`；
- FTP 默认端口 21 → `"ftp://nas.local"`；自定义端口 2121 → `"ftp://nas.local:2121"`；
- 空主机名返回 `nil`。

- [ ] **Step 2: Run test to verify it fails**

Run: 编译 `Tests/ConnectToServerTests.swift`
Expected: 编译失败（`NetworkDiscoveryService` 未定义）。

- [ ] **Step 3: Implement `FileManage/Services/NetworkDiscoveryService.swift` and update `Info.plist`**

- `NetworkDiscoveryService.swift`：
  - 使用 `Network.framework`（`NWBrowser`）并行浏览 4 类服务：`_smb._tcp`、`_webdav._tcp`、`_webdavs._tcp`、`_ftp._tcp`。
  - 发现 `.service(name:type:domain:interface:)` 后，使用 `NetService(domain:type:name:)`（`delegate` 回调 `netServiceDidResolveAddress`）解析 `hostName`、`port` 和 TXT Record 中的 `path` 字段，调用 `formatDiscoveredAddress` 更新对应条目。
  - `stop()` 取消所有 `NWBrowser`、停止所有正在解析的 `NetService` 并清空内部句柄；`deinit` 保证资源释放。
  - 捕获 `NWBrowser` `.failed` / `.waiting` 中的本地网络权限或策略错误，映射为中文提示（引导至「系统设置 → 隐私与安全性 → 本地网络」）。
- `Info.plist`：添加 `NSLocalNetworkUsageDescription` 与 `NSBonjourServices`（4 个服务类型数组）。

- [ ] **Step 4: Run test to verify it passes**

Run: 编译并执行 `/tmp/ConnectToServerTests`（链接 `-framework Network`）。
Expected: 全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add FileManage/Services/NetworkDiscoveryService.swift Info.plist Tests/ConnectToServerTests.swift
git commit -m "feat(server): add on-demand Bonjour network discovery and Info.plist keys"
```

---

### Task 5: 仿访达弹窗（`ConnectToServerSheet`）、应用集成与侧边栏网络卷增强

**Files:**
- Create: `FileManage/Views/ConnectToServerSheet.swift`
- Modify: `FileManage/App/AppState.swift`
- Modify: `FileManage/App/FileManageCommands.swift`
- Modify: `FileManage/Views/ContentView.swift`
- Modify: `FileManage/Models/LocationsProvider.swift`
- Modify: `FileManage/Views/SidebarView.swift`
- Modify: `FileManage/Services/FileActions.swift`

**Interfaces:**
- Consumes: `ConnectToServerViewModel`, `NetworkDiscoveryService`, `AppSettings` 服务器收藏/历史 API
- Produces:
  - `ConnectToServerSheet` SwiftUI View
  - `AppState.isConnectToServerPresented: Bool`、`AppState.presentConnectToServer()`
  - `BrowserCommandActions.connectToServer: () -> Void`（菜单「前往 → 连接服务器…」`⌘E`）
  - `LocationsProvider.Volume.isNetwork: Bool`

- [ ] **Step 1: Implement `FileManage/Views/ConnectToServerSheet.swift`**

严格对照设计文档 4.5 节与访达截图实现：
- 宽 `480pt`、原生 macOS Sheet 样式（与 `GoToFolderSheet` 协调）；
- 顶部标题「连接服务器」；
- 地址输入行：`TextField`（打开自动聚焦并全选）+ 右侧历史下拉 `Menu`（展示 `settings.recentServers` 与「清除最近使用的服务器」）；
- 状态反馈行：连接中显示 `ProgressView` +「正在连接到…」、失败显示红字错误、输入 `ftp://` 时显示只读提示；
- 「个人收藏服务器：」列表（高 `148pt`，圆角细边框 + 斑马纹交替行背景，单击选中并填入地址，双击立即连接，空态提示）；
- 底部左栏：组合按钮 `[ + | - | ⋯ ⌄ ]`（完整菜单项见设计文档 4.5 节）+ `?` 圆形按钮（`.popover` 展示 SMB / WebDAV / FTP 格式示例与只读说明）；
- 底部右栏：「浏览」按钮（`.popover` 内嵌 `NetworkDiscoveryService` 实时局域网服务器列表，打开启动扫描、关闭停止扫描，单击回填、双击立即连接）+ 「取消」（`Esc`，连接中取消挂载，空闲关闭弹窗）+ 「连接」（`.borderedProminent`，`Return`）。
- `.onDisappear` 调用 `viewModel.cancelActiveMountIfNeeded()` 与 `discovery.stop()`。

- [ ] **Step 2: Wire `AppState`, `FileManageCommands`, and `ContentView`**

- `AppState.swift`：
  - 新增 `var isConnectToServerPresented = false` 与 `func presentConnectToServer()`（若 `hasBlockingModalSheet` 则忽略；关闭命令面板与行内重命名后置 `true`）；
  - 将 `isConnectToServerPresented` 加入 `hasBlockingModalSheet`；
  - 新增 `func handleConnectedServer(_ outcome: ConnectMountOutcome)`：刷新 `locations.refresh()`、当前标签页导航至 `outcome.primaryURL`、遍历 `outcome.additionalTabURLs` 调用 `createNewTab(url:)`、若有 `outcome.noticeMessage` 则设置 `errorMessage`（或状态提示）。
  - 优化 `ejectVolume(_ volume:)`: 卸载前若当前窗口预览正打开该卷内文件则先 `preview.close()`；对于网络卷先将位于该卷或其子目录下的标签页切回主目录，再执行卸载，避免「资源正忙」。
- `FileManageCommands.swift`：
  - `BrowserCommandActions` 新增 `var connectToServer: () -> Void = {}`；
  - `CommandMenu("前往")` 新增 `Button("连接服务器…") { actions?.connectToServer() }.keyboardShortcut("e", modifiers: [.command]).disabled(actions == nil)`。
- `ContentView.swift`：
  - `hasActiveOverlay` 纳入 `app.isConnectToServerPresented`；
  - 新增 `.sheet(isPresented: $app.isConnectToServerPresented)` 展示 `ConnectToServerSheet`；
  - `commandActions.connectToServer = { app.presentConnectToServer() }`。

- [ ] **Step 3: Enhance `LocationsProvider`, `SidebarView`, and `FileActions` for network volumes**

- `LocationsProvider.swift`：
  - `Volume` 新增 `let isNetwork: Bool`（来自 `values.volumeIsLocal == false`）；
  - `symbolName`：`isNetwork ? "externaldrive.connected.to.line.below" : (isInternal ? "internaldrive" : "externaldrive")`；
  - `isEjectable`：`!isBootVolume && !isInternal && (isNetwork || (values.volumeIsEjectable ?? false) || (values.volumeIsRemovable ?? false))`；
  - 排序顺序：内置盘（`isInternal`）→ 外置本地盘（`!isInternal && !isNetwork`）→ 网络卷（`isNetwork`），同类按 `localizedStandardCompare` 升序。
- `SidebarView.swift`：
  - 卷行推出按钮 `.help(volume.isNetwork ? "断开连接“\(volume.name)”" : "推出“\(volume.name)”")`；
  - 卷行添加 `.contextMenu`：「打开」+（若 `volume.isEjectable`）分隔线与「断开连接」/「推出」。
- `FileActions.swift`：
  - `ejectVolume` 失败提示区分 `volume.isNetwork ? "无法断开“\(name)”：..." : "无法推出“\(name)”：..."`。

- [ ] **Step 4: Build entire app & run full test suite**

Run:
```bash
xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build
```
并运行新增 `Tests/ConnectToServerTests.swift` 及已有相关测试（`AppSettingsFavoritesTests`、`CommandPaletteTests`、`AppStateTabIntegrationTests`）。
Expected: `** BUILD SUCCEEDED **`，所有测试退出码 `0`。

- [ ] **Step 5: Commit**

```bash
git add FileManage/Views/ConnectToServerSheet.swift FileManage/App/AppState.swift FileManage/App/FileManageCommands.swift FileManage/Views/ContentView.swift FileManage/Models/LocationsProvider.swift FileManage/Views/SidebarView.swift FileManage/Services/FileActions.swift
git commit -m "feat(server): add Connect to Server sheet, Cmd+E shortcut, and network volume sidebar support"
```

---

## Self-Review Summary

- **Spec coverage**：4.1（Task 1）、4.2（Task 2）、4.3（Task 3）、4.4（Task 4）、4.5/4.6/4.7（Task 5）、5 节测试与构建（每任务独立 TDD + Task 5 全量构建）均一一对应，无遗漏。
- **Type consistency**：`ServerAddress`、`ParsedServerAddress`、`ServerBookmark`、`RecentServer`、`NetworkMountRequest`、`NetworkMounting`、`ConnectMountOutcome`、`ConnectToServerViewModel`、`DiscoveredServer`、`NetworkDiscoveryService`、`LocationsProvider.Volume.isNetwork` 跨任务命名与签名一致。
- **Review Focus**：全部 5 条边界场景均已在对应任务测试步骤中锚定。
