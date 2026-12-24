import Darwin
import Foundation

// External process launcher & memory sampler for app-level scenarios.
// Launches ONLY the executable path passed via --exec, samples that child PID's
// phys_footprint / RSS / CPU externally, and terminates ONLY that child PID.
// Completion is signaled by the child atomically writing --wait-for-file (its own result JSON).
// Using an external footprint sampler + in-app completion/visibility timestamps avoids
// relying on CGWindowList visibility, which is restricted for other PIDs inside sandboxes.

private func ms(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

private func mb(_ bytes: UInt64) -> Double { Double(bytes) / 1_048_576.0 }

@main
enum LaunchProbe {
    static func main() {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let execPath = value("--exec") else {
            FileHandle.standardError.write(Data("LaunchProbe requires --exec <binary>\n".utf8))
            exit(2)
        }
        guard let waitForFile = value("--wait-for-file") else {
            FileHandle.standardError.write(Data("LaunchProbe requires --wait-for-file <child json path>\n".utf8))
            exit(2)
        }
        let settleSeconds = value("--settle-seconds").flatMap(Double.init) ?? 3.0
        let timeoutSeconds = value("--timeout").flatMap(Double.init) ?? 45.0

        // Fresh file per child process so an old result never triggers completion.
        try? FileManager.default.removeItem(atPath: waitForFile)

        var childArgs: [String] = [execPath]
        if let bench = value("--perf-bench") {
            childArgs.append("--perf-bench=\(bench)")
        }
        if let target = value("--perf-target") {
            childArgs.append("--perf-target=\(target)")
        }
        childArgs.append("--perf-out=\(waitForFile)")

        let logPath = value("--child-log") ?? (NSTemporaryDirectory() + "filemanage-bench-child.log")
        let envPairs = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, logPath, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)

        var pid: pid_t = 0
        var cArgs: [UnsafeMutablePointer<CChar>?] = childArgs.map { strdup($0) }
        cArgs.append(nil)
        defer { for p in cArgs where p != nil { free(p) } }
        var cEnv: [UnsafeMutablePointer<CChar>?] = envPairs.map { strdup($0) }
        cEnv.append(nil)
        defer { for p in cEnv where p != nil { free(p) } }

        let spawnT0 = ContinuousClock.now
        let rc = posix_spawn(&pid, execPath, &fileActions, nil, &cArgs, &cEnv)
        guard rc == 0 else {
            FileHandle.standardError.write(Data("posix_spawn failed with rc=\(rc) for \(execPath)\n".utf8))
            exit(2)
        }

        var reaped = false
        var childExitedEarly = false
        var exitStatus: Int32 = 0
        func checkChildExited() -> Bool {
            if reaped { return true }
            let r = waitpid(pid, &exitStatus, WNOHANG)
            if r == pid {
                reaped = true
                return true
            }
            return false
        }

        var peakFP: UInt64 = 0
        var peakRSS: UInt64 = 0
        var samples: [(t: ContinuousClock.Instant, fp: UInt64)] = []
        func sampleOnce() {
            let fp = fm_phys_footprint_bytes(pid)
            let rss = fm_resident_size_bytes(pid)
            peakFP = max(peakFP, fp)
            peakRSS = max(peakRSS, rss)
            samples.append((ContinuousClock.now, fp))
        }

        var fileSeen = false
        let deadline = spawnT0.advanced(by: .milliseconds(Int(timeoutSeconds * 1000)))
        while ContinuousClock.now < deadline {
            sampleOnce()
            if FileManager.default.fileExists(atPath: waitForFile),
               let attrs = try? FileManager.default.attributesOfItem(atPath: waitForFile),
               (attrs[.size] as? NSNumber)?.intValue ?? 0 > 0 {
                fileSeen = true
                break
            }
            if checkChildExited() {
                childExitedEarly = true
                break
            }
            usleep(4000)
        }

        if fileSeen && !childExitedEarly {
            // Keep sampling peak footprint & CPU during post-completion settle.
            let settleEnd = ContinuousClock.now.advanced(by: .milliseconds(Int(settleSeconds * 1000)))
            while ContinuousClock.now < settleEnd {
                sampleOnce()
                if checkChildExited() {
                    childExitedEarly = true
                    break
                }
                usleep(5000)
            }
        }

        var settledFPs: [Double] = []
        if !samples.isEmpty {
            let lastT = samples.last!.t
            let cutoff = lastT.advanced(by: .milliseconds(-1000))
            for s in samples where s.t >= cutoff {
                settledFPs.append(Double(s.fp))
            }
        }
        let avgSettledFP = settledFPs.isEmpty ? 0 : settledFPs.reduce(0, +) / Double(settledFPs.count)
        let cpuNsBeforeKill = childExitedEarly ? 0 : fm_cpu_time_ns(pid)
        let observedMs = ms(ContinuousClock.now - spawnT0)

        // Terminate ONLY our spawned child PID and reap it.
        if !reaped {
            kill(pid, SIGTERM)
            let termDeadline = ContinuousClock.now.advanced(by: .seconds(2))
            while ContinuousClock.now < termDeadline {
                if checkChildExited() { break }
                usleep(20000)
            }
            if !reaped {
                kill(pid, SIGKILL)
                _ = waitpid(pid, &exitStatus, 0)
                reaped = true
            }
        }

        let metrics: [String: Double] = [
            "peak_phys_footprint_mb": mb(peakFP),
            "settled_phys_footprint_mb": mb(UInt64(avgSettledFP)),
            "peak_rss_mb": mb(peakRSS),
            "child_cpu_ms_total": Double(cpuNsBeforeKill) / 1_000_000.0,
            "external_observed_total_ms": observedMs,
            "result_file_seen": fileSeen ? 1.0 : 0.0,
            "child_exited_early": childExitedEarly ? 1.0 : 0.0
        ]
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data = try! enc.encode(metrics)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))

        if !fileSeen {
            exit(3)
        }
    }
}
