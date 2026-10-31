import SwiftUI

@main
struct FileManageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState.shared

    var body: some Scene {
        Window("文件管理器", id: "main") {
            ContentView()
                .environment(appState)
                .environment(appState.settings)
                .environment(appState.locations)
                .frame(minWidth: 820, minHeight: 520)
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            FileManageCommands()
        }

        Settings {
            SettingsView()
                .environment(appState.settings)
                .frame(width: 580, height: 470)
        }
    }
}
