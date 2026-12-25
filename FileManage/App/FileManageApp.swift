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
                .frame(width: 680, height: 520)
        }
    }
}

/// 每个窗口持有独立的 AppState，共享设置与外部打开路由。
private struct WindowRootView: View {
    @State private var appState = AppState()
    @State private var windowRef = WeakWindowRef()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ContentView()
            .environment(appState)
            .environment(appState.settings)
            .environment(appState.locations)
            .frame(minWidth: 820, minHeight: 520)
            .background(WindowReader { newWindow in
                if let previous = windowRef.window, previous !== newWindow {
                    AppWindows.shared.unregister(window: previous)
                }
                windowRef.window = newWindow
                if let newWindow {
                    AppWindows.shared.register(window: newWindow, appState: appState)
                }
            })
            .onOpenURL { url in
                AppWindows.shared.handleExternalOpen([url], from: windowRef.window)
            }
            .onAppear {
                AppWindows.shared.openNewWindow = { openWindow(id: "main") }
                AppWindows.shared.openSettingsWindow = { openSettings() }
            }
    }
}
