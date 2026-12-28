import Foundation

// MARK: - Path, Title, Timestamp & Command Helpers

enum AgentSessionPathMatcher {
    static func expandTilde(_ rawPath: String, homeDirectory: URL? = nil) -> String {
        guard rawPath.hasPrefix("~") else { return rawPath }
        let homePath = (homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser).path
        if rawPath == "~" {
            return homePath
        }
        if rawPath.hasPrefix("~/") {
            let suffix = String(rawPath.dropFirst(2))
            if homePath == "/" {
                return "/" + suffix
            }
            return homePath + "/" + suffix
        }
        return (rawPath as NSString).expandingTildeInPath
    }

    /// Normalizes a filesystem path using `resolvingSymlinksInPath` and `standardizedFileURL`.
    /// When the target does not yet exist, resolves symlinks on the longest existing ancestor
    /// and re-appends the remaining suffix so paths under `/var/...` align with `/private/var/...`.
    static func normalizePath(_ rawPath: String, homeDirectory: URL? = nil) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = expandTilde(trimmed, homeDirectory: homeDirectory)
        let fm = FileManager.default

        let directURL = URL(fileURLWithPath: expanded)
        if fm.fileExists(atPath: directURL.path) {
            return stripTrailingSlash(directURL.resolvingSymlinksInPath().standardizedFileURL.path)
        }

        // Walk upward to find the longest existing ancestor to resolve symlinks on.
        var current = directURL.standardizedFileURL
        var trailingComponents: [String] = []
        while current.path != "/" && current.path != "" && !fm.fileExists(atPath: current.path) {
            trailingComponents.append(current.lastPathComponent)
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }

        var resolved = current.resolvingSymlinksInPath().standardizedFileURL
        for component in trailingComponents.reversed() {
            resolved.appendPathComponent(component)
        }
        return stripTrailingSlash(resolved.standardizedFileURL.path)
    }

    static func stripTrailingSlash(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    /// Decodes a `file://` URI into a filesystem path, handling percent-encoding and UTF-8 characters.
    static func decodeFileURI(_ uri: String) -> String? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.lowercased().hasPrefix("file://") else {
            return nil
        }

        if let url = URL(string: trimmed), url.isFileURL {
            return url.path
        }

        // Fallback for unescaped spaces or UTF-8 characters after file://
        let withoutScheme = String(trimmed.dropFirst("file://".count))
        let pathPart: String
        if withoutScheme.hasPrefix("/") {
            pathPart = withoutScheme
        } else if withoutScheme.lowercased().hasPrefix("localhost/") {
            pathPart = String(withoutScheme.dropFirst("localhost".count))
        } else if let slashIndex = withoutScheme.firstIndex(of: "/") {
            pathPart = String(withoutScheme[slashIndex...])
        } else {
            return nil
        }

        let cleaned = pathPart.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? pathPart
        let noQuery = cleaned.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? cleaned
        return noQuery.removingPercentEncoding ?? noQuery
    }

    static func matches(
        sessionDirectory: String,
        targetDirectory: String,
        includeSubdirectories: Bool,
        homeDirectory: URL? = nil
    ) -> Bool {
        let normSession = normalizePath(sessionDirectory, homeDirectory: homeDirectory)
        let normTarget = normalizePath(targetDirectory, homeDirectory: homeDirectory)
        guard !normSession.isEmpty, !normTarget.isEmpty else { return false }
        if normSession == normTarget {
            return true
        }
        guard includeSubdirectories else {
            return false
        }
        let prefix = normTarget == "/" ? "/" : normTarget + "/"
        return normSession.hasPrefix(prefix)
    }

    /// Unwraps a JSON-encoded string literal if `raw` is surrounded by quotes (e.g. `"/path/to/file"`).
    static func unwrapPossibleJSONString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") else {
            return trimmed
        }
        if let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Converts an absolute, `~`-prefixed, `file://`, or relative file path into a normalized
    /// repository-relative POSIX path, or `nil` if the path lies outside `repoDirectory`.
    static func relativePath(
        for rawPath: String,
        inRepoDirectory repoDirectory: String,
        homeDirectory: URL? = nil
    ) -> String? {
        var candidate = unwrapPossibleJSONString(rawPath)
        guard !candidate.isEmpty else { return nil }

        if candidate.lowercased().hasPrefix("file://"),
           let decoded = decodeFileURI(candidate) {
            candidate = decoded
        }

        // Normalize backslashes if any external tool emitted Windows-style separators.
        if candidate.contains("\\") && !candidate.hasPrefix("/") {
            candidate = candidate.replacingOccurrences(of: "\\", with: "/")
        }

        let normRepo = normalizePath(repoDirectory, homeDirectory: homeDirectory)
        guard !normRepo.isEmpty else { return nil }

        let absoluteCandidate: String
        if candidate.hasPrefix("/") || candidate.hasPrefix("~") {
            absoluteCandidate = normalizePath(candidate, homeDirectory: homeDirectory)
        } else {
            let trimmedRel = candidate.hasPrefix("./") ? String(candidate.dropFirst(2)) : candidate
            let joined = normRepo == "/" ? "/\(trimmedRel)" : "\(normRepo)/\(trimmedRel)"
            absoluteCandidate = normalizePath(joined, homeDirectory: homeDirectory)
        }

        let prefix = normRepo == "/" ? "/" : normRepo + "/"
        guard absoluteCandidate.hasPrefix(prefix) else { return nil }
        let relative = String(absoluteCandidate.dropFirst(prefix.count))
        guard !relative.isEmpty, relative != "." else { return nil }
        return relative
    }

    /// Claude Code replaces every character outside `[A-Za-z0-9]` with `-`.
    static func encodeClaudeProjectPath(_ path: String) -> String {
        var result = String()
        result.reserveCapacity(path.count)
        for scalar in path.unicodeScalars {
            let v = scalar.value
            let isASCIIAlphaNum = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
            if isASCIIAlphaNum {
                result.unicodeScalars.append(scalar)
            } else {
                result.append("-")
            }
        }
        return result
    }

    /// Collapses newlines/whitespace and truncates to `maxLength` characters (with trailing `…` if truncated).
    static func sanitizeTitle(_ raw: String?, fallback: String, maxLength: Int = 60) -> String {
        let base = raw ?? ""
        let collapsed = base
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let chosen = collapsed.isEmpty ? fallback : collapsed
        guard maxLength > 1, chosen.count > maxLength else {
            return chosen
        }
        return String(chosen.prefix(maxLength - 1)) + "…"
    }

    /// Parses ISO8601 strings and AntigravityCLI timestamps like `2026-11-23 06:01:34.911763+00:00`.
    static func parseTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Normalize space-separated date/time and arbitrary fractional seconds (e.g. 6-digit microseconds).
        var normalized = trimmed
        if normalized.count >= 19 {
            let idx10 = normalized.index(normalized.startIndex, offsetBy: 10)
            if normalized[idx10] == " " {
                normalized.replaceSubrange(idx10...idx10, with: "T")
            }
        }
        normalized = normalizeFractionalSeconds(normalized)

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFrac.date(from: normalized) {
            return date
        }

        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]
        if let date = isoBasic.date(from: normalized) {
            return date
        }

        // Fallback if timezone suffix is missing (assume UTC).
        if !normalized.hasSuffix("Z") && !hasTimezoneOffset(normalized) {
            let withZ = normalized + "Z"
            if let date = isoFrac.date(from: withZ) {
                return date
            }
            if let date = isoBasic.date(from: withZ) {
                return date
            }
        }

        // Fallback for numeric string timestamps.
        if let numeric = Double(trimmed) {
            return parseFlexibleUnixTimestamp(numeric)
        }
        return nil
    }

    private static func hasTimezoneOffset(_ s: String) -> Bool {
        guard let tIndex = s.firstIndex(of: "T") else { return false }
        let timePart = s[s.index(after: tIndex)...]
        return timePart.contains("+") || timePart.contains("-")
    }

    private static func normalizeFractionalSeconds(_ s: String) -> String {
        guard let dotIndex = s.firstIndex(of: ".") else { return s }
        let afterDot = s.index(after: dotIndex)
        var endFrac = afterDot
        while endFrac < s.endIndex && s[endFrac].isNumber {
            endFrac = s.index(after: endFrac)
        }
        let frac = String(s[afterDot..<endFrac])
        guard !frac.isEmpty else { return s }
        let ms: String
        if frac.count >= 3 {
            ms = String(frac.prefix(3))
        } else {
            ms = frac.padding(toLength: 3, withPad: "0", startingAt: 0)
        }
        return String(s[..<afterDot]) + ms + String(s[endFrac...])
    }

    static func parseFlexibleUnixTimestamp(_ numeric: Double) -> Date {
        if numeric >= 1e14 {
            return Date(timeIntervalSince1970: numeric / 1_000_000.0)
        } else if numeric >= 1e11 {
            return Date(timeIntervalSince1970: numeric / 1_000.0)
        } else {
            return Date(timeIntervalSince1970: numeric)
        }
    }

    static func formatExecutable(_ override: String?, defaultName: String) -> String {
        let candidate = (override ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = candidate.isEmpty ? defaultName : candidate
        let isSimpleSafe = !raw.isEmpty && raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2E // .
                || v == 0x5F // _
                || v == 0x2D // -
                || v == 0x2F // /
        }
        return isSimpleSafe ? raw : AgentBridge.shellSingleQuoted(raw)
    }

    static func relativeTimeString(from date: Date, now: Date = Date()) -> String {
        let interval = now.timeIntervalSince(date)
        if interval < 60 {
            return "刚刚"
        }
        let minutes = Int(interval / 60)
        if minutes < 60 {
            return "\(minutes)分钟前"
        }
        let hours = Int(interval / 3600)
        if hours < 24 {
            return "\(hours)小时前"
        }
        let days = Int(interval / 86400)
        if days < 30 {
            return "\(days)天前"
        }
        let calendar = Calendar.current
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        if let y = comps.year, let m = comps.month, let d = comps.day {
            return String(format: "%04d-%02d-%02d", y, m, d)
        }
        return "\(days)天前"
    }
}

// MARK: - Streaming JSONL Head Reader

enum JSONLHeadReader {
    static let chunkSize = 4096

    /// Reads up to `maxLines` lines from the beginning of a file without reading the entire file into memory.
    /// Stops early if total bytes consumed exceeds `maxBytes` (unless no complete line has been returned yet
    /// and the first line fits within `firstLineMaxBytes`).
    static func readLines(
        from url: URL,
        maxLines: Int = 60,
        maxBytes: Int = 65_536,
        firstLineMaxBytes: Int = 262_144
    ) throws -> [String] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var lines: [String] = []
        var buffer = Data()
        var totalRead = 0
        let hardLimit = max(maxBytes, firstLineMaxBytes)

        while lines.count < maxLines && totalRead < hardLimit {
            let remainingLimit = (lines.isEmpty ? hardLimit : maxBytes) - totalRead
            guard remainingLimit > 0 else { break }

            let readCount = min(chunkSize, remainingLimit)
            let chunk = try handle.read(upToCount: readCount) ?? Data()
            if chunk.isEmpty {
                break
            }
            totalRead += chunk.count
            buffer.append(chunk)

            while lines.count < maxLines, let newlineIndex = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<newlineIndex]
                buffer.removeSubrange(buffer.startIndex...newlineIndex)
                if let line = String(data: lineData, encoding: .utf8) {
                    let trimmed = line.hasSuffix("\r") ? String(line.dropLast()) : line
                    if !trimmed.isEmpty {
                        lines.append(trimmed)
                    }
                }
            }

            if !lines.isEmpty && totalRead >= maxBytes {
                break
            }
        }

        // Flush trailing line if we hit EOF before maxLines without trailing newline.
        if lines.count < maxLines && !buffer.isEmpty && totalRead <= (lines.isEmpty ? hardLimit : maxBytes) {
            if let line = String(data: buffer, encoding: .utf8) {
                let trimmed = line.hasSuffix("\r") ? String(line.dropLast()) : line
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
        }

        return lines
    }
}

// MARK: - Streaming Full-File JSONL Line Reader

enum JSONLLineStreamer {
    static let defaultChunkSize = 65_536

    /// Streams lines from a JSONL file without loading the entire file into memory.
    /// Return `false` from `body` to stop reading early.
    static func forEachLine(
        in url: URL,
        chunkSize: Int = defaultChunkSize,
        body: (String) -> Bool
    ) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(chunkSize)

        while true {
            if Task.isCancelled { return }
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty {
                break
            }
            buffer.append(chunk)

            var searchStart = buffer.startIndex
            var keepRunning = true
            while let newlineIndex = buffer[searchStart...].firstIndex(of: 0x0A) {
                let lineData = buffer[searchStart..<newlineIndex]
                searchStart = buffer.index(after: newlineIndex)
                if !lineData.isEmpty, let line = String(data: lineData, encoding: .utf8) {
                    let trimmed = line.hasSuffix("\r") ? String(line.dropLast()) : line
                    if !trimmed.isEmpty {
                        keepRunning = body(trimmed)
                        if !keepRunning {
                            return
                        }
                    }
                }
            }
            if searchStart > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<searchStart)
            }
        }

        if !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8) {
            let trimmed = line.hasSuffix("\r") ? String(line.dropLast()) : line
            if !trimmed.isEmpty {
                _ = body(trimmed)
            }
        }
    }
}

// MARK: - Edited-File Pre-Filter & Patch Path Extraction

struct AgentSessionEditedFileFilter: Sendable {
    let normalizedRepoDirectory: String
    let homeDirectory: URL
    let candidateRelativePaths: Set<String>
    let candidateFileNames: [String]
    let since: Date?
    let sinceByRelativePath: [String: Date]

    /// 1-second leeway because `git log -1 --format=%ct` has 1-second resolution.
    static let sinceToleranceSeconds: TimeInterval = 1.0

    init(
        repoDirectory: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        candidateRelativePaths: Set<String>,
        since: Date?,
        sinceByRelativePath: [String: Date] = [:]
    ) {
        self.normalizedRepoDirectory = AgentSessionPathMatcher.normalizePath(repoDirectory, homeDirectory: homeDirectory)
        self.homeDirectory = homeDirectory
        self.candidateRelativePaths = candidateRelativePaths
        if candidateRelativePaths.isEmpty {
            self.candidateFileNames = []
        } else {
            var names: Set<String> = []
            for path in candidateRelativePaths {
                let name = (path as NSString).lastPathComponent
                if !name.isEmpty {
                    names.insert(name)
                }
            }
            self.candidateFileNames = Array(names)
        }
        self.since = since
        self.sinceByRelativePath = sinceByRelativePath
    }

    var isPreFilteringActive: Bool {
        !candidateRelativePaths.isEmpty
    }

    /// Fast pre-check on raw JSONL lines before invoking JSON deserialization.
    func lineMayContainCandidate(_ line: String) -> Bool {
        guard isPreFilteringActive else { return true }
        for name in candidateFileNames where line.contains(name) {
            return true
        }
        return false
    }

    /// Returns `true` if `timestamp` is acceptable given global `since` (when `timestamp == nil`, does not reject).
    func accepts(timestamp: Date?) -> Bool {
        guard let since, let timestamp else { return true }
        return timestamp.timeIntervalSince(since) >= -Self.sinceToleranceSeconds
    }

    /// Per-file timestamp acceptance: prefers `sinceByRelativePath[relativePath]`, falling back to `since`.
    /// Files absent from both (e.g. untracked files) are always accepted.
    func accepts(relativePath: String, timestamp: Date?) -> Bool {
        guard let timestamp else { return true }
        if let fileCutoff = sinceByRelativePath[relativePath] {
            return timestamp.timeIntervalSince(fileCutoff) >= -Self.sinceToleranceSeconds
        }
        if let since {
            return timestamp.timeIntervalSince(since) >= -Self.sinceToleranceSeconds
        }
        return true
    }

    /// Normalizes `rawPath` into a repo-relative path and intersects with `candidateRelativePaths` if non-empty.
    func matchRelativePath(_ rawPath: String) -> String? {
        guard let rel = AgentSessionPathMatcher.relativePath(
            for: rawPath,
            inRepoDirectory: normalizedRepoDirectory,
            homeDirectory: homeDirectory
        ) else {
            return nil
        }
        if isPreFilteringActive {
            return candidateRelativePaths.contains(rel) ? rel : nil
        }
        return rel
    }
}

enum AgentSessionPatchPathParser {
    private static let applyPatchPrefixes = [
        "*** Update File: ",
        "*** Add File: ",
        "*** Delete File: ",
        "*** Move to: "
    ]

    /// Extracts file paths from Codex `apply_patch` payloads or standard unified diffs.
    static func extractPaths(from patchText: String) -> [String] {
        var results: [String] = []
        patchText.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in applyPatchPrefixes where line.hasPrefix(prefix) {
                let path = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty {
                    results.append(path)
                }
                return
            }
            if line.hasPrefix("+++ b/") {
                let path = String(line.dropFirst("+++ b/".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty && path != "/dev/null" {
                    results.append(path)
                }
            } else if line.hasPrefix("--- a/") {
                let path = String(line.dropFirst("--- a/".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty && path != "/dev/null" {
                    results.append(path)
                }
            }
        }
        return results
    }
}

// MARK: - Lightweight Executable Detector

struct AgentExecutableDetector: Sendable {
    typealias Checker = @Sendable (_ executable: String) -> Bool

    let check: Checker

    init(check: @escaping Checker = Self.defaultCheck) {
        self.check = check
    }

    static let `default` = AgentExecutableDetector()

    static func defaultCheck(_ executable: String) -> Bool {
        let trimmed = executable.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let fm = FileManager.default
        if trimmed.contains("/") {
            let expanded = AgentSessionPathMatcher.expandTilde(trimmed)
            return fm.isExecutableFile(atPath: expanded)
        }

        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        var searchDirs = pathEnv.split(separator: ":").map(String.init)
        let home = fm.homeDirectoryForCurrentUser.path
        let commonDirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "\(home)/.local/bin",
            "\(home)/.claude/local",
            "\(home)/.cargo/bin",
            "\(home)/.opencode/bin",
            "\(home)/.npm-global/bin"
        ]
        for dir in commonDirs where !searchDirs.contains(dir) {
            searchDirs.append(dir)
        }
        for dir in searchDirs {
            let candidate = dir.hasSuffix("/") ? "\(dir)\(trimmed)" : "\(dir)/\(trimmed)"
            if fm.isExecutableFile(atPath: candidate) {
                return true
            }
        }
        return false
    }
}
