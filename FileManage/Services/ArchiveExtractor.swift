import Foundation

enum ArchiveFormat: Sendable {
    case zip
    case tar
}

enum ArchiveError: LocalizedError {
    case unsupportedFormat(String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let name): String(localized: "“\(name)”不是支持的压缩格式（zip、tar、tar.gz、tgz、tar.bz2、tbz2、tar.xz）。")
        case .commandFailed(let message): message
        }
    }
}

/// 调用系统自带的 ditto / tar 解压，解压结果保留目录结构与文件属性。
enum ArchiveExtractor {

    private static let tarSuffixes = [
        ".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz"
    ]

    static func format(for url: URL) -> ArchiveFormat? {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".zip") { return .zip }
        if tarSuffixes.contains(where: { name.hasSuffix($0) }) { return .tar }
        return nil
    }

    static func canExtract(_ url: URL) -> Bool {
        format(for: url) != nil
    }

    /// 解压到指定目录。该方法会阻塞当前线程，应在后台任务中调用。
    static func extract(_ archive: URL, into directory: URL) throws {
        try extract(archive, into: directory, onProcess: nil)
    }

    /// 支持外部持有并终止子进程的解压方法。
    static func extract(
        _ archive: URL,
        into directory: URL,
        onProcess: ((Process) -> Void)?
    ) throws {
        guard let format = format(for: archive) else {
            throw ArchiveError.unsupportedFormat(archive.lastPathComponent)
        }

        let process = Process()
        let errorPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorPipe

        switch format {
        case .zip:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", archive.path, directory.path]
        case .tar:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xf", archive.path, "-C", directory.path]
        }

        onProcess?(process)
        try process.run()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            if process.terminationReason == .uncaughtSignal {
                throw CancellationError()
            }
            let message = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ArchiveError.commandFailed(
                message.isEmpty ? String(localized: "无法解压“\(archive.lastPathComponent)”。") : message
            )
        }
    }
}
