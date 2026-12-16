import Foundation

@main
enum ConnectToServerTests {
    @MainActor
    static func main() {
        print("Running ConnectToServerTests...")
        testServerAddressParsing()
        testAppSettingsServersAndShortcuts()
        testNetworkMountErrorMappingAndViewModel()
        testNetworkDiscoveryFormatting()
        testLocationsProviderHelpers()
        print("ConnectToServerTests passed!")
    }

    // MARK: - Task 1: ServerAddress

    private static func testServerAddressParsing() {
        // SMB 与 CIFS 规范化
        let smb = expectSuccess(ServerAddress.parse("smb://192.168.110.67/sunp"))
        assert(smb.protocolType == .smb)
        assert(!smb.protocolType.isReadOnly)
        assert(smb.mountURL.absoluteString == "smb://192.168.110.67/sunp")
        assert(smb.smbSubpath == nil)
        assert(smb.sanitizedDisplayAddress == "smb://192.168.110.67/sunp")
        assert(smb.canonicalKey == "smb://192.168.110.67/sunp")

        let cifs = expectSuccess(ServerAddress.parse("  CIFS://192.168.1.10/Share  "))
        assert(cifs.protocolType == .smb)
        assert(cifs.mountURL.scheme == "smb")
        assert(cifs.mountURL.absoluteString == "smb://192.168.1.10/Share")
        assert(cifs.smbSubpath == nil)
        assert(cifs.sanitizedDisplayAddress == "smb://192.168.1.10/Share")

        // SMB 无共享名（交由原生共享选择器）
        let smbNoShare = expectSuccess(ServerAddress.parse("smb://192.168.1.10"))
        assert(smbNoShare.protocolType == .smb)
        assert(smbNoShare.mountURL.absoluteString == "smb://192.168.1.10")
        assert(smbNoShare.smbSubpath == nil)
        assert(smbNoShare.sanitizedDisplayAddress == "smb://192.168.1.10")

        // SMB 共享根与子路径拆分
        let smbSub = expectSuccess(ServerAddress.parse("smb://192.168.1.10/share/a/b/"))
        assert(smbSub.mountURL.absoluteString == "smb://192.168.1.10/share")
        assert(smbSub.smbSubpath == "a/b")
        assert(smbSub.sanitizedDisplayAddress == "smb://192.168.1.10/share/a/b")
        assert(smbSub.canonicalKey == "smb://192.168.1.10/share/a/b")

        // 中文与空格 SMB 共享名和子路径
        let smbCJK = expectSuccess(ServerAddress.parse("smb://192.168.1.10/公共共享/项目 文档"))
        assert(smbCJK.mountURL.absoluteString.contains("%E5%85%AC%E5%85%B1%E5%85%B1%E4%BA%AB"),
               "mountURL should percent-encode Chinese share name: \(smbCJK.mountURL.absoluteString)")
        assert(!smbCJK.mountURL.absoluteString.contains("项目"),
               "mountURL must stop at share root: \(smbCJK.mountURL.absoluteString)")
        assert(smbCJK.smbSubpath == "项目 文档", "got \(String(describing: smbCJK.smbSubpath))")
        assert(smbCJK.sanitizedDisplayAddress == "smb://192.168.1.10/公共共享/项目 文档",
               "got \(smbCJK.sanitizedDisplayAddress)")

        // WebDAV 协议别名规范化（保留完整路径，smbSubpath 为 nil）
        let webdav = expectSuccess(ServerAddress.parse("webdav://dav.example.com/files"))
        assert(webdav.protocolType == .webdav)
        assert(!webdav.protocolType.isReadOnly)
        assert(webdav.mountURL.absoluteString == "http://dav.example.com/files")
        assert(webdav.smbSubpath == nil)
        assert(webdav.sanitizedDisplayAddress == "http://dav.example.com/files")

        let dav = expectSuccess(ServerAddress.parse("dav://dav.example.com/files/sub"))
        assert(dav.protocolType == .webdav)
        assert(dav.mountURL.absoluteString == "http://dav.example.com/files/sub")
        assert(dav.smbSubpath == nil)

        let webdavs = expectSuccess(ServerAddress.parse("webdavs://dav.example.com:5006/dav"))
        assert(webdavs.protocolType == .webdav)
        assert(webdavs.mountURL.absoluteString == "https://dav.example.com:5006/dav")
        assert(webdavs.smbSubpath == nil)

        let davs = expectSuccess(ServerAddress.parse("davs://dav.example.com/dav"))
        assert(davs.protocolType == .webdav)
        assert(davs.mountURL.absoluteString == "https://dav.example.com/dav")
        assert(davs.smbSubpath == nil)

        let httpDav = expectSuccess(ServerAddress.parse("http://host/dav"))
        assert(httpDav.protocolType == .webdav)
        assert(httpDav.smbSubpath == nil)

        let httpsDav = expectSuccess(ServerAddress.parse("https://host/dav?mode=1"))
        assert(httpsDav.protocolType == .webdav)
        assert(httpsDav.mountURL.query == "mode=1")
        assert(httpsDav.sanitizedDisplayAddress == "https://host/dav?mode=1")
        assert(httpsDav.smbSubpath == nil)

        // FTP 只读
        let ftp = expectSuccess(ServerAddress.parse("ftp://192.168.1.20/pub"))
        assert(ftp.protocolType == .ftp)
        assert(ftp.protocolType.isReadOnly)
        assert(ftp.mountURL.absoluteString == "ftp://192.168.1.20/pub")
        assert(ftp.smbSubpath == nil)

        // 密码剥离脱敏（Review Focus #1）
        let withCreds = expectSuccess(ServerAddress.parse("smb://alice:s3cr3t@192.168.1.10/sunp"))
        assert(withCreds.embeddedUsername == "alice")
        assert(withCreds.embeddedPassword == "s3cr3t")
        assert(withCreds.sanitizedDisplayAddress == "smb://alice@192.168.1.10/sunp")
        assert(withCreds.mountURL.password == nil)
        assert(!withCreds.mountURL.absoluteString.contains("s3cr3t"))
        assert(!withCreds.canonicalKey.contains("s3cr3t"))

        let withPasswordOnly = expectSuccess(ServerAddress.parse("smb://:onlypass@192.168.1.10/sunp"))
        assert(withPasswordOnly.embeddedUsername == nil)
        assert(withPasswordOnly.embeddedPassword == "onlypass")
        assert(withPasswordOnly.sanitizedDisplayAddress == "smb://192.168.1.10/sunp")
        assert(!withPasswordOnly.mountURL.absoluteString.contains("onlypass"))
        assert(!withPasswordOnly.canonicalKey.contains("onlypass"))

        // IPv6 与默认端口去重（Review Focus #5）
        let ipv6Explicit = expectSuccess(ServerAddress.parse("smb://[::1]:445/share"))
        let ipv6Implicit = expectSuccess(ServerAddress.parse("smb://[::1]/share/"))
        assert(ipv6Explicit.mountURL.absoluteString == "smb://[::1]:445/share")
        assert(ipv6Explicit.canonicalKey == ipv6Implicit.canonicalKey,
               "Expected same canonicalKey, got \(ipv6Explicit.canonicalKey) vs \(ipv6Implicit.canonicalKey)")
        assert(ipv6Explicit.sanitizedDisplayAddress == "smb://[::1]:445/share")
        assert(ipv6Implicit.sanitizedDisplayAddress == "smb://[::1]/share")

        let davExplicitPort = expectSuccess(ServerAddress.parse("webdav://HOST:80/dav/"))
        let httpImplicitPort = expectSuccess(ServerAddress.parse("http://host/dav"))
        assert(davExplicitPort.canonicalKey == httpImplicitPort.canonicalKey,
               "Expected same canonicalKey, got \(davExplicitPort.canonicalKey) vs \(httpImplicitPort.canonicalKey)")

        let httpsExplicitPort = expectSuccess(ServerAddress.parse("davs://host:443/dav"))
        let httpsImplicitPort = expectSuccess(ServerAddress.parse("https://host/dav/"))
        assert(httpsExplicitPort.canonicalKey == httpsImplicitPort.canonicalKey)

        let ftpExplicitPort = expectSuccess(ServerAddress.parse("ftp://host:21/pub"))
        let ftpImplicitPort = expectSuccess(ServerAddress.parse("ftp://host/pub/"))
        assert(ftpExplicitPort.canonicalKey == ftpImplicitPort.canonicalKey)

        // 密码含 '@' 与百分号编码分隔符往返幂等解析（Review P2 #6 & #11）
        let passWithAt = expectSuccess(ServerAddress.parse("smb://alice:p@ss@192.168.1.10/share"))
        assert(passWithAt.embeddedUsername == "alice")
        assert(passWithAt.embeddedPassword == "p@ss")
        assert(passWithAt.sanitizedDisplayAddress == "smb://alice@192.168.1.10/share")
        assert(passWithAt.mountURL.password == nil)
        assert(!passWithAt.canonicalKey.contains("p@ss"))

        for raw in [
            "smb://user%2Fname@192.168.1.10/share",
            "smb://user%3A1@192.168.1.10/share",
            "https://dav.example.com/files/a%3Fb",
            "https://dav.example.com/files/c%23",
            "https://dav.example.com/files/100%25"
        ] {
            let first = expectSuccess(ServerAddress.parse(raw))
            let reparsed = expectSuccess(ServerAddress.parse(first.sanitizedDisplayAddress))
            assert(reparsed.canonicalKey == first.canonicalKey,
                   "Round-trip canonicalKey mismatch for \(raw): \(first.sanitizedDisplayAddress)")
            assert(reparsed.sanitizedDisplayAddress == first.sanitizedDisplayAddress,
                   "Round-trip sanitizedDisplayAddress not idempotent for \(raw)")
            assert(reparsed.embeddedUsername == first.embeddedUsername)
            assert(reparsed.embeddedPassword == nil)
        }

        let encodedSlashUser = expectSuccess(ServerAddress.parse("smb://user%2Fname@192.168.1.10/share"))
        assert(encodedSlashUser.embeddedUsername == "user/name")
        assert(encodedSlashUser.sanitizedDisplayAddress == "smb://user%2Fname@192.168.1.10/share")

        let encodedColonUser = expectSuccess(ServerAddress.parse("smb://user%3A1@192.168.1.10/share"))
        assert(encodedColonUser.embeddedUsername == "user:1")
        assert(encodedColonUser.embeddedPassword == nil)
        assert(encodedColonUser.sanitizedDisplayAddress == "smb://user%3A1@192.168.1.10/share")

        let encodedQuestionPath = expectSuccess(ServerAddress.parse("https://dav.example.com/files/a%3Fb"))
        assert(encodedQuestionPath.sanitizedDisplayAddress == "https://dav.example.com/files/a%3Fb")
        assert(encodedQuestionPath.mountURL.query == nil)

        // 含编码 .. 的 SMB 路径会解出相对子路径并交由 resolveMountOutcome 拦截越界
        let encodedTraversal = expectSuccess(ServerAddress.parse("smb://host/share/%2e%2e/%2e%2e/etc"))
        assert(encodedTraversal.mountURL.absoluteString == "smb://host/share")
        assert(encodedTraversal.smbSubpath == "../../etc")

        // 错误分支
        assert(ServerAddress.parse("   ") == .failure(.empty))
        assert(ServerAddress.parse("192.168.1.1/share") == .failure(.missingScheme))
        assert(ServerAddress.parse("sftp://host") == .failure(.unsupportedScheme("sftp")))
        assert(ServerAddress.parse("afp://nas.local") == .failure(.unsupportedScheme("afp")))
        assert(ServerAddress.parse("smb://") == .failure(.missingHost))
        assert(ServerAddress.parse("smb:///share") == .failure(.missingHost))
        assert(ServerAddress.parse("smb://host:99999/s") == .failure(.invalidPort))
        assert(ServerAddress.parse("smb://host:0/s") == .failure(.invalidPort))
        assert(ServerAddress.parse("smb://host:abc/s") == .failure(.invalidPort))
        assert(ServerAddress.parse("smb://host:/s") == .failure(.invalidPort))
    }

    // MARK: - Task 2: AppSettings Server Bookmarks/History & ⌘E Shortcut

    @MainActor
    private static func testAppSettingsServersAndShortcuts() {
        let suite = "dev.sunpeng.FileManage.ConnectToServerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        assert(settings.favoriteServers.isEmpty)
        assert(settings.recentServers.isEmpty)

        // 添加含密码收藏应脱敏且按 canonicalKey 去重（Review Focus #1 & #5）
        let added = settings.addFavoriteServer("smb://alice:secret@192.168.1.10/share")
        assert(added != nil)
        assert(added?.address == "smb://alice@192.168.1.10/share")
        assert(settings.favoriteServers.count == 1)
        assert(!settings.favoriteServers[0].address.contains("secret"))

        let duplicate = settings.addFavoriteServer("smb://alice@192.168.1.10:445/share/")
        assert(duplicate?.id == added?.id)
        assert(settings.favoriteServers.count == 1, "Duplicate canonical server bookmark must be deduplicated")
        assert(settings.isFavoriteServer("smb://alice@192.168.1.10/share"))
        assert(settings.isFavoriteServer("smb://alice:other@192.168.1.10:445/share/"))

        // 非法地址应被拒绝
        assert(settings.addFavoriteServer("192.168.1.10/share") == nil)
        assert(settings.addFavoriteServer("sftp://192.168.1.10") == nil)

        // 持久化重新加载
        let reloaded = AppSettings(defaults: defaults)
        assert(reloaded.favoriteServers.count == 1)
        assert(reloaded.favoriteServers[0].address == "smb://alice@192.168.1.10/share")

        // 写入超过 20 条最近连接：按最新时间排首位、上限 20、去重与脱敏
        for i in 1...25 {
            reloaded.recordRecentServer("smb://user\(i):pass\(i)@192.168.1.\(i)/share")
        }
        assert(reloaded.recentServers.count == 20, "Recent servers should cap at 20, got \(reloaded.recentServers.count)")
        assert(reloaded.recentServers[0].address == "smb://user25@192.168.1.25/share")
        assert(!reloaded.recentServers.contains { $0.address.contains("pass") })
        assert(!reloaded.recentServers.contains { $0.address.contains("192.168.1.5") })

        // 重复记录已有地址（使用不同别名/默认端口）应移至首位且不重复
        reloaded.recordRecentServer("smb://user10@192.168.1.10:445/share/")
        assert(reloaded.recentServers.count == 20)
        assert(reloaded.recentServers[0].address == "smb://user10@192.168.1.10:445/share")
        assert(reloaded.recentServers.filter { $0.address.contains("192.168.1.10") }.count == 1)

        // 删除与清空
        let persistedReload = AppSettings(defaults: defaults)
        assert(persistedReload.recentServers.count == 20)
        if let firstID = persistedReload.favoriteServers.first?.id {
            persistedReload.removeFavoriteServer(id: firstID)
        }
        assert(persistedReload.favoriteServers.isEmpty)
        persistedReload.addFavoriteServer("webdav://host:80/dav/")
        persistedReload.addFavoriteServer("http://host/dav")
        assert(persistedReload.favoriteServers.count == 1)
        persistedReload.clearFavoriteServers()
        assert(persistedReload.favoriteServers.isEmpty)
        persistedReload.clearRecentServers()
        assert(persistedReload.recentServers.isEmpty)

        // 脏数据（含密码或非法条目）在加载时应脱敏/过滤
        let dirtyFavorites = [
            ServerBookmark(id: UUID(), address: "smb://bob:leak@10.0.0.1/data", addedAt: .now),
            ServerBookmark(id: UUID(), address: "sftp://bad.example.com", addedAt: .now)
        ]
        defaults.set(try! JSONEncoder().encode(dirtyFavorites), forKey: "settings.favoriteServers")
        let sanitizedReload = AppSettings(defaults: defaults)
        assert(sanitizedReload.favoriteServers.count == 1)
        assert(sanitizedReload.favoriteServers[0].address == "smb://bob@10.0.0.1/data")

        // 快捷键冲突校验：⌘E 归属「连接服务器」，⌘K 仍为快速跳转默认且不冲突
        assert(KeyboardShortcutBinding.defaultCommandPalette == KeyboardShortcutBinding(key: "k", modifiers: .command))
        let cmdE = KeyboardShortcutBinding(key: "e", modifiers: .command)
        let conflictE = BuiltInShortcutCatalog.conflictMessage(for: cmdE)
        assert(conflictE?.contains("连接服务器") == true, "Expected Cmd+E conflict with 连接服务器, got \(String(describing: conflictE))")
        assert(BuiltInShortcutCatalog.conflictMessage(for: .defaultCommandPalette) == nil)
    }

    // MARK: - Task 3: NetworkMountService & ConnectToServerViewModel

    private final class MockNetworkMounter: NetworkMounting, @unchecked Sendable {
        var pendingCompletion: (@Sendable (Result<[URL], NetworkMountError>) -> Void)?
        var lastRequest: NetworkMountRequest?
        var cancelCount = 0
        var immediateResult: Result<[URL], NetworkMountError>?

        func startMount(
            request: NetworkMountRequest,
            completion: @escaping @Sendable (Result<[URL], NetworkMountError>) -> Void
        ) -> NetworkMountCancellation? {
            lastRequest = request
            if let immediateResult {
                completion(immediateResult)
                return nil
            }
            pendingCompletion = completion
            return NetworkMountCancellation { [weak self] in
                self?.cancelCount += 1
            }
        }
    }

    @MainActor
    private static func testNetworkMountErrorMappingAndViewModel() {
        // 错误码映射
        assert(NetFSNetworkMounter.mapStatusError(ECANCELED) == .cancelled)
        assert(NetFSNetworkMounter.mapStatusError(-128) == .cancelled)
        assert(NetFSNetworkMounter.mapStatusError(EAUTH) == .authenticationFailed)
        assert(NetFSNetworkMounter.mapStatusError(EACCES) == .authenticationFailed)
        assert(NetFSNetworkMounter.mapStatusError(EHOSTUNREACH) == .hostUnreachable)
        assert(NetFSNetworkMounter.mapStatusError(ENETUNREACH) == .hostUnreachable)
        assert(NetFSNetworkMounter.mapStatusError(ECONNREFUSED) == .connectionRefused)
        assert(NetFSNetworkMounter.mapStatusError(ETIMEDOUT) == .timedOut)
        assert(NetFSNetworkMounter.mapStatusError(ENOENT) == .notFound)
        assert(NetFSNetworkMounter.mapStatusError(ENXIO) == .notFound)
        assert(NetFSNetworkMounter.mapStatusError(EPROTONOSUPPORT) == .unsupportedProtocol)

        let suite = "dev.sunpeng.FileManage.MountVMTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)

        // 1. 单共享挂载成功（含密码脱敏传参 + 记录历史 + 关闭弹窗）
        do {
            let mock = MockNetworkMounter()
            let mountPoint = URL(fileURLWithPath: "/Volumes/TestShare", isDirectory: true)
            mock.immediateResult = .success([mountPoint])
            var outcomes: [ConnectMountOutcome] = []
            var dismissCount = 0

            let vm = ConnectToServerViewModel(
                settings: settings,
                mounter: mock,
                onDidConnect: { outcomes.append($0) },
                onDismiss: { dismissCount += 1 }
            )
            vm.connect(address: "smb://alice:topsecret@192.168.1.10/TestShare")

            assert(mock.lastRequest?.parsed.embeddedUsername == "alice")
            assert(mock.lastRequest?.parsed.embeddedPassword == "topsecret")
            assert(mock.lastRequest?.parsed.mountURL.password == nil)
            assert(outcomes == [ConnectMountOutcome(primaryURL: mountPoint, additionalTabURLs: [], noticeMessage: nil)])
            assert(dismissCount == 1)
            assert(!vm.isConnecting)
            assert(settings.recentServers.first?.address == "smb://alice@192.168.1.10/TestShare")
        }

        // 2. 多共享挂载成功
        do {
            let mock = MockNetworkMounter()
            let share1 = URL(fileURLWithPath: "/Volumes/ShareA", isDirectory: true)
            let share2 = URL(fileURLWithPath: "/Volumes/ShareB", isDirectory: true)
            mock.immediateResult = .success([share1, share2])
            var outcomes: [ConnectMountOutcome] = []

            let vm = ConnectToServerViewModel(
                settings: settings,
                mounter: mock,
                onDidConnect: { outcomes.append($0) },
                onDismiss: {}
            )
            vm.connect(address: "smb://192.168.1.10")
            assert(outcomes == [ConnectMountOutcome(primaryURL: share1, additionalTabURLs: [share2], noticeMessage: nil)])
        }

        // 3. SMB 子路径解析：目录存在 / 文件 / 不存在（Review Focus #4）
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConnectToServerSubpathTests-\(UUID().uuidString)", isDirectory: true)
        let subDir = tempRoot.appendingPathComponent("docs/sub", isDirectory: true)
        let regularFile = tempRoot.appendingPathComponent("notes/readme.txt")
        try! FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: regularFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! "hello".write(to: regularFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dirOutcome = ConnectToServerViewModel.resolveMountOutcome(mountPoints: [tempRoot], smbSubpath: "docs/sub")
        assert(dirOutcome == ConnectMountOutcome(primaryURL: subDir.standardizedFileURL, additionalTabURLs: [], noticeMessage: nil))

        let fileOutcome = ConnectToServerViewModel.resolveMountOutcome(mountPoints: [tempRoot], smbSubpath: "notes/readme.txt")
        assert(fileOutcome == ConnectMountOutcome(
            primaryURL: regularFile.deletingLastPathComponent().standardizedFileURL,
            additionalTabURLs: [],
            noticeMessage: nil
        ))

        let missingOutcome = ConnectToServerViewModel.resolveMountOutcome(mountPoints: [tempRoot], smbSubpath: "nonexistent/folder")
        assert(missingOutcome?.primaryURL == tempRoot.standardizedFileURL)
        assert(missingOutcome?.noticeMessage?.contains("未找到子路径") == true)

        // SMB 路径穿越防护（Review P2 #11）
        for escapingSubpath in ["../../etc/passwd", "..", "../otherShare", encodedTraversalSubpath()] {
            let escaped = ConnectToServerViewModel.resolveMountOutcome(mountPoints: [tempRoot], smbSubpath: escapingSubpath)
            assert(escaped?.primaryURL == tempRoot.standardizedFileURL,
                   "Escaping subpath \(escapingSubpath) must fall back to share root")
            assert(escaped?.noticeMessage?.contains("超出共享根目录") == true,
                   "Expected traversal notice for \(escapingSubpath), got \(String(describing: escaped?.noticeMessage))")
        }

        // 通过 VM 连接缺失子路径也必须记录历史并关闭弹窗
        do {
            let mock = MockNetworkMounter()
            mock.immediateResult = .success([tempRoot])
            var outcomes: [ConnectMountOutcome] = []
            var dismissCount = 0
            let vm = ConnectToServerViewModel(
                settings: settings,
                mounter: mock,
                onDidConnect: { outcomes.append($0) },
                onDismiss: { dismissCount += 1 }
            )
            vm.connect(address: "smb://192.168.1.99/share/missing")
            assert(outcomes.count == 1)
            assert(outcomes[0].primaryURL == tempRoot.standardizedFileURL)
            assert(outcomes[0].noticeMessage?.contains("missing") == true)
            assert(dismissCount == 1)
            assert(settings.recentServers.first?.address == "smb://192.168.1.99/share/missing")
        }

        // 4. 取消连接并忽略迟到回调（Review Focus #3）
        do {
            let mock = MockNetworkMounter()
            var outcomes: [ConnectMountOutcome] = []
            var dismissCount = 0
            let vm = ConnectToServerViewModel(
                settings: settings,
                mounter: mock,
                onDidConnect: { outcomes.append($0) },
                onDismiss: { dismissCount += 1 }
            )
            vm.connect(address: "smb://192.168.1.50/slow")
            assert(vm.isConnecting)
            let staleCompletion = mock.pendingCompletion

            vm.cancelOrDismiss()
            assert(!vm.isConnecting)
            assert(mock.cancelCount == 1)
            assert(dismissCount == 0, "Cancelling active mount must keep sheet open")

            // 迟到成功回调必须被 attemptToken 丢弃
            staleCompletion?(.success([URL(fileURLWithPath: "/Volumes/StaleShare", isDirectory: true)]))
            assert(outcomes.isEmpty, "Late success callback after cancel must be ignored")
            assert(dismissCount == 0)
            assert(vm.errorMessage == nil)

            // 迟到失败回调也必须被忽略
            staleCompletion?(.failure(.authenticationFailed))
            assert(vm.errorMessage == nil, "Late error callback after cancel must be ignored")

            // 重新发起连接后，前一次请求的迟到回调不能覆写新请求状态
            vm.connect(address: "smb://192.168.1.51/new")
            assert(vm.isConnecting)
            let secondCompletion = mock.pendingCompletion
            staleCompletion?(.failure(.timedOut))
            assert(vm.isConnecting)
            assert(vm.errorMessage == nil)
            secondCompletion?(.failure(.connectionRefused))
            assert(!vm.isConnecting)
            assert(vm.errorMessage != nil)
        }

        // 5. 系统取消静默恢复
        do {
            let mock = MockNetworkMounter()
            mock.immediateResult = .failure(.cancelled)
            var dismissCount = 0
            let vm = ConnectToServerViewModel(
                settings: settings,
                mounter: mock,
                onDidConnect: { _ in assertionFailure("Should not connect on cancel") },
                onDismiss: { dismissCount += 1 }
            )
            vm.connect(address: "smb://192.168.1.52/share")
            assert(!vm.isConnecting)
            assert(vm.errorMessage == nil)
            assert(dismissCount == 0)
        }

        // 6. 认证失败展示中文错误且不记录历史、不关闭弹窗
        do {
            let authSuite = "dev.sunpeng.FileManage.AuthFailTests.\(UUID().uuidString)"
            let authDefaults = UserDefaults(suiteName: authSuite)!
            defer { authDefaults.removePersistentDomain(forName: authSuite) }
            let authSettings = AppSettings(defaults: authDefaults)
            let mock = MockNetworkMounter()
            mock.immediateResult = .failure(.authenticationFailed)
            var dismissCount = 0
            let vm = ConnectToServerViewModel(
                settings: authSettings,
                mounter: mock,
                onDidConnect: { _ in assertionFailure("Should not connect on auth failure") },
                onDismiss: { dismissCount += 1 }
            )
            vm.connect(address: "smb://192.168.1.53/private")
            assert(!vm.isConnecting)
            assert(vm.errorMessage?.contains("认证失败") == true)
            assert(authSettings.recentServers.isEmpty)
            assert(dismissCount == 0)
        }

        // 7. FTP 只读提示
        do {
            let mock = MockNetworkMounter()
            let vm = ConnectToServerViewModel(
                settings: settings,
                mounter: mock,
                onDidConnect: { _ in },
                onDismiss: {}
            )
            vm.inputAddress = "ftp://192.168.1.20/pub"
            assert(vm.showsFTPReadOnlyHint)
            vm.inputAddress = "smb://192.168.1.20/share"
            assert(!vm.showsFTPReadOnlyHint)
        }

        // 8. NetworkMountCancellation.cancel() 多次调用幂等性
        do {
            final class CounterBox: @unchecked Sendable {
                private let lock = NSLock()
                private var value = 0
                func increment() {
                    lock.lock()
                    value += 1
                    lock.unlock()
                }
                var count: Int {
                    lock.lock()
                    defer { lock.unlock() }
                    return value
                }
            }
            let counter = CounterBox()
            let cancellation = NetworkMountCancellation {
                counter.increment()
            }
            cancellation.cancel()
            cancellation.cancel()
            cancellation.cancel()
            assert(counter.count == 1, "Cancellation handler must fire at most once")
        }

        // 9. prepareOnAppear / 收藏增删 / cancelActiveMountIfNeeded / 空挂载点 .success([])
        do {
            let vmSuite = "dev.sunpeng.FileManage.VMExtraTests.\(UUID().uuidString)"
            let vmDefaults = UserDefaults(suiteName: vmSuite)!
            defer { vmDefaults.removePersistentDomain(forName: vmSuite) }
            let vmSettings = AppSettings(defaults: vmDefaults)
            vmSettings.recordRecentServer("smb://192.168.1.88/last")

            let mock = MockNetworkMounter()
            var outcomes: [ConnectMountOutcome] = []
            var dismissCount = 0
            let vm = ConnectToServerViewModel(
                settings: vmSettings,
                mounter: mock,
                onDidConnect: { outcomes.append($0) },
                onDismiss: { dismissCount += 1 }
            )
            vm.isHelpPopoverPresented = true
            vm.isBrowsePopoverPresented = true
            vm.prepareOnAppear()
            assert(vm.inputAddress == "smb://192.168.1.88/last")
            assert(!vm.isHelpPopoverPresented)
            assert(!vm.isBrowsePopoverPresented)
            assert(vm.errorMessage == nil)

            // 添加并删除收藏
            assert(vm.canAddCurrentToFavorites)
            vm.addCurrentAddressToFavorites()
            assert(vmSettings.favoriteServers.count == 1)
            assert(vm.selectedFavoriteID == vmSettings.favoriteServers[0].id)
            assert(!vm.canAddCurrentToFavorites)
            vm.removeSelectedFavorite()
            assert(vmSettings.favoriteServers.isEmpty)
            assert(vm.selectedFavoriteID == nil)

            // 空挂载点 .success([])
            mock.immediateResult = .success([])
            vm.connect(address: "smb://192.168.1.89/empty")
            assert(!vm.isConnecting)
            assert(outcomes.isEmpty)
            assert(dismissCount == 0)
            assert(vm.errorMessage == NetworkMountError.emptyMountPoints.localizedDescription)
            assert(vmSettings.recentServers.first?.address == "smb://192.168.1.88/last")

            // cancelActiveMountIfNeeded 取消挂起请求并丢弃迟到回调
            mock.immediateResult = nil
            vm.connect(address: "smb://192.168.1.90/hang")
            assert(vm.isConnecting)
            let lateCompletion = mock.pendingCompletion
            vm.cancelActiveMountIfNeeded()
            assert(!vm.isConnecting)
            assert(mock.cancelCount == 1)
            lateCompletion?(.success([URL(fileURLWithPath: "/Volumes/Late", isDirectory: true)]))
            assert(outcomes.isEmpty)
            assert(dismissCount == 0)
        }
    }

    private static func encodedTraversalSubpath() -> String {
        expectSuccess(ServerAddress.parse("smb://host/share/%2e%2e/%2e%2e/etc")).smbSubpath ?? ""
    }

    // MARK: - Task 4: NetworkDiscoveryService Address Formatting

    @MainActor
    private static func testNetworkDiscoveryFormatting() {
        // SMB 默认端口与自定义端口
        assert(NetworkDiscoveryService.formatDiscoveredAddress(
            protocolType: .smb,
            isSecureWebDAV: false,
            hostName: "My-NAS.local.",
            port: 445,
            txtPath: nil
        ) == "smb://My-NAS.local")

        assert(NetworkDiscoveryService.formatDiscoveredAddress(
            protocolType: .smb,
            isSecureWebDAV: false,
            hostName: "My-NAS.local.",
            port: 1445,
            txtPath: nil
        ) == "smb://My-NAS.local:1445")

        // WebDAV HTTP + TXT path + 默认端口 80
        assert(NetworkDiscoveryService.formatDiscoveredAddress(
            protocolType: .webdav,
            isSecureWebDAV: false,
            hostName: "nas.local.",
            port: 80,
            txtPath: "/dav/files"
        ) == "http://nas.local/dav/files")

        // WebDAV HTTPS + 无前导斜杠 TXT path + 非默认端口 5006
        assert(NetworkDiscoveryService.formatDiscoveredAddress(
            protocolType: .webdav,
            isSecureWebDAV: true,
            hostName: "nas.local",
            port: 5006,
            txtPath: "remote.php/dav"
        ) == "https://nas.local:5006/remote.php/dav")

        // WebDAV 根路径 "/" 不保留多余尾斜杠
        assert(NetworkDiscoveryService.formatDiscoveredAddress(
            protocolType: .webdav,
            isSecureWebDAV: true,
            hostName: "nas.local.",
            port: 443,
            txtPath: "/"
        ) == "https://nas.local")

        // FTP 默认端口 21 与自定义端口 2121
        assert(NetworkDiscoveryService.formatDiscoveredAddress(
            protocolType: .ftp,
            isSecureWebDAV: false,
            hostName: "nas.local.",
            port: 21,
            txtPath: nil
        ) == "ftp://nas.local")

        assert(NetworkDiscoveryService.formatDiscoveredAddress(
            protocolType: .ftp,
            isSecureWebDAV: false,
            hostName: "nas.local.",
            port: 2121,
            txtPath: nil
        ) == "ftp://nas.local:2121")

        // IPv6 主机名自动加括号
        assert(NetworkDiscoveryService.formatDiscoveredAddress(
            protocolType: .smb,
            isSecureWebDAV: false,
            hostName: "fe80::1",
            port: 445,
            txtPath: nil
        ) == "smb://[fe80::1]")

        // 空主机名返回 nil
        assert(NetworkDiscoveryService.formatDiscoveredAddress(
            protocolType: .smb,
            isSecureWebDAV: false,
            hostName: "   .",
            port: 445,
            txtPath: nil
        ) == nil)

        // stop() 清理状态（确保重开「浏览」浮层不残留旧状态）
        let service = NetworkDiscoveryService()
        service.stop()
        assert(!service.isScanning)
        assert(service.servers.isEmpty)
        assert(service.statusErrorMessage == nil)
    }

    // MARK: - Task 5: LocationsProvider Network Volume Helpers

    private static func testLocationsProviderHelpers() {
        // 网络卷即使系统将 ejectable / removable 报为 false 也必须可断开
        assert(LocationsProvider.isVolumeEjectable(
            isBootVolume: false,
            isInternal: false,
            isNetwork: true,
            systemEjectable: false,
            systemRemovable: false
        ))
        // 启动盘与内置盘不可推出
        assert(!LocationsProvider.isVolumeEjectable(
            isBootVolume: true,
            isInternal: true,
            isNetwork: false,
            systemEjectable: true,
            systemRemovable: true
        ))
        assert(!LocationsProvider.isVolumeEjectable(
            isBootVolume: false,
            isInternal: true,
            isNetwork: true,
            systemEjectable: true,
            systemRemovable: true
        ))
        // 普通固定外置本地盘不可推出
        assert(!LocationsProvider.isVolumeEjectable(
            isBootVolume: false,
            isInternal: false,
            isNetwork: false,
            systemEjectable: false,
            systemRemovable: false
        ))

        let netB = LocationsProvider.Volume(
            url: URL(fileURLWithPath: "/Volumes/Z-NAS", isDirectory: true),
            name: "Z-NAS",
            isInternal: false,
            isNetwork: true,
            isEjectable: true
        )
        let netA = LocationsProvider.Volume(
            url: URL(fileURLWithPath: "/Volumes/A-NAS", isDirectory: true),
            name: "A-NAS",
            isInternal: false,
            isNetwork: true,
            isEjectable: true
        )
        let ext = LocationsProvider.Volume(
            url: URL(fileURLWithPath: "/Volumes/USB", isDirectory: true),
            name: "USB",
            isInternal: false,
            isNetwork: false,
            isEjectable: true
        )
        let internalDisk = LocationsProvider.Volume(
            url: URL(fileURLWithPath: "/", isDirectory: true),
            name: "Macintosh HD",
            isInternal: true,
            isNetwork: false,
            isEjectable: false
        )

        assert(netA.symbolName == "externaldrive.connected.to.line.below")
        assert(ext.symbolName == "externaldrive")
        assert(internalDisk.symbolName == "internaldrive")

        let sorted = LocationsProvider.sortVolumes([netB, ext, netA, internalDisk])
        assert(sorted.map(\.name) == ["Macintosh HD", "USB", "A-NAS", "Z-NAS"])
    }

    private static func expectSuccess(
        _ result: Result<ParsedServerAddress, ServerAddressError>,
        file: StaticString = #file,
        line: UInt = #line
    ) -> ParsedServerAddress {
        switch result {
        case .success(let parsed):
            return parsed
        case .failure(let error):
            fatalError("Expected success, got \(error)", file: file, line: line)
        }
    }
}
