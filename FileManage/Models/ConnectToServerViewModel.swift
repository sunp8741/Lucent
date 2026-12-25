import Foundation
import Observation

/// 挂载成功后待执行的导航结果。
struct ConnectMountOutcome: Equatable, Sendable {
    let primaryURL: URL
    let additionalTabURLs: [URL]
    let noticeMessage: String?
}

/// 驱动「连接服务器」弹窗的挂载状态机与收藏/历史交互。
@MainActor
@Observable
final class ConnectToServerViewModel {

    var inputAddress: String = ""
    var selectedFavoriteID: UUID?
    private(set) var isConnecting: Bool = false
    private(set) var errorMessage: String?
    var isHelpPopoverPresented: Bool = false
    var isBrowsePopoverPresented: Bool = false

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let mounter: any NetworkMounting
    @ObservationIgnored private let onDidConnect: (ConnectMountOutcome) -> Void
    @ObservationIgnored private let onDismiss: () -> Void
    @ObservationIgnored private var activeCancellation: NetworkMountCancellation?
    @ObservationIgnored private var attemptToken: UInt64 = 0

    init(
        settings: AppSettings,
        mounter: any NetworkMounting = NetFSNetworkMounter(),
        onDidConnect: @escaping (ConnectMountOutcome) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.settings = settings
        self.mounter = mounter
        self.onDidConnect = onDidConnect
        self.onDismiss = onDismiss
    }

    var parsedPreview: ParsedServerAddress? {
        guard case .success(let parsed) = ServerAddress.parse(inputAddress) else {
            return nil
        }
        return parsed
    }

    var showsFTPReadOnlyHint: Bool {
        parsedPreview?.protocolType.isReadOnly == true
    }

    var canAddCurrentToFavorites: Bool {
        parsedPreview != nil && !settings.isFavoriteServer(inputAddress)
    }

    var canConnect: Bool {
        !isConnecting && !inputAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func prepareOnAppear() {
        inputAddress = settings.recentServers.first?.address ?? ""
        selectedFavoriteID = nil
        errorMessage = nil
        isHelpPopoverPresented = false
        isBrowsePopoverPresented = false
    }

    func clearError() {
        errorMessage = nil
    }

    func connect() {
        connect(address: inputAddress)
    }

    func connect(address: String) {
        guard !isConnecting else { return }
        inputAddress = address

        let parsed: ParsedServerAddress
        switch ServerAddress.parse(address) {
        case .success(let value):
            parsed = value
        case .failure(let error):
            errorMessage = error.localizedDescription
            return
        }

        errorMessage = nil
        isConnecting = true
        attemptToken &+= 1
        let currentToken = attemptToken

        let cancellation = mounter.startMount(request: NetworkMountRequest(parsed: parsed)) { [weak self] result in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleMountCompletion(result, parsed: parsed, token: currentToken)
                }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.handleMountCompletion(result, parsed: parsed, token: currentToken)
                    }
                }
            }
        }

        // 若 mock 在 startMount 内部同步完成了回调，此处不得重新覆盖取消句柄。
        if attemptToken == currentToken, isConnecting {
            activeCancellation = cancellation
        }
    }

    func cancelOrDismiss() {
        if isConnecting {
            cancelActiveMountIfNeeded()
            errorMessage = nil
        } else {
            onDismiss()
        }
    }

    func cancelActiveMountIfNeeded() {
        guard isConnecting || activeCancellation != nil else { return }
        attemptToken &+= 1
        isConnecting = false
        let cancellation = activeCancellation
        activeCancellation = nil
        cancellation?.cancel()
    }

    func selectFavorite(_ bookmark: ServerBookmark) {
        selectedFavoriteID = bookmark.id
        inputAddress = bookmark.address
        errorMessage = nil
    }

    func addCurrentAddressToFavorites() {
        guard let bookmark = settings.addFavoriteServer(inputAddress) else {
            if case .failure(let error) = ServerAddress.parse(inputAddress) {
                errorMessage = error.localizedDescription
            }
            return
        }
        selectedFavoriteID = bookmark.id
        errorMessage = nil
    }

    func removeSelectedFavorite() {
        guard let id = selectedFavoriteID else { return }
        let removedIndex = settings.favoriteServers.firstIndex(where: { $0.id == id })
        settings.removeFavoriteServer(id: id)
        if let removedIndex, !settings.favoriteServers.isEmpty {
            let nextIndex = min(removedIndex, settings.favoriteServers.count - 1)
            selectedFavoriteID = settings.favoriteServers[nextIndex].id
        } else {
            selectedFavoriteID = nil
        }
    }

    func clearFavorites() {
        settings.clearFavoriteServers()
        selectedFavoriteID = nil
    }

    func clearRecentServers() {
        settings.clearRecentServers()
    }

    /// 根据挂载点数组与可选的 SMB 子路径计算最终跳转目标与非致命提示。
    static func resolveMountOutcome(
        mountPoints: [URL],
        smbSubpath: String?,
        fileManager: FileManager = .default
    ) -> ConnectMountOutcome? {
        guard let firstURL = mountPoints.first else { return nil }
        let root = firstURL.standardizedFileURL

        if mountPoints.count == 1,
           let rawSubpath = smbSubpath?.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
           !rawSubpath.isEmpty {
            var candidate = root
            for segment in rawSubpath.split(separator: "/") {
                candidate.appendPathComponent(String(segment))
            }
            let target = candidate.standardizedFileURL
            let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            guard target.path == root.path || target.path.hasPrefix(rootPrefix) else {
                return ConnectMountOutcome(
                    primaryURL: root,
                    additionalTabURLs: [],
                    noticeMessage: String(localized: "已连接共享，但子路径“\(rawSubpath)”超出共享根目录。")
                )
            }

            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: target.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    return ConnectMountOutcome(
                        primaryURL: target,
                        additionalTabURLs: [],
                        noticeMessage: nil
                    )
                }
                return ConnectMountOutcome(
                    primaryURL: target.deletingLastPathComponent(),
                    additionalTabURLs: [],
                    noticeMessage: nil
                )
            }
            return ConnectMountOutcome(
                primaryURL: root,
                additionalTabURLs: [],
                noticeMessage: String(localized: "已连接共享，但未找到子路径“\(rawSubpath)”。")
            )
        }

        let extras = mountPoints.dropFirst().map(\.standardizedFileURL)
        return ConnectMountOutcome(
            primaryURL: root,
            additionalTabURLs: extras,
            noticeMessage: nil
        )
    }

    // MARK: - Private

    private func handleMountCompletion(
        _ result: Result<[URL], NetworkMountError>,
        parsed: ParsedServerAddress,
        token: UInt64
    ) {
        guard token == attemptToken, isConnecting else { return }
        isConnecting = false
        activeCancellation = nil

        switch result {
        case .success(let mountPoints):
            guard let outcome = Self.resolveMountOutcome(mountPoints: mountPoints, smbSubpath: parsed.smbSubpath) else {
                errorMessage = NetworkMountError.emptyMountPoints.localizedDescription
                return
            }
            settings.recordRecentServer(parsed.sanitizedDisplayAddress)
            onDidConnect(outcome)
            onDismiss()
        case .failure(.cancelled):
            errorMessage = nil
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }
}
