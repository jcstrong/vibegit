import Foundation
import AppKit
import Darwin

enum RunPortProcessManager {
    /// Returns PIDs currently listening on the given local TCP port, excluding VibeGit itself.
    static func listeningPIDs(on port: Int) async -> [pid_t] {
        guard port > 0, port <= 65535 else { return [] }
        let output = await runUtility(
            executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"]
        )
        let selfPID = getpid()
        var unique: [pid_t] = []
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let pid = Int32(trimmed), pid > 1, pid != selfPID else { continue }
            if !unique.contains(pid) {
                unique.append(pid)
            }
        }
        return unique
    }

    /// Fast non-blocking TCP connect probe to check whether `127.0.0.1:<port>` is accepting connections.
    static func isPortListening(_ port: Int) async -> Bool {
        guard port > 0, port <= 65535 else { return false }
        return await Task.detached(priority: .utility) {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { close(fd) }

            let flags = fcntl(fd, F_GETFL, 0)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(port).bigEndian)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")

            let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }

            if connectResult == 0 {
                return true
            }
            if errno != EINPROGRESS {
                return false
            }

            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let pollResult = poll(&pfd, 1, 150)
            guard pollResult > 0 else { return false }

            var socketError: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &len) == 0 else {
                return false
            }
            return socketError == 0
        }.value
    }

    /// Gracefully stops processes listening on `port`: SIGTERM -> wait -> SIGKILL survivors.
    /// Returns `true` when the port is free afterward.
    @discardableResult
    static func gracefulStopPort(
        _ port: Int,
        timeoutSeconds: Int = 3,
        log: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        let initialPIDs = await listeningPIDs(on: port)
        guard !initialPIDs.isEmpty else {
            return true
        }

        let pidList = initialPIDs.map(String.init).joined(separator: ", ")
        log("检测到端口 :\(port) 被占用 (PID: \(pidList))，正在发送 SIGTERM...")
        for pid in initialPIDs {
            _ = kill(pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(TimeInterval(max(1, timeoutSeconds)))
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            let remaining = await listeningPIDs(on: port)
            if remaining.isEmpty {
                log("端口 :\(port) 已释放")
                return true
            }
        }

        let survivors = await listeningPIDs(on: port)
        if !survivors.isEmpty {
            let survivorList = survivors.map(String.init).joined(separator: ", ")
            log("端口 :\(port) 仍被占用 (PID: \(survivorList))，正在强制结束 (SIGKILL)...")
            for pid in survivors {
                _ = kill(pid, SIGKILL)
            }
            try? await Task.sleep(for: .milliseconds(200))
        }

        let finalRemaining = await listeningPIDs(on: port)
        if finalRemaining.isEmpty {
            log("端口 :\(port) 已释放")
            return true
        }
        log("警告：端口 :\(port) 仍未能释放")
        return false
    }

    /// Gracefully stops a macOS `.app` bundle or named process matching `name`.
    static func gracefulStopProcessName(
        _ name: String,
        timeoutSeconds: Int = 3,
        log: @escaping @Sendable (String) -> Void
    ) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if trimmed.lowercased().hasSuffix(".app") {
            let appBaseName = (trimmed as NSString).deletingPathExtension
            let terminatedCount = await MainActor.run { () -> Int in
                let selfPID = getpid()
                let apps = NSWorkspace.shared.runningApplications.filter { app in
                    guard app.processIdentifier != selfPID else { return false }
                    let localizedMatch = app.localizedName?.caseInsensitiveCompare(appBaseName) == .orderedSame
                    let bundleMatch = app.bundleURL?.lastPathComponent.caseInsensitiveCompare(trimmed) == .orderedSame
                    return localizedMatch || bundleMatch
                }
                for app in apps {
                    app.terminate()
                }
                return apps.count
            }

            guard terminatedCount > 0 else { return }
            log("正在请求退出应用 \(trimmed)（\(terminatedCount) 个实例）...")
            let deadline = Date().addingTimeInterval(TimeInterval(max(1, timeoutSeconds)))
            while Date() < deadline {
                try? await Task.sleep(for: .milliseconds(200))
                let stillRunning = await MainActor.run { () -> Bool in
                    let selfPID = getpid()
                    return NSWorkspace.shared.runningApplications.contains { app in
                        guard app.processIdentifier != selfPID, !app.isTerminated else { return false }
                        let localizedMatch = app.localizedName?.caseInsensitiveCompare(appBaseName) == .orderedSame
                        let bundleMatch = app.bundleURL?.lastPathComponent.caseInsensitiveCompare(trimmed) == .orderedSame
                        return localizedMatch || bundleMatch
                    }
                }
                if !stillRunning {
                    log("应用 \(trimmed) 已退出")
                    return
                }
            }

            await MainActor.run {
                let selfPID = getpid()
                for app in NSWorkspace.shared.runningApplications where app.processIdentifier != selfPID && !app.isTerminated {
                    let localizedMatch = app.localizedName?.caseInsensitiveCompare(appBaseName) == .orderedSame
                    let bundleMatch = app.bundleURL?.lastPathComponent.caseInsensitiveCompare(trimmed) == .orderedSame
                    if localizedMatch || bundleMatch {
                        app.forceTerminate()
                    }
                }
            }
            log("已强制退出应用 \(trimmed)")
            return
        }

        let matchedPIDs = await findPIDsMatching(name: trimmed)
        guard !matchedPIDs.isEmpty else { return }

        let pidList = matchedPIDs.map(String.init).joined(separator: ", ")
        log("检测到进程 \(trimmed) (PID: \(pidList))，正在发送 SIGTERM...")
        for pid in matchedPIDs {
            _ = kill(pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(TimeInterval(max(1, timeoutSeconds)))
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            let remaining = await findPIDsMatching(name: trimmed)
            if remaining.isEmpty {
                log("进程 \(trimmed) 已停止")
                return
            }
        }

        let survivors = await findPIDsMatching(name: trimmed)
        if !survivors.isEmpty {
            for pid in survivors {
                _ = kill(pid, SIGKILL)
            }
            log("已强制停止进程 \(trimmed)")
        }
    }

    private static func findPIDsMatching(name: String) async -> [pid_t] {
        let output = await runUtility(executable: "/usr/bin/pgrep", arguments: ["-f", name])
        let selfPID = getpid()
        var results: [pid_t] = []
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let pid = Int32(trimmed), pid > 1, pid != selfPID else { continue }
            if !results.contains(pid) {
                results.append(pid)
            }
        }
        return results
    }

    private static func runUtility(executable: String, arguments: [String]) async -> String {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return String(data: data, encoding: .utf8) ?? ""
            } catch {
                return ""
            }
        }.value
    }
}
