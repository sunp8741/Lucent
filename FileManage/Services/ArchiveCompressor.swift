import Foundation

/// 使用系统 zip 命令把文件/文件夹打包为 zip。
/// 压缩包与源文件放在同一目录：单个项目以其名称命名，多选时统一命名为「归档」。
enum ArchiveCompressor {

    static func suggestedName(for urls: [URL]) -> String {
        guard urls.count == 1, let url = urls.first else { return String(localized: "归档.zip") }

        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)

        let base: String
        if isDirectory.boolValue || url.pathExtension.isEmpty {
            base = url.lastPathComponent
        } else {
            base = (url.lastPathComponent as NSString).deletingPathExtension
        }
        return base + ".zip"
    }

    /// 生成不冲突的目标路径：alpha.zip、alpha 2.zip、alpha 3.zip。
    static func uniqueDestination(for urls: [URL], in directory: URL) -> URL {
        let name = suggestedName(for: urls)
        let base = (name as NSString).deletingPathExtension
        let fileManager = FileManager.default

        var index = 1
        var candidate = directory.appendingPathComponent(name)
        while fileManager.fileExists(atPath: candidate.path) {
            index += 1
            candidate = directory.appendingPathComponent("\(base) \(index).zip")
        }
        return candidate
    }

    /// 压缩到指定路径。会阻塞当前线程，应在后台任务中调用。
    static func compress(_ urls: [URL], to destination: URL) throws {
        try compress(urls, to: destination, onProcess: nil)
    }

    /// 支持外部持有并终止子进程的压缩方法。
    static func compress(
        _ urls: [URL],
        to destination: URL,
        onProcess: ((Process) -> Void)?
    ) throws {
        guard let directory = urls.first?.deletingLastPathComponent() else { return }

        let process = Process()
        let errorPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-qr", destination.path] + urls.map(\.lastPathComponent)
        process.currentDirectoryURL = directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorPipe

        onProcess?(process)
        try process.run()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: destination)
            if process.terminationReason == .uncaughtSignal {
                throw CancellationError()
            }
            let message = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ArchiveError.commandFailed(message.isEmpty ? String(localized: "无法创建压缩包。") : message)
        }
    }
}
