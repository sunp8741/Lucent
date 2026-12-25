import Foundation
import UniformTypeIdentifiers

struct StatusBarRecentFile: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL
    let name: String
    let modifiedAt: Date
    let isImage: Bool
    let sourceFolderPath: String
}

enum StatusBarRecentFilesLogic {
    static let defaultMaxCount = 20

    static let ignoredTempExtensions: Set<String> = [
        "crdownload",
        "part",
        "opdownload",
        "download",
        "tmp"
    ]

    static func defaultMonitoredPaths(fileManager: FileManager = .default) -> [String] {
        let candidates = [
            fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path,
            fileManager.urls(for: .documentDirectory, in: .userDomainMask).first?.path
        ].compactMap { $0 }
        return normalizedUniquePaths(candidates)
    }

    static func canonicalPath(for path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func normalizedUniquePaths(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for rawPath in paths {
            guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            let canonical = canonicalPath(for: standardized)
            guard seen.insert(canonical).inserted else { continue }
            result.append(standardized)
        }
        return result
    }

    static func isImageFile(url: URL, contentType: UTType? = nil) -> Bool {
        if let contentType, contentType != .symbolicLink {
            return contentType.conforms(to: .image)
        }
        let resolvedURL = url.resolvingSymlinksInPath()
        if let values = try? resolvedURL.resourceValues(forKeys: [.contentTypeKey]),
           let resourceType = values.contentType,
           resourceType != .symbolicLink {
            return resourceType.conforms(to: .image)
        }
        let ext = resolvedURL.pathExtension.isEmpty ? url.pathExtension : resolvedURL.pathExtension
        guard !ext.isEmpty, let inferred = UTType(filenameExtension: ext) else {
            return false
        }
        return inferred.conforms(to: .image)
    }

    static func scanRecentFiles(
        in folderPaths: [String],
        maxCount: Int = defaultMaxCount,
        fileManager: FileManager = .default
    ) -> [StatusBarRecentFile] {
        guard maxCount > 0 else { return [] }

        let normalizedFolders = normalizedUniquePaths(folderPaths)
        let resourceKeys: Set<URLResourceKey> = [
            .isHiddenKey,
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .addedToDirectoryDateKey,
            .contentModificationDateKey,
            .creationDateKey,
            .contentTypeKey
        ]

        var results: [StatusBarRecentFile] = []
        var indexByID: [String: Int] = [:]

        for folderPath in normalizedFolders {
            let folderURL = URL(fileURLWithPath: folderPath, isDirectory: true)
            guard let children = try? fileManager.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for itemURL in children {
                let name = itemURL.lastPathComponent
                guard !name.hasPrefix(".") else { continue }

                let ext = itemURL.pathExtension.lowercased()
                guard !ignoredTempExtensions.contains(ext) else { continue }

                let values = try? itemURL.resourceValues(forKeys: resourceKeys)
                if values?.isHidden == true { continue }
                if values?.isDirectory == true && values?.isPackage != true { continue }
                if values?.isSymbolicLink == true {
                    let resolvedURL = itemURL.resolvingSymlinksInPath()
                    guard fileManager.fileExists(atPath: resolvedURL.path) else { continue }
                    let resolvedValues = try? resolvedURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                    if resolvedValues?.isDirectory == true && resolvedValues?.isPackage != true { continue }
                }

                let timestampCandidates = [
                    values?.addedToDirectoryDate,
                    values?.contentModificationDate
                ].compactMap { $0 }
                let modifiedAt = timestampCandidates.max() ?? values?.creationDate ?? .distantPast

                let isImage = isImageFile(url: itemURL, contentType: values?.contentType)
                let canonicalID = canonicalPath(for: itemURL.path)
                let entry = StatusBarRecentFile(
                    id: canonicalID,
                    url: itemURL.standardizedFileURL,
                    name: name,
                    modifiedAt: modifiedAt,
                    isImage: isImage,
                    sourceFolderPath: folderPath
                )

                if let existingIndex = indexByID[canonicalID] {
                    if entry.modifiedAt > results[existingIndex].modifiedAt {
                        results[existingIndex] = entry
                    }
                } else {
                    indexByID[canonicalID] = results.count
                    results.append(entry)
                }
            }
        }

        results.sort { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        if results.count > maxCount {
            return Array(results.prefix(maxCount))
        }
        return results
    }

    static func relativeTimeText(for date: Date, now: Date = Date()) -> String {
        guard date != .distantPast else { return String(localized: "未知时间") }
        let elapsed = now.timeIntervalSince(date)
        guard elapsed.isFinite else { return String(localized: "未知时间") }

        if elapsed < 60 {
            return String(localized: "刚刚")
        }
        if elapsed < 3600 {
            let minutes = Int(elapsed / 60)
            return String(localized: "\(minutes) 分钟前")
        }
        if elapsed < 86_400 {
            let hours = Int(elapsed / 3600)
            return String(localized: "\(hours) 小时前")
        }
        if elapsed < 86_400 * 30 {
            let days = Int(elapsed / 86_400)
            return String(localized: "\(days) 天前")
        }
        if elapsed < 86_400 * 365 {
            let months = Int(elapsed / (86_400 * 30))
            return String(localized: "\(months) 个月前")
        }
        let years = Int(elapsed / (86_400 * 365))
        return String(localized: "\(years) 年前")
    }

    static func changedImageURLs(
        previous: [StatusBarRecentFile],
        current: [StatusBarRecentFile]
    ) -> [URL] {
        var previousImageDates: [String: Date] = [:]
        for item in previous where item.isImage {
            previousImageDates[item.id] = item.modifiedAt
        }

        var changed: [URL] = []
        var seen = Set<String>()
        for item in current where item.isImage {
            guard let oldDate = previousImageDates[item.id], oldDate != item.modifiedAt else {
                continue
            }
            if seen.insert(item.id).inserted {
                changed.append(item.url)
            }
        }
        return changed
    }

    static func thumbnailURLsToInvalidate(
        previous: [StatusBarRecentFile],
        current: [StatusBarRecentFile],
        includeNewImages: Bool
    ) -> [URL] {
        var previousImagesByID: [String: StatusBarRecentFile] = [:]
        for item in previous where item.isImage {
            previousImagesByID[item.id] = item
        }

        var currentImagesByID: [String: StatusBarRecentFile] = [:]
        for item in current where item.isImage {
            currentImagesByID[item.id] = item
        }

        var urls: [URL] = []
        var seen = Set<String>()

        for item in current where item.isImage {
            if let prev = previousImagesByID[item.id] {
                if prev.modifiedAt != item.modifiedAt, seen.insert(item.id).inserted {
                    urls.append(item.url)
                }
            } else if includeNewImages, seen.insert(item.id).inserted {
                urls.append(item.url)
            }
        }

        for item in previous where item.isImage {
            if currentImagesByID[item.id] == nil, seen.insert(item.id).inserted {
                urls.append(item.url)
            }
        }

        return urls
    }
}
