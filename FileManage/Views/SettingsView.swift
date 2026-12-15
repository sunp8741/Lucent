import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("通用", systemImage: "gearshape") }
            SidebarSettingsView()
                .tabItem { Label("边栏", systemImage: "sidebar.left") }
            OpenCommandSettingsView()
                .tabItem { Label("打开方式", systemImage: "terminal") }
            ContextMenuSettingsView()
                .tabItem { Label("右键菜单", systemImage: "contextualmenu.and.cursorarrow") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 通用

private struct GeneralSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @State private var hasFullDiskAccess = FullDiskAccess.isGranted

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section("权限") {
                Toggle("完全磁盘权限", isOn: fullDiskAccessBinding)

                Text(hasFullDiskAccess
                     ? "已获得完全磁盘权限，可以浏览受保护的系统目录。"
                     : "未获得完全磁盘权限，部分受保护目录无法访问。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !hasFullDiskAccess {
                    Button("打开系统设置授权…") {
                        FullDiskAccess.openSystemSettings()
                    }
                }
            }

            Section("浏览") {
                Toggle("显示隐藏文件", isOn: $settings.showHiddenFiles)
                Toggle("显示文件扩展名", isOn: $settings.showFileExtensions)

                Picker("图标大小", selection: $settings.iconSize) {
                    ForEach(IconSize.allCases) { size in
                        Text(size.title)
                            .tag(size)
                    }
                }
                .pickerStyle(.segmented)

                Picker("回车键行为", selection: $settings.returnKeyAction) {
                    ForEach(ReturnKeyAction.allCases) { action in
                        Text(action.title)
                            .tag(action)
                    }
                }
            }

            Section("启动") {
                Toggle("恢复上次浏览的位置", isOn: $settings.restoreLastLocation)
                Text("关闭后，每次启动会打开主目录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("标签页") {
                Picker("新标签页打开", selection: $settings.newTabLocation) {
                    ForEach(NewTabDefaultLocation.allCases) { location in
                        Text(location.title).tag(location)
                    }
                }

                if settings.newTabLocation == .custom {
                    HStack {
                        Text(settings.newTabCustomPath.isEmpty ? "未选择文件夹" : settings.newTabCustomPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(settings.newTabCustomPath.isEmpty ? .secondary : .primary)
                        Spacer()
                        Button("选取…") {
                            chooseCustomFolder()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { refreshFullDiskAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshFullDiskAccess()
        }
    }

    private var fullDiskAccessBinding: Binding<Bool> {
        Binding(
            get: { hasFullDiskAccess },
            // 权限只能在系统设置里修改，点击开关直接打开对应面板。
            set: { _ in
                FullDiskAccess.openSystemSettings()
                refreshFullDiskAccess()
            }
        )
    }

    private func refreshFullDiskAccess() {
        hasFullDiskAccess = FullDiskAccess.isGranted
    }

    private func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            settings.newTabCustomPath = url.path
        }
    }
}

// MARK: - 边栏

private struct SidebarSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Form {
            Section("边栏项目") {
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
            }

            Section("收藏目录") {
                if settings.favoriteLocations.isEmpty {
                    Text("在浏览区对目录点右键，选择“添加到收藏”。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.favoriteLocations) { favorite in
                        HStack {
                            Label(favorite.name, systemImage: "star")
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                settings.removeFavorite(favorite.url)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("从收藏中移除")
                        }
                    }
                }
            }

            Section {
                Text("隐藏的项目不会出现在左侧边栏，也不影响文件浏览。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 打开方式

private struct OpenCommandSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @State private var revealEnabled = false
    @State private var currentViewerName: String?
    @State private var installedTerminals: [TerminalApp] = []

    var body: some View {
        @Bindable var settings = settings

        VStack(alignment: .leading, spacing: 10) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker("默认终端", selection: defaultTerminalBinding) {
                            ForEach(installedTerminals) { terminal in
                                Text(terminal.name).tag(terminal.bundleID)
                            }
                        }
                        .frame(maxWidth: 300)
                        Spacer()
                    }
                    Text("“在终端中打开”将使用所选终端打开对应目录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("“在访达中显示”时使用文件管理器", isOn: $revealEnabled)
                        .onChange(of: revealEnabled) { _, enabled in
                            FileRevealIntegration.setEnabled(enabled)
                            refreshRevealState()
                        }

                    Text(revealHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            Text("配置外部命令后，右键目录时可通过“用命令打开”执行。命令以该目录为工作目录，例如 code .")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 16)

            if settings.openCommands.isEmpty {
                Text("还没有配置命令。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach($settings.openCommands) { $command in
                        HStack(spacing: 10) {
                            TextField("名称", text: $command.name)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 120)

                            TextField("命令，例如 code .", text: $command.command)
                                .textFieldStyle(.roundedBorder)

                            Button {
                                settings.openCommands.removeAll { $0.id == command.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("删除命令")
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.inset)
            }

            HStack {
                Button("添加命令") {
                    settings.openCommands.append(OpenCommand())
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .onAppear { refreshRevealState() }
    }

    private var revealHint: String {
        if let currentViewerName, !revealEnabled {
            return "当前由 \(currentViewerName) 接管。开启后改为文件管理器；只影响其他应用中的“在访达中显示”，不影响访达本身。已运行的应用需重启后生效。"
        }
        return "只影响其他应用中的“在访达中显示”，不影响访达本身。已运行的应用需重启后生效。"
    }

    private var defaultTerminalBinding: Binding<String> {
        Binding(
            get: {
                TerminalApp.resolvePreferred(
                    bundleID: settings.defaultTerminalBundleID,
                    installed: installedTerminals
                )?.bundleID ?? settings.defaultTerminalBundleID
            },
            set: { newValue in
                settings.defaultTerminalBundleID = newValue
            }
        )
    }

    private func refreshRevealState() {
        installedTerminals = TerminalApp.installedApps()
        revealEnabled = FileRevealIntegration.isEnabled
        currentViewerName = FileRevealIntegration.currentViewerName
    }
}

// MARK: - 右键菜单

private struct ContextMenuSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        VStack(alignment: .leading, spacing: 10) {
            Text("拖动调整顺序，开关控制是否显示。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 16)

            List {
                ForEach($settings.contextMenuItems) { $item in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.tertiary)

                        Label(item.id.title, systemImage: item.id.symbolName)

                        Spacer()

                        Toggle("", isOn: $item.isEnabled)
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .onMove { source, destination in
                    settings.contextMenuItems.move(fromOffsets: source, toOffset: destination)
                }
            }
            .listStyle(.inset)

            HStack {
                Text("右键文件或文件夹即可看到当前配置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认") {
                    settings.resetContextMenu()
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
    }
}
