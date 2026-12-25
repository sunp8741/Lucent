import Darwin
import Foundation
import NetFS

/// 一次网络挂载请求（仅携带当次调用所需凭据，绝不持久化密码）。
struct NetworkMountRequest: Equatable, Sendable {
    let parsed: ParsedServerAddress
}

/// 网络挂载错误类型（面向用户的简体中文说明）。
enum NetworkMountError: LocalizedError, Equatable, Sendable {
    case cancelled
    case authenticationFailed
    case hostUnreachable
    case connectionRefused
    case timedOut
    case notFound
    case unsupportedProtocol
    case emptyMountPoints
    case systemError(code: Int32, message: String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            String(localized: "已取消连接。")
        case .authenticationFailed:
            String(localized: "认证失败，请检查用户名和密码。")
        case .hostUnreachable:
            String(localized: "无法访问服务器，请检查地址与网络连接。")
        case .connectionRefused:
            String(localized: "服务器拒绝了连接，请确认对应服务已开启。")
        case .timedOut:
            String(localized: "连接超时，请稍后重试。")
        case .notFound:
            String(localized: "未找到服务器或指定的共享路径。")
        case .unsupportedProtocol:
            String(localized: "系统不支持该连接协议。")
        case .emptyMountPoints:
            String(localized: "服务器已响应，但未返回可用的挂载路径。")
        case .systemError(let code, let message):
            message.isEmpty
                ? String(localized: "无法连接到服务器（错误码 \(code)）。")
                : String(localized: "无法连接到服务器：\(message)（错误码 \(code)）")
        }
    }
}

/// 线程安全、幂等的挂载取消句柄。
final class NetworkMountCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let cancelHandler: @Sendable () -> Void

    init(cancelHandler: @escaping @Sendable () -> Void) {
        self.cancelHandler = cancelHandler
    }

    func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        lock.unlock()
        cancelHandler()
    }
}

/// 抽象挂载接口，便于状态机脱离真实网络与 NetFS 进行单元测试。
protocol NetworkMounting: Sendable {
    func startMount(
        request: NetworkMountRequest,
        completion: @escaping @Sendable (Result<[URL], NetworkMountError>) -> Void
    ) -> NetworkMountCancellation?
}

/// 基于 macOS 原生 NetFS.framework 的异步挂载实现。
final class NetFSNetworkMounter: NetworkMounting, Sendable {

    private final class AsyncRequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var requestID: AsyncRequestID?
        private var isCompleted = false
        private var isCancelled = false

        func setRequestID(_ id: AsyncRequestID?) {
            lock.lock()
            if isCompleted {
                // 挂载已完成，绝不可对已结束句柄调用 NetFSMountURLCancel。
                lock.unlock()
                return
            }
            if isCancelled {
                lock.unlock()
                if let id {
                    _ = NetFSMountURLCancel(id)
                }
                return
            }
            requestID = id
            lock.unlock()
        }

        func markFinished() {
            lock.lock()
            isCompleted = true
            requestID = nil
            lock.unlock()
        }

        func takeForCancel() -> AsyncRequestID? {
            lock.lock()
            defer { lock.unlock() }
            guard !isCompleted, !isCancelled else { return nil }
            isCancelled = true
            let current = requestID
            requestID = nil
            return current
        }
    }

    private let callbackQueue: DispatchQueue

    init(callbackQueue: DispatchQueue = DispatchQueue(label: "dev.sunpeng.FileManage.NetFS", qos: .userInitiated)) {
        self.callbackQueue = callbackQueue
    }

    func startMount(
        request: NetworkMountRequest,
        completion: @escaping @Sendable (Result<[URL], NetworkMountError>) -> Void
    ) -> NetworkMountCancellation? {
        let openOptions = NSMutableDictionary()
        // 允许回环地址挂载（如本机端口转发），且不设置 kNAUIOptionKey 抑制系统认证与共享选择弹窗。
        openOptions[kNetFSAllowLoopbackKey as String] = true

        let state = AsyncRequestBox()
        var requestID: AsyncRequestID?

        let syncStatus = NetFSMountURLAsync(
            request.parsed.mountURL as CFURL,
            nil,
            request.parsed.embeddedUsername as CFString?,
            request.parsed.embeddedPassword as CFString?,
            openOptions,
            nil,
            &requestID,
            callbackQueue
        ) { status, _, mountpoints in
            state.markFinished()
            if status != 0 {
                completion(.failure(Self.mapStatusError(status)))
                return
            }
            let urls = (mountpoints as NSArray?)?
                .compactMap { $0 as? String }
                .filter { !$0.isEmpty }
                .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? []
            if urls.isEmpty {
                completion(.failure(.emptyMountPoints))
            } else {
                completion(.success(urls))
            }
        }

        if syncStatus != 0 {
            state.markFinished()
            callbackQueue.async {
                completion(.failure(Self.mapStatusError(syncStatus)))
            }
            return nil
        }

        state.setRequestID(requestID)
        return NetworkMountCancellation {
            if let id = state.takeForCancel() {
                _ = NetFSMountURLCancel(id)
            }
        }
    }

    /// 将 POSIX errno / Carbon OSStatus 映射为语义化挂载错误。
    static func mapStatusError(_ status: Int32) -> NetworkMountError {
        switch status {
        case ECANCELED, -128: // -128 == userCanceledErr
            return .cancelled
        case EAUTH, EACCES:
            return .authenticationFailed
        case EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN:
            return .hostUnreachable
        case ECONNREFUSED:
            return .connectionRefused
        case ETIMEDOUT:
            return .timedOut
        case ENOENT, ENXIO:
            return .notFound
        case EPROTONOSUPPORT, ENOTSUP:
            return .unsupportedProtocol
        default:
            let message: String
            if status > 0 {
                message = NSError(domain: NSPOSIXErrorDomain, code: Int(status)).localizedDescription
            } else {
                let nsError = NSError(domain: NSOSStatusErrorDomain, code: Int(status))
                message = nsError.localizedDescription
            }
            return .systemError(code: status, message: message)
        }
    }
}
