import Foundation

enum AgentBridgeError: LocalizedError, Sendable {
    case notConfigured
    case executableNotFound(String)
    case nonZeroExit(code: Int32, stderr: String)
    case emptyOutput
    case timeout
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "未配置 Agent CLI"
        case let .executableNotFound(name):
            return "未找到 Agent 命令「\(name)」，请确认已安装并在登录 shell 的 PATH 中可用"
        case let .nonZeroExit(code, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Agent 命令执行失败（退出码 \(code)）"
            }
            return "Agent 命令执行失败（退出码 \(code)）：\(String(trimmed.prefix(400)))"
        case .emptyOutput:
            return "Agent 未返回有效内容"
        case .timeout:
            return "Agent 执行超时，请重试或检查终端网络/登录状态"
        case .cancelled:
            return "已取消 Agent 任务"
        }
    }
}

private final class LockedProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var timedOut = false
    private var cancelled = false

    func setProcess(_ process: Process) {
        lock.lock()
        self.process = process
        let shouldTerminate = cancelled || timedOut
        lock.unlock()
        if shouldTerminate && process.isRunning {
            process.terminate()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let p = process
        lock.unlock()
        if let p, p.isRunning {
            p.terminate()
        }
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        let p = process
        lock.unlock()
        if let p, p.isRunning {
            p.terminate()
        }
    }

    func status() -> (cancelled: Bool, timedOut: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (cancelled, timedOut)
    }
}

/// Bridges VibeGit UI buttons to locally installed, already-authenticated Agent CLIs.
struct AgentBridge: Sendable {
    static func resolveLoginShell() -> String {
        if let envShell = ProcessInfo.processInfo.environment["SHELL"],
           !envShell.isEmpty,
           FileManager.default.isExecutableFile(atPath: envShell) {
            return envShell
        }
        return "/bin/zsh"
    }

    static func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func detectInstalledAgents() async -> [AgentPreset: AgentAvailability] {
        let shell = resolveLoginShell()
        let script = """
        for cmd in claude codex gemini; do
            printf "%s\\t%s\\n" "$cmd" "$(command -v "$cmd" 2>/dev/null || true)"
        done
        """
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.executableURL = URL(fileURLWithPath: shell)
                process.arguments = ["-l", "-c", script]
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                var map: [AgentPreset: AgentAvailability] = [
                    .claudeCode: AgentAvailability(preset: .claudeCode, executablePath: nil),
                    .codex: AgentAvailability(preset: .codex, executablePath: nil),
                    .gemini: AgentAvailability(preset: .gemini, executablePath: nil)
                ]

                do {
                    try process.run()
                    let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()

                    let output = String(data: outData, encoding: .utf8) ?? ""
                    for line in output.components(separatedBy: .newlines) {
                        let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                        guard parts.count == 2 else { continue }
                        let cmd = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                        let path = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !path.isEmpty else { continue }
                        switch cmd {
                        case "claude":
                            map[.claudeCode] = AgentAvailability(preset: .claudeCode, executablePath: path)
                        case "codex":
                            map[.codex] = AgentAvailability(preset: .codex, executablePath: path)
                        case "gemini":
                            map[.gemini] = AgentAvailability(preset: .gemini, executablePath: path)
                        default:
                            break
                        }
                    }
                } catch {
                    // Best-effort detection; leave map with nil paths.
                }

                continuation.resume(returning: map)
            }
        }
    }

    static func buildInteractiveShellCommand(prompt: String, config: AgentConfig) throws -> String {
        guard config.isInteractiveConfigured else {
            throw AgentBridgeError.notConfigured
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibegit-agent-prompt-\(UUID().uuidString).txt")
        try prompt.write(to: tempURL, atomically: true, encoding: .utf8)
        let quotedPath = shellSingleQuoted(tempURL.path)

        switch config.preset {
        case .none:
            try? FileManager.default.removeItem(at: tempURL)
            throw AgentBridgeError.notConfigured
        case .claudeCode:
            return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); claude \"$PROMPT\""
        case .codex:
            return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); codex \"$PROMPT\""
        case .gemini:
            return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); gemini -i \"$PROMPT\""
        case .custom:
            let template = config.customInteractiveCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !template.isEmpty else {
                try? FileManager.default.removeItem(at: tempURL)
                throw AgentBridgeError.notConfigured
            }
            if template.contains("{prompt_file}") {
                let substituted = template.replacingOccurrences(of: "{prompt_file}", with: quotedPath)
                return "\(substituted); rm -f \(quotedPath)"
            }
            if template.contains("{prompt_quoted}") {
                let substituted = template.replacingOccurrences(of: "{prompt_quoted}", with: "\"$PROMPT\"")
                return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); \(substituted)"
            }
            return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); \(template) \"$PROMPT\""
        }
    }

    func runHeadless(
        prompt: String,
        workingDirectory: String,
        config: AgentConfig,
        timeoutSeconds: TimeInterval = 90
    ) async throws -> String {
        guard config.isHeadlessConfigured else {
            throw AgentBridgeError.notConfigured
        }

        var tempPromptFile: URL?
        defer {
            if let tempPromptFile {
                try? FileManager.default.removeItem(at: tempPromptFile)
            }
        }

        let command: String
        var sendPromptViaStdin = true
        let fallbackName: String

        switch config.preset {
        case .none:
            throw AgentBridgeError.notConfigured
        case .claudeCode:
            command = "claude -p --output-format text"
            fallbackName = "claude"
        case .codex:
            command = "codex exec -"
            fallbackName = "codex"
        case .gemini:
            command = "gemini -p"
            fallbackName = "gemini"
        case .custom:
            let trimmed = config.customHeadlessCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw AgentBridgeError.notConfigured
            }
            if trimmed.contains("{prompt_file}") {
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("vibegit-agent-prompt-\(UUID().uuidString).txt")
                try prompt.write(to: tmp, atomically: true, encoding: .utf8)
                tempPromptFile = tmp
                command = trimmed.replacingOccurrences(of: "{prompt_file}", with: Self.shellSingleQuoted(tmp.path))
                sendPromptViaStdin = false
            } else {
                command = trimmed
            }
            fallbackName = trimmed.split(separator: " ").first.map(String.init) ?? trimmed
        }

        let shell = Self.resolveLoginShell()
        let box = LockedProcessBox()
        let promptData = sendPromptViaStdin ? Data(prompt.utf8) : nil

        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(timeoutSeconds, 1) * 1_000_000_000))
            if !Task.isCancelled {
                box.markTimedOut()
            }
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    let stdinPipe = Pipe()
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()

                    process.executableURL = URL(fileURLWithPath: shell)
                    process.arguments = ["-l", "-c", command]
                    if FileManager.default.fileExists(atPath: workingDirectory) {
                        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
                    }
                    process.standardInput = stdinPipe
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe

                    box.setProcess(process)

                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: AgentBridgeError.executableNotFound(fallbackName))
                        return
                    }

                    // Drain stdout and stderr concurrently to avoid pipe deadlocks.
                    let group = DispatchGroup()
                    final class DataBox: @unchecked Sendable {
                        var data = Data()
                    }
                    let outBox = DataBox()
                    let errBox = DataBox()

                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }

                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }

                    // Write prompt to stdin and close so CLI sees EOF.
                    if let promptData {
                        do {
                            try stdinPipe.fileHandleForWriting.write(contentsOf: promptData)
                        } catch {
                            // Process may have exited early; error handled below.
                        }
                    }
                    try? stdinPipe.fileHandleForWriting.close()

                    process.waitUntilExit()
                    group.wait()

                    let flags = box.status()
                    if flags.cancelled {
                        continuation.resume(throwing: AgentBridgeError.cancelled)
                        return
                    }
                    if flags.timedOut {
                        continuation.resume(throwing: AgentBridgeError.timeout)
                        return
                    }

                    let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
                    let stderr = String(data: errBox.data, encoding: .utf8) ?? ""

                    if process.terminationStatus == 127 {
                        continuation.resume(throwing: AgentBridgeError.executableNotFound(fallbackName))
                        return
                    }
                    if process.terminationStatus != 0 {
                        continuation.resume(throwing: AgentBridgeError.nonZeroExit(code: process.terminationStatus, stderr: stderr))
                        return
                    }
                    let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        continuation.resume(throwing: AgentBridgeError.emptyOutput)
                        return
                    }
                    continuation.resume(returning: trimmed)
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}
