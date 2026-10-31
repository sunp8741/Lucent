import SwiftUI

struct SidebarView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LocationsProvider.self) private var locations

    @Binding var selection: String?
    let onOpen: (URL) -> Void

    private var commonLocations: [SidebarLocation] {
        SidebarLocation.commonLocations().filter { settings.isSidebarItemVisible($0.id) }
    }

    private var volumes: [LocationsProvider.Volume] {
        guard settings.isSidebarItemVisible(SidebarItemID.volumes.rawValue) else { return [] }
        return locations.volumes
    }

    var body: some View {
        List(selection: $selection) {
            if !commonLocations.isEmpty || !settings.favoriteLocations.isEmpty {
                Section("个人收藏") {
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
                    }
                }
            }

            if !volumes.isEmpty {
                Section("位置") {
                    ForEach(volumes) { volume in
                        sidebarRow(
                            title: volume.name,
                            symbolName: volume.symbolName,
                            tag: volume.id,
                            url: volume.url
                        )
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("文件管理器")
        .onChange(of: selection) { _, newValue in
            guard let newValue, let url = url(for: newValue) else { return }
            onOpen(url)
        }
    }

    private func sidebarRow(title: String, symbolName: String, tag: String, url: URL) -> some View {
        Label(title, systemImage: symbolName)
            .tag(tag)
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded {
                    onOpen(url)
                }
            )
    }

    private func url(for id: String) -> URL? {
        if id.hasPrefix("favorite:") {
            let path = String(id.dropFirst("favorite:".count))
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if let location = SidebarLocation.commonLocations().first(where: { $0.id == id }) {
            return location.url
        }
        return locations.volumes.first(where: { $0.id == id })?.url
    }
}
