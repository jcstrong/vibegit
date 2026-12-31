import Foundation

struct ClaudeCodeSessionProvider: AgentSessionProvider {
    let id: String = AgentSessionSource.claude.rawValue
    let source: AgentSessionSource = .claude
    let displayName: String = AgentSessionSource.claude.displayName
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

    var projectsRootURL: URL {
        if let override = dataDirectoryOverride {
            return override
        }
        return homeDirectory
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
    }

    private var effectiveExecutable: String {
        AgentSessionPathMatcher.formatExecutable(executableOverride, defaultName: "claude")
    }

    func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
        let root = projectsRootURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            let exeName = (executableOverride?.isEmpty == false) ? executableOverride! : "claude"
            if dataDirectoryOverride == nil && !executableDetector.check(exeName) {
                throw AgentSessionProviderError.notInstalled(executable: exeName)
            }
            throw AgentSessionProviderError.dataNotFound(path: root.path)
        }

        let candidateDirs = locateCandidateProjectDirs(
            root: root,
            targetDirectory: query.directory,
            includeSubdirectories: query.includeSubdirectories
        )
        guard !candidateDirs.isEmpty else {
            return []
        }

        var items: [AgentSessionItem] = []
        for dirURL in candidateDirs {
            try Task.checkCancellation()
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for fileURL in children where fileURL.pathExtension.lowercased() == "jsonl" {
                try Task.checkCancellation()
                if let item = parseSessionFile(
                    fileURL,
                    targetDirectory: query.directory,
                    includeSubdirectories: query.includeSubdirectories
                ) {
                    items.append(item)
                }
            }
        }

        items.sort { $0.updatedAt > $1.updatedAt }
        if query.limit > 0 && items.count > query.limit {
            return Array(items.prefix(query.limit))
        }
        return items
    }

    func resumeCommand(for item: AgentSessionItem) -> String {
        "\(effectiveExecutable) --resume \(AgentBridge.shellSingleQuoted(item.sessionID))"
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
        let fm = FileManager.default
        let primaryURL = URL(fileURLWithPath: filePath)
        guard fm.fileExists(atPath: primaryURL.path) else {
            return []
        }

        var transcriptURLs: [URL] = [primaryURL]
        let subagentsDir = primaryURL.deletingPathExtension().appendingPathComponent("subagents", isDirectory: true)
        if let children = try? fm.contentsOfDirectory(
            at: subagentsDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children where child.pathExtension.lowercased() == "jsonl" {
                transcriptURLs.append(child)
            }
        }

        let filter = AgentSessionEditedFileFilter(
            repoDirectory: directory,
            homeDirectory: homeDirectory,
            candidateRelativePaths: candidateRelativePaths,
            since: since,
            sinceByRelativePath: sinceByRelativePath
        )
        let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
        var matched: Set<String> = []

        for fileURL in transcriptURLs {
            if filter.isPreFilteringActive && matched.count >= filter.candidateRelativePaths.count {
                break
            }

            try? JSONLLineStreamer.forEachLine(in: fileURL) { line in
                guard line.contains("\"tool_use\""),
                      line.contains("\"Edit\"") || line.contains("\"Write\"") || line.contains("\"MultiEdit\"") || line.contains("\"NotebookEdit\"") || line.contains("\"Bash\""),
                      filter.lineMayContainCandidate(line) else {
                    return true
                }

                guard let data = line.data(using: .utf8),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    return true
                }

                let recordTimestamp: Date? = (obj["timestamp"] as? String).flatMap { AgentSessionPathMatcher.parseTimestamp($0) }
                if sinceByRelativePath.isEmpty && !filter.accepts(timestamp: recordTimestamp) {
                    return true
                }

                guard let message = obj["message"] as? [String: Any],
                      let blocks = message["content"] as? [[String: Any]] else {
                    return true
                }

                for block in blocks {
                    guard (block["type"] as? String) == "tool_use",
                          let toolName = block["name"] as? String,
                          let input = block["input"] as? [String: Any] else {
                        continue
                    }
                    if editTools.contains(toolName) {
                        for key in ["file_path", "path", "notebook_path"] {
                            if let rawPath = input[key] as? String,
                               let rel = Self.resolveRelative(rawPath, sessionDir: item.directory, filter: filter),
                               filter.accepts(relativePath: rel, timestamp: recordTimestamp) {
                                matched.insert(rel)
                            }
                        }
                    } else if toolName == "Bash", let command = input["command"] as? String {
                        let mutated = AgentSessionShellPathParser.extractMutatedPaths(
                            from: command,
                            sessionDir: item.directory,
                            filter: filter
                        )
                        for rel in mutated where filter.accepts(relativePath: rel, timestamp: recordTimestamp) {
                            matched.insert(rel)
                        }
                    }
                }

                if filter.isPreFilteringActive && matched.count >= filter.candidateRelativePaths.count {
                    return false
                }
                return true
            }
        }

        return matched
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

    // MARK: - Helpers

    private func locateCandidateProjectDirs(
        root: URL,
        targetDirectory: String,
        includeSubdirectories: Bool
    ) -> [URL] {
        let rawStripped = AgentSessionPathMatcher.stripTrailingSlash(
            AgentSessionPathMatcher.expandTilde(targetDirectory, homeDirectory: homeDirectory)
        )
        let normStripped = AgentSessionPathMatcher.normalizePath(targetDirectory, homeDirectory: homeDirectory)

        var encodedTargets: Set<String> = []
        if !rawStripped.isEmpty {
            encodedTargets.insert(AgentSessionPathMatcher.encodeClaudeProjectPath(rawStripped))
        }
        if !normStripped.isEmpty {
            encodedTargets.insert(AgentSessionPathMatcher.encodeClaudeProjectPath(normStripped))
        }
        guard !encodedTargets.isEmpty else { return [] }

        let fm = FileManager.default
        if !includeSubdirectories {
            var matched: [URL] = []
            var seen: Set<String> = []
            for name in encodedTargets {
                let candidate = root.appendingPathComponent(name, isDirectory: true)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                    let key = candidate.resolvingSymlinksInPath().standardizedFileURL.path
                    if seen.insert(key).inserted {
                        matched.append(candidate)
                    }
                }
            }
            return matched
        }

        guard let allDirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var matched: [URL] = []
        for entry in allDirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let name = entry.lastPathComponent
            let isCandidate = encodedTargets.contains { encoded in
                name == encoded || name.hasPrefix(encoded + "-")
            }
            if isCandidate {
                matched.append(entry)
            }
        }
        return matched
    }

    private func parseSessionFile(
        _ fileURL: URL,
        targetDirectory: String,
        includeSubdirectories: Bool
    ) -> AgentSessionItem? {
        guard let lines = try? JSONLHeadReader.readLines(from: fileURL, maxLines: 60, maxBytes: 65_536) else {
            return nil
        }
        guard !lines.isEmpty else { return nil }

        var cwd: String?
        var sessionID: String?
        var customTitle: String?
        var summary: String?
        var firstUserMessage: String?
        var gitBranch: String?
        var lastTimestamp: Date?
        var sawConversationRecord = false
        var firstConversationIsSidechain = false

        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }

            let recordType = (obj["type"] as? String) ?? ""

            if cwd == nil, let rawCwd = obj["cwd"] as? String, !rawCwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                cwd = rawCwd
            }
            if sessionID == nil, let sid = obj["sessionId"] as? String, !sid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sessionID = sid
            }
            if gitBranch == nil, let branch = obj["gitBranch"] as? String, !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                gitBranch = branch
            }
            if let tsStr = obj["timestamp"] as? String, let parsed = AgentSessionPathMatcher.parseTimestamp(tsStr) {
                lastTimestamp = parsed
            }

            if recordType == "custom-title", let t = obj["customTitle"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                customTitle = t
            }
            if recordType == "summary", let s = obj["summary"] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                summary = s
            }

            let messageDict = obj["message"] as? [String: Any]
            let role = (messageDict?["role"] as? String) ?? ""
            let isConversation = recordType == "user" || recordType == "assistant" || role == "user" || role == "assistant"
            if isConversation && !sawConversationRecord {
                sawConversationRecord = true
                if (obj["isSidechain"] as? Bool) == true {
                    firstConversationIsSidechain = true
                }
            }

            if firstUserMessage == nil && (recordType == "user" || role == "user") {
                let isMeta = (obj["isMeta"] as? Bool) == true
                if !isMeta, let extracted = extractUserText(from: messageDict) {
                    firstUserMessage = extracted
                }
            }
        }

        if firstConversationIsSidechain {
            return nil
        }

        // Crucial: verify `cwd` from inside the JSONL to avoid encoded directory collisions
        // (e.g. `/tmp/foo-bar` vs `/tmp/foo_bar` both encode to `-tmp-foo-bar`).
        guard let verifiedCwd = cwd,
              AgentSessionPathMatcher.matches(
                  sessionDirectory: verifiedCwd,
                  targetDirectory: targetDirectory,
                  includeSubdirectories: includeSubdirectories,
                  homeDirectory: homeDirectory
              ) else {
            return nil
        }

        let resolvedID = sessionID ?? fileURL.deletingPathExtension().lastPathComponent
        let fileAttrs = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey])
        let updatedAt = fileAttrs?.contentModificationDate ?? lastTimestamp ?? .distantPast
        let title = AgentSessionPathMatcher.sanitizeTitle(
            customTitle ?? summary ?? firstUserMessage,
            fallback: resolvedID,
            maxLength: 60
        )

        var extra: [String: String] = ["filePath": fileURL.path]
        if let gitBranch {
            extra["gitBranch"] = gitBranch
        }

        return AgentSessionItem(
            source: .claude,
            sessionID: resolvedID,
            title: title,
            directory: verifiedCwd,
            updatedAt: updatedAt,
            messageCount: nil,
            extra: extra
        )
    }

    private func extractUserText(from message: [String: Any]?) -> String? {
        guard let content = message?["content"] else { return nil }
        if let text = content as? String {
            return cleanedUserText(text)
        }
        if let blocks = content as? [[String: Any]] {
            for block in blocks {
                let type = (block["type"] as? String) ?? ""
                if type == "text", let text = block["text"] as? String {
                    if let cleaned = cleanedUserText(text) {
                        return cleaned
                    }
                }
            }
        }
        return nil
    }

    private func cleanedUserText(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Skip internal command wrappers when looking for a readable fallback title.
        if trimmed.hasPrefix("<command-") || trimmed.hasPrefix("<local-command-") {
            return nil
        }
        return trimmed
    }
}
