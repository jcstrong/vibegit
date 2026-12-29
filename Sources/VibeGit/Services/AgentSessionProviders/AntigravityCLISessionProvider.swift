import Foundation

struct AntigravityCLISessionProvider: AgentSessionProvider {
    let id: String = AgentSessionSource.antigravityCLI.rawValue
    let source: AgentSessionSource = .antigravityCLI
    let displayName: String = AgentSessionSource.antigravityCLI.displayName
    let homeDirectory: URL
    let executableOverride: String?
    let dataDirectoryOverride: URL?
    let executableDetector: AgentExecutableDetector

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        executableOverride: String? = nil,
        dataDirectoryOverride: URL? = nil,
        executableDetector: AgentExecutableDetector = .default
    ) {
        self.homeDirectory = homeDirectory
        self.executableOverride = executableOverride
        self.dataDirectoryOverride = dataDirectoryOverride
        self.executableDetector = executableDetector
    }

    var databaseURL: URL {
        if let override = dataDirectoryOverride {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: override.path, isDirectory: &isDir) {
                if !isDir.boolValue {
                    return override
                }
                return override.appendingPathComponent("conversation_summaries.db")
            }
            if override.pathExtension.lowercased() == "db" {
                return override
            }
            return override.appendingPathComponent("conversation_summaries.db")
        }
        return homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity-cli", isDirectory: true)
            .appendingPathComponent("conversation_summaries.db")
    }

    var appDatabaseURL: URL {
        homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
            .appendingPathComponent("conversation_summaries.db")
    }

    var brainRootURL: URL {
        homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
            .appendingPathComponent("brain", isDirectory: true)
    }

    var cliConversationsDirectoryURL: URL {
        if dataDirectoryOverride != nil {
            return databaseURL.deletingLastPathComponent().appendingPathComponent("conversations", isDirectory: true)
        }
        return homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity-cli", isDirectory: true)
            .appendingPathComponent("conversations", isDirectory: true)
    }

    var appConversationsDirectoryURL: URL {
        homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
            .appendingPathComponent("conversations", isDirectory: true)
    }

    private func candidateDatabaseURLs() -> [URL] {
        if dataDirectoryOverride != nil {
            return [databaseURL]
        }
        return [databaseURL, appDatabaseURL]
    }

    private func existingLocalTrajectoryIDs() -> Set<String>? {
        let fm = FileManager.default
        let dirs = dataDirectoryOverride != nil
            ? [cliConversationsDirectoryURL]
            : [cliConversationsDirectoryURL, appConversationsDirectoryURL]
        var foundAnyDir = false
        var ids = Set<String>()
        for dir in dirs {
            guard fm.fileExists(atPath: dir.path),
                  let entries = try? fm.contentsOfDirectory(atPath: dir.path) else {
                continue
            }
            foundAnyDir = true
            for name in entries {
                if name.hasSuffix(".db") || name.hasSuffix(".pb") {
                    ids.insert(String(name.dropLast(3)))
                }
            }
        }
        return foundAnyDir ? ids : nil
    }

    private var effectiveExecutable: String {
        AgentSessionPathMatcher.formatExecutable(executableOverride, defaultName: "agy")
    }

    func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
        let fm = FileManager.default
        let existingDBs = candidateDatabaseURLs()
            .filter { fm.fileExists(atPath: $0.path) }
        guard !existingDBs.isEmpty else {
            let exeName = (executableOverride?.isEmpty == false) ? executableOverride! : "agy"
            if dataDirectoryOverride == nil && !executableDetector.check(exeName) {
                throw AgentSessionProviderError.notInstalled(executable: exeName)
            }
            throw AgentSessionProviderError.dataNotFound(path: databaseURL.path)
        }

        let localTrajectoryIDs = query.onlyResumableInCLI ? existingLocalTrajectoryIDs() : nil

        var mergedByID: [String: AgentSessionItem] = [:]
        var firstError: AgentSessionProviderError?
        var succeededAtLeastOnce = false

        for dbURL in existingDBs {
            try Task.checkCancellation()
            do {
                let dbItems = try fetchSessionsFromDatabase(at: dbURL, query: query)
                succeededAtLeastOnce = true
                for item in dbItems {
                    if let localTrajectoryIDs, !localTrajectoryIDs.contains(item.sessionID) {
                        continue
                    }
                    if let existing = mergedByID[item.sessionID] {
                        if item.updatedAt > existing.updatedAt {
                            mergedByID[item.sessionID] = item
                        }
                    } else {
                        mergedByID[item.sessionID] = item
                    }
                }
            } catch let error as AgentSessionProviderError {
                if firstError == nil {
                    firstError = error
                }
            }
        }

        if !succeededAtLeastOnce, let firstError {
            throw firstError
        }

        var items = Array(mergedByID.values)
        items.sort { $0.updatedAt > $1.updatedAt }
        if query.limit > 0 && items.count > query.limit {
            return Array(items.prefix(query.limit))
        }
        return items
    }

    private func fetchSessionsFromDatabase(at dbURL: URL, query: AgentSessionQuery) throws -> [AgentSessionItem] {
        do {
            let rows: [[String: SQLiteValue]] = try ReadOnlySQLite.withConnection(at: dbURL.path) { conn in
                let columns = try conn.tableColumns(table: "conversation_summaries")
                guard !columns.isEmpty else {
                    throw AgentSessionProviderError.formatChanged(reason: "缺少 conversation_summaries 表")
                }

                let required: Set<String> = ["conversation_id", "workspace_uris", "last_modified_time"]
                let missing = required.subtracting(columns).sorted()
                guard missing.isEmpty else {
                    throw AgentSessionProviderError.formatChanged(reason: "缺少列：\(missing.joined(separator: ", "))")
                }

                var selectCols = ["conversation_id", "workspace_uris", "last_modified_time"]
                let hasTitle = columns.contains("title")
                let hasPreview = columns.contains("preview")
                let hasStepCount = columns.contains("step_count")
                let hasParent = columns.contains("parent_conversation_id")

                if hasTitle { selectCols.append("title") }
                if hasPreview { selectCols.append("preview") }
                if hasStepCount { selectCols.append("step_count") }
                if hasParent { selectCols.append("parent_conversation_id") }

                let sql = """
                SELECT \(selectCols.joined(separator: ", "))
                FROM conversation_summaries
                ORDER BY last_modified_time DESC
                """
                return try conn.query(sql)
            }

            // Build parent map so subagent transcripts can be aggregated into their root session.
            var parentByID: [String: String] = [:]
            if rows.first?.keys.contains("parent_conversation_id") == true {
                for row in rows {
                    guard let cid = row["conversation_id"]?.stringValue, !cid.isEmpty,
                          let pid = row["parent_conversation_id"]?.stringValue, !pid.isEmpty else {
                        continue
                    }
                    parentByID[cid] = pid
                }
            }

            func rootID(for conversationID: String) -> String {
                var current = conversationID
                var depth = 0
                while depth < 10, let parent = parentByID[current], !parent.isEmpty, parent != current {
                    current = parent
                    depth += 1
                }
                return current
            }

            var childIDsByRootID: [String: [String]] = [:]
            for (cid, _) in parentByID {
                let root = rootID(for: cid)
                if root != cid {
                    childIDsByRootID[root, default: []].append(cid)
                }
            }

            var items: [AgentSessionItem] = []
            for row in rows {
                try Task.checkCancellation()
                guard let conversationID = row["conversation_id"]?.stringValue,
                      !conversationID.isEmpty else {
                    continue
                }
                // Only emit top-level sessions in lists; subagent transcripts are attached below.
                if let parentID = row["parent_conversation_id"]?.stringValue, !parentID.isEmpty {
                    continue
                }
                guard let rawURIs = row["workspace_uris"]?.stringValue else {
                    continue
                }
                guard let matchedDir = matchWorkspaceURI(
                    rawURIs: rawURIs,
                    targetDirectory: query.directory,
                    includeSubdirectories: query.includeSubdirectories
                ) else {
                    continue
                }

                let rawTitle = row["title"]?.stringValue
                let rawPreview = row["preview"]?.stringValue
                let chosenRaw: String?
                if let rawTitle, !rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    chosenRaw = rawTitle
                } else {
                    chosenRaw = rawPreview
                }
                let title = AgentSessionPathMatcher.sanitizeTitle(
                    chosenRaw,
                    fallback: conversationID,
                    maxLength: 60
                )

                var updatedAt = parseModifiedTime(row["last_modified_time"]) ?? .distantPast
                let stepCount: Int?
                if let rawCount = row["step_count"]?.int64Value, rawCount >= 0 {
                    stepCount = Int(rawCount)
                } else {
                    stepCount = nil
                }

                var extra: [String: String] = ["dbPath": dbURL.path]
                if dbURL.path == databaseURL.path {
                    extra["cliResumable"] = "true"
                } else {
                    extra["cliResumable"] = "false"
                }
                if let transcriptURL = locateTranscriptURL(for: conversationID, dbURL: dbURL) {
                    extra["transcriptPath"] = transcriptURL.path
                    if let mtime = (try? transcriptURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                       mtime > updatedAt {
                        updatedAt = mtime
                    }
                }

                if let childIDs = childIDsByRootID[conversationID], !childIDs.isEmpty {
                    var childTranscriptPaths: [String] = []
                    for childID in childIDs {
                        if let childURL = locateTranscriptURL(for: childID, dbURL: dbURL) {
                            childTranscriptPaths.append(childURL.path)
                            if let mtime = (try? childURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                               mtime > updatedAt {
                                updatedAt = mtime
                            }
                        }
                    }
                    if !childTranscriptPaths.isEmpty,
                       let encoded = try? JSONEncoder().encode(childTranscriptPaths),
                       let encodedStr = String(data: encoded, encoding: .utf8) {
                        extra["childTranscriptPaths"] = encodedStr
                    }
                }

                items.append(
                    AgentSessionItem(
                        source: .antigravityCLI,
                        sessionID: conversationID,
                        title: title,
                        directory: matchedDir,
                        updatedAt: updatedAt,
                        messageCount: stepCount,
                        extra: extra
                    )
                )
            }

            return items
        } catch let error as AgentSessionProviderError {
            throw error
        } catch let error as ReadOnlySQLiteError {
            if case .fileNotFound = error {
                throw AgentSessionProviderError.dataNotFound(path: dbURL.path)
            }
            throw AgentSessionProviderError.io(message: error.localizedDescription)
        } catch {
            throw AgentSessionProviderError.io(message: error.localizedDescription)
        }
    }

    func resumeCommand(for item: AgentSessionItem) -> String {
        "\(effectiveExecutable) --conversation \(AgentBridge.shellSingleQuoted(item.sessionID))"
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
        let dbURL = item.extra["dbPath"].map { URL(fileURLWithPath: $0) }
        var transcriptURLs: [URL] = []
        var seenPaths: Set<String> = []
        let fm = FileManager.default

        if let primary = resolveTranscriptURL(for: item, dbURL: dbURL),
           seenPaths.insert(primary.path).inserted {
            transcriptURLs.append(primary)
        }
        if let rawChildren = item.extra["childTranscriptPaths"],
           let data = rawChildren.data(using: .utf8),
           let childPaths = try? JSONDecoder().decode([String].self, from: data) {
            for childPath in childPaths where fm.fileExists(atPath: childPath) {
                if seenPaths.insert(childPath).inserted {
                    transcriptURLs.append(URL(fileURLWithPath: childPath))
                }
            }
        }
        guard !transcriptURLs.isEmpty else {
            return []
        }

        let filter = AgentSessionEditedFileFilter(
            repoDirectory: directory,
            homeDirectory: homeDirectory,
            candidateRelativePaths: candidateRelativePaths,
            since: since,
            sinceByRelativePath: sinceByRelativePath
        )
        let editTools: Set<String> = [
            "write_file",
            "edit_file",
            "write_to_file",
            "replace_file_content",
            "multi_replace_file_content"
        ]
        let maxCompletionWindowSeconds: TimeInterval = 120
        var matched: Set<String> = []

        for transcriptURL in transcriptURLs {
            if filter.isPreFilteringActive && matched.count >= filter.candidateRelativePaths.count {
                break
            }

            var pendingEdits: [(path: String, startTimestamp: Date?)] = []

            try? JSONLLineStreamer.forEachLine(in: transcriptURL) { line in
                // Resolve pending edits from the previous tool_calls line using this line's completion timestamp.
                var lineObj: [String: Any]?
                var lineTimestamp: Date?
                var didParseLine = false

                if !pendingEdits.isEmpty {
                    let nextTimestamp = Self.extractTimestampFast(from: line)
                    for pending in pendingEdits {
                        let effectiveTs: Date?
                        if let startTs = pending.startTimestamp, let nextTimestamp, nextTimestamp > startTs {
                            effectiveTs = min(nextTimestamp, startTs.addingTimeInterval(maxCompletionWindowSeconds))
                        } else {
                            effectiveTs = pending.startTimestamp
                        }
                        if filter.accepts(relativePath: pending.path, timestamp: effectiveTs) {
                            matched.insert(pending.path)
                        }
                    }
                    pendingEdits.removeAll(keepingCapacity: true)
                    if filter.isPreFilteringActive && matched.count >= filter.candidateRelativePaths.count {
                        return false
                    }
                }

                guard line.contains("\"tool_calls\"") else {
                    return true
                }
                let mayContainEdit = line.contains("write_file")
                    || line.contains("edit_file")
                    || line.contains("write_to_file")
                    || line.contains("replace_file_content")
                    || line.contains("multi_replace_file_content")
                let mayContainShell = line.contains("run_command")
                guard (mayContainEdit || mayContainShell),
                      filter.lineMayContainCandidate(line) else {
                    return true
                }

                if !didParseLine {
                    guard let data = line.data(using: .utf8),
                          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        return true
                    }
                    lineObj = obj
                    lineTimestamp = ((obj["created_at"] as? String) ?? (obj["timestamp"] as? String))
                        .flatMap { AgentSessionPathMatcher.parseTimestamp($0) }
                    didParseLine = true
                }

                guard let obj = lineObj,
                      let toolCalls = obj["tool_calls"] as? [[String: Any]] else {
                    return true
                }

                for call in toolCalls {
                    guard let name = (call["name"] as? String) ?? (call["tool_name"] as? String) else {
                        continue
                    }

                    let argsDict: [String: Any]?
                    if let dict = call["args"] as? [String: Any] {
                        argsDict = dict
                    } else if let dict = call["arguments"] as? [String: Any] {
                        argsDict = dict
                    } else if let rawArgs = (call["args"] as? String) ?? (call["arguments"] as? String),
                              let argsData = rawArgs.data(using: .utf8) {
                        argsDict = (try? JSONSerialization.jsonObject(with: argsData)) as? [String: Any]
                    } else {
                        argsDict = nil
                    }
                    guard let argsDict else { continue }

                    if editTools.contains(name) {
                        for key in ["Path", "path", "TargetFile", "file_path"] {
                            if let rawPath = argsDict[key] as? String,
                               let rel = filter.matchRelativePath(rawPath) {
                                if filter.accepts(relativePath: rel, timestamp: lineTimestamp) {
                                    matched.insert(rel)
                                } else if !matched.contains(rel) {
                                    pendingEdits.append((path: rel, startTimestamp: lineTimestamp))
                                }
                            }
                        }
                    } else if name == "run_command" {
                        let rawCmd = (argsDict["CommandLine"] as? String) ?? (argsDict["command"] as? String)
                        if let rawCmd {
                            let cmd = AgentSessionPathMatcher.unwrapPossibleJSONString(rawCmd)
                            let mutated = AgentSessionShellPathParser.extractMutatedPaths(
                                from: cmd,
                                sessionDir: item.directory,
                                filter: filter
                            )
                            for rel in mutated {
                                if filter.accepts(relativePath: rel, timestamp: lineTimestamp) {
                                    matched.insert(rel)
                                } else if !matched.contains(rel) {
                                    pendingEdits.append((path: rel, startTimestamp: lineTimestamp))
                                }
                            }
                        }
                    }
                }

                if filter.isPreFilteringActive && matched.count >= filter.candidateRelativePaths.count {
                    return false
                }
                return true
            }

            // Flush trailing pending edits at EOF using session's updatedAt clamped to a 120s step window.
            if !pendingEdits.isEmpty {
                for pending in pendingEdits {
                    let effectiveTs = pending.startTimestamp.map {
                        min(max($0, item.updatedAt), $0.addingTimeInterval(maxCompletionWindowSeconds))
                    }
                    if filter.accepts(relativePath: pending.path, timestamp: effectiveTs) {
                        matched.insert(pending.path)
                    }
                }
            }
        }

        return matched
    }

    private static func extractTimestampFast(from line: String) -> Date? {
        for key in ["\"created_at\":\"", "\"created_at\": \"", "\"timestamp\":\"", "\"timestamp\": \""] {
            guard let range = line.range(of: key) else { continue }
            let rest = line[range.upperBound...]
            guard let endQuote = rest.firstIndex(of: "\"") else { continue }
            let raw = String(rest[..<endQuote])
            if let parsed = AgentSessionPathMatcher.parseTimestamp(raw) {
                return parsed
            }
        }
        return nil
    }

    private func resolveTranscriptURL(for item: AgentSessionItem, dbURL: URL?) -> URL? {
        let fm = FileManager.default
        if let explicit = item.extra["transcriptPath"], !explicit.isEmpty, fm.fileExists(atPath: explicit) {
            return URL(fileURLWithPath: explicit)
        }
        return locateTranscriptURL(for: item.sessionID, dbURL: dbURL)
    }

    private func locateTranscriptURL(for sessionID: String, dbURL: URL?) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let dbURL {
            let siblingBrain = dbURL.deletingLastPathComponent()
                .appendingPathComponent("brain", isDirectory: true)
                .appendingPathComponent(sessionID, isDirectory: true)
                .appendingPathComponent(".system_generated", isDirectory: true)
                .appendingPathComponent("logs", isDirectory: true)
                .appendingPathComponent("transcript.jsonl")
            candidates.append(siblingBrain)
        }

        let defaultBrain = brainRootURL
            .appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent(".system_generated", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("transcript.jsonl")
        candidates.append(defaultBrain)

        for candidate in candidates where fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    // MARK: - Helpers

    private func matchWorkspaceURI(
        rawURIs: String,
        targetDirectory: String,
        includeSubdirectories: Bool
    ) -> String? {
        let uris = extractURIs(from: rawURIs)
        for uri in uris {
            let candidatePath: String
            if let decoded = AgentSessionPathMatcher.decodeFileURI(uri) {
                candidatePath = decoded
            } else if uri.hasPrefix("/") {
                candidatePath = uri
            } else {
                continue
            }
            if AgentSessionPathMatcher.matches(
                sessionDirectory: candidatePath,
                targetDirectory: targetDirectory,
                includeSubdirectories: includeSubdirectories,
                homeDirectory: homeDirectory
            ) {
                return candidatePath
            }
        }
        return nil
    }

    private func extractURIs(from raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] {
            return array.compactMap { $0 as? String }
        }
        return trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func parseModifiedTime(_ value: SQLiteValue?) -> Date? {
        guard let value else { return nil }
        switch value {
        case let .text(str):
            return AgentSessionPathMatcher.parseTimestamp(str)
        case let .integer(i):
            return AgentSessionPathMatcher.parseFlexibleUnixTimestamp(Double(i))
        case let .double(d):
            return AgentSessionPathMatcher.parseFlexibleUnixTimestamp(d)
        case .null, .blob:
            return nil
        }
    }
}
