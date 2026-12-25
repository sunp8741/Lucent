import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LocationsProvider.self) private var locations
    @Environment(\.appearsActive) private var appearsActive

    @Binding var selection: String?
    @FocusState private var isListFocused: Bool
    @State private var isFavoritesTargeted = false
    let onOpen: (URL) -> Void
    var releaseSpaceBytes: Int64 = 0
    var isReleaseSpaceScanning: Bool = false
    var onOpenSpecialView: (SpecialView) -> Void = { _ in }
    var onEjectVolume: (LocationsProvider.Volume) -> Void = { _ in }
    var onEmptyTrash: () -> Void = {}
    var onApplyWorkspace: (WorkspacePreset) -> Void = { _ in }
    var onSaveWorkspace: () -> Void = {}
    var onUpdateWorkspace: (WorkspacePreset) -> Void = { _ in }
    var onSelectTag: (String) -> Void = { _ in }

    private var commonLocations: [SidebarLocation] {
        SidebarLocation.commonLocations().filter { settings.isSidebarItemVisible($0.id) }
    }

    private var cloudLocations: [SidebarLocation] {
        guard settings.isSidebarItemVisible(SidebarItemID.icloud.rawValue) else { return [] }
        return locations.cloudLocations
    }

    private var volumes: [LocationsProvider.Volume] {
        guard settings.isSidebarItemVisible(SidebarItemID.volumes.rawValue) else { return [] }
        return locations.volumes
    }

    private var showsTrash: Bool {
        settings.isSidebarItemVisible(SidebarItemID.trash.rawValue)
    }

    var body: some View {
        List(selection: $selection) {
            Section {
                ForEach(commonLocations) { location in
                    sidebarRow(
                        title: location.title,
                        symbolName: location.symbolName,
                        tag: location.id,
                        url: location.url
                    )
                }
                ForEach(settings.favoriteLocations) { favorite in
                    sidebarRow(
                        title: favorite.name,
                        symbolName: "star",
                        tag: "favorite:" + favorite.path,
                        url: favorite.url
                    )
                    .contextMenu {
                        Button("从收藏中移除") {
                            settings.removeFavorite(favorite.url)
                        }
                    }
                    .onDrop(of: FileItemInteractionModifier.dropTypes, isTargeted: nil) { providers in
                        handleFavoriteDrop(providers, before: favorite.path)
                    }
                }
                .onMove { source, destination in
                    settings.moveFavorite(fromOffsets: source, toOffset: destination)
                }
            } header: {
                Text("个人收藏")
                    .foregroundStyle(isFavoritesTargeted ? Color.accentColor : Color.secondary)
            }
            .onDrop(of: FileItemInteractionModifier.dropTypes, isTargeted: $isFavoritesTargeted) { providers in
                handleFavoriteDrop(providers, before: nil)
            }

            if !cloudLocations.isEmpty || !volumes.isEmpty || showsTrash {
                Section {
                    ForEach(cloudLocations) { location in
                        sidebarRow(
                            title: location.title,
                            symbolName: location.symbolName,
                            tag: location.id,
                            url: location.url
                        )
                    }
                    ForEach(volumes) { volume in
                        volumeRow(volume)
                    }
                    if showsTrash {
                        let trash = locations.trashLocation
                        sidebarRow(
                            title: trash.title,
                            symbolName: trash.symbolName,
                            tag: trash.id,
                            url: trash.url
                        )
                        .contextMenu {
                            Button("打开废纸篓") {
                                onOpen(trash.url)
                            }
                            Divider()
                            Button("清倒废纸篓…", role: .destructive) {
                                onEmptyTrash()
                            }
                        }
                    }
                } header: {
                    Text(String(localized: "sidebar.section.locations", defaultValue: "位置"))
                }
            }

            Section("工具") {
                releaseSpaceRow
            }

            Section {
                if settings.workspaces.isEmpty {
                    Button {
                        onSaveWorkspace()
                    } label: {
                        Label("保存当前工作区…", systemImage: "plus.rectangle.on.rectangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                } else {
                    ForEach(settings.workspaces) { workspace in
                        Button {
                            onApplyWorkspace(workspace)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "rectangle.stack")
                                    .foregroundStyle(.secondary)
                                Text(workspace.name)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(verbatim: "\(workspace.tabs.count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(workspace.summaryText)
                        .contextMenu {
                            Button("切换到此工作区") {
                                onApplyWorkspace(workspace)
                            }
                            Button("用当前窗口布局更新") {
                                onUpdateWorkspace(workspace)
                            }
                            Divider()
                            Button("删除工作区", role: .destructive) {
                                settings.removeWorkspace(id: workspace.id)
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("工作区")
                    Spacer()
                    Button {
                        onSaveWorkspace()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("保存当前工作区 (⌘⇧S)")
                }
            }

            if settings.showSidebarTags {
                Section("标签") {
                    ForEach(FinderTagOption.standardTags) { tag in
                        Button {
                            onSelectTag(tag.name)
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(tag.swiftUIColor)
                                    .frame(width: 9, height: 9)
                                Text(tag.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("按“\(tag.name)”标签筛选文件")
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .focused($isListFocused)
        .navigationTitle("文件管理器")
        .onChange(of: selection) { _, newValue in
            guard let newValue else { return }
            if newValue == SpecialView.releaseSpace.sidebarSelectionID {
                onOpenSpecialView(.releaseSpace)
                return
            }
            guard let url = url(for: newValue) else { return }
            onOpen(url)
        }
    }

    private var releaseSpaceRow: some View {
        let tag = SpecialView.releaseSpace.sidebarSelectionID
        let emphasized = selection == tag && isListFocused && appearsActive

        return HStack(spacing: 6) {
            Label("释放空间", systemImage: "gauge.with.dots.needle.33percent")
                .foregroundStyle(Color.rowText(emphasized: emphasized))
                .lineLimit(1)
            Spacer(minLength: 4)
            if isReleaseSpaceScanning {
                ProgressView()
                    .controlSize(.mini)
            } else if releaseSpaceBytes > 0 {
                Text(formatByteCount(releaseSpaceBytes))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(emphasized ? Color.white.opacity(0.85) : Color.secondary)
            }
        }
        .tag(tag)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                onOpenSpecialView(.releaseSpace)
            }
        )
    }

    private func sidebarRow(title: String, symbolName: String, tag: String, url: URL) -> some View {
        // 蓝色高亮只出现在列表获得焦点时，此时文字反白；失焦的灰底选中保持正文色。
        let emphasized = selection == tag && isListFocused && appearsActive

        return Label(title, systemImage: symbolName)
            .foregroundStyle(Color.rowText(emphasized: emphasized))
            .tag(tag)
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded {
                    onOpen(url)
                }
            )
    }

    private func volumeRow(_ volume: LocationsProvider.Volume) -> some View {
        let emphasized = selection == volume.id && isListFocused && appearsActive

        return HStack(spacing: 6) {
            HStack(spacing: 0) {
                Label(volume.name, systemImage: volume.symbolName)
                    .foregroundStyle(Color.rowText(emphasized: emphasized))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded {
                    onOpen(volume.url)
                }
            )
            if volume.isEjectable {
                Button {
                    onEjectVolume(volume)
                } label: {
                    Image(systemName: "eject.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(emphasized ? Color.white.opacity(0.85) : Color.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(volume.isNetwork ? String(localized: "断开连接“\(volume.name)”") : String(localized: "推出“\(volume.name)”"))
            }
        }
        .tag(volume.id)
        .contextMenu {
            Button("打开") {
                onOpen(volume.url)
            }
            if volume.isEjectable {
                Divider()
                Button(volume.isNetwork ? String(localized: "断开连接") : String(localized: "推出")) {
                    onEjectVolume(volume)
                }
            }
        }
    }

    private func handleFavoriteDrop(_ providers: [NSItemProvider], before targetPath: String?) -> Bool {
        extractDroppedFileURLs(from: providers) { urls in
            for rawURL in urls {
                let url = rawURL.standardizedFileURL
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard values?.isDirectory == true, values?.isPackage != true else { continue }
                if settings.isFavorite(url) {
                    if let targetPath {
                        settings.moveFavorite(draggedPath: url.path, beforePath: targetPath)
                    }
                } else {
                    settings.addFavorite(url)
                    if let targetPath {
                        settings.moveFavorite(draggedPath: url.path, beforePath: targetPath)
                    }
                }
            }
        }
    }

    private func url(for id: String) -> URL? {
        if id.hasPrefix("favorite:") {
            let path = String(id.dropFirst("favorite:".count))
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if id == SidebarItemID.trash.rawValue {
            return LocationsProvider.trashURL
        }
        if let location = SidebarLocation.commonLocations().first(where: { $0.id == id }) {
            return location.url
        }
        if let location = locations.cloudLocations.first(where: { $0.id == id }) {
            return location.url
        }
        return locations.volumes.first(where: { $0.id == id })?.url
    }
}
