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

    private func candidateDatabaseURLs(onlyResumableInCLI: Bool) -> [URL] {
        if dataDirectoryOverride != nil || onlyResumableInCLI {
            return [databaseURL]
        }
        return [databaseURL, appDatabaseURL]
    }

    private func existingCLITrajectoryIDs() -> Set<String>? {
        let fm = FileManager.default
        let dir = cliConversationsDirectoryURL
        guard fm.fileExists(atPath: dir.path),
              let entries = try? fm.contentsOfDirectory(atPath: dir.path) else {
            return nil
        }
        var ids = Set<String>()
        for name in entries {
            if name.hasSuffix(".db") {
                ids.insert(String(name.dropLast(3)))
            } else if name.hasSuffix(".pb") {
                ids.insert(String(name.dropLast(3)))
            }
        }
        return ids
    }

    private var effectiveExecutable: String {
        AgentSessionPathMatcher.formatExecutable(executableOverride, defaultName: "agy")
    }

    func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
        let fm = FileManager.default
        let existingDBs = candidateDatabaseURLs(onlyResumableInCLI: query.onlyResumableInCLI)
            .filter { fm.fileExists(atPath: $0.path) }
        guard !existingDBs.isEmpty else {
            let exeName = (executableOverride?.isEmpty == false) ? executableOverride! : "agy"
            if dataDirectoryOverride == nil && !executableDetector.check(exeName) {
                throw AgentSessionProviderError.notInstalled(executable: exeName)
            }
            throw AgentSessionProviderError.dataNotFound(path: databaseURL.path)
        }

        let cliTrajectoryIDs = query.onlyResumableInCLI ? existingCLITrajectoryIDs() : nil

        var mergedByID: [String: AgentSessionItem] = [:]
        var firstError: AgentSessionProviderError?
        var succeededAtLeastOnce = false

        for dbURL in existingDBs {
            try Task.checkCancellation()
            do {
                let dbItems = try fetchSessionsFromDatabase(at: dbURL, query: query)
                succeededAtLeastOnce = true
                for item in dbItems {
                    if let cliTrajectoryIDs, !cliTrajectoryIDs.contains(item.sessionID) {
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

                let whereClause = hasParent ? "WHERE COALESCE(parent_conversation_id, '') = ''" : ""
                let sql = """
                SELECT \(selectCols.joined(separator: ", "))
                FROM conversation_summaries
                \(whereClause)
                ORDER BY last_modified_time DESC
                """
                return try conn.query(sql)
            }

            var items: [AgentSessionItem] = []
            for row in rows {
                try Task.checkCancellation()
                guard let conversationID = row["conversation_id"]?.stringValue,
                      !conversationID.isEmpty else {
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
        guard let transcriptURL = resolveTranscriptURL(for: item, dbURL: dbURL) else {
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
        var matched: Set<String> = []

        try? JSONLLineStreamer.forEachLine(in: transcriptURL) { line in
            guard line.contains("\"tool_calls\""),
                  line.contains("write_file") || line.contains("edit_file") || line.contains("write_to_file") || line.contains("replace_file_content"),
                  filter.lineMayContainCandidate(line) else {
                return true
            }

            guard let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return true
            }

            let recordTimestamp: Date? = ((obj["created_at"] as? String) ?? (obj["timestamp"] as? String))
                .flatMap { AgentSessionPathMatcher.parseTimestamp($0) }
            if sinceByRelativePath.isEmpty && !filter.accepts(timestamp: recordTimestamp) {
                return true
            }

            guard let toolCalls = obj["tool_calls"] as? [[String: Any]] else {
                return true
            }

            for call in toolCalls {
                guard let name = (call["name"] as? String) ?? (call["tool_name"] as? String),
                      editTools.contains(name) else {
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
                for key in ["Path", "path", "TargetFile", "file_path"] {
                    if let rawPath = argsDict[key] as? String,
                       let rel = filter.matchRelativePath(rawPath),
                       filter.accepts(relativePath: rel, timestamp: recordTimestamp) {
                        matched.insert(rel)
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
