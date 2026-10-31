import AppKit

enum FileRevealIntegration {
    private static let viewerKey = "NSFileViewer"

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
}
