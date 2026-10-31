import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("通用", systemImage: "gearshape") }
            SidebarSettingsView()
                .tabItem { Label("边栏", systemImage: "sidebar.left") }
            ContextMenuSettingsView()
                .tabItem { Label("右键菜单", systemImage: "contextualmenu.and.cursorarrow") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 通用

private struct GeneralSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        Form {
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

            Section {
                Text("隐藏的项目不会出现在左侧边栏，也不影响文件浏览。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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
