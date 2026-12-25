import AppKit
import SwiftUI

/// 设置页中的交互式快捷键录制控件（专用于全局快速跳转面板热键配置）。
struct ShortcutRecorderView: View {
    @Environment(AppSettings.self) private var settings
    @State private var isRecording = false
    @State private var isHovering = false
    @State private var errorMessage: String?

    private var isDefaultShortcut: Bool {
        settings.commandPaletteShortcut == .defaultCommandPalette
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("呼出快速跳转面板")
                    Text("在当前窗口快速搜索高频目录、收藏、标签页、工作区与常用操作")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        toggleRecording()
                    } label: {
                        HStack(spacing: 5) {
                            if isRecording {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 6, height: 6)
                                Text("按下新快捷键…")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                            } else {
                                Text(settings.commandPaletteShortcut.displayString)
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.primary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .frame(minWidth: 74)
                        .background(recorderBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(recorderBorderColor, lineWidth: isRecording ? 1.5 : 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isHovering = hovering
                    }
                    .help(isRecording ? String(localized: "按下新组合键，或按 Esc 取消录制") : String(localized: "点击录制新的快捷键"))

                    if isRecording {
                        Button("取消") {
                            stopRecording(clearError: true)
                        }
                        .controlSize(.small)
                    } else if !isDefaultShortcut {
                        Button("恢复默认") {
                            settings.resetCommandPaletteShortcut()
                            errorMessage = nil
                        }
                        .controlSize(.small)
                    }
                }
            }

            if let errorMessage {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                    Text(errorMessage)
                        .font(.caption)
                }
                .foregroundStyle(.red)
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if isRecording {
                Text("请按下包含 ⌘、⌥ 或 ⌃ 的组合键，按 Esc 取消。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.16), value: isRecording)
        .animation(.snappy(duration: 0.16), value: errorMessage)
        .background(
            ShortcutRecorderMonitorBridge(
                isRecording: isRecording,
                onKeyDown: handleRecordedEvent,
                onResignKey: {
                    stopRecording(clearError: false)
                }
            )
            .frame(width: 0, height: 0)
        )
        .onChange(of: isRecording) { _, newValue in
            settings.isRecordingShortcut = newValue
        }
        .onDisappear {
            isRecording = false
            settings.isRecordingShortcut = false
        }
    }

    private var recorderBackground: Color {
        if isRecording {
            return Color.accentColor.opacity(0.12)
        }
        return isHovering ? Color.primary.opacity(0.10) : Color.primary.opacity(0.06)
    }

    private var recorderBorderColor: Color {
        if isRecording {
            return Color.accentColor
        }
        return Color(nsColor: .separatorColor).opacity(isHovering ? 0.85 : 0.55)
    }

    private func toggleRecording() {
        if isRecording {
            stopRecording(clearError: true)
        } else {
            errorMessage = nil
            isRecording = true
            settings.isRecordingShortcut = true
        }
    }

    private func stopRecording(clearError: Bool) {
        isRecording = false
        settings.isRecordingShortcut = false
        if clearError {
            errorMessage = nil
        }
    }

    private func handleRecordedEvent(_ event: NSEvent) {
        // Esc 随时取消录制
        if event.keyCode == 53 {
            stopRecording(clearError: true)
            return
        }

        guard let candidate = KeyboardShortcutBinding.from(event: event) else {
            return
        }

        guard candidate.isValid else {
            errorMessage = String(localized: "快捷键必须包含 ⌘、⌥ 或 ⌃ 修饰键，且不可使用 Esc")
            return
        }

        if candidate == settings.commandPaletteShortcut {
            stopRecording(clearError: true)
            return
        }

        if let conflict = BuiltInShortcutCatalog.conflictMessage(for: candidate) {
            errorMessage = conflict
            return
        }

        settings.commandPaletteShortcut = candidate
        stopRecording(clearError: true)
    }
}

/// 绑定到设置窗口的本地 `NSEvent` 监听桥接：仅在录制态安装，退出录制/失焦/卸载/销毁时严格注销，防止泄漏。
private struct ShortcutRecorderMonitorBridge: NSViewRepresentable {
    let isRecording: Bool
    let onKeyDown: (NSEvent) -> Void
    let onResignKey: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onKeyDown = onKeyDown
        view.onResignKey = onResignKey
        view.setRecording(isRecording)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onKeyDown = onKeyDown
        nsView.onResignKey = onResignKey
        nsView.setRecording(isRecording)
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.teardown()
    }

    final class MonitorView: NSView {
        var onKeyDown: ((NSEvent) -> Void)?
        var onResignKey: (() -> Void)?

        private var keyMonitor: Any?
        private var resignObserver: NSObjectProtocol?
        private var active = false

        func setRecording(_ recording: Bool) {
            active = recording
            if recording {
                installMonitorsIfNeeded()
            } else {
                removeMonitors()
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                removeMonitors()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if active, window != nil {
                installMonitorsIfNeeded()
            }
        }

        func teardown() {
            active = false
            removeMonitors()
        }

        deinit {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
            }
        }

        private func installMonitorsIfNeeded() {
            guard let hostWindow = window else { return }

            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, self.active, event.window === self.window else {
                        return event
                    }
                    self.onKeyDown?(event)
                    return nil
                }
            }

            if resignObserver == nil {
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: hostWindow,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.onResignKey?()
                    }
                }
            }
        }

        private func removeMonitors() {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
                self.resignObserver = nil
            }
        }
    }
}
