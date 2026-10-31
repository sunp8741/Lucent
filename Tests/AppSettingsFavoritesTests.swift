import Foundation

@main
struct AppSettingsFavoritesTests {
    @MainActor
    static func main() {
        let suite = "dev.sunpeng.FileManage.Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!

        let settings = AppSettings(defaults: defaults)
        assert(settings.favoriteLocations.isEmpty, "Favorites should start empty")
        assert(settings.openCommands.isEmpty, "Open commands should start empty")

        // 收藏添加、去重与判定
        let home = FileManager.default.homeDirectoryForCurrentUser
        settings.addFavorite(home)
        assert(settings.favoriteLocations.count == 1, "Favorite should be added")
        assert(settings.isFavorite(home), "Home should be a favorite")
        settings.addFavorite(home)
        assert(settings.favoriteLocations.count == 1, "Duplicate favorite must be ignored")

        // 打开命令持久化
        settings.openCommands.append(OpenCommand(name: "VS Code", command: "code ."))

        // 重新加载验证持久化
        let reloaded = AppSettings(defaults: defaults)
        assert(reloaded.favoriteLocations.count == 1, "Favorites should persist")
        assert(reloaded.favoriteLocations.first?.path == home.standardizedFileURL.path,
               "Favorite path should be standardized")
        assert(reloaded.isFavorite(home), "Persisted favorite should be recognized")
        assert(reloaded.openCommands.count == 1, "Open commands should persist")
        assert(reloaded.openCommands.first?.name == "VS Code")
        assert(reloaded.openCommands.first?.command == "code .")

        // 移除收藏
        reloaded.removeFavorite(home)
        assert(reloaded.favoriteLocations.isEmpty, "Favorite should be removed")
        assert(!reloaded.isFavorite(home), "Removed favorite should no longer match")

        // 旧配置缺少新增菜单项时应自动补齐
        let legacy = ContextMenuEntry.defaults.filter {
            $0.id != .addToFavorites && $0.id != .openWithCommand
        }
        defaults.set(try! JSONEncoder().encode(legacy), forKey: "settings.contextMenuItems")
        let upgraded = AppSettings(defaults: defaults)
        assert(upgraded.contextMenuItems.contains { $0.id == .addToFavorites },
               "Missing addToFavorites entry should be appended")
        assert(upgraded.contextMenuItems.contains { $0.id == .openWithCommand },
               "Missing openWithCommand entry should be appended")

        print("AppSettingsFavoritesTests passed")
    }
}
