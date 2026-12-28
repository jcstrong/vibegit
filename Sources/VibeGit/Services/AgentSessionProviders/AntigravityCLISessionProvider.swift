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

    private var effectiveExecutable: String {
        AgentSessionPathMatcher.formatExecutable(executableOverride, defaultName: "agy")
    }

    func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
        let dbURL = databaseURL
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            let exeName = (executableOverride?.isEmpty == false) ? executableOverride! : "agy"
            if dataDirectoryOverride == nil && !executableDetector.check(exeName) {
                throw AgentSessionProviderError.notInstalled(executable: exeName)
            }
            throw AgentSessionProviderError.dataNotFound(path: dbURL.path)
        }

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

                let updatedAt = parseModifiedTime(row["last_modified_time"]) ?? .distantPast
                let stepCount: Int?
                if let rawCount = row["step_count"]?.int64Value, rawCount >= 0 {
                    stepCount = Int(rawCount)
                } else {
                    stepCount = nil
                }

                items.append(
                    AgentSessionItem(
                        source: .antigravityCLI,
                        sessionID: conversationID,
                        title: title,
                        directory: matchedDir,
                        updatedAt: updatedAt,
                        messageCount: stepCount,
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
        "\(effectiveExecutable) --conversation \(AgentBridge.shellSingleQuoted(item.sessionID))"
    }

    func newSessionCommand(in directory: String) -> String {
        effectiveExecutable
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
