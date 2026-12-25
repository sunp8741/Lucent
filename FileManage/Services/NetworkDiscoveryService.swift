import Foundation
import Network
import Observation

/// 局域网 Bonjour 发现到的文件服务器条目。
struct DiscoveredServer: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let protocolType: ServerProtocol
    let resolvedAddress: String?
    let isResolving: Bool
}

/// 按需启动的 Bonjour 局域网服务器发现服务（仅在打开「浏览」浮层时扫描，关闭即停）。
@MainActor
@Observable
final class NetworkDiscoveryService {

    private struct ServiceDescriptor: Sendable {
        let bonjourType: String
        let protocolType: ServerProtocol
        let isSecureWebDAV: Bool
    }

    private final class ResolverEntry {
        let service: NetService
        let delegate: ResolverDelegate

        init(service: NetService, delegate: ResolverDelegate) {
            self.service = service
            self.delegate = delegate
            self.service.delegate = delegate
        }

        func start() {
            service.resolve(withTimeout: 5.0)
        }

        func stop() {
            service.delegate = nil
            service.stop()
        }
    }

    private final class ResolverDelegate: NSObject, NetServiceDelegate {
        let onResolved: (String?, Int, String?) -> Void
        let onFailed: () -> Void

        init(
            onResolved: @escaping (String?, Int, String?) -> Void,
            onFailed: @escaping () -> Void
        ) {
            self.onResolved = onResolved
            self.onFailed = onFailed
        }

        func netServiceDidResolveAddress(_ sender: NetService) {
            var txtPath: String?
            if let txtData = sender.txtRecordData() {
                let dict = NetService.dictionary(fromTXTRecord: txtData)
                if let pathData = dict["path"] {
                    txtPath = String(data: pathData, encoding: .utf8)
                }
            }
            onResolved(sender.hostName, sender.port, txtPath)
        }

        func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
            onFailed()
        }
    }

    /// 在 deinit（非主隔离上下文）中安全持有待取消的浏览器与解析器。
    private final class ResourceStore: @unchecked Sendable {
        private let lock = NSLock()
        private var browsers: [NWBrowser] = []
        private var resolvers: [String: ResolverEntry] = [:]

        func setBrowsers(_ newBrowsers: [NWBrowser]) {
            lock.lock()
            let previous = browsers
            browsers = newBrowsers
            lock.unlock()
            previous.forEach { $0.cancel() }
        }

        func setResolver(_ entry: ResolverEntry, for id: String) {
            lock.lock()
            let previous = resolvers.updateValue(entry, forKey: id)
            lock.unlock()
            previous?.stop()
            entry.start()
        }

        func removeResolver(for id: String) {
            lock.lock()
            let removed = resolvers.removeValue(forKey: id)
            lock.unlock()
            removed?.stop()
        }

        func cancelAll() {
            lock.lock()
            let activeBrowsers = browsers
            let activeResolvers = Array(resolvers.values)
            browsers = []
            resolvers = [:]
            lock.unlock()
            activeBrowsers.forEach { $0.cancel() }
            activeResolvers.forEach { $0.stop() }
        }
    }

    private static let serviceDescriptors: [ServiceDescriptor] = [
        ServiceDescriptor(bonjourType: "_smb._tcp", protocolType: .smb, isSecureWebDAV: false),
        ServiceDescriptor(bonjourType: "_webdav._tcp", protocolType: .webdav, isSecureWebDAV: false),
        ServiceDescriptor(bonjourType: "_webdavs._tcp", protocolType: .webdav, isSecureWebDAV: true),
        ServiceDescriptor(bonjourType: "_ftp._tcp", protocolType: .ftp, isSecureWebDAV: false)
    ]

    private(set) var servers: [DiscoveredServer] = []
    private(set) var isScanning: Bool = false
    private(set) var statusErrorMessage: String?

    @ObservationIgnored private let resources = ResourceStore()
    @ObservationIgnored private var serverMap: [String: DiscoveredServer] = [:]
    @ObservationIgnored private var errorsByType: [String: String] = [:]
    @ObservationIgnored private var sessionID: UInt64 = 0

    deinit {
        resources.cancelAll()
    }

    func start() {
        guard !isScanning else { return }
        sessionID &+= 1
        let activeSession = sessionID
        errorsByType = [:]
        statusErrorMessage = nil
        isScanning = true

        var createdBrowsers: [NWBrowser] = []
        for descriptor in Self.serviceDescriptors {
            let parameters = NWParameters()
            parameters.includePeerToPeer = false
            let browser = NWBrowser(
                for: .bonjourWithTXTRecord(type: descriptor.bonjourType, domain: nil),
                using: parameters
            )
            browser.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    self?.handleBrowserState(state, descriptor: descriptor, session: activeSession)
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                MainActor.assumeIsolated {
                    self?.handleBrowseResults(results, descriptor: descriptor, session: activeSession)
                }
            }
            createdBrowsers.append(browser)
            browser.start(queue: .main)
        }
        resources.setBrowsers(createdBrowsers)
    }

    func stop() {
        sessionID &+= 1
        isScanning = false
        resources.cancelAll()
        serverMap = [:]
        servers = []
        errorsByType = [:]
        statusErrorMessage = nil
    }

    func restart() {
        stop()
        start()
    }

    /// 将 Bonjour 解析结果组装为可连接地址字符串（省略协议默认端口与主机名末尾点号）。
    nonisolated static func formatDiscoveredAddress(
        protocolType: ServerProtocol,
        isSecureWebDAV: Bool,
        hostName: String,
        port: Int,
        txtPath: String?
    ) -> String? {
        var trimmedHost = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmedHost.hasSuffix(".") {
            trimmedHost.removeLast()
        }
        guard !trimmedHost.isEmpty else { return nil }

        let hostLiteral: String
        if trimmedHost.contains(":"), !trimmedHost.hasPrefix("[") {
            hostLiteral = "[\(trimmedHost)]"
        } else {
            hostLiteral = trimmedHost
        }

        let scheme: String
        let defaultPort: Int
        switch protocolType {
        case .smb:
            scheme = "smb"
            defaultPort = 445
        case .webdav:
            scheme = isSecureWebDAV ? "https" : "http"
            defaultPort = isSecureWebDAV ? 443 : 80
        case .ftp:
            scheme = "ftp"
            defaultPort = 21
        }

        let portSuffix: String
        if (1...65535).contains(port), port != defaultPort {
            portSuffix = ":\(port)"
        } else {
            portSuffix = ""
        }

        var pathSuffix = ""
        if protocolType == .webdav, let rawPath = txtPath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPath.isEmpty {
            let trimmedPath = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !trimmedPath.isEmpty {
                pathSuffix = "/" + trimmedPath
            }
        }

        return "\(scheme)://\(hostLiteral)\(portSuffix)\(pathSuffix)"
    }

    // MARK: - Browser Handling

    private func handleBrowserState(
        _ state: NWBrowser.State,
        descriptor: ServiceDescriptor,
        session: UInt64
    ) {
        guard session == sessionID else { return }
        switch state {
        case .ready:
            errorsByType.removeValue(forKey: descriptor.bonjourType)
            publishStatusErrorMessage()
        case .waiting(let error), .failed(let error):
            if Self.isLocalNetworkPermissionError(error) {
                errorsByType[descriptor.bonjourType] = String(localized: "没有本地网络访问权限，请前往「系统设置 → 隐私与安全性 → 本地网络」允许 FileManage 访问本地网络。")
                publishStatusErrorMessage()
            } else if case .failed = state {
                errorsByType[descriptor.bonjourType] = String(localized: "\(descriptor.protocolType.displayName) 局域网扫描失败：\(error.localizedDescription)")
                publishStatusErrorMessage()
            }
        default:
            break
        }
    }

    private func publishStatusErrorMessage() {
        var seen = Set<String>()
        var messages: [String] = []
        for descriptor in Self.serviceDescriptors {
            if let message = errorsByType[descriptor.bonjourType], seen.insert(message).inserted {
                messages.append(message)
            }
        }
        statusErrorMessage = messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    private func handleBrowseResults(
        _ results: Set<NWBrowser.Result>,
        descriptor: ServiceDescriptor,
        session: UInt64
    ) {
        guard session == sessionID else { return }

        let typePrefix = "\(descriptor.bonjourType):"
        var activeIDs = Set<String>()

        for result in results {
            guard case .service(let name, let type, let domain, _) = result.endpoint else {
                continue
            }
            let id = "\(descriptor.bonjourType):\(name).\(domain)"
            activeIDs.insert(id)

            if let existing = serverMap[id] {
                // 若 TXT 已包含 path 且仍在解析则保持原状态，已解析则保留地址。
                if existing.resolvedAddress != nil || existing.isResolving {
                    continue
                }
            }

            serverMap[id] = DiscoveredServer(
                id: id,
                name: name,
                protocolType: descriptor.protocolType,
                resolvedAddress: nil,
                isResolving: true
            )

            let browserTXTPath: String?
            if case .bonjour(let txtRecord) = result.metadata {
                browserTXTPath = txtRecord["path"]
            } else {
                browserTXTPath = nil
            }

            let service = NetService(domain: domain, type: type, name: name)
            let delegate = ResolverDelegate(
                onResolved: { [weak self] hostName, port, txtPath in
                    MainActor.assumeIsolated {
                        self?.handleResolved(
                            id: id,
                            name: name,
                            descriptor: descriptor,
                            hostName: hostName,
                            port: port,
                            txtPath: txtPath ?? browserTXTPath,
                            session: session
                        )
                    }
                },
                onFailed: { [weak self] in
                    MainActor.assumeIsolated {
                        self?.handleResolveFailed(id: id, session: session)
                    }
                }
            )
            resources.setResolver(ResolverEntry(service: service, delegate: delegate), for: id)
        }

        // 移除已下线的同类型服务。
        let staleIDs = serverMap.keys.filter { $0.hasPrefix(typePrefix) && !activeIDs.contains($0) }
        for id in staleIDs {
            serverMap.removeValue(forKey: id)
            resources.removeResolver(for: id)
        }

        publishSortedServers()
    }

    private func handleResolved(
        id: String,
        name: String,
        descriptor: ServiceDescriptor,
        hostName: String?,
        port: Int,
        txtPath: String?,
        session: UInt64
    ) {
        resources.removeResolver(for: id)
        guard session == sessionID, serverMap[id] != nil else { return }

        let address = hostName.flatMap {
            Self.formatDiscoveredAddress(
                protocolType: descriptor.protocolType,
                isSecureWebDAV: descriptor.isSecureWebDAV,
                hostName: $0,
                port: port,
                txtPath: txtPath
            )
        }
        serverMap[id] = DiscoveredServer(
            id: id,
            name: name,
            protocolType: descriptor.protocolType,
            resolvedAddress: address,
            isResolving: false
        )
        publishSortedServers()
    }

    private func handleResolveFailed(id: String, session: UInt64) {
        resources.removeResolver(for: id)
        guard session == sessionID, let existing = serverMap[id] else { return }
        serverMap[id] = DiscoveredServer(
            id: existing.id,
            name: existing.name,
            protocolType: existing.protocolType,
            resolvedAddress: existing.resolvedAddress,
            isResolving: false
        )
        publishSortedServers()
    }

    private func publishSortedServers() {
        func rank(_ proto: ServerProtocol) -> Int {
            switch proto {
            case .smb: 0
            case .webdav: 1
            case .ftp: 2
            }
        }
        servers = serverMap.values.sorted { lhs, rhs in
            let leftRank = rank(lhs.protocolType)
            let rightRank = rank(rhs.protocolType)
            if leftRank != rightRank {
                return leftRank < rightRank
            }
            let byName = lhs.name.localizedStandardCompare(rhs.name)
            if byName != .orderedSame {
                return byName == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    private static func isLocalNetworkPermissionError(_ error: NWError) -> Bool {
        if case .dns(let code) = error {
            return code == -65570 // kDNSServiceErr_PolicyDenied
        }
        let message = error.localizedDescription.lowercased()
        return message.contains("policy") || message.contains("denied")
    }
}
