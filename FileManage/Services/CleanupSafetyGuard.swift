import AppKit
import Darwin
import Foundation

/// 删除/移入废纸篓前安全校验结论。
enum CleanupSafetyDecision: Equatable, Sendable {
    case allowed
    case denied(reason: String)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    var denialReason: String? {
        if case .denied(let reason) = self { return reason }
        return nil
    }
}

/// Mole 工程化安全守卫：路径四件套、祖先符号链接逃逸拦截、硬保护白名单、运行中应用守卫与 TOCTOU 身份绑定。
struct CleanupSafetyGuard: Sendable {
    let homeDirectory: URL
    let currentAppBundleURL: URL
    let currentBundleID: String
    let expectedUID: uid_t

    private let resolvedHomeDirectory: URL?
    private let resolvedCurrentAppBundleURL: URL?
    private let runningBundleIDsProvider: @Sendable () -> Set<String>
    private let runningProcessNamesProvider: @Sendable () -> Set<String>

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        currentAppBundleURL: URL = Bundle.main.bundleURL,
        currentBundleID: String = Bundle.main.bundleIdentifier ?? "dev.sunpeng.FileManage",
        expectedUID: uid_t = getuid(),
        runningBundleIDsProvider: (@Sendable () -> Set<String>)? = nil,
        runningProcessNamesProvider: (@Sendable () -> Set<String>)? = nil
    ) {
        let normalizedHome = homeDirectory.standardizedFileURL
        self.homeDirectory = normalizedHome
        self.resolvedHomeDirectory = Self.realpathURL(normalizedHome)
        let normalizedApp = currentAppBundleURL.standardizedFileURL
        self.currentAppBundleURL = normalizedApp
        self.resolvedCurrentAppBundleURL = Self.realpathURL(normalizedApp)
        self.currentBundleID = currentBundleID
        self.expectedUID = expectedUID

        self.runningBundleIDsProvider = runningBundleIDsProvider ?? {
            Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        }
        self.runningProcessNamesProvider = runningProcessNamesProvider ?? {
            Self.collectRunningProcessNames()
        }
    }

    /// 供单元测试直接注入运行中 bundleID / 进程名集合。
    init(
        homeDirectory: URL,
        runningBundleIDs: Set<String>,
        runningProcessNames: Set<String> = [],
        currentAppBundleURL: URL = URL(fileURLWithPath: "/Applications/FileManage.app"),
        currentBundleID: String = "dev.sunpeng.FileManage",
        expectedUID: uid_t = getuid()
    ) {
        self.init(
            homeDirectory: homeDirectory,
            currentAppBundleURL: currentAppBundleURL,
            currentBundleID: currentBundleID,
            expectedUID: expectedUID,
            runningBundleIDsProvider: { runningBundleIDs },
            runningProcessNamesProvider: { runningProcessNames }
        )
    }

    // MARK: - 公开校验入口

    /// 路径四件套校验（原路径 + 祖先符号链接真实路径 + 叶子符号链接目标 + 硬保护白名单 + 应用包策略）。
    func validatePathForDeletion(
        url: URL,
        allowsApplicationBundleTrash: Bool = false
    ) -> CleanupSafetyDecision {
        validatePathForDeletion(
            path: url.path,
            allowsApplicationBundleTrash: allowsApplicationBundleTrash
        )
    }

    func validatePathForDeletion(
        path: String,
        allowsApplicationBundleTrash: Bool = false
    ) -> CleanupSafetyDecision {
        // 1. 基础合法性：非空、绝对路径、无 `.` / `..` 独立组件、无控制字符/换行
        if path.isEmpty {
            return .denied(reason: String(localized: "路径为空"))
        }
        guard path.hasPrefix("/") else {
            return .denied(reason: String(localized: "仅允许操作绝对路径"))
        }
        if containsControlCharacters(path) {
            return .denied(reason: String(localized: "路径包含非法控制字符"))
        }
        if containsDotOrParentTraversalComponent(path) {
            return .denied(reason: String(localized: "路径包含不允许的相对目录组件 (. 或 ..)"))
        }

        let lexicalPath = normalizeLexicalPath(path)
        let normalizedPolicy = normalizeForComparison(lexicalPath)

        // 2. 应用目录与 .app 包规则（优先检查根目录）
        if normalizedPolicy == "/applications" || normalizedPolicy == "/system/applications" {
            return .denied(reason: String(localized: "系统应用目录不可删除"))
        }
        if hasPathPrefix(normalizedPolicy, prefix: "/system/applications") {
            return .denied(reason: String(localized: "系统预装应用不可删除"))
        }

        // 3. 原始路径：关键系统路径 & 硬安全白名单检查
        if let reason = protectionReason(forNormalizedPath: normalizedPolicy, originalPath: lexicalPath, isResolvedFromSymlink: false) {
            return .denied(reason: reason)
        }

        // 4. 叶子符号链接检查：若目标为软链，解析其目标并同时校验
        var leafStat = stat()
        let hasLeafStat = (lstat(lexicalPath, &leafStat) == 0)
        if hasLeafStat && (leafStat.st_mode & S_IFMT) == S_IFLNK {
            guard let linkTarget = readSymlinkTarget(at: lexicalPath) else {
                return .denied(reason: String(localized: "无法读取符号链接目标，已拒绝操作"))
            }
            let targetAbsolute: String
            if linkTarget.hasPrefix("/") {
                targetAbsolute = linkTarget
            } else {
                let parent = (lexicalPath as NSString).deletingLastPathComponent
                targetAbsolute = (parent as NSString).appendingPathComponent(linkTarget)
            }
            if containsParentTraversalComponent(targetAbsolute) {
                // 解析相对 symlink 的 .. 到真实绝对路径后再校验
                if let resolvedTarget = Self.realpathString(lexicalPath) {
                    let normTarget = normalizeForComparison(resolvedTarget)
                    if let reason = protectionReason(forNormalizedPath: normTarget, originalPath: resolvedTarget, isResolvedFromSymlink: true) {
                        return .denied(reason: String(localized: "符号链接指向受保护路径（\(reason)）"))
                    }
                    if isApplicationBundleRoot(normalizedPath: normTarget) {
                        return .denied(reason: String(localized: "符号链接指向应用包"))
                    }
                } else {
                    return .denied(reason: String(localized: "无法安全解析符号链接目标"))
                }
            } else {
                let resolvedTarget = Self.realpathString(targetAbsolute) ?? normalizeLexicalPath(targetAbsolute)
                let normTarget = normalizeForComparison(resolvedTarget)
                let normRawTarget = normalizeForComparison(normalizeLexicalPath(targetAbsolute))
                if let reason = protectionReason(forNormalizedPath: normRawTarget, originalPath: targetAbsolute, isResolvedFromSymlink: true)
                    ?? protectionReason(forNormalizedPath: normTarget, originalPath: resolvedTarget, isResolvedFromSymlink: true)
                {
                    return .denied(reason: String(localized: "符号链接指向受保护路径（\(reason)）"))
                }
                if isApplicationBundleRoot(normalizedPath: normTarget) {
                    return .denied(reason: String(localized: "符号链接指向应用包"))
                }
            }
        }

        // 5. 祖先符号链接检查（逐级 lstat 检查存在的父路径；若存在软链则解析真实路径并双校验）
        let parentPath = parentDirectoryPath(of: lexicalPath)
        let ancestorCheck = resolveExistingAncestorIfNeeded(for: lexicalPath, startingAt: parentPath)
        switch ancestorCheck {
        case .resolutionFailed:
            // 真实存在的祖先符号链接无法解析：fail-closed
            return .denied(reason: String(localized: "无法解析祖先符号链接真实路径"))
        case .noSymlink:
            break
        case .resolved(let resolvedPath, let normParent, let normResolvedParent):
            let normResolved = normalizeForComparison(resolvedPath)
            if normResolvedParent != normParent {
                if let reason = protectionReason(forNormalizedPath: normResolved, originalPath: resolvedPath, isResolvedFromSymlink: true) {
                    return .denied(reason: String(localized: "祖先目录经符号链接指向受保护位置（\(reason)）"))
                }
                // 防止 ~/Library/Caches 或 ~/.cache 等被软链重定向进 ~/Documents、~/Desktop 等用户核心目录
                if isCacheOrToolPath(normalizedPolicy), isInsideProtectedUserContentTree(normResolved) {
                    return .denied(reason: String(localized: "符号链接将缓存路径重定向到了受保护的用户目录"))
                }
                // 若原路径不是应用包路径但真实路径落进系统应用目录，也拒绝
                if hasPathPrefix(normResolved, prefix: "/system/applications") {
                    return .denied(reason: String(localized: "祖先目录经符号链接指向系统应用目录"))
                }
            }
        }

        // 6. .app 应用包本身校验
        let resolvedForAppCheck = resolveForComparisonIfNeeded(lexicalPath)
        if isApplicationBundleRoot(normalizedPath: normalizedPolicy)
            || isApplicationBundleRoot(normalizedPath: resolvedForAppCheck)
        {
            return validateApplicationBundleDeletion(
                lexicalPath: lexicalPath,
                resolvedNormalizedPath: resolvedForAppCheck,
                allowsApplicationBundleTrash: allowsApplicationBundleTrash
            )
        }

        // 禁止直接删除 /Applications 下的非 .app 任意子目录（如 Utilities），除非是显式允许的应用包
        let appRoots = applicationRootNormalizedPaths()
        if appRoots.contains(where: { hasStrictPathPrefix(normalizedPolicy, prefix: $0) || hasStrictPathPrefix(resolvedForAppCheck, prefix: $0) }) {
            return .denied(reason: String(localized: "仅支持安全移除独立的应用包 (.app)"))
        }

        return .allowed
    }

    /// 检查路径是否受关键系统路径或硬白名单保护（只读判断）。
    func isProtectedPath(_ path: String) -> Bool {
        guard !path.isEmpty, path.hasPrefix("/") else { return true }
        let lexical = normalizeLexicalPath(path)
        let norm = normalizeForComparison(lexical)
        if protectionReason(forNormalizedPath: norm, originalPath: lexical, isResolvedFromSymlink: false) != nil {
            return true
        }
        let parent = parentDirectoryPath(of: lexical)
        if case .resolved(let resolvedPath, _, _) = resolveExistingAncestorIfNeeded(for: lexical, startingAt: parent) {
            let normResolved = normalizeForComparison(resolvedPath)
            if protectionReason(forNormalizedPath: normResolved, originalPath: resolvedPath, isResolvedFromSymlink: true) != nil {
                return true
            }
            if isCacheOrToolPath(norm), isInsideProtectedUserContentTree(normResolved) {
                return true
            }
        }
        return false
    }

    /// 检查 bundleID / 名称是否命中敏感安全、密码管理器或代理保护规则。
    func isProtectedBundleIdentifier(_ bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        if lower.isEmpty { return false }
        if Self.sensitiveBundleKeywords.contains(where: { Self.matchesSensitiveKeyword($0, in: lower) }) {
            return true
        }
        if Self.protectedSystemUIAndCloudTokens.contains(where: { lower.contains($0) }) {
            return true
        }
        return false
    }

    /// 检查指定 bundleID、应用名或路径是否对应正在运行的应用。
    /// 若正在运行，返回可读原因（例如 `"Google Chrome 正在运行"`）；未运行则返回 `nil`。
    func runningAppBlockReason(
        bundleID: String? = nil,
        appName: String? = nil,
        path: String? = nil
    ) -> String? {
        let runningIDs = runningBundleIDsProvider()
        let runningIDsLower = Set(runningIDs.map { $0.lowercased() })
        let runningNames = runningProcessNamesProvider()
        let runningNamesLower = Set(runningNames.map { $0.lowercased() })

        if let bundleID, !bundleID.isEmpty {
            let lowerID = bundleID.lowercased()
            if runningIDsLower.contains(lowerID) {
                let display = (appName?.isEmpty == false ? appName! : friendlyName(forBundleID: bundleID))
                return String(localized: "\(display) 正在运行")
            }
            // 同家族 helper / 常见主进程匹配
            if let family = Self.appFamily(forLowerID: lowerID),
               family.processNames.contains(where: { runningNamesLower.contains($0.lowercased()) })
                || runningNamesLower.contains(family.displayName.lowercased())
            {
                return String(localized: "\(family.displayName) 正在运行")
            }
        }

        if let appName, !appName.isEmpty {
            let lowerName = appName.lowercased()
            if runningNamesLower.contains(lowerName) {
                return String(localized: "\(appName) 正在运行")
            }
            // 反向检查运行中 bundleID 最后一段是否一致（如 "Xcode" vs "com.apple.dt.Xcode"）
            if runningIDs.contains(where: { $0.split(separator: ".").last?.lowercased() == lowerName }) {
                return String(localized: "\(appName) 正在运行")
            }
        }

        if let path, !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            let lastComponent = url.lastPathComponent
            let lowerPath = path.lowercased()

            // 如果是 .app 包，读取 Info.plist 获取真实 bundleID 与显示名
            if lastComponent.lowercased().hasSuffix(".app") {
                let info = readAppBundleInfo(at: url)
                let resolvedName = info.displayName ?? url.deletingPathExtension().lastPathComponent
                if let infoID = info.bundleID, runningIDsLower.contains(infoID.lowercased()) {
                    return String(localized: "\(resolvedName) 正在运行")
                }
                if runningNamesLower.contains(resolvedName.lowercased()) {
                    return String(localized: "\(resolvedName) 正在运行")
                }
            }

            // 如果是 *.savedState 或反向 DNS 缓存目录，剥离后缀匹配
            let strippedSavedState = lastComponent.lowercased().hasSuffix(".savedstate")
                ? String(lastComponent.dropLast(".savedstate".count))
                : lastComponent

            if strippedSavedState.contains("."), runningIDsLower.contains(strippedSavedState.lowercased()) {
                let display = friendlyName(forBundleID: strippedSavedState)
                return String(localized: "\(display) 正在运行")
            }

            // 匹配路径组件中是否出现受监测的浏览器/应用缓存归属
            for (token, family) in Self.pathToAppFamilyRules {
                if lowerPath.contains(token) {
                    if family.bundleIDs.contains(where: { runningIDsLower.contains($0.lowercased()) })
                        || family.processNames.contains(where: { runningNamesLower.contains($0.lowercased()) })
                    {
                        return String(localized: "\(family.displayName) 正在运行")
                    }
                }
            }
        }

        return nil
    }

    /// 获取目标与父目录的 `lstat` 身份快照（用于 TOCTOU 绑定）。
    func captureIdentity(for url: URL) -> PathIdentitySnapshot? {
        let lexical = normalizeLexicalPath(url.path)
        let parent = parentDirectoryPath(of: lexical)

        var parentStat = stat()
        guard lstat(parent, &parentStat) == 0 else { return nil }

        var targetStat = stat()
        guard lstat(lexical, &targetStat) == 0 else { return nil }

        return PathIdentitySnapshot(
            parentDevice: parentStat.st_dev,
            parentInode: parentStat.st_ino,
            targetDevice: targetStat.st_dev,
            targetInode: targetStat.st_ino,
            targetUID: targetStat.st_uid,
            isSymlink: (targetStat.st_mode & S_IFMT) == S_IFLNK
        )
    }

    /// 在真正调用 `trashItem` 前执行最终三重校验：路径四件套 + 运行中应用 + TOCTOU 身份与归属校验。
    func validateBeforeTrash(
        url: URL,
        expectedIdentity: PathIdentitySnapshot,
        allowsApplicationBundleTrash: Bool = false,
        bundleID: String? = nil,
        appName: String? = nil
    ) -> CleanupSafetyDecision {
        // 1. 路径四件套复检
        let pathDecision = validatePathForDeletion(
            url: url,
            allowsApplicationBundleTrash: allowsApplicationBundleTrash
        )
        guard pathDecision.isAllowed else { return pathDecision }

        // 2. 运行中应用复检
        if let reason = runningAppBlockReason(bundleID: bundleID, appName: appName, path: url.path) {
            return .denied(reason: reason)
        }

        // 3. TOCTOU 身份绑定复检
        guard let currentIdentity = captureIdentity(for: url) else {
            return .denied(reason: String(localized: "目标已不存在或无法读取状态"))
        }
        guard currentIdentity.parentDevice == expectedIdentity.parentDevice,
              currentIdentity.parentInode == expectedIdentity.parentInode,
              currentIdentity.targetDevice == expectedIdentity.targetDevice,
              currentIdentity.targetInode == expectedIdentity.targetInode
        else {
            return .denied(reason: String(localized: "文件位置或身份在扫描后发生变化，已拒绝操作"))
        }

        // 4. 归属权校验：用户目录要求 uid == expectedUID；.app 允许用户可写
        let isAppBundle = isApplicationBundleRoot(normalizedPath: normalizeForComparison(normalizeLexicalPath(url.path)))
        if isAppBundle && allowsApplicationBundleTrash {
            let isOwned = (currentIdentity.targetUID == expectedUID)
            let isWritable = FileManager.default.isWritableFile(atPath: url.path)
            guard isOwned || isWritable else {
                return .denied(reason: String(localized: "当前用户无权移走此应用"))
            }
        } else {
            guard currentIdentity.targetUID == expectedUID else {
                return .denied(reason: String(localized: "目标不属于当前用户，已拒绝操作"))
            }
        }

        return .allowed
    }

    // MARK: - 应用包校验

    func readAppBundleInfo(at url: URL) -> (bundleID: String?, displayName: String?) {
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            return (nil, nil)
        }
        let bundleID = dict["CFBundleIdentifier"] as? String
        let displayName = (dict["CFBundleDisplayName"] as? String)
            ?? (dict["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return (bundleID, displayName)
    }

    func isCurrentAppBundle(url: URL, bundleID: String?) -> Bool {
        if let bundleID, !bundleID.isEmpty {
            let lower = bundleID.lowercased()
            if lower == currentBundleID.lowercased() || lower == "dev.sunpeng.filemanage" {
                return true
            }
        }
        let candidateNorm = normalizeForComparison(normalizeLexicalPath(url.path))
        let selfNorm = normalizeForComparison(normalizeLexicalPath(currentAppBundleURL.path))
        if candidateNorm == selfNorm {
            return true
        }
        if let candidateReal = Self.realpathString(url.path),
           let selfReal = resolvedCurrentAppBundleURL?.path
        {
            if normalizeForComparison(candidateReal) == normalizeForComparison(selfReal) {
                return true
            }
        }
        return false
    }

    func isSystemCoreApplication(url: URL, bundleID: String?) -> Bool {
        let normPath = normalizeForComparison(normalizeLexicalPath(url.path))
        if hasPathPrefix(normPath, prefix: "/system/applications") {
            return true
        }
        guard let bundleID, !bundleID.isEmpty else { return false }
        let lower = bundleID.lowercased()
        // 允许用户从 App Store / 开发者官网自行安装的 Apple 应用
        if Self.appleUninstallableBundlePrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        if Self.systemCriticalBundleIDs.contains(lower) {
            return true
        }
        if Self.systemCriticalBundlePrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        return false
    }

    private func validateApplicationBundleDeletion(
        lexicalPath: String,
        resolvedNormalizedPath: String,
        allowsApplicationBundleTrash: Bool
    ) -> CleanupSafetyDecision {
        guard allowsApplicationBundleTrash else {
            return .denied(reason: String(localized: "应用包需明确确认后才能移入废纸篓"))
        }
        if hasPathPrefix(resolvedNormalizedPath, prefix: "/system/applications") {
            return .denied(reason: String(localized: "系统预装应用不可移入废纸篓"))
        }
        // 只允许 /Applications/<Name>.app 或 ~/Applications/<Name>.app（及 Setapp）顶层应用
        let normLexical = normalizeForComparison(lexicalPath)
        guard isAllowedApplicationLocation(normLexical) else {
            return .denied(reason: String(localized: "非标准应用目录中的应用包不可自动移除"))
        }

        let appURL = URL(fileURLWithPath: lexicalPath)
        let info = readAppBundleInfo(at: appURL)
        let appName = info.displayName ?? appURL.deletingPathExtension().lastPathComponent

        if isCurrentAppBundle(url: appURL, bundleID: info.bundleID) {
            return .denied(reason: String(localized: "不能移除当前正在运行的本应用"))
        }
        if isSystemCoreApplication(url: appURL, bundleID: info.bundleID) {
            return .denied(reason: String(localized: "\(appName) 是 macOS 核心系统应用，不可移除"))
        }
        if let bundleID = info.bundleID, isProtectedBundleIdentifier(bundleID) {
            return .denied(reason: String(localized: "\(appName) 属于受保护的安全或系统敏感应用"))
        }
        if Self.sensitiveBundleKeywords.contains(where: { Self.matchesSensitiveKeyword($0, in: appName.lowercased()) }) {
            return .denied(reason: String(localized: "\(appName) 属于受保护的安全或敏感应用"))
        }
        if let reason = runningAppBlockReason(bundleID: info.bundleID, appName: appName, path: lexicalPath) {
            return .denied(reason: reason)
        }
        return .allowed
    }

    // MARK: - 核心保护规则判定

    private func protectionReason(
        forNormalizedPath normPath: String,
        originalPath: String,
        isResolvedFromSymlink: Bool
    ) -> String? {
        // A. 精确匹配的致命系统根目录
        if Self.exactCriticalSystemPaths.contains(normPath) {
            return String(localized: "受保护的系统关键目录")
        }

        // B. 不可删除整棵树的系统目录（含子项）
        for prefix in Self.prefixCriticalSystemPaths {
            if hasPathPrefix(normPath, prefix: prefix) {
                return String(localized: "受保护的系统核心路径")
            }
        }

        // C. 用户主目录及一级标准目录本身
        for homeRoot in homeNormalizedRoots() {
            if normPath == homeRoot {
                return String(localized: "用户主目录不可删除")
            }
            for relativeExact in Self.protectedHomeExactRelativePaths {
                let target = joinNormalized(homeRoot, relativeExact)
                if normPath == target {
                    return String(localized: "受保护的用户标准目录本身")
                }
            }

            // D. 硬安全白名单（目录本身及全部子项不可绕过）
            for relativeTree in Self.protectedHomeTreeRelativePaths {
                let target = joinNormalized(homeRoot, relativeTree)
                if hasPathPrefix(normPath, prefix: target) {
                    return String(localized: "硬保护的安全或私密数据路径")
                }
            }

            // E. ~/Library/Mail 特殊规则：根目录及普通子项受保护，仅放行 Mail Downloads 子项
            let mailRoot = joinNormalized(homeRoot, "library/mail")
            let mailDownloads = joinNormalized(homeRoot, "library/mail downloads")
            let mailContainerDownloads = joinNormalized(
                homeRoot,
                "library/containers/com.apple.mail/data/library/mail downloads"
            )
            if hasPathPrefix(normPath, prefix: mailRoot) {
                return String(localized: "邮件主数据库受保护")
            }
            if normPath == mailDownloads || normPath == mailContainerDownloads {
                return String(localized: "邮件附件目录本身受保护")
            }
            // 注意：Mail Downloads 内部子项允许继续走后续检查
        }

        // F. 全局敏感路径碎片匹配（浏览器登录/扩展状态、AI/开发保护目录、密码管理器、安全软件）
        if isAllowedMailDownloadsChild(normPath) {
            return nil
        }

        // 若路径是软链解析后的结果且落在受保护的用户数据根目录内部
        if isResolvedFromSymlink {
            for homeRoot in homeNormalizedRoots() {
                let keychains = joinNormalized(homeRoot, "library/keychains")
                if hasPathPrefix(normPath, prefix: keychains) {
                    return String(localized: "钥匙串数据受保护")
                }
            }
        }

        for fragment in Self.hardProtectedPathFragments {
            if normPath.contains(fragment) {
                // 避免 `Mail Downloads` 被误伤
                return String(localized: "命中硬安全白名单保护规则")
            }
        }

        // G. 检查路径末段或目录组件中的敏感 bundle / 名称（如 1password、bitwarden、littlesnitch、eset 边界匹配等）
        let components = normPath.split(separator: "/").map(String.init)
        for keyword in Self.sensitiveBundleKeywords {
            if components.contains(where: { Self.matchesSensitiveKeyword(keyword, in: $0) }) {
                return String(localized: "受保护的凭据或安全应用数据")
            }
        }

        // H. 精确保护 Browser 敏感子项（允许父级存在，但子项绝不放行）
        if isProtectedBrowserStatePath(normPath, components: components) {
            return String(localized: "受保护的浏览器登录、扩展或离线状态数据")
        }

        return nil
    }

    private func isProtectedBrowserStatePath(_ normPath: String, components: [String]) -> Bool {
        if normPath.contains("service worker/scriptcache") || normPath.contains("service worker/database") {
            return true
        }
        let exactComponentNames: Set<String> = [
            "extension settings",
            "local extension settings",
            "sync extension settings",
            "extension state",
            "cookies",
            "login data",
            "indexeddb",
        ]
        // 在 Library/Application Support、Library/Caches 或包含浏览器关键字的路径内精确匹配敏感目录/文件组件
        let isBrowserOrAppDataTree = normPath.contains("/library/application support/")
            || normPath.contains("/library/caches/")
            || normPath.contains("/library/safari/")
            || normPath.contains("/chrome/")
            || normPath.contains("/firefox/")
            || normPath.contains("/edge/")
            || normPath.contains("/brave/")
            || normPath.contains("/arc/")
            || normPath.contains("/vivaldi/")
            || normPath.contains("/opera/")
        if isBrowserOrAppDataTree && components.contains(where: { exactComponentNames.contains($0) }) {
            return true
        }
        return false
    }

    private func isAllowedMailDownloadsChild(_ normPath: String) -> Bool {
        for homeRoot in homeNormalizedRoots() {
            let roots = [
                joinNormalized(homeRoot, "library/mail downloads"),
                joinNormalized(homeRoot, "library/containers/com.apple.mail/data/library/mail downloads"),
            ]
            if roots.contains(where: { hasStrictPathPrefix(normPath, prefix: $0) }) {
                return true
            }
        }
        return false
    }

    private func isCacheOrToolPath(_ normPath: String) -> Bool {
        for homeRoot in homeNormalizedRoots() {
            let cacheRoots = [
                joinNormalized(homeRoot, "library/caches"),
                joinNormalized(homeRoot, "library/logs"),
                joinNormalized(homeRoot, "library/application support"),
                joinNormalized(homeRoot, "library/saved application state"),
                joinNormalized(homeRoot, ".cache"),
                joinNormalized(homeRoot, ".npm"),
                joinNormalized(homeRoot, ".cargo"),
                joinNormalized(homeRoot, ".rustup"),
                joinNormalized(homeRoot, ".gradle"),
                joinNormalized(homeRoot, ".android"),
            ]
            if cacheRoots.contains(where: { hasPathPrefix(normPath, prefix: $0) }) {
                return true
            }
        }
        return false
    }

    private func isInsideProtectedUserContentTree(_ normPath: String) -> Bool {
        for homeRoot in homeNormalizedRoots() {
            let userContentTrees = [
                joinNormalized(homeRoot, "documents"),
                joinNormalized(homeRoot, "desktop"),
                joinNormalized(homeRoot, "downloads"),
                joinNormalized(homeRoot, "pictures"),
                joinNormalized(homeRoot, "movies"),
                joinNormalized(homeRoot, "music"),
                joinNormalized(homeRoot, "library/preferences"),
                joinNormalized(homeRoot, "library/keychains"),
                joinNormalized(homeRoot, "library/mobile documents"),
                joinNormalized(homeRoot, "library/cloudstorage"),
                joinNormalized(homeRoot, "library/calendars"),
                joinNormalized(homeRoot, "library/contacts"),
                joinNormalized(homeRoot, "library/mail"),
            ]
            if userContentTrees.contains(where: { hasPathPrefix(normPath, prefix: $0) }) {
                return true
            }
        }
        return false
    }

    private func homeNormalizedRoots() -> [String] {
        var roots = [normalizeForComparison(normalizeLexicalPath(homeDirectory.path))]
        if let resolved = resolvedHomeDirectory?.path {
            let normResolved = normalizeForComparison(normalizeLexicalPath(resolved))
            if !roots.contains(normResolved) {
                roots.append(normResolved)
            }
        }
        return roots
    }

    private func applicationRootNormalizedPaths() -> [String] {
        var roots = ["/applications"]
        for homeRoot in homeNormalizedRoots() {
            roots.append(joinNormalized(homeRoot, "applications"))
        }
        return roots
    }

    private func isApplicationBundleRoot(normalizedPath: String) -> Bool {
        normalizedPath.hasSuffix(".app")
    }

    private func isAllowedApplicationLocation(_ normalizedPath: String) -> Bool {
        let parent = parentDirectoryPath(of: normalizedPath)
        if parent == "/applications" || parent == "/applications/setapp" {
            return true
        }
        for homeRoot in homeNormalizedRoots() {
            if parent == joinNormalized(homeRoot, "applications") {
                return true
            }
        }
        return false
    }

    // MARK: - 路径与符号链接工具

    private func containsControlCharacters(_ path: String) -> Bool {
        for scalar in path.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return true
            }
        }
        return false
    }

    private func containsParentTraversalComponent(_ path: String) -> Bool {
        path.split(separator: "/").contains("..")
    }

    private func containsDotOrParentTraversalComponent(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    private func normalizeLexicalPath(_ path: String) -> String {
        let isAbsolute = path.hasPrefix("/")
        let filtered = path.split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." }
            .map(String.init)
        if filtered.isEmpty {
            return isAbsolute ? "/" : ""
        }
        return (isAbsolute ? "/" : "") + filtered.joined(separator: "/")
    }

    private static func matchesSensitiveKeyword(_ keyword: String, in token: String) -> Bool {
        if keyword == "eset" {
            return token == "eset"
                || token.hasPrefix("eset.")
                || token.hasPrefix("eset-")
                || token.contains("com.eset.")
        }
        return token.contains(keyword)
    }

    /// 同时采集 GUI 应用（NSWorkspace）与当前运行中的无界面 CLI 进程名（Darwin `proc_listallpids` + `proc_name` / `proc_pidpath`）。
    private static func collectRunningProcessNames() -> Set<String> {
        var names: Set<String> = []
        for app in NSWorkspace.shared.runningApplications {
            if let name = app.localizedName, !name.isEmpty {
                names.insert(name)
            }
            if let bundleName = app.bundleURL?.deletingPathExtension().lastPathComponent,
               !bundleName.isEmpty
            {
                names.insert(bundleName)
            }
            if let execName = app.executableURL?.lastPathComponent, !execName.isEmpty {
                names.insert(execName)
            }
        }

        let estimatedCount = proc_listallpids(nil, 0)
        if estimatedCount > 0 {
            let capacity = Int(estimatedCount) + 64
            var pids = [pid_t](repeating: 0, count: capacity)
            let bytesUsed = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride))
            if bytesUsed > 0 {
                let actualCount = Int(bytesUsed) / MemoryLayout<pid_t>.stride
                var nameBuffer = [CChar](repeating: 0, count: 256)
                var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                for index in 0..<actualCount {
                    let pid = pids[index]
                    guard pid > 0 else { continue }
                    if proc_name(pid, &nameBuffer, UInt32(nameBuffer.count)) > 0 {
                        let procName = String(cString: nameBuffer)
                        if !procName.isEmpty {
                            names.insert(procName)
                        }
                    }
                    if proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 {
                        let execPath = String(cString: pathBuffer)
                        let execBase = (execPath as NSString).lastPathComponent
                        if !execBase.isEmpty {
                            names.insert(execBase)
                        }
                    }
                }
            }
        }
        return names
    }

    private func normalizeForComparison(_ path: String) -> String {
        normalizeLexicalPath(path).lowercased()
    }

    private func parentDirectoryPath(of lexicalPath: String) -> String {
        let parent = (lexicalPath as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : normalizeLexicalPath(parent)
    }

    private func hasPathPrefix(_ path: String, prefix: String) -> Bool {
        path == prefix || path.hasPrefix(prefix == "/" ? "/" : prefix + "/")
    }

    private func hasStrictPathPrefix(_ path: String, prefix: String) -> Bool {
        path.hasPrefix(prefix == "/" ? "/" : prefix + "/")
    }

    private func joinNormalized(_ base: String, _ relative: String) -> String {
        if base == "/" { return "/\(relative)" }
        return "\(base)/\(relative)"
    }

    private func hasSymlinkAncestor(_ parentPath: String) -> Bool {
        var probe = normalizeLexicalPath(parentPath)
        while probe.count > 1 {
            var st = stat()
            if lstat(probe, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                return true
            }
            let next = parentDirectoryPath(of: probe)
            if next == probe { break }
            probe = next
        }
        return false
    }

    private enum AncestorResolution {
        case noSymlink
        case resolved(fullPath: String, normAncestor: String, normResolvedAncestor: String)
        case resolutionFailed
    }

    private func resolveExistingAncestorIfNeeded(for lexicalPath: String, startingAt parentPath: String) -> AncestorResolution {
        var existingAncestor = normalizeLexicalPath(parentPath)
        var tailComponents: [String] = [(lexicalPath as NSString).lastPathComponent]

        while existingAncestor.count > 1 {
            var st = stat()
            if lstat(existingAncestor, &st) == 0 {
                break
            }
            tailComponents.insert((existingAncestor as NSString).lastPathComponent, at: 0)
            let next = parentDirectoryPath(of: existingAncestor)
            if next == existingAncestor { break }
            existingAncestor = next
        }

        guard hasSymlinkAncestor(existingAncestor) else {
            return .noSymlink
        }
        guard let resolvedAncestor = Self.realpathString(existingAncestor) else {
            return .resolutionFailed
        }

        var fullResolved = normalizeLexicalPath(resolvedAncestor)
        for comp in tailComponents where !comp.isEmpty {
            fullResolved = fullResolved == "/" ? "/\(comp)" : "\(fullResolved)/\(comp)"
        }
        return .resolved(
            fullPath: normalizeLexicalPath(fullResolved),
            normAncestor: normalizeForComparison(existingAncestor),
            normResolvedAncestor: normalizeForComparison(resolvedAncestor)
        )
    }

    private func resolveForComparisonIfNeeded(_ lexicalPath: String) -> String {
        let parent = parentDirectoryPath(of: lexicalPath)
        if case .resolved(let resolvedPath, _, _) = resolveExistingAncestorIfNeeded(for: lexicalPath, startingAt: parent) {
            return normalizeForComparison(resolvedPath)
        }
        return normalizeForComparison(lexicalPath)
    }

    private func readSymlinkTarget(at path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlink(path, &buffer, Int(PATH_MAX))
        guard length > 0 else { return nil }
        buffer[length] = 0
        return String(cString: buffer)
    }

    static func realpathURL(_ url: URL) -> URL? {
        guard let resolved = realpathString(url.path) else { return nil }
        return URL(fileURLWithPath: resolved)
    }

    static func realpathString(_ path: String) -> String? {
        guard let cPath = realpath(path, nil) else { return nil }
        defer { free(cPath) }
        return String(cString: cPath)
    }

    private func friendlyName(forBundleID bundleID: String) -> String {
        if let known = Self.bundleDisplayName(forLowerID: bundleID.lowercased()) {
            return known
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    private static func appFamily(forLowerID lowerID: String) -> AppFamily? {
        for (_, family) in pathToAppFamilyRules {
            if family.bundleIDs.contains(where: { $0.lowercased() == lowerID }) {
                return family
            }
        }
        return nil
    }

    private static func bundleDisplayName(forLowerID lowerID: String) -> String? {
        appFamily(forLowerID: lowerID)?.displayName
    }

    // MARK: - 静态保护清单（源自 Mole base.sh / app_protection.sh）

    private static let exactCriticalSystemPaths: Set<String> = [
        "/",
        "/bin",
        "/sbin",
        "/usr",
        "/system",
        "/library",
        "/library/apple",
        "/library/extensions",
        "/library/keychains",
        "/volumes",
        "/etc",
        "/private",
        "/private/etc",
        "/var",
        "/private/var",
        "/opt",
        "/opt/homebrew",
        "/users",
        "/applications",
        "/system/applications",
    ]

    private static let prefixCriticalSystemPaths: [String] = [
        "/bin",
        "/sbin",
        "/usr",
        "/system",
        "/library/apple",
        "/library/extensions",
        "/library/keychains",
        "/etc",
        "/private/etc",
        "/opt/homebrew",
        "/var/db",
        "/var/root",
        "/private/var/db",
        "/private/var/root",
    ]

    private static let protectedHomeExactRelativePaths: [String] = [
        "desktop",
        "documents",
        "downloads",
        "pictures",
        "movies",
        "music",
        "applications",
        "library",
        "library/caches",
        "library/logs",
        "library/application support",
        "library/preferences",
        "library/containers",
        "library/group containers",
        "library/saved application state",
        ".trash",
        ".cache",
        ".config",
        ".local",
    ]

    private static let protectedHomeTreeRelativePaths: [String] = [
        // 凭据私密
        ".ssh",
        ".gnupg",
        ".aws",
        "library/keychains",
        "library/accounts",
        // 云盘与核心个人数据库
        "library/mobile documents",
        "library/cloudstorage",
        "library/calendars",
        "library/contacts",
        // AI / 开发工具重要状态
        ".claude",
        ".codex",
        ".gemini",
        ".grok",
        ".yarn/berry/cache",
        ".npm/_npx",
        ".gradle/caches",
        ".ollama/models",
    ]

    private static let hardProtectedPathFragments: [String] = [
        // 系统 UI 与云同步关键组件
        "com.apple.fontregistry",
        "com.apple.spotlight",
        "/spotlight",
        "cloudkit",
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.systempreferences",
        "com.apple.controlcenter",
        // 开发工具受保护子目录（无论在 ~ 还是自定义目录）
        "pypoetry/virtualenvs",
        "pnpm/dlx",
        "pdm/packages",
        "pdm/plugins",
        "ms-playwright",
        "/cypress",
        "/jetbrains",
        ".yarn/berry/cache",
        ".npm/_npx",
        ".gradle/caches",
        ".ollama/models",
    ]

    private static let sensitiveBundleKeywords: [String] = [
        "1password",
        "onepassword",
        "agilebits",
        "bitwarden",
        "keepass",
        "keychain",
        "lastpass",
        "dashlane",
        "enpass",
        "crowdstrike",
        "sentinelone",
        "jamf",
        "eset",
        "littlesnitch",
        "nssurge",
        "surge-mac",
    ]

    private static let protectedSystemUIAndCloudTokens: [String] = [
        "com.apple.fontregistry",
        "com.apple.spotlight",
        "cloudkit",
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.systempreferences",
        "com.apple.controlcenter",
    ]

    private static let systemCriticalBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.safari",
        "com.apple.mail",
        "com.apple.systempreferences",
        "com.apple.systemsettings",
        "com.apple.spotlight",
        "com.apple.notificationcenterui",
        "com.apple.loginwindow",
        "com.apple.preview",
        "com.apple.textedit",
        "com.apple.notes",
        "com.apple.reminders",
        "com.apple.ical",
        "com.apple.addressbook",
        "com.apple.photos",
        "com.apple.appstore",
        "com.apple.calculator",
        "com.apple.dictionary",
        "com.apple.screensharing",
        "com.apple.activitymonitor",
        "com.apple.console",
        "com.apple.diskutility",
        "com.apple.keychainaccess",
        "com.apple.terminal",
        "com.apple.passwords",
        "com.apple.messages",
        "com.apple.mobilesms",
        "com.apple.facetime",
    ]

    private static let systemCriticalBundlePrefixes: [String] = [
        "com.apple.settings",
        "com.apple.controlcenter",
        "com.apple.systempreferences",
        "com.apple.coreservices",
        "com.apple.security",
        "com.apple.keychain",
        "com.apple.icloud",
        "com.apple.cloudd",
        "com.apple.inputmethod.",
        "com.apple.textinput",
    ]

    private static let appleUninstallableBundlePrefixes: [String] = [
        "com.apple.dt.",
        "com.apple.finalcut",
        "com.apple.motion",
        "com.apple.compressor",
        "com.apple.logic",
        "com.apple.garageband",
        "com.apple.imovie",
        "com.apple.iwork.",
        "com.apple.mainstage",
        "com.apple.playgrounds",
    ]

    private struct AppFamily {
        let displayName: String
        let bundleIDs: [String]
        let processNames: [String]
    }

    private static let pathToAppFamilyRules: [(token: String, family: AppFamily)] = [
        ("com.google.chrome", AppFamily(displayName: "Google Chrome", bundleIDs: ["com.google.Chrome", "com.google.Chrome.canary"], processNames: ["Google Chrome", "Google Chrome Canary"])),
        ("application support/google/chrome", AppFamily(displayName: "Google Chrome", bundleIDs: ["com.google.Chrome"], processNames: ["Google Chrome"])),
        ("library/caches/google/chrome", AppFamily(displayName: "Google Chrome", bundleIDs: ["com.google.Chrome"], processNames: ["Google Chrome"])),
        ("com.microsoft.edgemac", AppFamily(displayName: "Microsoft Edge", bundleIDs: ["com.microsoft.edgemac"], processNames: ["Microsoft Edge"])),
        ("application support/microsoft edge", AppFamily(displayName: "Microsoft Edge", bundleIDs: ["com.microsoft.edgemac"], processNames: ["Microsoft Edge"])),
        ("library/caches/microsoft edge", AppFamily(displayName: "Microsoft Edge", bundleIDs: ["com.microsoft.edgemac"], processNames: ["Microsoft Edge"])),
        ("company.thebrowser.browser", AppFamily(displayName: "Arc", bundleIDs: ["company.thebrowser.Browser"], processNames: ["Arc"])),
        ("application support/arc", AppFamily(displayName: "Arc", bundleIDs: ["company.thebrowser.Browser"], processNames: ["Arc"])),
        ("library/caches/arc", AppFamily(displayName: "Arc", bundleIDs: ["company.thebrowser.Browser"], processNames: ["Arc"])),
        ("com.brave.browser", AppFamily(displayName: "Brave", bundleIDs: ["com.brave.Browser"], processNames: ["Brave Browser", "Brave"])),
        ("application support/bravesoftware", AppFamily(displayName: "Brave", bundleIDs: ["com.brave.Browser"], processNames: ["Brave Browser", "Brave"])),
        ("library/caches/bravesoftware", AppFamily(displayName: "Brave", bundleIDs: ["com.brave.Browser"], processNames: ["Brave Browser", "Brave"])),
        ("com.vivaldi.vivaldi", AppFamily(displayName: "Vivaldi", bundleIDs: ["com.vivaldi.Vivaldi"], processNames: ["Vivaldi"])),
        ("application support/vivaldi", AppFamily(displayName: "Vivaldi", bundleIDs: ["com.vivaldi.Vivaldi"], processNames: ["Vivaldi"])),
        ("library/caches/vivaldi", AppFamily(displayName: "Vivaldi", bundleIDs: ["com.vivaldi.Vivaldi"], processNames: ["Vivaldi"])),
        ("com.operasoftware.opera", AppFamily(displayName: "Opera", bundleIDs: ["com.operasoftware.Opera"], processNames: ["Opera"])),
        ("org.mozilla.firefox", AppFamily(displayName: "Firefox", bundleIDs: ["org.mozilla.firefox"], processNames: ["Firefox"])),
        ("library/caches/firefox", AppFamily(displayName: "Firefox", bundleIDs: ["org.mozilla.firefox"], processNames: ["Firefox"])),
        ("com.apple.safari", AppFamily(displayName: "Safari", bundleIDs: ["com.apple.Safari"], processNames: ["Safari"])),
        ("com.apple.mail", AppFamily(displayName: String(localized: "邮件"), bundleIDs: ["com.apple.mail"], processNames: ["Mail"])),
        ("mail downloads", AppFamily(displayName: String(localized: "邮件"), bundleIDs: ["com.apple.mail"], processNames: ["Mail"])),
        ("com.apple.dt.xcode", AppFamily(displayName: "Xcode", bundleIDs: ["com.apple.dt.Xcode"], processNames: ["Xcode", "xcodebuild"])),
        ("developer/xcode/deriveddata", AppFamily(displayName: "Xcode", bundleIDs: ["com.apple.dt.Xcode"], processNames: ["Xcode", "xcodebuild"])),
        ("coresimulator/caches", AppFamily(displayName: "Simulator", bundleIDs: ["com.apple.iphonesimulator"], processNames: ["Simulator", "Xcode"])),
        ("library/developer/coresimulator/devices", AppFamily(displayName: "Simulator", bundleIDs: ["com.apple.iphonesimulator"], processNames: ["Simulator", "Xcode", "xcodebuild"])),
        ("library/containers/com.docker.docker", AppFamily(displayName: "Docker Desktop", bundleIDs: ["com.docker.docker"], processNames: ["Docker Desktop", "Docker", "docker", "com.docker.backend"])),
        (".cargo/registry/cache", AppFamily(displayName: "Cargo", bundleIDs: [], processNames: ["cargo", "rustc"])),
        (".rustup/downloads", AppFamily(displayName: "Rustup", bundleIDs: [], processNames: ["cargo", "rustc", "rustup"])),
    ]
}
