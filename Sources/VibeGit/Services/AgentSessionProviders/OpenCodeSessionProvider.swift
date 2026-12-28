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
}
