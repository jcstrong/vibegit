import Foundation

struct CodexIndexEntry: Codable, Equatable, Sendable {
    let relativePath: String
    let mtime: TimeInterval
    let size: Int64
    let sessionID: String
    let cwd: String
    let title: String
    let updatedAt: TimeInterval
}

struct CodexIndexSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var entries: [String: CodexIndexEntry]

    init(version: Int = Self.currentVersion, entries: [String: CodexIndexEntry] = [:]) {
        self.version = version
        self.entries = entries
    }
}

struct CodexScanStats: Equatable, Sendable {
    let items: [AgentSessionItem]
    let parsedFileCount: Int
    let cacheHitCount: Int
    let removedEntryCount: Int
}

struct CodexSessionProvider: AgentSessionProvider {
    let id: String = AgentSessionSource.codex.rawValue
    let source: AgentSessionSource = .codex
    let displayName: String = AgentSessionSource.codex.displayName
    let homeDirectory: URL
    let executableOverride: String?
    let dataDirectoryOverride: URL?
    let indexFileURL: URL
    let executableDetector: AgentExecutableDetector

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        executableOverride: String? = nil,
        dataDirectoryOverride: URL? = nil,
        appSupportDirectory: URL? = nil,
        indexFileURL: URL? = nil,
        executableDetector: AgentExecutableDetector = .default
    ) {
        self.homeDirectory = homeDirectory
        self.executableOverride = executableOverride
        self.dataDirectoryOverride = dataDirectoryOverride
        self.executableDetector = executableDetector

        if let indexFileURL {
            self.indexFileURL = indexFileURL
        } else {
            let baseAppSupport = appSupportDirectory
                ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.indexFileURL = baseAppSupport
                .appendingPathComponent("GitWish", isDirectory: true)
                .appendingPathComponent("agent-session-index", isDirectory: true)
                .appendingPathComponent("codex.json")
        }
    }

    var sessionsRootURL: URL {
        if let override = dataDirectoryOverride {
            return override
        }
        return homeDirectory
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    private var effectiveExecutable: String {
        AgentSessionPathMatcher.formatExecutable(executableOverride, defaultName: "codex")
    }

    func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
        let stats = try scanWithStats(query: query)
        return stats.items
    }

    func scanWithStats(query: AgentSessionQuery) throws -> CodexScanStats {
        let root = sessionsRootURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            let exeName = (executableOverride?.isEmpty == false) ? executableOverride! : "codex"
            if dataDirectoryOverride == nil && !executableDetector.check(exeName) {
                throw AgentSessionProviderError.notInstalled(executable: exeName)
            }
            throw AgentSessionProviderError.dataNotFound(path: root.path)
        }

        let normalizedRoot = AgentSessionPathMatcher.normalizePath(root.path, homeDirectory: homeDirectory)
        var snapshot = loadIndexSnapshot()
        var indexDirty = false
        var parsedFileCount = 0
        var cacheHitCount = 0
        var seenRelativePaths: Set<String> = []

        if let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                try Task.checkCancellation()
                let fileName = fileURL.lastPathComponent
                guard fileName.hasPrefix("rollout-") && fileURL.pathExtension.lowercased() == "jsonl" else {
                    continue
                }

                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
                guard values?.isRegularFile == true else { continue }

                let relativePath = makeRelativePath(for: fileURL, rootPath: normalizedRoot)
                seenRelativePaths.insert(relativePath)

                let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                let size = Int64(values?.fileSize ?? 0)

                if let cached = snapshot.entries[relativePath],
                   abs(cached.mtime - mtime) < 0.001,
                   cached.size == size {
                    cacheHitCount += 1
                    continue
                }

                parsedFileCount += 1
                if let entry = parseRolloutFile(
                    fileURL,
                    relativePath: relativePath,
                    mtime: mtime,
                    size: size
                ) {
                    snapshot.entries[relativePath] = entry
                    indexDirty = true
                } else if snapshot.entries.removeValue(forKey: relativePath) != nil {
                    indexDirty = true
                }
            }
        }

        let staleKeys = snapshot.entries.keys.filter { !seenRelativePaths.contains($0) }
        for stale in staleKeys {
            snapshot.entries.removeValue(forKey: stale)
            indexDirty = true
        }

        if indexDirty {
            saveIndexSnapshot(snapshot)
        }

        var items: [AgentSessionItem] = []
        for entry in snapshot.entries.values {
            guard AgentSessionPathMatcher.matches(
                sessionDirectory: entry.cwd,
                targetDirectory: query.directory,
                includeSubdirectories: query.includeSubdirectories,
                homeDirectory: homeDirectory
            ) else {
                continue
            }
            let fullPath = root.appendingPathComponent(entry.relativePath).path
            items.append(
                AgentSessionItem(
                    source: .codex,
                    sessionID: entry.sessionID,
                    title: entry.title,
                    directory: entry.cwd,
                    updatedAt: Date(timeIntervalSince1970: entry.updatedAt),
                    messageCount: nil,
                    extra: ["filePath": fullPath]
                )
            )
        }

        items.sort { $0.updatedAt > $1.updatedAt }
        if query.limit > 0 && items.count > query.limit {
            items = Array(items.prefix(query.limit))
        }

        return CodexScanStats(
            items: items,
            parsedFileCount: parsedFileCount,
            cacheHitCount: cacheHitCount,
            removedEntryCount: staleKeys.count
        )
    }

    func resumeCommand(for item: AgentSessionItem) -> String {
        "\(effectiveExecutable) resume \(AgentBridge.shellSingleQuoted(item.sessionID))"
    }

    func newSessionCommand(in directory: String) -> String {
        effectiveExecutable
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
        guard let filePath = item.extra["filePath"], !filePath.isEmpty else {
            return []
        }
        let fileURL = URL(fileURLWithPath: filePath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }

        let filter = AgentSessionEditedFileFilter(
            repoDirectory: directory,
            homeDirectory: homeDirectory,
            candidateRelativePaths: candidateRelativePaths,
            since: since,
            sinceByRelativePath: sinceByRelativePath
        )
        let shellToolNames: Set<String> = ["shell", "exec_command", "shell_command"]
        var matched: Set<String> = []

        try? JSONLLineStreamer.forEachLine(in: fileURL) { line in
            let mayBePatch = line.contains("apply_patch")
                || line.contains("*** Update File:")
                || line.contains("*** Add File:")
                || line.contains("*** Delete File:")
                || line.contains("*** Move to:")
            let mayBeShell = line.contains("exec_command")
                || line.contains("\"shell\"")
                || line.contains("shell_command")
                || line.contains("local_shell_call")
            guard (mayBePatch || mayBeShell),
                  filter.lineMayContainCandidate(line) else {
                return true
            }

            guard let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return true
            }

            let payload = obj["payload"] as? [String: Any]
            let rawTs = nonEmptyString(obj["timestamp"]) ?? nonEmptyString(payload?["timestamp"])
            let recordTimestamp = rawTs.flatMap { AgentSessionPathMatcher.parseTimestamp($0) }
            if sinceByRelativePath.isEmpty && !filter.accepts(timestamp: recordTimestamp) {
                return true
            }

            let payloadType = nonEmptyString(payload?["type"]) ?? ""
            let toolName = nonEmptyString(payload?["name"]) ?? nonEmptyString(obj["name"]) ?? ""

            if shellToolNames.contains(toolName) || payloadType == "local_shell_call" {
                let commands = extractShellCommands(from: payload ?? obj)
                for cmd in commands {
                    let mutated = AgentSessionShellPathParser.extractMutatedPaths(
                        from: cmd,
                        sessionDir: item.directory,
                        filter: filter
                    )
                    for rel in mutated where filter.accepts(relativePath: rel, timestamp: recordTimestamp) {
                        matched.insert(rel)
                    }
                }
            } else if toolName == "apply_patch" || toolName.isEmpty {
                let patchTexts = extractPatchTexts(from: payload ?? obj)
                for patchText in patchTexts {
                    let rawPaths = AgentSessionPatchPathParser.extractPaths(from: patchText)
                    for rawPath in rawPaths {
                        if let rel = resolveRelativePath(rawPath, sessionDir: item.directory, filter: filter),
                           filter.accepts(relativePath: rel, timestamp: recordTimestamp) {
                            matched.insert(rel)
                        }
                    }
                }
            }

            if filter.isPreFilteringActive && matched.count >= filter.candidateRelativePaths.count {
                return false
            }
            return true
        }

        return matched
    }

    private func extractShellCommands(from container: [String: Any]) -> [String] {
        var commands: [String] = []

        func appendCommand(_ value: Any?) {
            if let str = value as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { commands.append(trimmed) }
            } else if let arr = value as? [Any] {
                let parts = arr.compactMap { $0 as? String }
                if !parts.isEmpty {
                    commands.append(parts.joined(separator: " "))
                }
            }
        }

        if let action = container["action"] as? [String: Any] {
            appendCommand(action["command"])
            appendCommand(action["cmd"])
        }
        appendCommand(container["command"])
        appendCommand(container["cmd"])

        if let argsStr = container["arguments"] as? String, !argsStr.isEmpty {
            if let argsData = argsStr.data(using: .utf8),
               let argsObj = (try? JSONSerialization.jsonObject(with: argsData)) as? [String: Any] {
                appendCommand(argsObj["cmd"])
                appendCommand(argsObj["command"])
            }
        } else if let argsObj = container["arguments"] as? [String: Any] {
            appendCommand(argsObj["cmd"])
            appendCommand(argsObj["command"])
        }

        return commands
    }

    private func extractPatchTexts(from container: [String: Any]) -> [String] {
        var texts: [String] = []
        if let input = container["input"] as? String, !input.isEmpty {
            texts.append(input)
        }
        if let patch = container["patch"] as? String, !patch.isEmpty {
            texts.append(patch)
        }
        if let argsStr = container["arguments"] as? String, !argsStr.isEmpty {
            if let argsData = argsStr.data(using: .utf8),
               let argsObj = (try? JSONSerialization.jsonObject(with: argsData)) as? [String: Any] {
                for key in ["input", "patch", "diff", "patchText"] {
                    if let val = argsObj[key] as? String, !val.isEmpty {
                        texts.append(val)
                    }
                }
            } else {
                texts.append(argsStr)
            }
        } else if let argsObj = container["arguments"] as? [String: Any] {
            for key in ["input", "patch", "diff", "patchText"] {
                if let val = argsObj[key] as? String, !val.isEmpty {
                    texts.append(val)
                }
            }
        }
        return texts
    }

    private func resolveRelativePath(
        _ rawPath: String,
        sessionDir: String,
        filter: AgentSessionEditedFileFilter
    ) -> String? {
        let unwrapped = AgentSessionPathMatcher.unwrapPossibleJSONString(rawPath)
        guard !unwrapped.isEmpty else { return nil }
        if !unwrapped.hasPrefix("/") && !unwrapped.hasPrefix("~") && !unwrapped.lowercased().hasPrefix("file://") && !sessionDir.isEmpty {
            let trimmed = unwrapped.hasPrefix("./") ? String(unwrapped.dropFirst(2)) : unwrapped
            let base = AgentSessionPathMatcher.stripTrailingSlash(sessionDir)
            if let rel = filter.matchRelativePath("\(base)/\(trimmed)") {
                return rel
            }
        }
        return filter.matchRelativePath(unwrapped)
    }

    // MARK: - Parsing

    private func makeRelativePath(for fileURL: URL, rootPath: String) -> String {
        let normFile = AgentSessionPathMatcher.normalizePath(fileURL.path, homeDirectory: homeDirectory)
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        if normFile.hasPrefix(prefix) {
            return String(normFile.dropFirst(prefix.count))
        }
        return fileURL.lastPathComponent
    }

    private func parseRolloutFile(
        _ fileURL: URL,
        relativePath: String,
        mtime: TimeInterval,
        size: Int64
    ) -> CodexIndexEntry? {
        // Read head lines streamingly; allow a generous first line limit for Codex `base_instructions`.
        guard let lines = try? JSONLHeadReader.readLines(
            from: fileURL,
            maxLines: 32,
            maxBytes: 65_536,
            firstLineMaxBytes: 262_144
        ), !lines.isEmpty else {
            return nil
        }

        var sessionID: String?
        var cwd: String?
        var title: String?
        var metaTimestamp: Date?

        for (idx, line) in lines.enumerated() {
            guard let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }

            let recordType = (obj["type"] as? String) ?? ""
            let payload = obj["payload"] as? [String: Any]

            if idx == 0 || recordType == "session_meta" {
                if recordType == "session_meta" || payload?["cwd"] != nil || obj["cwd"] != nil {
                    if sessionID == nil {
                        sessionID = nonEmptyString(payload?["id"])
                            ?? nonEmptyString(payload?["session_id"])
                            ?? nonEmptyString(obj["id"])
                            ?? nonEmptyString(obj["session_id"])
                    }
                    if cwd == nil {
                        cwd = nonEmptyString(payload?["cwd"]) ?? nonEmptyString(obj["cwd"])
                    }
                    if metaTimestamp == nil {
                        if let ts = nonEmptyString(payload?["timestamp"]) ?? nonEmptyString(obj["timestamp"]) {
                            metaTimestamp = AgentSessionPathMatcher.parseTimestamp(ts)
                        }
                    }
                }
                if title == nil, let explicitTitle = nonEmptyString(payload?["title"]) ?? nonEmptyString(obj["title"]) {
                    title = explicitTitle
                }
            }

            if title == nil {
                if recordType == "event_msg",
                   let pType = payload?["type"] as? String,
                   pType == "user_message",
                   let msg = nonEmptyString(payload?["message"]) {
                    title = cleanedUserMessage(msg)
                } else if recordType == "response_item",
                          let pRole = payload?["role"] as? String,
                          pRole == "user" {
                    title = extractResponseItemUserText(from: payload)
                }
            }

            if sessionID != nil && cwd != nil && title != nil {
                break
            }
        }

        guard let resolvedCwd = cwd else { return nil }
        let fallbackID = fileURL.deletingPathExtension().lastPathComponent
        let resolvedID = sessionID ?? fallbackID
        let sanitizedTitle = AgentSessionPathMatcher.sanitizeTitle(title, fallback: resolvedID, maxLength: 60)
        let updatedAt = mtime > 0 ? mtime : (metaTimestamp?.timeIntervalSince1970 ?? 0)

        return CodexIndexEntry(
            relativePath: relativePath,
            mtime: mtime,
            size: size,
            sessionID: resolvedID,
            cwd: resolvedCwd,
            title: sanitizedTitle,
            updatedAt: updatedAt
        )
    }

    private func extractResponseItemUserText(from payload: [String: Any]?) -> String? {
        guard let content = payload?["content"] else { return nil }
        if let str = content as? String {
            return cleanedUserMessage(str)
        }
        if let items = content as? [[String: Any]] {
            for item in items {
                let itemType = (item["type"] as? String) ?? ""
                if itemType == "input_text" || itemType == "text",
                   let text = item["text"] as? String,
                   let cleaned = cleanedUserMessage(text) {
                    return cleaned
                }
            }
        }
        return nil
    }

    private func cleanedUserMessage(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ignoredPrefixes = [
            "<environment_context>",
            "<permissions",
            "<recommended_skills",
            "# AGENTS.md",
            "<INSTRUCTIONS>"
        ]
        for prefix in ignoredPrefixes where trimmed.hasPrefix(prefix) {
            return nil
        }
        return trimmed
    }

    private func nonEmptyString(_ any: Any?) -> String? {
        guard let str = any as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Incremental Index Persistence

    private func loadIndexSnapshot() -> CodexIndexSnapshot {
        guard let data = try? Data(contentsOf: indexFileURL),
              let decoded = try? JSONDecoder().decode(CodexIndexSnapshot.self, from: data),
              decoded.version == CodexIndexSnapshot.currentVersion else {
            return CodexIndexSnapshot()
        }
        return decoded
    }

    private func saveIndexSnapshot(_ snapshot: CodexIndexSnapshot) {
        let dir = indexFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: indexFileURL, options: .atomic)
    }
}
