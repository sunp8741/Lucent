import Foundation

/// 支持的网络文件服务器协议。
enum ServerProtocol: String, Codable, CaseIterable, Hashable, Sendable {
    case smb
    case webdav
    case ftp

    var displayName: String {
        switch self {
        case .smb: "SMB"
        case .webdav: "WebDAV"
        case .ftp: "FTP"
        }
    }

    var isReadOnly: Bool {
        self == .ftp
    }
}

/// 服务器地址解析错误。
enum ServerAddressError: LocalizedError, Equatable, Sendable {
    case empty
    case missingScheme
    case unsupportedScheme(String)
    case missingHost
    case invalidPort
    case invalidFormat

    var errorDescription: String? {
        switch self {
        case .empty:
            String(localized: "请输入服务器地址。")
        case .missingScheme:
            String(localized: "请填写协议前缀，例如 smb://、http://、https://、webdav:// 或 ftp://。")
        case .unsupportedScheme(let scheme):
            String(localized: "不支持的协议“\(scheme)://”，仅支持 SMB、WebDAV 和 FTP。")
        case .missingHost:
            String(localized: "服务器地址缺少主机名或 IP 地址。")
        case .invalidPort:
            String(localized: "端口号无效，请输入 1 到 65535 之间的数字。")
        case .invalidFormat:
            String(localized: "服务器地址格式无效，请检查后重试。")
        }
    }
}

/// 解析并脱敏规范化后的服务器地址。
struct ParsedServerAddress: Equatable, Sendable {
    let protocolType: ServerProtocol
    /// 已规范化 scheme 且不含密码的挂载地址（SMB 已截断到共享根）。
    let mountURL: URL
    /// 仅 SMB URL 携带共享内相对子路径时非空（已解码且去除首尾 `/`）。
    let smbSubpath: String?
    /// 当次手工输入的内嵌用户名（仅用于当次 NetFS 调用）。
    let embeddedUsername: String?
    /// 当次手工输入的内嵌密码（仅用于当次 NetFS 调用，绝不持久化）。
    let embeddedPassword: String?
    /// 脱敏且人类可读的完整地址，用于界面展示、收藏和历史持久化。
    let sanitizedDisplayAddress: String
    /// 用于收藏与最近记录去重的规范化键（不含密码，省略协议默认端口）。
    let canonicalKey: String
}

/// 服务器地址解析与规范化工具（纯逻辑，无 UI 或网络依赖）。
enum ServerAddress {

    private struct SchemeSpec {
        let protocolType: ServerProtocol
        let normalizedScheme: String
        let defaultPort: Int
    }

    private static let pathSegmentAllowedCharacters: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/")
        return set
    }()

    private static let userAllowedCharacters: CharacterSet = {
        var set = CharacterSet.urlUserAllowed
        set.remove(charactersIn: ":/?#%@")
        return set
    }()

    static func parse(_ raw: String) -> Result<ParsedServerAddress, ServerAddressError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.empty)
        }

        guard let schemeRange = trimmed.range(of: "://") else {
            return .failure(.missingScheme)
        }

        let rawScheme = String(trimmed[..<schemeRange.lowerBound]).lowercased()
        guard !rawScheme.isEmpty else {
            return .failure(.missingScheme)
        }

        guard let spec = schemeSpec(for: rawScheme) else {
            return .failure(.unsupportedScheme(rawScheme))
        }

        let afterScheme = String(trimmed[schemeRange.upperBound...])
        // 丢弃 fragment，只保留 authority / path / query。
        let withoutFragment: String
        if let hashIndex = afterScheme.firstIndex(of: "#") {
            withoutFragment = String(afterScheme[..<hashIndex])
        } else {
            withoutFragment = afterScheme
        }

        let authorityEnd = withoutFragment.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? withoutFragment.endIndex
        let authority = String(withoutFragment[..<authorityEnd])
        let remainder = String(withoutFragment[authorityEnd...])

        guard !authority.isEmpty else {
            return .failure(.missingHost)
        }

        // 拆分可选 userinfo（取最后一个 '@'，兼容密码中包含 '@'）。
        let userinfoString: String?
        let hostPortString: String
        if let atIndex = authority.lastIndex(of: "@") {
            userinfoString = String(authority[..<atIndex])
            hostPortString = String(authority[authority.index(after: atIndex)...])
        } else {
            userinfoString = nil
            hostPortString = authority
        }

        var embeddedUsername: String?
        var embeddedPassword: String?
        if let userinfoString {
            if let colonIndex = userinfoString.firstIndex(of: ":") {
                let rawUser = String(userinfoString[..<colonIndex])
                let rawPass = String(userinfoString[userinfoString.index(after: colonIndex)...])
                let decodedUser = rawUser.removingPercentEncoding ?? rawUser
                let decodedPass = rawPass.removingPercentEncoding ?? rawPass
                embeddedUsername = decodedUser.isEmpty ? nil : decodedUser
                embeddedPassword = decodedPass.isEmpty ? nil : decodedPass
            } else {
                let decodedUser = userinfoString.removingPercentEncoding ?? userinfoString
                embeddedUsername = decodedUser.isEmpty ? nil : decodedUser
            }
        }

        // 解析主机（支持 IPv6 字面量）与显式端口校验。
        let hostLiteral: String
        let explicitPort: Int?
        switch parseHostAndPort(hostPortString) {
        case .success(let parsed):
            hostLiteral = parsed.hostLiteral
            explicitPort = parsed.port
        case .failure(let error):
            return .failure(error)
        }

        // 拆分路径与查询参数。
        let rawPath: String
        let rawQuery: String?
        if let qIndex = remainder.firstIndex(of: "?") {
            rawPath = String(remainder[..<qIndex])
            let queryPart = String(remainder[remainder.index(after: qIndex)...])
            rawQuery = queryPart.isEmpty ? nil : queryPart
        } else {
            rawPath = remainder
            rawQuery = nil
        }

        // 将路径按 '/' 分段并解码，保留人类可读文本并防止重复百分比编码。
        let decodedSegments = rawPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { segment -> String in
                let string = String(segment)
                return string.removingPercentEncoding ?? string
            }

        let mountSegments: [String]
        let smbSubpath: String?
        if spec.protocolType == .smb, let share = decodedSegments.first {
            mountSegments = [share]
            let tail = Array(decodedSegments.dropFirst())
            smbSubpath = tail.isEmpty ? nil : tail.joined(separator: "/")
        } else {
            mountSegments = decodedSegments
            smbSubpath = nil
        }

        let displayPath = decodedSegments.isEmpty
            ? ""
            : "/" + decodedSegments
                .map { encodeDisplayComponent($0) }
                .joined(separator: "/")
        let encodedMountPath = mountSegments.isEmpty
            ? ""
            : "/" + mountSegments
                .map { encodePathSegment($0) }
                .joined(separator: "/")

        let encodedUserPrefix: String
        let displayUserPrefix: String
        if let username = embeddedUsername {
            let encodedUser = username.addingPercentEncoding(withAllowedCharacters: userAllowedCharacters) ?? username
            encodedUserPrefix = "\(encodedUser)@"
            displayUserPrefix = "\(encodeDisplayComponent(username))@"
        } else {
            encodedUserPrefix = ""
            displayUserPrefix = ""
        }

        let explicitPortSuffix = explicitPort.map { ":\($0)" } ?? ""
        let canonicalPortSuffix: String
        if let explicitPort, explicitPort != spec.defaultPort {
            canonicalPortSuffix = ":\(explicitPort)"
        } else {
            canonicalPortSuffix = ""
        }

        let sanitizedQuerySuffix = rawQuery.map { "?\($0)" } ?? ""
        let mountQuerySuffix: String
        if let rawQuery {
            let encodedQuery = rawQuery.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? rawQuery
            // 如果原始 query 已包含有效百分比序列，优先保持原样避免把 %20 二次编码。
            let probe = URLComponents(string: "http://example.com?\(rawQuery)")
            mountQuerySuffix = (probe != nil) ? "?\(rawQuery)" : "?\(encodedQuery)"
        } else {
            mountQuerySuffix = ""
        }

        let mountURLString = "\(spec.normalizedScheme)://\(encodedUserPrefix)\(hostLiteral)\(explicitPortSuffix)\(encodedMountPath)\(mountQuerySuffix)"
        guard var components = URLComponents(string: mountURLString) else {
            return .failure(.invalidFormat)
        }
        // 强制确保挂载 URL 中绝不写入密码。
        components.password = nil
        guard let mountURL = components.url, mountURL.host != nil else {
            return .failure(.invalidFormat)
        }

        let sanitizedDisplayAddress = "\(spec.normalizedScheme)://\(displayUserPrefix)\(hostLiteral)\(explicitPortSuffix)\(displayPath)\(sanitizedQuerySuffix)"
        let canonicalHost = hostLiteral.lowercased()
        let canonicalKey = "\(spec.normalizedScheme)://\(displayUserPrefix)\(canonicalHost)\(canonicalPortSuffix)\(displayPath)\(sanitizedQuerySuffix)"

        return .success(
            ParsedServerAddress(
                protocolType: spec.protocolType,
                mountURL: mountURL,
                smbSubpath: smbSubpath,
                embeddedUsername: embeddedUsername,
                embeddedPassword: embeddedPassword,
                sanitizedDisplayAddress: sanitizedDisplayAddress,
                canonicalKey: canonicalKey
            )
        )
    }

    static func canonicalKey(for raw: String) -> String? {
        guard case .success(let parsed) = parse(raw) else { return nil }
        return parsed.canonicalKey
    }

    // MARK: - Helpers

    private static func schemeSpec(for lowercasedScheme: String) -> SchemeSpec? {
        switch lowercasedScheme {
        case "smb", "cifs":
            SchemeSpec(protocolType: .smb, normalizedScheme: "smb", defaultPort: 445)
        case "http", "webdav", "dav":
            SchemeSpec(protocolType: .webdav, normalizedScheme: "http", defaultPort: 80)
        case "https", "webdavs", "davs":
            SchemeSpec(protocolType: .webdav, normalizedScheme: "https", defaultPort: 443)
        case "ftp":
            SchemeSpec(protocolType: .ftp, normalizedScheme: "ftp", defaultPort: 21)
        default:
            nil
        }
    }

    private static func parseHostAndPort(_ input: String) -> Result<(hostLiteral: String, port: Int?), ServerAddressError> {
        guard !input.isEmpty else {
            return .failure(.missingHost)
        }

        if input.hasPrefix("[") {
            guard let closingBracket = input.firstIndex(of: "]") else {
                return .failure(.invalidFormat)
            }
            let inner = String(input[input.index(after: input.startIndex)..<closingBracket])
            guard !inner.isEmpty else {
                return .failure(.missingHost)
            }
            guard !inner.contains(where: { $0.isWhitespace }) else {
                return .failure(.invalidFormat)
            }
            let remainder = input[input.index(after: closingBracket)...]
            if remainder.isEmpty {
                return .success((hostLiteral: "[\(inner)]", port: nil))
            }
            guard remainder.hasPrefix(":") else {
                return .failure(.invalidFormat)
            }
            let portString = String(remainder.dropFirst())
            guard let port = parsePort(portString) else {
                return .failure(.invalidPort)
            }
            return .success((hostLiteral: "[\(inner)]", port: port))
        }

        if let colonIndex = input.firstIndex(of: ":") {
            let host = String(input[..<colonIndex])
            guard !host.isEmpty else {
                return .failure(.missingHost)
            }
            guard !host.contains(where: { $0.isWhitespace }) else {
                return .failure(.invalidFormat)
            }
            let rest = String(input[input.index(after: colonIndex)...])
            // 多冒号且未加方括号视为无效格式。
            guard !rest.contains(":") else {
                return .failure(.invalidFormat)
            }
            guard let port = parsePort(rest) else {
                return .failure(.invalidPort)
            }
            return .success((hostLiteral: host, port: port))
        }

        guard !input.contains(where: { $0.isWhitespace }) else {
            return .failure(.invalidFormat)
        }
        return .success((hostLiteral: input, port: nil))
    }

    private static func parsePort(_ string: String) -> Int? {
        guard !string.isEmpty,
              string.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(string),
              (1...65535).contains(port)
        else {
            return nil
        }
        return port
    }

    private static func encodePathSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowedCharacters) ?? segment
    }

    /// 保留空格与非 ASCII 字符可读性，仅对 URL 结构分隔符进行百分号编码，确保展示地址可幂等回解析。
    private static func encodeDisplayComponent(_ component: String) -> String {
        var result = ""
        result.reserveCapacity(component.utf8.count)
        for char in component {
            switch char {
            case ":": result.append("%3A")
            case "/": result.append("%2F")
            case "?": result.append("%3F")
            case "#": result.append("%23")
            case "%": result.append("%25")
            case "@": result.append("%40")
            default: result.append(char)
            }
        }
        return result
    }
}
