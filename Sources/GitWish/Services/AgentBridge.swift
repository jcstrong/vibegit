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

struct AgentCLIExecutionOutcome: Sendable {
    let command: String
    let exitCode: Int32?
    let stdout: String
    let stderr: String
    let error: AgentBridgeError?
}

/// Bridges GitWish UI buttons to locally installed, already-authenticated Agent CLIs.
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

    static func formatNonZeroExitDetail(stdout: String, stderr: String) -> String {
        let trimmedStdout = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedStderr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedStderr.isEmpty {
            return trimmedStdout
        }
        if trimmedStdout.isEmpty {
            return trimmedStderr
        }
        let nonEmptyStderrLines = trimmedStderr
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let onlyUnrecognizedModelNoise = !nonEmptyStderrLines.isEmpty &&
            nonEmptyStderrLines.allSatisfy { $0.contains("[claude-code:unrecognized_model]") }
        if onlyUnrecognizedModelNoise {
            return "\(trimmedStdout)\n\(trimmedStderr)"
        }
        return "\(trimmedStderr)\n\(trimmedStdout)"
    }

    static func detectInstalledAgents() async -> [AgentPreset: AgentAvailability] {
        let shell = resolveLoginShell()
        let script = """
        for cmd in claude agy opencode codex gemini; do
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

                var map: [AgentPreset: AgentAvailability] = Dictionary(
                    uniqueKeysWithValues: AgentPreset.detectableCases.map {
                        ($0, AgentAvailability(preset: $0, executablePath: nil))
                    }
                )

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
                        case "agy":
                            map[.antigravity] = AgentAvailability(preset: .antigravity, executablePath: path)
                        case "opencode":
                            map[.opencode] = AgentAvailability(preset: .opencode, executablePath: path)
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

    static func parseAvailableModels(output: String, for preset: AgentPreset) -> [AgentModelOption] {
        guard preset.supportsLiveModelDiscovery else {
            return preset.staticSuggestedModels
        }

        let cleanedOutput = output.replacingOccurrences(
            of: "\u{001B}\\[[0-9;]*[A-Za-z]",
            with: "",
            options: .regularExpression
        )

        var results: [AgentModelOption] = []
        var seen: Set<String> = []

        for rawLine in cleanedOutput.components(separatedBy: "\n") {
            let segment: String
            if rawLine.contains("\r") {
                segment = rawLine.components(separatedBy: "\r").last ?? rawLine
            } else {
                segment = rawLine
            }
            let line = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            switch preset {
            case .antigravity:
                if line.hasPrefix("Fetching") || line.hasPrefix("Error:") || line.hasPrefix("Usage:") {
                    continue
                }
                guard let firstWhitespace = line.rangeOfCharacter(from: .whitespaces) else {
                    if seen.insert(line).inserted {
                        results.append(AgentModelOption(id: line))
                    }
                    continue
                }
                let id = String(line[..<firstWhitespace.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let displayName = String(line[firstWhitespace.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, seen.insert(id).inserted else { continue }
                results.append(AgentModelOption(id: id, displayName: displayName))

            case .opencode:
                if line.hasPrefix("Error:") || line.rangeOfCharacter(from: .whitespaces) != nil {
                    continue
                }
                if seen.insert(line).inserted {
                    results.append(AgentModelOption(id: line))
                }

            case .none, .claudeCode, .codex, .gemini, .custom:
                break
            }
        }

        return results
    }

    static func fetchAvailableModels(
        for preset: AgentPreset,
        timeoutSeconds: TimeInterval = 15
    ) async throws -> [AgentModelOption] {
        let result = await fetchAvailableModelsDetailed(for: preset, timeoutSeconds: timeoutSeconds)
        if let error = result.outcome.error {
            throw error
        }
        return result.models
    }

    static func fetchAvailableModelsDetailed(
        for preset: AgentPreset,
        timeoutSeconds: TimeInterval = 15
    ) async -> (models: [AgentModelOption], outcome: AgentCLIExecutionOutcome) {
        guard preset.supportsLiveModelDiscovery else {
            return (
                preset.staticSuggestedModels,
                AgentCLIExecutionOutcome(command: "", exitCode: 0, stdout: "", stderr: "", error: nil)
            )
        }

        let command: String
        let fallbackName: String
        switch preset {
        case .antigravity:
            command = "agy models"
            fallbackName = "agy"
        case .opencode:
            command = "opencode models"
            fallbackName = "opencode"
        case .none, .claudeCode, .codex, .gemini, .custom:
            return (
                preset.staticSuggestedModels,
                AgentCLIExecutionOutcome(command: "", exitCode: 0, stdout: "", stderr: "", error: nil)
            )
        }

        let shell = resolveLoginShell()
        let box = LockedProcessBox()

        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(timeoutSeconds, 1) * 1_000_000_000))
            if !Task.isCancelled {
                box.markTimedOut()
            }
        }
        defer { timeoutTask.cancel() }

        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()

                    process.executableURL = URL(fileURLWithPath: shell)
                    process.arguments = ["-l", "-c", command]
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe

                    box.setProcess(process)

                    do {
                        try process.run()
                    } catch {
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: nil,
                            stdout: "",
                            stderr: "",
                            error: .executableNotFound(fallbackName)
                        ))
                        return
                    }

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

                    process.waitUntilExit()
                    group.wait()

                    let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
                    let stderr = String(data: errBox.data, encoding: .utf8) ?? ""
                    let exitCode = process.terminationStatus

                    let flags = box.status()
                    if flags.cancelled {
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: exitCode,
                            stdout: stdout,
                            stderr: stderr,
                            error: .cancelled
                        ))
                        return
                    }
                    if flags.timedOut {
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: exitCode,
                            stdout: stdout,
                            stderr: stderr,
                            error: .timeout
                        ))
                        return
                    }

                    if exitCode == 127 {
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: exitCode,
                            stdout: stdout,
                            stderr: stderr,
                            error: .executableNotFound(fallbackName)
                        ))
                        return
                    }
                    if exitCode != 0 {
                        let detail = Self.formatNonZeroExitDetail(stdout: stdout, stderr: stderr)
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: exitCode,
                            stdout: stdout,
                            stderr: stderr,
                            error: .nonZeroExit(code: exitCode, stderr: detail)
                        ))
                        return
                    }

                    continuation.resume(returning: AgentCLIExecutionOutcome(
                        command: command,
                        exitCode: exitCode,
                        stdout: stdout,
                        stderr: stderr,
                        error: nil
                    ))
                }
            }
        } onCancel: {
            box.cancel()
        }

        if outcome.error != nil {
            return ([], outcome)
        }
        let parsed = Self.parseAvailableModels(output: outcome.stdout, for: preset)
        return (parsed, outcome)
    }

    private static func effortFlagValue(for effort: AgentThinkingEffort, allowNone: Bool) -> String? {
        switch effort {
        case .cliDefault: return nil
        case .none: return allowNone ? "none" : "low"
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        }
    }

    static func buildHeadlessCommand(
        config: AgentConfig,
        taskKind: AgentTaskKind = .commitMessage,
        promptFilePath: String? = nil
    ) throws -> (command: String, fallbackName: String, sendViaStdin: Bool) {
        guard config.isHeadlessConfigured else {
            throw AgentBridgeError.notConfigured
        }

        let model = config.effectiveModel(for: taskKind)
        let configuredEffort = config.effectiveEffort(for: taskKind)

        switch config.preset {
        case .none:
            throw AgentBridgeError.notConfigured
        case .claudeCode:
            var parts = ["claude", "-p", "--output-format", "text", "--no-session-persistence"]
            if !model.isEmpty {
                parts += ["--model", shellSingleQuoted(model)]
            }
            if let effort = effortFlagValue(for: configuredEffort, allowNone: false) {
                parts += ["--effort", effort]
            }
            return (parts.joined(separator: " "), "claude", true)
        case .antigravity:
            var parts = ["agy", "--output-format", "text", "--disable-slash-commands"]
            if !model.isEmpty {
                parts += ["--model", shellSingleQuoted(model)]
            }
            if let effort = effortFlagValue(for: configuredEffort, allowNone: true) {
                parts += ["--effort", effort]
            }
            parts.append("-p=\"$(cat)\"")
            return (parts.joined(separator: " "), "agy", true)
        case .opencode:
            var parts = ["opencode", "run", "--archived"]
            if !model.isEmpty {
                parts += ["-m", shellSingleQuoted(model)]
            }
            return (parts.joined(separator: " "), "opencode", true)
        case .codex:
            var parts = ["codex", "exec", "-"]
            if !model.isEmpty {
                parts += ["-m", shellSingleQuoted(model)]
            }
            if let effort = effortFlagValue(for: configuredEffort, allowNone: false) {
                parts += ["-c", "model_reasoning_effort=\(effort)"]
            }
            return (parts.joined(separator: " "), "codex", true)
        case .gemini:
            var parts = ["gemini", "-p"]
            if !model.isEmpty {
                parts += ["-m", shellSingleQuoted(model)]
            }
            return (parts.joined(separator: " "), "gemini", true)
        case .custom:
            var trimmed = config.customHeadlessCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw AgentBridgeError.notConfigured
            }
            if !model.isEmpty {
                trimmed = trimmed.replacingOccurrences(of: "{model}", with: shellSingleQuoted(model))
            }
            let effortStr = effortFlagValue(for: configuredEffort, allowNone: true) ?? ""
            trimmed = trimmed.replacingOccurrences(of: "{effort}", with: effortStr)
            let fallbackName = trimmed.split(separator: " ").first.map(String.init) ?? trimmed
            if trimmed.contains("{prompt_file}"), let promptFilePath {
                return (
                    trimmed.replacingOccurrences(of: "{prompt_file}", with: shellSingleQuoted(promptFilePath)),
                    fallbackName,
                    false
                )
            }
            return (trimmed, fallbackName, true)
        }
    }

    static func buildInteractiveShellCommand(
        prompt: String,
        config: AgentConfig,
        taskKind: AgentTaskKind = .conflictResolution
    ) throws -> String {
        guard config.isInteractiveConfigured else {
            throw AgentBridgeError.notConfigured
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-agent-prompt-\(UUID().uuidString).txt")
        try prompt.write(to: tempURL, atomically: true, encoding: .utf8)
        let quotedPath = shellSingleQuoted(tempURL.path)
        let model = config.effectiveModel(for: taskKind)
        let configuredEffort = config.effectiveEffort(for: taskKind)

        switch config.preset {
        case .none:
            try? FileManager.default.removeItem(at: tempURL)
            throw AgentBridgeError.notConfigured
        case .claudeCode:
            var parts = ["claude"]
            if !model.isEmpty { parts += ["--model", shellSingleQuoted(model)] }
            if let effort = effortFlagValue(for: configuredEffort, allowNone: false) {
                parts += ["--effort", effort]
            }
            parts.append("\"$PROMPT\"")
            return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); \(parts.joined(separator: " "))"
        case .antigravity:
            var parts = ["agy"]
            if !model.isEmpty { parts += ["--model", shellSingleQuoted(model)] }
            if let effort = effortFlagValue(for: configuredEffort, allowNone: true) {
                parts += ["--effort", effort]
            }
            parts += ["-i", "\"$PROMPT\""]
            return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); \(parts.joined(separator: " "))"
        case .opencode:
            return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); opencode --prompt \"$PROMPT\""
        case .codex:
            var parts = ["codex"]
            if !model.isEmpty { parts += ["-m", shellSingleQuoted(model)] }
            if let effort = effortFlagValue(for: configuredEffort, allowNone: false) {
                parts += ["-c", "model_reasoning_effort=\(effort)"]
            }
            parts.append("\"$PROMPT\"")
            return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); \(parts.joined(separator: " "))"
        case .gemini:
            var parts = ["gemini"]
            if !model.isEmpty { parts += ["-m", shellSingleQuoted(model)] }
            parts += ["-i", "\"$PROMPT\""]
            return "PROMPT=\"$(cat \(quotedPath))\"; rm -f \(quotedPath); \(parts.joined(separator: " "))"
        case .custom:
            var template = config.customInteractiveCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !template.isEmpty else {
                try? FileManager.default.removeItem(at: tempURL)
                throw AgentBridgeError.notConfigured
            }
            if !model.isEmpty {
                template = template.replacingOccurrences(of: "{model}", with: shellSingleQuoted(model))
            }
            let effortStr = effortFlagValue(for: configuredEffort, allowNone: true) ?? ""
            template = template.replacingOccurrences(of: "{effort}", with: effortStr)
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
        taskKind: AgentTaskKind = .commitMessage,
        extraEnv: [String: String] = [:],
        timeoutSeconds: TimeInterval = 90
    ) async throws -> String {
        let outcome = await runHeadlessDetailed(
            prompt: prompt,
            workingDirectory: workingDirectory,
            config: config,
            taskKind: taskKind,
            extraEnv: extraEnv,
            timeoutSeconds: timeoutSeconds
        )
        if let error = outcome.error {
            throw error
        }
        return outcome.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func runHeadlessDetailed(
        prompt: String,
        workingDirectory: String,
        config: AgentConfig,
        taskKind: AgentTaskKind = .commitMessage,
        extraEnv: [String: String] = [:],
        timeoutSeconds: TimeInterval = 90,
        onOutputSnapshot: (@Sendable (String) -> Void)? = nil
    ) async -> AgentCLIExecutionOutcome {
        guard config.isHeadlessConfigured else {
            return AgentCLIExecutionOutcome(command: "", exitCode: nil, stdout: "", stderr: "", error: .notConfigured)
        }

        var tempPromptFile: URL?
        defer {
            if let tempPromptFile {
                try? FileManager.default.removeItem(at: tempPromptFile)
            }
        }

        let promptFilePath: String?
        if config.preset == .custom && config.customHeadlessCommand.contains("{prompt_file}") {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("gitwish-agent-prompt-\(UUID().uuidString).txt")
            do {
                try prompt.write(to: tmp, atomically: true, encoding: .utf8)
            } catch {
                return AgentCLIExecutionOutcome(
                    command: config.customHeadlessCommand,
                    exitCode: nil,
                    stdout: "",
                    stderr: error.localizedDescription,
                    error: .nonZeroExit(code: -1, stderr: "写入临时 Prompt 文件失败：\(error.localizedDescription)")
                )
            }
            tempPromptFile = tmp
            promptFilePath = tmp.path
        } else {
            promptFilePath = nil
        }

        let built: (command: String, fallbackName: String, sendViaStdin: Bool)
        do {
            built = try Self.buildHeadlessCommand(config: config, taskKind: taskKind, promptFilePath: promptFilePath)
        } catch let error as AgentBridgeError {
            return AgentCLIExecutionOutcome(command: "", exitCode: nil, stdout: "", stderr: "", error: error)
        } catch {
            return AgentCLIExecutionOutcome(command: "", exitCode: nil, stdout: "", stderr: error.localizedDescription, error: .notConfigured)
        }

        let command = built.command
        let fallbackName = built.fallbackName
        let sendPromptViaStdin = built.sendViaStdin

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

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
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
                    if !extraEnv.isEmpty {
                        var env = ProcessInfo.processInfo.environment
                        for (k, v) in extraEnv {
                            env[k] = v
                        }
                        process.environment = env
                    }
                    process.standardInput = stdinPipe
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe

                    box.setProcess(process)

                    do {
                        try process.run()
                    } catch {
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: nil,
                            stdout: "",
                            stderr: "",
                            error: .executableNotFound(fallbackName)
                        ))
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
                        if let onOutputSnapshot {
                            let handle = stdoutPipe.fileHandleForReading
                            var lastEmitted = ""
                            while true {
                                let chunk = handle.availableData
                                if chunk.isEmpty { break }
                                outBox.data.append(chunk)
                                var decoded = String(decoding: outBox.data, as: UTF8.self)
                                // Drop trailing U+FFFD if a multi-byte UTF-8 character is split across chunks.
                                while decoded.hasSuffix("\u{FFFD}") {
                                    decoded.removeLast()
                                }
                                if !decoded.isEmpty && decoded != lastEmitted {
                                    lastEmitted = decoded
                                    onOutputSnapshot(decoded)
                                }
                            }
                        } else {
                            outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        }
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

                    let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
                    let stderr = String(data: errBox.data, encoding: .utf8) ?? ""
                    let exitCode = process.terminationStatus

                    let flags = box.status()
                    if flags.cancelled {
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: exitCode,
                            stdout: stdout,
                            stderr: stderr,
                            error: .cancelled
                        ))
                        return
                    }
                    if flags.timedOut {
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: exitCode,
                            stdout: stdout,
                            stderr: stderr,
                            error: .timeout
                        ))
                        return
                    }

                    if exitCode == 127 {
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: exitCode,
                            stdout: stdout,
                            stderr: stderr,
                            error: .executableNotFound(fallbackName)
                        ))
                        return
                    }
                    if exitCode != 0 {
                        let detail = Self.formatNonZeroExitDetail(stdout: stdout, stderr: stderr)
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: exitCode,
                            stdout: stdout,
                            stderr: stderr,
                            error: .nonZeroExit(code: exitCode, stderr: detail)
                        ))
                        return
                    }
                    let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        continuation.resume(returning: AgentCLIExecutionOutcome(
                            command: command,
                            exitCode: exitCode,
                            stdout: stdout,
                            stderr: stderr,
                            error: .emptyOutput
                        ))
                        return
                    }
                    continuation.resume(returning: AgentCLIExecutionOutcome(
                        command: command,
                        exitCode: exitCode,
                        stdout: stdout,
                        stderr: stderr,
                        error: nil
                    ))
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}
