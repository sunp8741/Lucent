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
            if !commonLocations.isEmpty {
                Section("个人收藏") {
                    ForEach(commonLocations) { location in
                        sidebarRow(
                            title: location.title,
                            symbolName: location.symbolName,
                            tag: location.id,
                            url: location.url
                        )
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
        if let location = SidebarLocation.commonLocations().first(where: { $0.id == id }) {
            return location.url
        }
        return locations.volumes.first(where: { $0.id == id })?.url
    }
}
