import AppKit

/// 完全磁盘访问权限（TCC）没有公开的查询 API。
/// 系统 TCC 数据库只对已获授权的进程开放读取，因此「能否打开它」就是授权状态。
enum FullDiskAccess {

    private static let protectedFiles = [
        "/Library/Application Support/com.apple.TCC/TCC.db",
        NSString(string: "~/Library/Application Support/com.apple.TCC/TCC.db").expandingTildeInPath,
    ]

    static var isGranted: Bool {
        protectedFiles.contains { path in
            let fd = open(path, O_RDONLY)
            guard fd >= 0 else { return false }
            close(fd)
            return true
        }
    }

    static func openSystemSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }
}
