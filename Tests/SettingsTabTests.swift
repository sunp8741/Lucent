import Foundation

@main
struct SettingsTabTests {
    @MainActor
    static func main() {
        let defaults = UserDefaults(suiteName: "dev.sunpeng.FileManage.Tests.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)

        // 默认应为 home
        assert(settings.newTabLocation == .home, "Default newTabLocation should be .home")
        assert(settings.resolvedNewTabURL == FileManager.default.homeDirectoryForCurrentUser, "Default URL should be home")

        // documents
        settings.newTabLocation = .documents
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        assert(settings.resolvedNewTabURL == docsURL, "Should resolve to Documents")

        // custom 不存在时回退至 home
        settings.newTabLocation = .custom
        settings.newTabCustomPath = "/non/existent/path/for/test"
        assert(settings.resolvedNewTabURL == FileManager.default.homeDirectoryForCurrentUser, "Invalid custom path should fallback to home")

        // custom 存在时使用自定义路径
        let tempDir = FileManager.default.temporaryDirectory
        settings.newTabCustomPath = tempDir.path
        assert(settings.resolvedNewTabURL.path == tempDir.standardizedFileURL.path, "Valid custom path should be resolved")

        print("SettingsTabTests passed")
    }
}
