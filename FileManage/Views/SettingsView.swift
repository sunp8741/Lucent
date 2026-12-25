import AppKit
import Observation
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case appearance
    case sidebar
    case statusBar
    case actions
    case shortcutsAndAbout

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "通用")
        case .appearance: String(localized: "外观与浏览")
        case .sidebar: String(localized: "边栏")
        case .statusBar: String(localized: "状态栏")
        case .actions: String(localized: "操作与菜单")
        case .shortcutsAndAbout: String(localized: "快捷键与关于")
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "macwindow"
        case .sidebar: "sidebar.left"
        case .statusBar: "menubar.rectangle"
        case .actions: "contextualmenu.and.cursorarrow"
        case .shortcutsAndAbout: "command"
        }
    }
}

@MainActor
@Observable
final class SettingsRouter {
    static let shared = SettingsRouter()

    var selectedSection: SettingsSection = .general

    private init() {}
}

struct SettingsView: View {
    @State private var router = SettingsRouter.shared
    @State private var settingsWindowRef = WeakWindowRef()

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsSection.allCases, selection: $router.selectedSection) { section in
                Label(section.title, systemImage: section.symbolName)
                    .tag(section)
                    .padding(.vertical, 2)
            }
            .listStyle(.sidebar)
            .frame(width: 168)

            Divider()

            Group {
                switch router.selectedSection {
                case .general:
                    GeneralSettingsPane()
                case .appearance:
                    AppearanceSettingsPane()
                case .sidebar:
                    SidebarSettingsPane()
                case .statusBar:
                    StatusBarSettingsPane()
                case .actions:
                    ActionsAndMenuSettingsPane()
                case .shortcutsAndAbout:
                    ShortcutsAndAboutPane()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 640, minHeight: 480)
        .background(WindowReader { newWindow in
            guard let newWindow else { return }
            settingsWindowRef.window = newWindow
            AppWindows.shared.registerSettingsWindow(newWindow)
        })
        .onAppear {
            if let window = settingsWindowRef.window {
                AppWindows.shared.registerSettingsWindow(window)
            }
        }
    }
}

// MARK: - 1. 通用

private struct GeneralSettingsPane: View {
    @Environment(AppSettings.self) private var settings
    @State private var hasFullDiskAccess = FullDiskAccess.isGranted
    @State private var revealEnabled = false
    @State private var currentViewerName: String?
    @State private var installedTerminals: [TerminalApp] = []

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section("系统集成") {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("完全磁盘访问权限")
                            statusBadge(granted: hasFullDiskAccess)
                        }
                        Text(hasFullDiskAccess
                             ? String(localized: "已授权，可正常浏览受保护目录与外接卷。")
                             : String(localized: "未授权，部分受保护的系统与隐私目录无法读取。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(hasFullDiskAccess ? String(localized: "系统设置…") : String(localized: "前往授权…")) {
                        FullDiskAccess.openSystemSettings()
                    }
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("接管其他应用的「在访达中显示」", isOn: $revealEnabled)
                        .onChange(of: revealEnabled) { _, enabled in
                            FileRevealIntegration.setEnabled(enabled)
                            refreshSystemState()
                        }
                    Text(revealHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("语言与地区") {
                Picker("语言", selection: $settings.appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }

                if settings.requiresRelaunchForLanguageChange {
                    HStack(spacing: 10) {
                        Text("更改语言需重新启动应用后生效。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("重新启动") {
                            relaunchApplication()
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("启动与标签页") {
                Toggle("启动时恢复上次浏览的位置", isOn: $settings.restoreLastLocation)

                Picker("新标签页默认打开", selection: $settings.newTabLocation) {
                    ForEach(NewTabDefaultLocation.allCases) { location in
                        Text(location.title).tag(location)
                    }
                }

                if settings.newTabLocation == .custom {
                    HStack {
                        Text(settings.newTabCustomPath.isEmpty
                             ? String(localized: "未选择文件夹")
                             : (settings.newTabCustomPath as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(settings.newTabCustomPath.isEmpty ? .secondary : .primary)
                        Spacer()
                        Button("选取…") { chooseCustomFolder() }
                            .controlSize(.small)
                    }
                }

                Toggle("始终显示标签栏", isOn: $settings.alwaysShowTabBar)
                Text("关闭后，仅在打开多个标签页时显示标签栏以节省垂直空间。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("交互习惯") {
                Picker("回车键行为", selection: $settings.returnKeyAction) {
                    ForEach(ReturnKeyAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                }

                Picker("默认终端应用", selection: defaultTerminalBinding) {
                    ForEach(installedTerminals) { terminal in
                        Text(terminal.name).tag(terminal.bundleID)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { refreshSystemState() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshSystemState()
        }
    }

    private func statusBadge(granted: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.caption2)
            Text(granted ? String(localized: "已授权") : String(localized: "未授权"))
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(granted ? Color.green : Color.orange)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            (granted ? Color.green : Color.orange).opacity(0.12),
            in: Capsule()
        )
    }

    private var revealHint: String {
        if let currentViewerName, !revealEnabled {
            return String(localized: "当前由 \(currentViewerName) 接管；不影响访达本身，已运行应用需重启后生效。")
        }
        return String(localized: "不影响访达本身的正常使用；已运行的其他应用需重启后生效。")
    }

    private var defaultTerminalBinding: Binding<String> {
        Binding(
            get: {
                TerminalApp.resolvePreferred(
                    bundleID: settings.defaultTerminalBundleID,
                    installed: installedTerminals
                )?.bundleID ?? settings.defaultTerminalBundleID
            },
            set: { settings.defaultTerminalBundleID = $0 }
        )
    }

    private func refreshSystemState() {
        hasFullDiskAccess = FullDiskAccess.isGranted
        revealEnabled = FileRevealIntegration.isEnabled
        currentViewerName = FileRevealIntegration.currentViewerName
        installedTerminals = TerminalApp.installedApps()
    }

    private func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "settings.chooseFolder.prompt", defaultValue: "选择")
        if panel.runModal() == .OK, let url = panel.url {
            settings.newTabCustomPath = url.path
        }
    }

    private func relaunchApplication() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL,
            configuration: configuration
        ) { _, error in
            guard error == nil else { return }
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }
}

// MARK: - 2. 外观与浏览

private struct AppearanceSettingsPane: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section("文件与列表") {
                Toggle("显示隐藏文件", isOn: $settings.showHiddenFiles)
                Toggle("显示文件扩展名", isOn: $settings.showFileExtensions)
                Toggle("列表交替行底色", isOn: $settings.showAlternatingRows)

                Picker("日期格式", selection: $settings.dateFormatStyle) {
                    ForEach(DateFormatStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
            }

            Section("图标与密度") {
                Picker("图标大小", selection: $settings.iconSize) {
                    ForEach(IconSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                .pickerStyle(.segmented)

                Text("也可在主窗口右下角状态栏随时快速切换图标大小。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("界面组件") {
                Toggle("显示底部路径栏", isOn: $settings.showPathBar)
                Toggle("显示状态栏（项目数、已选总大小与磁盘剩余空间）", isOn: $settings.showStatusBar)
                Toggle("显示右侧检查器面板 (⌘I)", isOn: $settings.showInspector)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 3. 边栏

private struct SidebarSettingsPane: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Form {
            Section("预置位置") {
                ForEach(SidebarItemID.allCases) { item in
                    Toggle(
                        isOn: Binding(
                            get: { settings.isSidebarItemVisible(item.rawValue) },
                            set: { settings.setSidebarItem(item.rawValue, visible: $0) }
                        )
                    ) {
                        Label(item.title, systemImage: item.symbolName)
                    }
                }
                Toggle(
                    isOn: Binding(
                        get: { settings.showSidebarTags },
                        set: { settings.showSidebarTags = $0 }
                    )
                ) {
                    Label("彩色标签快捷筛选", systemImage: "tag")
                }
            }

            Section {
                if settings.favoriteLocations.isEmpty {
                    Text("暂无收藏目录。可在浏览区直接拖拽文件夹至侧边栏，或点下方按钮添加。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.favoriteLocations) { favorite in
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal")
                                .font(.caption)
                                .foregroundStyle(.tertiary)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(favorite.name)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text((favorite.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            Button {
                                settings.removeFavorite(favorite.url)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("从收藏中移除")
                        }
                    }
                    .onMove { source, destination in
                        settings.moveFavorite(fromOffsets: source, toOffset: destination)
                    }
                }

                HStack {
                    Button("添加收藏文件夹…") {
                        addFavoriteFolder()
                    }
                    .controlSize(.small)
                    Spacer()
                    if settings.favoriteLocations.count > 1 {
                        Text("可拖动行调整显示顺序")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            } header: {
                Text("自定义收藏")
            }
        }
        .formStyle(.grouped)
    }

    private func addFavoriteFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "添加到收藏")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            settings.addFavorite(url)
        }
    }
}

// MARK: - 4. 状态栏

private struct StatusBarSettingsPane: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section("菜单栏") {
                Toggle("在菜单栏显示图标", isOn: $settings.showStatusBarIcon)
                Text("关闭后会立即移除顶部菜单栏图标并停止监控文件夹；重新开启后立即恢复。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("监控文件夹") {
                if settings.statusBarMonitoredPaths.isEmpty {
                    Text("当前未监控任何文件夹。点击「添加文件夹…」开始监控，或点「恢复默认」恢复下载与文稿。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.statusBarMonitoredPaths, id: \.self) { path in
                        let url = URL(fileURLWithPath: path, isDirectory: true)
                        HStack(spacing: 10) {
                            Image(nsImage: IconProvider.icon(for: url))
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 18, height: 18)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(FileManager.default.displayName(atPath: path))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text((path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            Button {
                                settings.removeStatusBarMonitoredPath(path)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("移出监控列表")
                        }
                    }
                }

                HStack {
                    Button("添加文件夹…") {
                        addMonitoredFolder()
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("恢复默认") {
                        settings.resetStatusBarMonitoredPaths()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func addMonitoredFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "添加")
        guard panel.runModal() == .OK else { return }
        settings.addStatusBarMonitoredPaths(panel.urls)
    }
}

// MARK: - 5. 操作与菜单

private struct ActionsAndMenuSettingsPane: View {
    @Environment(AppSettings.self) private var settings
    @State private var installedEditors: [EditorPreset] = []

    private var availablePresets: [EditorPreset] {
        installedEditors.filter { preset in
            !settings.openCommands.contains {
                $0.command.trimmingCharacters(in: .whitespacesAndNewlines) == preset.command
                    || $0.name.caseInsensitiveCompare(preset.name) == .orderedSame
            }
        }
    }

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section {
                if !availablePresets.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("快速添加已安装的编辑器")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(availablePresets) { preset in
                                    Button {
                                        settings.openCommands.append(preset.makeOpenCommand())
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(nsImage: IconProvider.icon(for: preset.appURL))
                                                .resizable()
                                                .frame(width: 14, height: 14)
                                            Text(preset.name)
                                                .font(.caption)
                                            Image(systemName: "plus")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                if settings.openCommands.isEmpty {
                    Text("尚未配置命令。配置后，右键文件夹即可通过「用命令打开」以该目录为工作目录执行。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach($settings.openCommands) { $command in
                        HStack(spacing: 8) {
                            TextField("名称", text: $command.name)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 110)

                            TextField("命令，例如 code .", text: $command.command)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))

                            Button {
                                settings.openCommands.removeAll { $0.id == command.id }
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("删除命令")
                        }
                    }
                }

                Button("添加自定义命令") {
                    settings.openCommands.append(OpenCommand())
                }
                .controlSize(.small)
            } header: {
                Text("外部打开命令")
            }

            Section {
                ForEach($settings.contextMenuItems) { $item in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal")
                            .font(.caption)
                            .foregroundStyle(.tertiary)

                        Label(item.id.title, systemImage: item.id.symbolName)

                        Spacer()

                        Toggle(isOn: $item.isEnabled) {
                            EmptyView()
                        }
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
                .onMove { source, destination in
                    settings.contextMenuItems.move(fromOffsets: source, toOffset: destination)
                }

                HStack {
                    Text("拖动行可调整右键菜单顺序。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复默认") {
                        settings.resetContextMenu()
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("右键菜单")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            installedEditors = EditorPreset.installedPresets()
        }
    }
}

// MARK: - 5. 快捷键与关于

private struct ShortcutsAndAboutPane: View {
    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return String(localized: "版本 \(short) (\(build))")
    }

    var body: some View {
        Form {
            Section("关于") {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 52, height: 52)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("文件管理器")
                            .font(.headline)
                        Text(appVersion)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("专为 macOS 15 及更新系统打造的原生文件管理器")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()

                    Button("新手引导…") {
                        AppWindows.shared.presentOnboarding()
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }

            Section("全局快速跳转") {
                ShortcutRecorderView()
            }

            ForEach(BuiltInShortcutCatalog.Group.allCases) { group in
                shortcutSection(group.title, entries: BuiltInShortcutCatalog.entries(in: group))
            }
        }
        .formStyle(.grouped)
    }

    private func shortcutSection(_ title: String, entries: [BuiltInShortcutCatalog.Entry]) -> some View {
        Section(title) {
            ForEach(entries) { entry in
                HStack {
                    Text(entry.title)
                    Spacer()
                    Text(entry.displayKeys)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
            }
        }
    }
}
