import Foundation

// MARK: - Search Options & Result Models

struct WorkspaceSearchOptions: Equatable, Sendable {
    var query: String = ""
    var isCaseSensitive: Bool = false
    var isWholeWord: Bool = false
    var isRegex: Bool = false
    var includePattern: String = ""
    var excludePattern: String = ""
    var useIgnoreFiles: Bool = true
}

struct SearchLineMatch: Identifiable, Hashable, Sendable {
    let id: String
    let relativePath: String
    let lineNumber: Int            // 1-based line number
    let column: Int                // 0-based UTF-16 offset in the line
    let matchLength: Int           // UTF-16 length of the match
    let matchedText: String
    let previewText: String        // Trimmed snippet for sidebar rendering
    let previewMatchLocation: Int  // UTF-16 offset in previewText
    let previewMatchLength: Int    // UTF-16 length in previewText
}

struct SearchFileResult: Identifiable, Hashable, Sendable {
    var id: String { relativePath }
    let relativePath: String
    let fileName: String
    let directoryPath: String
    var matches: [SearchLineMatch]
}

struct WorkspaceSearchResult: Equatable, Sendable {
    var files: [SearchFileResult] = []
    var totalMatchCount: Int = 0
    var isTruncated: Bool = false
    var errorMessage: String? = nil

    static let empty = WorkspaceSearchResult()
}

// MARK: - WorkspaceSearchService

/// VS Code-compatible full-text workspace search & replace engine.
/// Supports case sensitivity, whole word, regular expressions, include/exclude glob patterns,
/// `.gitignore` filtering, preserve-case replacement, and cancellable background execution.
struct WorkspaceSearchService: Sendable {
    static let defaultIgnoredDirs: Set<String> = [
        ".git", ".build", ".swiftpm", "node_modules", ".DS_Store", "DerivedData"
    ]
    static let alwaysIgnoredDirs: Set<String> = [
        ".git", ".DS_Store"
    ]

    static let maxFileSizeBytes: Int = 2 * 1024 * 1024 // 2 MB
    static let defaultMaxMatches: Int = 2000
    static let defaultMaxFiles: Int = 500

    // MARK: - Search

    func search(
        in repoPath: String,
        options: WorkspaceSearchOptions,
        maxMatches: Int = WorkspaceSearchService.defaultMaxMatches,
        maxFiles: Int = WorkspaceSearchService.defaultMaxFiles
    ) -> WorkspaceSearchResult {
        guard !options.query.isEmpty else {
            return .empty
        }

        let regex: NSRegularExpression
        do {
            regex = try Self.compileRegex(for: options)
        } catch {
            return WorkspaceSearchResult(
                files: [],
                totalMatchCount: 0,
                isTruncated: false,
                errorMessage: "无效的正则表达式：\(error.localizedDescription)"
            )
        }

        let includeMatchers = Self.parseGlobPatterns(options.includePattern)
        let excludeMatchers = Self.parseGlobPatterns(options.excludePattern)

        let candidatePaths = Self.collectCandidateFiles(
            in: repoPath,
            useIgnoreFiles: options.useIgnoreFiles
        )

        var fileResults: [SearchFileResult] = []
        var totalMatches = 0
        var isTruncated = false

        for relPath in candidatePaths {
            if Task.isCancelled {
                return .empty
            }

            if !includeMatchers.isEmpty && !includeMatchers.contains(where: { $0.matches(relativePath: relPath) }) {
                continue
            }
            if !excludeMatchers.isEmpty && excludeMatchers.contains(where: { $0.matches(relativePath: relPath) }) {
                continue
            }

            let fullURL = URL(fileURLWithPath: repoPath).appendingPathComponent(relPath)
            guard let content = Self.readSearchableText(at: fullURL) else {
                continue
            }

            let remainingBudget = maxMatches - totalMatches
            if remainingBudget <= 0 || fileResults.count >= maxFiles {
                isTruncated = true
                break
            }

            let (matches, hitLimit) = Self.findMatches(
                in: content,
                relativePath: relPath,
                regex: regex,
                maxCount: remainingBudget
            )

            if !matches.isEmpty {
                let nsPath = relPath as NSString
                let fileName = nsPath.lastPathComponent
                let dirPath = nsPath.deletingLastPathComponent
                fileResults.append(
                    SearchFileResult(
                        relativePath: relPath,
                        fileName: fileName,
                        directoryPath: dirPath,
                        matches: matches
                    )
                )
                totalMatches += matches.count
            }

            if hitLimit {
                isTruncated = true
                break
            }
        }

        return WorkspaceSearchResult(
            files: fileResults,
            totalMatchCount: totalMatches,
            isTruncated: isTruncated,
            errorMessage: nil
        )
    }

    // MARK: - Replace

    /// Computes the replacement string for a single matched text, supporting regex capture groups
    /// (`$1`, `$2`, `\n`, `\t`) and VS Code-style Preserve Case (`AB`).
    static func replacementPreview(
        for matchedText: String,
        replacementTemplate: String,
        options: WorkspaceSearchOptions,
        preserveCase: Bool
    ) -> String {
        let baseReplacement: String
        if options.isRegex, let regex = try? compileRegex(for: options) {
            let expandedTemplate = unescapeRegexReplacement(replacementTemplate)
            let nsMatched = matchedText as NSString
            let fullRange = NSRange(location: 0, length: nsMatched.length)
            if let result = regex.firstMatch(in: matchedText, options: [], range: fullRange) {
                baseReplacement = regex.replacementString(for: result, in: matchedText, offset: 0, template: expandedTemplate)
            } else {
                baseReplacement = expandedTemplate
            }
        } else {
            baseReplacement = replacementTemplate
        }

        if preserveCase {
            return applyPreserveCase(source: matchedText, target: baseReplacement)
        }
        return baseReplacement
    }

    /// Replaces a single occurrence in its file on disk.
    @discardableResult
    func replaceSingleMatch(
        in repoPath: String,
        match: SearchLineMatch,
        replacementTemplate: String,
        options: WorkspaceSearchOptions,
        preserveCase: Bool
    ) throws -> Bool {
        let fullURL = URL(fileURLWithPath: repoPath).appendingPathComponent(match.relativePath)
        let content = try String(contentsOf: fullURL, encoding: .utf8)
        let nsContent = content as NSString

        guard let lineRange = Self.utf16LineRange(in: nsContent, lineNumber: match.lineNumber) else {
            return false
        }

        let matchLoc = lineRange.location + match.column
        let targetRange = NSRange(location: matchLoc, length: match.matchLength)
        guard NSMaxRange(targetRange) <= nsContent.length else {
            return false
        }

        let actualText = nsContent.substring(with: targetRange)
        guard actualText == match.matchedText else {
            return false
        }

        let replacement = Self.replacementPreview(
            for: actualText,
            replacementTemplate: replacementTemplate,
            options: options,
            preserveCase: preserveCase
        )

        let updated = nsContent.replacingCharacters(in: targetRange, with: replacement)
        try updated.write(to: fullURL, atomically: true, encoding: .utf8)
        return true
    }

    /// Replaces all listed matches in a single file on disk (from bottom to top so ranges stay valid).
    @discardableResult
    func replaceMatchesInFile(
        in repoPath: String,
        fileResult: SearchFileResult,
        replacementTemplate: String,
        options: WorkspaceSearchOptions,
        preserveCase: Bool
    ) throws -> Int {
        guard !fileResult.matches.isEmpty else { return 0 }
        let fullURL = URL(fileURLWithPath: repoPath).appendingPathComponent(fileResult.relativePath)
        let content = try String(contentsOf: fullURL, encoding: .utf8)
        let mutable = NSMutableString(string: content)

        // Precompute line start offsets once
        let lineStarts = Self.computeUTF16LineStarts(in: mutable)

        // Sort matches in reverse document order so earlier offsets remain valid
        let sortedMatches = fileResult.matches.sorted { lhs, rhs in
            if lhs.lineNumber != rhs.lineNumber {
                return lhs.lineNumber > rhs.lineNumber
            }
            return lhs.column > rhs.column
        }

        var count = 0
        for match in sortedMatches {
            let lineIdx = match.lineNumber - 1
            guard lineIdx >= 0 && lineIdx < lineStarts.count else { continue }
            let targetRange = NSRange(location: lineStarts[lineIdx] + match.column, length: match.matchLength)
            guard NSMaxRange(targetRange) <= mutable.length else { continue }
            let actualText = mutable.substring(with: targetRange)
            guard actualText == match.matchedText else { continue }

            let replacement = Self.replacementPreview(
                for: actualText,
                replacementTemplate: replacementTemplate,
                options: options,
                preserveCase: preserveCase
            )
            mutable.replaceCharacters(in: targetRange, with: replacement)
            count += 1
        }

        if count > 0 {
            try (mutable as String).write(to: fullURL, atomically: true, encoding: .utf8)
        }
        return count
    }

    /// Replaces all matches across all files in the provided search results.
    func replaceAll(
        in repoPath: String,
        files: [SearchFileResult],
        replacementTemplate: String,
        options: WorkspaceSearchOptions,
        preserveCase: Bool
    ) throws -> (filesModified: Int, replacementsMade: Int) {
        var filesModified = 0
        var totalReplaced = 0
        for file in files {
            let replaced = try replaceMatchesInFile(
                in: repoPath,
                fileResult: file,
                replacementTemplate: replacementTemplate,
                options: options,
                preserveCase: preserveCase
            )
            if replaced > 0 {
                filesModified += 1
                totalReplaced += replaced
            }
        }
        return (filesModified, totalReplaced)
    }

    // MARK: - Regex & Matching Helpers

    static func compileRegex(for options: WorkspaceSearchOptions) throws -> NSRegularExpression {
        var pattern = options.isRegex
            ? options.query
            : NSRegularExpression.escapedPattern(for: options.query)

        if options.isWholeWord {
            let prefix = needsWordBoundaryStart(options: options) ? "\\b" : ""
            let suffix = needsWordBoundaryEnd(options: options) ? "\\b" : ""
            if prefix.isEmpty && suffix.isEmpty {
                pattern = "(?:\\b|\(pattern)\\b)"
            } else {
                pattern = "\(prefix)(?:\(pattern))\(suffix)"
            }
        }

        var regexOptions: NSRegularExpression.Options = []
        if !options.isCaseSensitive {
            regexOptions.insert(.caseInsensitive)
        }
        return try NSRegularExpression(pattern: pattern, options: regexOptions)
    }

    private static func needsWordBoundaryStart(options: WorkspaceSearchOptions) -> Bool {
        if options.isRegex { return true }
        guard let first = options.query.unicodeScalars.first else { return false }
        return isWordScalar(first)
    }

    private static func needsWordBoundaryEnd(options: WorkspaceSearchOptions) -> Bool {
        if options.isRegex { return true }
        guard let last = options.query.unicodeScalars.last else { return false }
        return isWordScalar(last)
    }

    private static func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
        CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
    }

    private static func findMatches(
        in content: String,
        relativePath: String,
        regex: NSRegularExpression,
        maxCount: Int
    ) -> ([SearchLineMatch], Bool) {
        var results: [SearchLineMatch] = []
        var lineNumber = 0
        var hitLimit = false

        let nsContent = content as NSString
        var cursor = 0
        let totalLength = nsContent.length

        while cursor <= totalLength {
            if cursor == totalLength {
                break
            }
            lineNumber += 1
            let lineRange = nsContent.lineRange(for: NSRange(location: cursor, length: 0))
            let nextCursor = NSMaxRange(lineRange)

            // Strip trailing \n and \r
            var contentLength = lineRange.length
            while contentLength > 0 {
                let lastChar = nsContent.character(at: lineRange.location + contentLength - 1)
                if lastChar == 0x0A || lastChar == 0x0D {
                    contentLength -= 1
                } else {
                    break
                }
            }

            if contentLength > 0 {
                let trimmedLineRange = NSRange(location: lineRange.location, length: contentLength)
                let lineString = nsContent.substring(with: trimmedLineRange)
                let lineNS = lineString as NSString
                let matches = regex.matches(in: lineString, options: [], range: NSRange(location: 0, length: lineNS.length))

                for m in matches {
                    // Skip zero-length matches to avoid noisy empty highlights
                    if m.range.length == 0 { continue }

                    let matchedText = lineNS.substring(with: m.range)
                    let (previewText, previewLoc, previewLen) = buildPreview(
                        line: lineNS,
                        matchRange: m.range
                    )
                    let id = "\(relativePath):\(lineNumber):\(m.range.location):\(m.range.length)"
                    results.append(
                        SearchLineMatch(
                            id: id,
                            relativePath: relativePath,
                            lineNumber: lineNumber,
                            column: m.range.location,
                            matchLength: m.range.length,
                            matchedText: matchedText,
                            previewText: previewText,
                            previewMatchLocation: previewLoc,
                            previewMatchLength: previewLen
                        )
                    )
                    if results.count >= maxCount {
                        hitLimit = true
                        return (results, hitLimit)
                    }
                }
            }

            if nextCursor <= cursor { break }
            cursor = nextCursor
        }

        return (results, hitLimit)
    }

    private static func buildPreview(
        line: NSString,
        matchRange: NSRange
    ) -> (text: String, matchLoc: Int, matchLen: Int) {
        // Trim leading whitespace (spaces & tabs)
        var leadingWS = 0
        while leadingWS < line.length {
            let ch = line.character(at: leadingWS)
            if ch == 0x20 || ch == 0x09 {
                leadingWS += 1
            } else {
                break
            }
        }

        let trimmedStart = min(leadingWS, matchRange.location)
        let trimmed = line.substring(from: trimmedStart) as NSString
        let relLoc = matchRange.location - trimmedStart
        let matchLen = matchRange.length

        let maxPrefix = 36
        let maxPreviewLen = 180

        if relLoc <= maxPrefix {
            if trimmed.length <= maxPreviewLen {
                return (trimmed as String, relLoc, matchLen)
            }
            let sliceLen = min(trimmed.length, max(maxPreviewLen, relLoc + matchLen + 24))
            let snippet = trimmed.substring(to: sliceLen) + "…"
            return (snippet, relLoc, matchLen)
        } else {
            let start = max(0, relLoc - 24)
            let available = trimmed.length - start
            let take = min(available, max(maxPreviewLen, (relLoc - start) + matchLen + 24))
            let core = trimmed.substring(with: NSRange(location: start, length: take))
            let hasTrailingEllipsis = (start + take) < trimmed.length
            let snippet = "…" + core + (hasTrailingEllipsis ? "…" : "")
            let adjustedLoc = 1 + (relLoc - start) // "…" is 1 UTF-16 code unit
            return (snippet, adjustedLoc, matchLen)
        }
    }

    // MARK: - Preserve Case & Regex Unescape

    static func applyPreserveCase(source: String, target: String) -> String {
        guard !source.isEmpty, !target.isEmpty else { return target }
        let letters = source.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return target }

        let allUpper = letters.allSatisfy { CharacterSet.uppercaseLetters.contains($0) }
        if allUpper {
            return target.uppercased()
        }

        let allLower = letters.allSatisfy { CharacterSet.lowercaseLetters.contains($0) }
        if allLower {
            return target.lowercased()
        }

        if let first = letters.first, CharacterSet.uppercaseLetters.contains(first) {
            let restLower = letters.dropFirst().allSatisfy { CharacterSet.lowercaseLetters.contains($0) }
            if restLower {
                let firstChar = target.prefix(1).uppercased()
                let rest = target.dropFirst().lowercased()
                return firstChar + rest
            }
        }

        return target
    }

    private static func unescapeRegexReplacement(_ template: String) -> String {
        var result = ""
        var iterator = template.makeIterator()
        while let ch = iterator.next() {
            if ch == "\\", let next = iterator.next() {
                switch next {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "\\": result.append("\\")
                default:
                    result.append("\\")
                    result.append(next)
                }
            } else {
                result.append(ch)
            }
        }
        return result
    }

    // MARK: - File Discovery & Reading

    private static func collectCandidateFiles(in repoPath: String, useIgnoreFiles: Bool) -> [String] {
        if useIgnoreFiles {
            let gitDir = URL(fileURLWithPath: repoPath).appendingPathComponent(".git").path
            if FileManager.default.fileExists(atPath: gitDir),
               let gitFiles = listGitSearchableFiles(in: repoPath) {
                return gitFiles
            }
        }
        return enumerateFiles(
            in: repoPath,
            ignoredNames: useIgnoreFiles ? defaultIgnoredDirs : alwaysIgnoredDirs
        )
    }

    private static func listGitSearchableFiles(in repoPath: String) -> [String]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repoPath, "ls-files", "--cached", "--others", "--exclude-standard", "-z"]

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return nil
        }

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }

        let fm = FileManager.default
        let parts = data.split(separator: 0, omittingEmptySubsequences: true)
        var results: [String] = []
        results.reserveCapacity(parts.count)

        for slice in parts {
            guard let relPath = String(data: Data(slice), encoding: .utf8), !relPath.isEmpty else {
                continue
            }
            if relPath.hasSuffix(".DS_Store") { continue }
            let fullPath = (repoPath as NSString).appendingPathComponent(relPath)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: fullPath, isDirectory: &isDir), !isDir.boolValue {
                results.append(relPath)
            }
        }

        return results.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func enumerateFiles(in repoPath: String, ignoredNames: Set<String>) -> [String] {
        let rootURL = URL(fileURLWithPath: repoPath).resolvingSymlinksInPath().standardizedFileURL
        let prefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: []
        ) else {
            return []
        }

        var results: [String] = []
        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if ignoredNames.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true {
                continue
            }
            if values?.isRegularFile == false {
                continue
            }
            let path = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            if path.hasPrefix(prefix) {
                results.append(String(path.dropFirst(prefix.count)))
            }
        }
        return results.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func readSearchableText(at url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int,
              fileSize > 0,
              fileSize <= maxFileSizeBytes else {
            return nil
        }

        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }

        // Skip binary files (check for NUL byte in first 8 KB)
        let probeLen = min(data.count, 8192)
        if data.prefix(probeLen).contains(0) {
            return nil
        }

        return String(data: data, encoding: .utf8)
    }

    // MARK: - Line Offset Helpers

    private static func computeUTF16LineStarts(in text: NSString) -> [Int] {
        var starts: [Int] = [0]
        var cursor = 0
        let length = text.length
        while cursor < length {
            let lineRange = text.lineRange(for: NSRange(location: cursor, length: 0))
            let next = NSMaxRange(lineRange)
            if next <= cursor { break }
            if next < length {
                starts.append(next)
            }
            cursor = next
        }
        return starts
    }

    private static func utf16LineRange(in text: NSString, lineNumber: Int) -> NSRange? {
        guard lineNumber >= 1 else { return nil }
        var currentLine = 1
        var cursor = 0
        let length = text.length
        while cursor < length {
            let range = text.lineRange(for: NSRange(location: cursor, length: 0))
            if currentLine == lineNumber {
                return range
            }
            let next = NSMaxRange(range)
            if next <= cursor { break }
            cursor = next
            currentLine += 1
        }
        return nil
    }

    // MARK: - VS Code-Style Glob Pattern Matching

    struct GlobMatcher: Sendable {
        private let rawPattern: String
        private let isPlainPath: Bool
        private let regex: NSRegularExpression?
        private let matchFileNameOnly: Bool

        init?(pattern: String) {
            var cleaned = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            if cleaned.hasPrefix("./") {
                cleaned = String(cleaned.dropFirst(2))
            }
            if cleaned.hasSuffix("/") {
                cleaned = String(cleaned.dropLast())
            }
            guard !cleaned.isEmpty else { return nil }

            self.rawPattern = cleaned
            let hasGlobMeta = cleaned.contains("*") || cleaned.contains("?") || cleaned.contains("{")
            self.isPlainPath = !hasGlobMeta

            if hasGlobMeta {
                self.matchFileNameOnly = !cleaned.contains("/")
                let regexString = Self.globToRegex(cleaned)
                self.regex = try? NSRegularExpression(pattern: regexString, options: [.caseInsensitive])
            } else {
                self.matchFileNameOnly = false
                self.regex = nil
            }
        }

        func matches(relativePath: String) -> Bool {
            if isPlainPath {
                let lowerPath = relativePath.lowercased()
                let lowerPat = rawPattern.lowercased()
                if lowerPath == lowerPat { return true }
                if lowerPath.hasPrefix(lowerPat + "/") { return true }
                if lowerPath.hasSuffix("/" + lowerPat) { return true }
                if lowerPath.contains("/" + lowerPat + "/") { return true }
                return false
            }

            guard let regex else { return false }
            let target = matchFileNameOnly
                ? (relativePath as NSString).lastPathComponent
                : relativePath
            let nsTarget = target as NSString
            return regex.firstMatch(in: target, options: [], range: NSRange(location: 0, length: nsTarget.length)) != nil
        }

        private static func globToRegex(_ glob: String) -> String {
            var result = "^"
            let chars = Array(glob)
            var i = 0
            while i < chars.count {
                let ch = chars[i]
                if ch == "*" {
                    if i + 1 < chars.count && chars[i + 1] == "*" {
                        if i + 2 < chars.count && chars[i + 2] == "/" {
                            result += "(?:.*/)?"
                            i += 3
                        } else {
                            result += ".*"
                            i += 2
                        }
                    } else {
                        result += "[^/]*"
                        i += 1
                    }
                } else if ch == "?" {
                    result += "[^/]"
                    i += 1
                } else if ch == "{" {
                    if let closeIdx = chars[i...].firstIndex(of: "}") {
                        let inner = String(chars[(i + 1)..<closeIdx])
                        let alts = inner
                            .split(separator: ",")
                            .map { NSRegularExpression.escapedPattern(for: String($0).trimmingCharacters(in: .whitespaces)) }
                        result += "(?:" + alts.joined(separator: "|") + ")"
                        i = closeIdx + 1
                    } else {
                        result += "\\{"
                        i += 1
                    }
                } else {
                    result += NSRegularExpression.escapedPattern(for: String(ch))
                    i += 1
                }
            }
            result += "$"
            return result
        }
    }

    static func parseGlobPatterns(_ raw: String) -> [GlobMatcher] {
        // Split by commas that are outside `{...}` braces
        var parts: [String] = []
        var current = ""
        var braceDepth = 0
        for ch in raw {
            if ch == "{" {
                braceDepth += 1
                current.append(ch)
            } else if ch == "}" {
                braceDepth = max(0, braceDepth - 1)
                current.append(ch)
            } else if ch == "," && braceDepth == 0 {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            parts.append(current)
        }
        return parts.compactMap { GlobMatcher(pattern: $0) }
    }
}
