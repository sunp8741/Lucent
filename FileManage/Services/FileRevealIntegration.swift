import AppKit

enum FileRevealIntegration {
    private static let viewerKey = "NSFileViewer"

    /// LaunchServices 的用户级默认处理器列表。`public.folder` 的条目决定双击文件夹由谁打开。
    private static let launchServicesDomain =
        "com.apple.LaunchServices/com.apple.launchservices.secure" as CFString
    private static let handlersKey = "LSHandlers"
    private static let contentTypeKey = "LSHandlerContentType"
    private static let roleKey = "LSHandlerRoleAll"
    private static let folderContentType = "public.folder"
    private static let finderBundleID = "com.apple.finder"

    static func currentViewerBundleID(
        applicationID: CFString = kCFPreferencesAnyApplication
    ) -> String? {
        guard let value = CFPreferencesCopyValue(
            viewerKey as CFString,
            applicationID,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else { return nil }
        return value as? String
    }

    static func setViewerBundleID(
        _ bundleID: String?,
        applicationID: CFString = kCFPreferencesAnyApplication
    ) {
        CFPreferencesSetValue(
            viewerKey as CFString,
            bundleID.map { $0 as CFString },
            applicationID,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesAppSynchronize(applicationID)
    }

    static var isEnabled: Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        return currentViewerBundleID() == bundleID
    }

    /// 只在本应用占据该设置时清除，避免覆盖其他文件管理器（如 QSpace）的选择。
    static func setEnabled(_ enabled: Bool) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        if enabled {
            setViewerBundleID(bundleID)
        } else if isEnabled {
            setViewerBundleID(nil)
        }
    }

    static var currentViewerName: String? {
        guard let bundleID = currentViewerBundleID() else { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return FileManager.default.displayName(atPath: url.path)
    }

    // MARK: - public.folder 默认处理器

    /// 当前 `public.folder` 的默认处理器。没有条目时系统使用访达。
    static func folderHandlerBundleID(
        applicationID: CFString = launchServicesDomain
    ) -> String? {
        guard let handlers = handlers(applicationID: applicationID) else { return nil }
        return handlers.last { $0[contentTypeKey] as? String == folderContentType }?[roleKey] as? String
    }

    /// 替换 `public.folder` 的默认处理器；传 nil 时恢复为访达。
    /// 会先移除已有条目，避免像 `defaults -array-add` 那样不断累积。
    static func setFolderHandlerBundleID(
        _ bundleID: String?,
        applicationID: CFString = launchServicesDomain
    ) {
        var entries = handlers(applicationID: applicationID) ?? []
        entries.removeAll { $0[contentTypeKey] as? String == folderContentType }
        entries.append([
            contentTypeKey: folderContentType,
            roleKey: bundleID ?? finderBundleID,
        ])
        CFPreferencesSetValue(
            handlersKey as CFString,
            entries as CFArray,
            applicationID,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesAppSynchronize(applicationID)
    }

    static var isFolderHandlerEnabled: Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        return folderHandlerBundleID() == bundleID
    }

    /// 关闭时只在本应用占据该设置时恢复访达，避免覆盖其他文件管理器的选择。
    static func setFolderHandlerEnabled(_ enabled: Bool) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        if enabled {
            setFolderHandlerBundleID(bundleID)
        } else if isFolderHandlerEnabled {
            setFolderHandlerBundleID(nil)
        }
    }

    private static func handlers(applicationID: CFString) -> [[String: Any]]? {
        CFPreferencesCopyValue(
            handlersKey as CFString,
            applicationID,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? [[String: Any]]
    }
}
