import AppKit
import SwiftUI

@main
struct FileManageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("文件管理器", id: "main") {
            WindowRootView()
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            FileManageCommands()
        }

        Settings {
            SettingsView()
                .environment(AppSettings.shared)
                .foregroundStyle(Color.appText)
                .frame(width: 580, height: 470)
        }
    }
}

/// 每个窗口持有独立的 AppState，共享设置与外部打开路由。
private struct WindowRootView: View {
    @State private var appState = AppState()
    @State private var window: NSWindow?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView()
            .environment(appState)
            .environment(appState.settings)
            .environment(appState.locations)
            .foregroundStyle(Color.appText)
            .frame(minWidth: 820, minHeight: 520)
            .background(WindowReader { window in
                guard let window else { return }
                self.window = window
                AppWindows.shared.register(window: window, appState: appState)
            })
            .onOpenURL { url in
                AppWindows.shared.handleExternalOpen([url], from: window)
            }
            .onAppear {
                AppWindows.shared.openNewWindow = { openWindow(id: "main") }
            }
    }
}
