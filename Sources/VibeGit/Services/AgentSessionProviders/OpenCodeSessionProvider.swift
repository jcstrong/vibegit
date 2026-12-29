import Foundation

struct OpenCodeSessionProvider: AgentSessionProvider {
    let id: String = AgentSessionSource.opencode.rawValue
    let source: AgentSessionSource = .opencode
    let displayName: String = AgentSessionSource.opencode.displayName
    let homeDirectory: URL
    let executableOverride: String?
    let dataDirectoryOverride: URL?
    let executableDetector: AgentExecutableDetector

    static let requiredColumns: Set<String> = [
        "id", "directory", "time_updated", "title", "parent_id", "time_archived"
    ]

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
                return override.appendingPathComponent("opencode.db")
            }
            if override.pathExtension.lowercased() == "db" {
                return override
            }
            return override.appendingPathComponent("opencode.db")
        }
        return homeDirectory
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("share", isDirectory: true)
            .appendingPathComponent("opencode", isDirectory: true)
            .appendingPathComponent("opencode.db")
    }

    private var effectiveExecutable: String {
        AgentSessionPathMatcher.formatExecutable(executableOverride, defaultName: "opencode")
    }

    func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
        let dbURL = databaseURL
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            let exeName = (executableOverride?.isEmpty == false) ? executableOverride! : "opencode"
            if dataDirectoryOverride == nil && !executableDetector.check(exeName) {
                throw AgentSessionProviderError.notInstalled(executable: exeName)
            }
            throw AgentSessionProviderError.dataNotFound(path: dbURL.path)
        }

        do {
            let rows: [[String: SQLiteValue]] = try ReadOnlySQLite.withConnection(at: dbURL.path) { conn in
                let columns = try conn.tableColumns(table: "session_v2")
                guard !columns.isEmpty else {
                    throw AgentSessionProviderError.formatChanged(reason: "缺少 session_v2 表")
                }

                let missing = Self.requiredColumns.subtracting(columns).sorted()
                guard missing.isEmpty else {
                    throw AgentSessionProviderError.formatChanged(reason: "session_v2 缺少列：\(missing.joined(separator: ", "))")
                }

                var selectCols = ["id", "directory", "time_updated", "title", "parent_id", "time_archived"]
                if columns.contains("slug") {
                    selectCols.append("slug")
                }

                let sql = """
                SELECT \(selectCols.joined(separator: ", "))
                FROM session_v2
                WHERE (parent_id IS NULL OR parent_id = '')
                  AND (time_archived IS NULL OR time_archived = 0)
                ORDER BY time_updated DESC
                """
                return try conn.query(sql)
            }

            var items: [AgentSessionItem] = []
            for row in rows {
                try Task.checkCancellation()
                guard let sessionID = row["id"]?.stringValue, !sessionID.isEmpty else { continue }
                guard let directory = row["directory"]?.stringValue, !directory.isEmpty else { continue }

                guard AgentSessionPathMatcher.matches(
                    sessionDirectory: directory,
                    targetDirectory: query.directory,
                    includeSubdirectories: query.includeSubdirectories,
                    homeDirectory: homeDirectory
                ) else {
                    continue
                }

                let updatedAt: Date
                if let ms = row["time_updated"]?.doubleValue {
                    // OpenCode stores `time_updated` in milliseconds.
                    updatedAt = Date(timeIntervalSince1970: ms / 1000.0)
                } else {
                    updatedAt = .distantPast
                }

                let rawTitle = row["title"]?.stringValue
                let rawSlug = row["slug"]?.stringValue
                let chosenTitle: String?
                if let rawTitle, !rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    chosenTitle = rawTitle
                } else {
                    chosenTitle = rawSlug
                }

                let title = AgentSessionPathMatcher.sanitizeTitle(
                    chosenTitle,
                    fallback: sessionID,
                    maxLength: 60
                )

                items.append(
                    AgentSessionItem(
                        source: .opencode,
                        sessionID: sessionID,
                        title: title,
                        directory: directory,
                        updatedAt: updatedAt,
                        messageCount: nil,
                        extra: ["dbPath": dbURL.path]
                    )
                )
            }

            items.sort { $0.updatedAt > $1.updatedAt }
            if query.limit > 0 && items.count > query.limit {
                return Array(items.prefix(query.limit))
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
        "\(effectiveExecutable) -s \(AgentBridge.shellSingleQuoted(item.sessionID))"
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
        let dbPath = item.extra["dbPath"] ?? databaseURL.path
        guard FileManager.default.fileExists(atPath: dbPath) else {
            return []
        }

        let filter = AgentSessionEditedFileFilter(
            repoDirectory: directory,
            homeDirectory: homeDirectory,
            candidateRelativePaths: candidateRelativePaths,
            since: since,
            sinceByRelativePath: sinceByRelativePath
        )
        let editToolNames: Set<String> = ["edit", "write", "multiedit", "patch", "apply_patch", "edit_file", "write_file"]

        let extracted: Set<String>? = try? ReadOnlySQLite.withConnection(at: dbPath) { conn in
            var matched: Set<String> = []
            let sessionCols = (try? conn.tableColumns(table: "session_v2")) ?? []

            // Gather root + up to 2 levels of subagent child session IDs.
            var sessionIDs: [String] = [item.sessionID]
            var seenIDs: Set<String> = [item.sessionID]
            if sessionCols.contains("id") && sessionCols.contains("parent_id") {
                var frontier: [String] = [item.sessionID]
                for _ in 0..<2 {
                    guard !frontier.isEmpty else { break }
                    var nextFrontier: [String] = []
                    for parentID in frontier {
                        let childRows = (try? conn.query(
                            "SELECT id FROM session_v2 WHERE parent_id = ?",
                            bindings: [.text(parentID)]
                        )) ?? []
                        for row in childRows {
                            if let childID = row["id"]?.stringValue, !childID.isEmpty,
                               seenIDs.insert(childID).inserted {
                                sessionIDs.append(childID)
                                nextFrontier.append(childID)
                            }
                        }
                    }
                    frontier = nextFrontier
                }
            }

            // 1. Inspect tool invocations in `session_part`
            let partCols = (try? conn.tableColumns(table: "session_part")) ?? []
            if partCols.contains("session_id") && partCols.contains("type") && partCols.contains("data") {
                let hasTimeUpdated = partCols.contains("time_updated")
                let selectCols = hasTimeUpdated ? "data, time_updated" : "data"
                let shellToolNames: Set<String> = ["bash", "shell"]

                for sid in sessionIDs {
                    if Task.isCancelled { break }
                    let rows = (try? conn.query(
                        "SELECT \(selectCols) FROM session_part WHERE session_id = ? AND type = 'tool'",
                        bindings: [.text(sid)]
                    )) ?? []

                    for row in rows {
                        if Task.isCancelled { break }
                        let rowTimestamp: Date? = hasTimeUpdated
                            ? row["time_updated"]?.doubleValue.map { AgentSessionPathMatcher.parseFlexibleUnixTimestamp($0) }
                            : nil
                        if sinceByRelativePath.isEmpty && !filter.accepts(timestamp: rowTimestamp) {
                            continue
                        }
                        guard let rawData = row["data"]?.stringValue,
                              !rawData.isEmpty,
                              filter.lineMayContainCandidate(rawData),
                              let data = rawData.data(using: .utf8),
                              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                            continue
                        }

                        let toolName = ((obj["name"] as? String) ?? (obj["tool"] as? String) ?? "").lowercased()
                        let stateInput = (obj["state"] as? [String: Any])?["input"] as? [String: Any]
                        let directInput = obj["input"] as? [String: Any]
                        let inputDict = stateInput ?? directInput

                        if editToolNames.contains(toolName) {
                            if let inputDict {
                                for key in ["path", "filePath", "file_path", "target_file", "targetFile"] {
                                    if let rawPath = inputDict[key] as? String,
                                       let rel = Self.resolveRelative(rawPath, sessionDir: item.directory, filter: filter),
                                       filter.accepts(relativePath: rel, timestamp: rowTimestamp) {
                                        matched.insert(rel)
                                    }
                                }
                                for key in ["patchText", "patch", "diff", "input"] {
                                    if let patchStr = inputDict[key] as? String {
                                        for rawPath in AgentSessionPatchPathParser.extractPaths(from: patchStr) {
                                            if let rel = Self.resolveRelative(rawPath, sessionDir: item.directory, filter: filter),
                                               filter.accepts(relativePath: rel, timestamp: rowTimestamp) {
                                                matched.insert(rel)
                                            }
                                        }
                                    }
                                }
                            }
                        } else if shellToolNames.contains(toolName), let inputDict {
                            let cmd = (inputDict["command"] as? String) ?? (inputDict["cmd"] as? String)
                            if let cmd {
                                let mutated = AgentSessionShellPathParser.extractMutatedPaths(
                                    from: cmd,
                                    sessionDir: item.directory,
                                    filter: filter
                                )
                                for rel in mutated where filter.accepts(relativePath: rel, timestamp: rowTimestamp) {
                                    matched.insert(rel)
                                }
                            }
                        }
                    }
                }
            }

            // 2. Inspect `session_v2.summary_diffs` if available
            if sessionCols.contains("id") && sessionCols.contains("summary_diffs") {
                let hasTimeUpdated = sessionCols.contains("time_updated")
                let selectCols = hasTimeUpdated ? "summary_diffs, time_updated" : "summary_diffs"
                for sid in sessionIDs {
                    if Task.isCancelled { break }
                    let rows = (try? conn.query(
                        "SELECT \(selectCols) FROM session_v2 WHERE id = ? LIMIT 1",
                        bindings: [.text(sid)]
                    )) ?? []

                    if let row = rows.first,
                       let rawDiffs = row["summary_diffs"]?.stringValue,
                       !rawDiffs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let summaryTimestamp: Date? = hasTimeUpdated
                            ? row["time_updated"]?.doubleValue.map { AgentSessionPathMatcher.parseFlexibleUnixTimestamp($0) }
                            : nil

                        if filter.lineMayContainCandidate(rawDiffs) {
                            for rawPath in Self.extractPathsFromSummaryDiffs(rawDiffs) {
                                if let rel = Self.resolveRelative(rawPath, sessionDir: item.directory, filter: filter),
                                   filter.accepts(relativePath: rel, timestamp: summaryTimestamp) {
                                    matched.insert(rel)
                                }
                            }
                        }
                    }
                }
            }

            return matched
        }

        return extracted ?? []
    }

    private static func extractPathsFromSummaryDiffs(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            var paths: [String] = []
            func walk(_ node: Any) {
                if let dict = node as? [String: Any] {
                    for key in ["file", "path", "filePath", "file_path", "newPath", "oldPath"] {
                        if let p = dict[key] as? String, !p.isEmpty {
                            paths.append(p)
                        }
                    }
                    for value in dict.values {
                        walk(value)
                    }
                } else if let array = node as? [Any] {
                    for elem in array {
                        walk(elem)
                    }
                }
            }
            walk(json)
            if !paths.isEmpty {
                return paths
            }
        }

        return AgentSessionPatchPathParser.extractPaths(from: trimmed)
    }

    private static func resolveRelative(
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
}
