import AppKit
import Foundation
import Observation

/// 当前挂载的磁盘卷。监听挂载/卸载/重命名通知自动刷新。
@MainActor
@Observable
final class LocationsProvider {

    struct Volume: Identifiable, Hashable {
        let url: URL
        let name: String
        let isInternal: Bool
        let isEjectable: Bool

        var id: String { "volume:" + url.standardizedFileURL.path }

        var symbolName: String {
            isInternal ? "internaldrive" : "externaldrive"
        }
    }

    static var trashURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash", isDirectory: true)
            .standardizedFileURL
    }

    var trashLocation: SidebarLocation {
        SidebarLocation(
            id: SidebarItemID.trash.rawValue,
            title: SidebarItemID.trash.title,
            symbolName: SidebarItemID.trash.symbolName,
            url: Self.trashURL
        )
    }

    private(set) var volumes: [Volume] = []

    /// iCloud 云盘不是挂载卷，Finder 也按这个固定路径单独提供。
    var cloudLocations: [SidebarLocation] {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents", isDirectory: true)
            .appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }

        return [
            SidebarLocation(
                id: SidebarItemID.icloud.rawValue,
                title: SidebarItemID.icloud.title,
                symbolName: SidebarItemID.icloud.symbolName,
                url: url
            )
        ]
    }

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        refresh()

        let center = NSWorkspace.shared.notificationCenter
        let notifications: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification
        ]

        for name in notifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
            observers.append(token)
        }
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers {
            center.removeObserver(observer)
        }
    }

    func refresh() {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeIsInternalKey,
            .volumeIsBrowsableKey,
            .volumeIsLocalKey,
            .volumeIsEjectableKey,
            .volumeIsRemovableKey
        ]

        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? []

        var result: [Volume] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            guard values.volumeIsBrowsable != false else { continue }
            let name = values.volumeName ?? url.lastPathComponent
            let isInternal = values.volumeIsInternal ?? false
            let isBootVolume = url.standardizedFileURL.path == "/"
            let isEjectable = !isBootVolume && !isInternal && (
                (values.volumeIsEjectable ?? false) || (values.volumeIsRemovable ?? false)
            )
            result.append(
                Volume(
                    url: url,
                    name: name,
                    isInternal: isInternal,
                    isEjectable: isEjectable
                )
            )
        }

        // 内置磁盘（通常是启动盘）排在最前。
        result.sort { lhs, rhs in
            if lhs.isInternal != rhs.isInternal { return lhs.isInternal }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        volumes = result
    }
}

struct SidebarLocation: Identifiable, Hashable {
    let id: String
    let title: String
    let symbolName: String
    let url: URL

    static func commonLocations() -> [SidebarLocation] {
        let fileManager = FileManager.default
        var items: [SidebarLocation] = []

        items.append(
            SidebarLocation(
                id: SidebarItemID.home.rawValue,
                title: SidebarItemID.home.title,
                symbolName: SidebarItemID.home.symbolName,
                url: fileManager.homeDirectoryForCurrentUser
            )
        )

        func append(
            _ item: SidebarItemID,
            directory: FileManager.SearchPathDirectory
        ) {
            guard let url = fileManager.urls(for: directory, in: .userDomainMask).first,
                  fileManager.fileExists(atPath: url.path)
            else { return }
            items.append(
                SidebarLocation(
                    id: item.rawValue,
                    title: item.title,
                    symbolName: item.symbolName,
                    url: url
                )
            )
        }

        append(.desktop, directory: .desktopDirectory)
        append(.downloads, directory: .downloadsDirectory)
        append(.documents, directory: .documentDirectory)

        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if fileManager.fileExists(atPath: applications.path) {
            items.append(
                SidebarLocation(
                    id: SidebarItemID.applications.rawValue,
                    title: SidebarItemID.applications.title,
                    symbolName: SidebarItemID.applications.symbolName,
                    url: applications
                )
            )
        }

        return items
    }
}
