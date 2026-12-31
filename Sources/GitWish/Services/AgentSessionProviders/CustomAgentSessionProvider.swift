import Foundation

private final class CustomProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var timedOut = false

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

struct CustomAgentSessionProvider: AgentSessionProvider {
    let config: CustomAgentSessionSourceConfig
    let homeDirectory: URL
    let timeoutSeconds: TimeInterval

    var id: String { "custom:\(config.id.uuidString)" }
    let source: AgentSessionSource = .custom
    var displayName: String { config.effectiveName }
    var executableOverride: String? { nil }
    var dataDirectoryOverride: URL? { nil }

    init(
        config: CustomAgentSessionSourceConfig,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        timeoutSeconds: TimeInterval = 10
    ) {
        self.config = config
        self.homeDirectory = homeDirectory
        self.timeoutSeconds = timeoutSeconds
    }

    func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
        let rawListCmd = config.listCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawListCmd.isEmpty else {
            throw AgentSessionProviderError.formatChanged(reason: "未配置 list 命令")
        }

        let resolvedCmd = substituteCommand(rawListCmd, cwd: query.directory, sessionID: nil)
        let stdout = try await runShellCommand(resolvedCmd, workingDirectory: query.directory)
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return []
        }

        return try Self.parseSessionsJSON(
            data: Data(trimmed.utf8),
            fallbackDirectory: query.directory,
            targetDirectory: query.directory,
            includeSubdirectories: query.includeSubdirectories,
            homeDirectory: homeDirectory,
            limit: query.limit,
            groupID: id
        )
    }

    func resumeCommand(for item: AgentSessionItem) -> String {
        let template = config.resumeCommandTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let quotedID = AgentBridge.shellSingleQuoted(item.sessionID)
        guard !template.isEmpty else {
            return quotedID
        }
        if template.contains("{id}") || template.contains("{cwd}") {
            let replaced = substituteCommand(template, cwd: item.directory, sessionID: item.sessionID)
            if template.contains("{id}") {
                return replaced
            }
            return "\(replaced) \(quotedID)"
        }
        return "\(template) \(quotedID)"
    }

    func newSessionCommand(in directory: String) -> String {
        let template = config.newCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.isEmpty else {
            return ""
        }
        return substituteCommand(template, cwd: directory, sessionID: nil)
    }

    func editedFilePaths(
        for item: AgentSessionItem,
        since: Date?,
        directory: String,
        candidateRelativePaths: Set<String>
    ) async -> Set<String> {
        await editedFilePaths(
            for: item,
            since: since,
            sinceByRelativePath: [:],
            directory: directory,
            candidateRelativePaths: candidateRelativePaths
        )
    }

    func editedFilePaths(
        for item: AgentSessionItem,
        since: Date?,
        sinceByRelativePath: [String: Date],
        directory: String,
        candidateRelativePaths: Set<String>
    ) async -> Set<String> {
        guard let rawJSON = item.extra["editedFiles"],
              let data = rawJSON.data(using: .utf8),
              let rawPaths = try? JSONDecoder().decode([String].self, from: data),
              !rawPaths.isEmpty else {
            return []
        }

        let filter = AgentSessionEditedFileFilter(
            repoDirectory: directory,
            homeDirectory: homeDirectory,
            candidateRelativePaths: candidateRelativePaths,
            since: since,
            sinceByRelativePath: sinceByRelativePath
        )

        var matched: Set<String> = []
        for rawPath in rawPaths {
            let unwrapped = AgentSessionPathMatcher.unwrapPossibleJSONString(rawPath)
            guard !unwrapped.isEmpty else { continue }
            var resolved: String?
            if !unwrapped.hasPrefix("/") && !unwrapped.hasPrefix("~") && !unwrapped.lowercased().hasPrefix("file://") && !item.directory.isEmpty {
                let trimmed = unwrapped.hasPrefix("./") ? String(unwrapped.dropFirst(2)) : unwrapped
                let base = AgentSessionPathMatcher.stripTrailingSlash(item.directory)
                resolved = filter.matchRelativePath("\(base)/\(trimmed)")
            }
            if resolved == nil {
                resolved = filter.matchRelativePath(unwrapped)
            }
            if let rel = resolved, filter.accepts(relativePath: rel, timestamp: item.updatedAt) {
                matched.insert(rel)
            }
        }
        return matched
    }

    // MARK: - Command Substitution & Lenient JSON Parsing

    func substituteCommand(_ template: String, cwd: String, sessionID: String?) -> String {
        var result = template.replacingOccurrences(of: "{cwd}", with: AgentBridge.shellSingleQuoted(cwd))
        if let sessionID {
            result = result.replacingOccurrences(of: "{id}", with: AgentBridge.shellSingleQuoted(sessionID))
        }
        return result
    }

    /// Leniently parses a JSON array of `[{id, title, directory, updatedAt, messageCount?}]`.
    /// Unknown fields are ignored; missing optional fields degrade gracefully.
    static func parseSessionsJSON(
        data: Data,
        fallbackDirectory: String,
        targetDirectory: String,
        includeSubdirectories: Bool,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        limit: Int = 200,
        groupID: String = "custom"
    ) throws -> [AgentSessionItem] {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw AgentSessionProviderError.formatChanged(reason: "stdout 不是合法 JSON：\(error.localizedDescription)")
        }

        guard let array = parsed as? [Any] else {
            throw AgentSessionProviderError.formatChanged(reason: "stdout 顶层必须为 JSON 数组")
        }

        var items: [AgentSessionItem] = []
        for element in array {
            guard let obj = element as? [String: Any] else { continue }
            guard let rawID = stringValue(obj["id"]), !rawID.isEmpty else { continue }

            let rawDirectory = stringValue(obj["directory"]) ?? fallbackDirectory
            // Client-side fallback directory filtering in case the external command returned extra rows.
            guard AgentSessionPathMatcher.matches(
                sessionDirectory: rawDirectory,
                targetDirectory: targetDirectory,
                includeSubdirectories: includeSubdirectories,
                homeDirectory: homeDirectory
            ) else {
                continue
            }

            let rawTitle = stringValue(obj["title"])
            let title = AgentSessionPathMatcher.sanitizeTitle(rawTitle, fallback: rawID, maxLength: 60)
            let updatedAt = parseFlexibleDate(obj["updatedAt"]) ?? .distantPast
            let messageCount = parseInt(obj["messageCount"])

            var extra: [String: String] = ["groupID": groupID]
            if let rawEdited = obj["editedFiles"] as? [Any] {
                let editedList = rawEdited.compactMap { stringValue($0) }
                if !editedList.isEmpty,
                   let encoded = try? JSONEncoder().encode(editedList),
                   let encodedStr = String(data: encoded, encoding: .utf8) {
                    extra["editedFiles"] = encodedStr
                }
            }

            items.append(
                AgentSessionItem(
                    id: "\(groupID):\(rawID)",
                    source: .custom,
                    sessionID: rawID,
                    title: title,
                    directory: rawDirectory,
                    updatedAt: updatedAt,
                    messageCount: messageCount,
                    extra: extra
                )
            )
        }

        items.sort { $0.updatedAt > $1.updatedAt }
        if limit > 0 && items.count > limit {
            return Array(items.prefix(limit))
        }
        return items
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let n = value as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse) {
            return n.stringValue
        }
        return nil
    }

    private static func parseInt(_ value: Any?) -> Int? {
        if let n = value as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse) {
            let intVal = n.intValue
            return intVal >= 0 ? intVal : nil
        }
        if let s = value as? String, let intVal = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return intVal >= 0 ? intVal : nil
        }
        return nil
    }

    private static func parseFlexibleDate(_ value: Any?) -> Date? {
        if let s = value as? String {
            return AgentSessionPathMatcher.parseTimestamp(s)
        }
        if let n = value as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse) {
            return AgentSessionPathMatcher.parseFlexibleUnixTimestamp(n.doubleValue)
        }
        return nil
    }

    // MARK: - Subprocess Execution

    private func runShellCommand(_ command: String, workingDirectory: String) async throws -> String {
        let shell = AgentBridge.resolveLoginShell()
        let box = CustomProcessBox()
        let timeout = max(timeoutSeconds, 1)

        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled {
                box.markTimedOut()
            }
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let process = Process()
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()

                    process.executableURL = URL(fileURLWithPath: shell)
                    process.arguments = ["-l", "-c", command]
                    if FileManager.default.fileExists(atPath: workingDirectory) {
                        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
                    }
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe

                    box.setProcess(process)

                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: AgentSessionProviderError.io(message: error.localizedDescription))
                        return
                    }

                    final class DataBox: @unchecked Sendable {
                        var data = Data()
                    }
                    let group = DispatchGroup()
                    let outBox = DataBox()
                    let errBox = DataBox()

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }

                    process.waitUntilExit()
                    group.wait()

                    let status = box.status()
                    if status.cancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if status.timedOut {
                        continuation.resume(throwing: AgentSessionProviderError.io(message: "执行超时（\(Int(timeout))s）"))
                        return
                    }

                    let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
                    let stderr = String(data: errBox.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    if process.terminationStatus == 127 {
                        let exe = command.split(separator: " ").first.map(String.init) ?? command
                        continuation.resume(throwing: AgentSessionProviderError.notInstalled(executable: exe))
                        return
                    }
                    if process.terminationStatus != 0 {
                        let detail = stderr.isEmpty ? "退出码 \(process.terminationStatus)" : String(stderr.prefix(240))
                        continuation.resume(throwing: AgentSessionProviderError.io(message: detail))
                        return
                    }
                    continuation.resume(returning: stdout)
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}
