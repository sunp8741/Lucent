import Darwin
import Foundation

/// 磁盘空间分析器：并发读取主卷容量、废纸篓体积与彩色存储条分段分布，全程带超时保护。
struct DiskStorageAnalyzer: Sendable {
    let homeDirectory: URL
    let rootVolumeURL: URL
    let applicationDirectories: [URL]
    let fullDiskAccessChecker: @Sendable () -> Bool

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        rootVolumeURL: URL = URL(fileURLWithPath: "/"),
        applicationDirectories: [URL]? = nil,
        fullDiskAccessChecker: @escaping @Sendable () -> Bool = { FullDiskAccess.isGranted }
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.rootVolumeURL = rootVolumeURL
        self.applicationDirectories = applicationDirectories ?? [
            URL(fileURLWithPath: "/Applications"),
            homeDirectory.standardizedFileURL.appendingPathComponent("Applications"),
        ]
        self.fullDiskAccessChecker = fullDiskAccessChecker
    }

    func analyze() async -> DiskStorageOverview {
        let capacity = readVolumeCapacity(at: rootVolumeURL)
        let hasFDA = fullDiskAccessChecker()

        let trashURL = homeDirectory.appendingPathComponent(".Trash")
        let homeURL = homeDirectory
        let appDirs = applicationDirectories

        async let trashResult = Self.runCancellable {
            Self.measureTrashSize(at: trashURL, timeout: 2.0)
        }

        async let appsResult = Self.runCancellable {
            Self.measureDirectories(appDirs, timeout: 2.5, skipCloudAndLibrary: false)
        }

        async let userFilesResult = Self.runCancellable {
            Self.measureUserFiles(in: homeURL, timeout: 3.0)
        }

        async let systemBytesResult = Self.runCancellable {
            Self.estimateSystemVolumeBytes(totalBytes: capacity.totalBytes, usedBytes: capacity.usedBytes)
        }

        let trash = await trashResult
        let apps = await appsResult
        let userFiles = await userFilesResult
        let systemEstimate = await systemBytesResult

        let segments = Self.buildSegments(
            totalBytes: capacity.totalBytes,
            usedBytes: capacity.usedBytes,
            availableBytes: capacity.availableBytes,
            userFiles: userFiles,
            apps: apps,
            macOSSystem: systemEstimate,
            trash: trash
        )

        return DiskStorageOverview(
            volumeName: capacity.volumeName,
            totalBytes: capacity.totalBytes,
            availableBytes: capacity.availableBytes,
            usedBytes: capacity.usedBytes,
            purgeableBytes: capacity.purgeableBytes,
            trashBytes: trash.bytes,
            trashIsApproximate: trash.isApproximate,
            hasFullDiskAccess: hasFDA,
            segments: segments
        )
    }

    /// 仅快速刷新废纸篓与主卷容量，用于清理/撤销后的即时反馈。
    func refreshQuick(basedOn previous: DiskStorageOverview) async -> DiskStorageOverview {
        let capacity = readVolumeCapacity(at: rootVolumeURL)
        let trashURL = homeDirectory.appendingPathComponent(".Trash")
        let trash = await Self.runCancellable {
            Self.measureTrashSize(at: trashURL, timeout: 2.0)
        }

        let prevUser = previous.segments.first(where: { $0.kind == .userFiles })
        let prevApps = previous.segments.first(where: { $0.kind == .apps })
        let prevSys = previous.segments.first(where: { $0.kind == .macOSSystem })

        let userMeasurement = SizeMeasurement(
            bytes: prevUser?.bytes ?? 0,
            isApproximate: prevUser?.isApproximate ?? false
        )
        let appsMeasurement = SizeMeasurement(
            bytes: prevApps?.bytes ?? 0,
            isApproximate: prevApps?.isApproximate ?? false
        )
        let sysMeasurement = SizeMeasurement(
            bytes: prevSys?.bytes ?? Self.estimateSystemVolumeBytes(totalBytes: capacity.totalBytes, usedBytes: capacity.usedBytes).bytes,
            isApproximate: prevSys?.isApproximate ?? true
        )

        let segments = Self.buildSegments(
            totalBytes: capacity.totalBytes,
            usedBytes: capacity.usedBytes,
            availableBytes: capacity.availableBytes,
            userFiles: userMeasurement,
            apps: appsMeasurement,
            macOSSystem: sysMeasurement,
            trash: trash
        )

        return DiskStorageOverview(
            volumeName: capacity.volumeName,
            totalBytes: capacity.totalBytes,
            availableBytes: capacity.availableBytes,
            usedBytes: capacity.usedBytes,
            purgeableBytes: capacity.purgeableBytes,
            trashBytes: trash.bytes,
            trashIsApproximate: trash.isApproximate,
            hasFullDiskAccess: fullDiskAccessChecker(),
            segments: segments
        )
    }

    private static func runCancellable<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let task = Task.detached(priority: .utility) {
            work()
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - 卷容量

    private struct VolumeCapacity {
        let volumeName: String
        let totalBytes: Int64
        let availableBytes: Int64
        let usedBytes: Int64
        let purgeableBytes: Int64
    }

    private func readVolumeCapacity(at url: URL) -> VolumeCapacity {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return VolumeCapacity(
                volumeName: "Macintosh HD",
                totalBytes: 0,
                availableBytes: 0,
                usedBytes: 0,
                purgeableBytes: 0
            )
        }

        let name = values.volumeName ?? "Macintosh HD"
        let total = Int64(values.volumeTotalCapacity ?? 0)
        let availableRaw = Int64(values.volumeAvailableCapacity ?? 0)
        let availableForImportant = values.volumeAvailableCapacityForImportantUsage ?? availableRaw
        let clampedAvailable = min(total, max(0, availableForImportant))
        let purgeable = max(0, clampedAvailable - max(0, availableRaw))
        let used = max(0, total - clampedAvailable)

        return VolumeCapacity(
            volumeName: name,
            totalBytes: max(0, total),
            availableBytes: clampedAvailable,
            usedBytes: used,
            purgeableBytes: purgeable
        )
    }

    // MARK: - 分段对齐计算

    struct SizeMeasurement: Equatable, Sendable {
        let bytes: Int64
        let isApproximate: Bool
    }

    /// 构造非负且严格满足 `sum(segments.bytes) == totalBytes` 的存储分段数组。
    static func buildSegments(
        totalBytes: Int64,
        usedBytes: Int64,
        availableBytes: Int64,
        userFiles: SizeMeasurement,
        apps: SizeMeasurement,
        macOSSystem: SizeMeasurement,
        trash: SizeMeasurement
    ) -> [StorageSegment] {
        guard totalBytes > 0 else { return [] }

        let safeAvailable = min(totalBytes, max(0, availableBytes))
        let safeUsed = max(0, totalBytes - safeAvailable)

        var remaining = safeUsed
        let clampedTrash = min(remaining, max(0, trash.bytes))
        remaining -= clampedTrash

        let clampedApps = min(remaining, max(0, apps.bytes))
        remaining -= clampedApps

        let clampedUser = min(remaining, max(0, userFiles.bytes))
        remaining -= clampedUser

        let clampedSystem = min(remaining, max(0, macOSSystem.bytes))
        remaining -= clampedSystem

        let snapshotsAndSystemData = max(0, remaining)

        return [
            StorageSegment(kind: .userFiles, bytes: clampedUser, isApproximate: userFiles.isApproximate),
            StorageSegment(kind: .apps, bytes: clampedApps, isApproximate: apps.isApproximate),
            StorageSegment(kind: .macOSSystem, bytes: clampedSystem, isApproximate: macOSSystem.isApproximate),
            StorageSegment(
                kind: .snapshotsAndSystemData,
                bytes: snapshotsAndSystemData,
                isApproximate: userFiles.isApproximate || apps.isApproximate || macOSSystem.isApproximate || trash.isApproximate
            ),
            StorageSegment(kind: .trash, bytes: clampedTrash, isApproximate: trash.isApproximate),
            StorageSegment(kind: .available, bytes: safeAvailable, isApproximate: false),
        ]
    }

    // MARK: - 目录快速物理块测量（硬链接去重 + 不跟随符号链接 + 同设备 + 超时）

    struct FileIdentityKey: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    static func measureTrashSize(at trashURL: URL, timeout: TimeInterval) -> SizeMeasurement {
        measureDirectories([trashURL], timeout: timeout, skipCloudAndLibrary: false)
    }

    static func measureUserFiles(in homeURL: URL, timeout: TimeInterval) -> SizeMeasurement {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: homeURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return SizeMeasurement(bytes: 0, isApproximate: true)
        }

        let excludedNames: Set<String> = [
            "Library",
            "Applications",
            "Public",
        ]
        var targetDirs: [URL] = []
        for child in children {
            let name = child.lastPathComponent
            if excludedNames.contains(name) { continue }
            if let values = try? child.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true
            {
                continue
            }
            targetDirs.append(child)
        }
        return measureDirectories(targetDirs, timeout: timeout, skipCloudAndLibrary: true)
    }

    static func measureDirectories(
        _ roots: [URL],
        timeout: TimeInterval,
        skipCloudAndLibrary: Bool
    ) -> SizeMeasurement {
        let deadline = Date().addingTimeInterval(timeout)
        var total: Int64 = 0
        var isApproximate = false
        var seenInodes = Set<FileIdentityKey>()
        let fm = FileManager.default

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey,
        ]

        for root in roots {
            if Date() >= deadline || Task.isCancelled {
                isApproximate = true
                break
            }

            var rootStat = stat()
            guard lstat(root.path, &rootStat) == 0 else {
                // 目录不存在不视为近似；权限拒绝才标记近似
                if errno == EACCES || errno == EPERM {
                    isApproximate = true
                }
                continue
            }

            if (rootStat.st_mode & S_IFMT) == S_IFLNK {
                continue
            }

            // 顶层本身就是普通文件
            if (rootStat.st_mode & S_IFMT) == S_IFREG {
                let key = FileIdentityKey(device: rootStat.st_dev, inode: rootStat.st_ino)
                if seenInodes.insert(key).inserted {
                    total += allocatedSize(of: root, fallbackStat: rootStat)
                }
                continue
            }

            guard (rootStat.st_mode & S_IFMT) == S_IFDIR else { continue }
            let rootDevice = rootStat.st_dev

            // 显式尝试读取顶层列表，探测 TCC EPERM
            if (try? fm.contentsOfDirectory(atPath: root.path)) == nil {
                isApproximate = true
                continue
            }

            var hadError = false
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: Array(keys),
                options: [],
                errorHandler: { _, _ in
                    hadError = true
                    return true
                }
            ) else {
                isApproximate = true
                continue
            }

            for case let fileURL as URL in enumerator {
                if Date() >= deadline || Task.isCancelled {
                    isApproximate = true
                    break
                }

                let path = fileURL.path
                if skipCloudAndLibrary && isCloudPlaceholderPath(path) {
                    enumerator.skipDescendants()
                    continue
                }

                var st = stat()
                guard lstat(path, &st) == 0 else {
                    hadError = true
                    continue
                }

                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFLNK {
                    enumerator.skipDescendants()
                    continue
                }

                if st.st_dev != rootDevice {
                    if fileType == S_IFDIR {
                        enumerator.skipDescendants()
                    }
                    continue
                }

                if fileType == S_IFREG {
                    let key = FileIdentityKey(device: st.st_dev, inode: st.st_ino)
                    if seenInodes.insert(key).inserted {
                        if let values = try? fileURL.resourceValues(forKeys: keys) {
                            let bytes = values.totalFileAllocatedSize
                                ?? values.fileAllocatedSize
                                ?? values.fileSize
                            total += max(0, Int64(bytes ?? 0))
                        } else {
                            total += max(0, Int64(st.st_blocks) * 512)
                        }
                    }
                }
            }

            if hadError {
                isApproximate = true
            }
        }

        return SizeMeasurement(bytes: total, isApproximate: isApproximate)
    }

    private static func allocatedSize(of url: URL, fallbackStat: stat) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        if let values = try? url.resourceValues(forKeys: keys) {
            if let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize {
                return max(0, Int64(bytes))
            }
        }
        return max(0, Int64(fallbackStat.st_blocks) * 512)
    }

    private static func isCloudPlaceholderPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.contains("/library/mobile documents") || lower.contains("/library/cloudstorage")
    }

    // MARK: - macOS 系统卷快速估算（避免慢遍历 /System）

    /// 快速估算 macOS 系统占用，不触发 /System 递归遍历。
    /// APFS 共享容器下 `/` 与 `/System/Volumes/Data` 共享空闲块，因此使用合理安全上界并标记 `isApproximate = true`。
    static func estimateSystemVolumeBytes(totalBytes: Int64, usedBytes: Int64) -> SizeMeasurement {
        guard totalBytes > 0, usedBytes > 0 else {
            return SizeMeasurement(bytes: 0, isApproximate: true)
        }

        // 尝试读取只读系统卷与数据卷挂载信息，若为独立非共享容量则直接取系统卷占用
        var rootStat = statfs()
        var dataStat = statfs()
        if statfs("/", &rootStat) == 0 && statfs("/System/Volumes/Data", &dataStat) == 0 {
            let rootTotal = Int64(rootStat.f_blocks) * Int64(rootStat.f_bsize)
            let dataTotal = Int64(dataStat.f_blocks) * Int64(dataStat.f_bsize)
            let rootUsed = Int64(rootStat.f_blocks &- rootStat.f_bfree) * Int64(rootStat.f_bsize)
            let dataUsed = Int64(dataStat.f_blocks &- dataStat.f_bfree) * Int64(dataStat.f_bsize)

            // 非 APFS 共享容器时直接返回系统卷独立已用
            if rootTotal > 0 && abs(rootTotal - dataTotal) > 4_000_000_000 && rootUsed > 0 {
                return SizeMeasurement(bytes: min(usedBytes, rootUsed), isApproximate: true)
            }
            // 同容器下尝试用 Preboot/System SSV 常见基线（若容器总差不可区分）
            let _ = dataUsed
        }

        // macOS 15+ APFS SSV 系统快照 + 内置应用典型占用约 18 GB，上限不超过当前总已用空间
        let typicalMacOSSystemBytes: Int64 = 18 * 1_000_000_000
        return SizeMeasurement(bytes: min(usedBytes, typicalMacOSSystemBytes), isApproximate: true)
    }
}
