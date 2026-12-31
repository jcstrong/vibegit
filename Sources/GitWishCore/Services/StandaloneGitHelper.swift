import Foundation

public enum StandaloneGitError: LocalizedError, Sendable {
    case notAGitRepository(String)
    case gitCommandFailed(args: [String], code: Int32, stderr: String)
    case conflictMarkersRemaining(String)

    public var errorDescription: String? {
        switch self {
        case let .notAGitRepository(path):
            return "不是有效的 Git 仓库：\(path)"
        case let .gitCommandFailed(args, code, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "git \(args.joined(separator: " ")) 失败（退出码 \(code)）\(trimmed.isEmpty ? "" : "：\(trimmed)")"
        case let .conflictMarkersRemaining(path):
            return "文件仍包含未解决的冲突标记（<<<<<<< / ======= / >>>>>>>）：\(path)"
        }
    }
}

/// Pure Foundation Git helper shared by `gitwish` CLI (standalone mode) and GUI conflict IPC handlers.
/// Strictly read-only except `markResolved`, which only runs `git add -- <path>` after verifying no markers remain.
public struct StandaloneGitHelper: Sendable {
    private struct ProcessOutput: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
    }

    private static let unmergedCodes: Set<String> = ["UU", "AA", "DD", "AU", "UA", "DU", "UD"]

    private static func runGit(
        at path: String,
        arguments: [String],
        allowNonZeroExit: Bool = false
    ) throws -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments
        process.currentDirectoryURL = URL(fileURLWithPath: path)
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        // Drain stdout and stderr concurrently to avoid pipe deadlocks.
        let group = DispatchGroup()
        final class DataBox: @unchecked Sendable { var data = Data() }
        let outBox = DataBox()
        let errBox = DataBox()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.wait()
        process.waitUntilExit()

        let output = ProcessOutput(exitCode: process.terminationStatus, stdout: outBox.data, stderr: errBox.data)
        if !allowNonZeroExit && output.exitCode != 0 {
            let errText = String(data: output.stderr, encoding: .utf8) ?? ""
            throw StandaloneGitError.gitCommandFailed(args: arguments, code: output.exitCode, stderr: errText)
        }
        return output
    }

    public static func resolveRepoRoot(from path: String) throws -> String {
        let candidate = path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? FileManager.default.currentDirectoryPath
            : path
        let output = try runGit(at: candidate, arguments: ["rev-parse", "--show-toplevel"], allowNonZeroExit: true)
        guard output.exitCode == 0 else {
            throw StandaloneGitError.notAGitRepository(candidate)
        }
        let raw = String(data: output.stdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else {
            throw StandaloneGitError.notAGitRepository(candidate)
        }
        return URL(fileURLWithPath: raw).resolvingSymlinksInPath().standardizedFileURL.path
    }

    public static func currentBranch(at repoPath: String) -> String {
        if let output = try? runGit(at: repoPath, arguments: ["branch", "--show-current"], allowNonZeroExit: true),
           output.exitCode == 0 {
            let name = String(data: output.stdout, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !name.isEmpty { return name }
        }
        if let headOut = try? runGit(at: repoPath, arguments: ["rev-parse", "--short", "HEAD"], allowNonZeroExit: true),
           headOut.exitCode == 0 {
            let short = String(data: headOut.stdout, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !short.isEmpty { return "HEAD (\(short))" }
        }
        return "unborn"
    }

    public static func listRemotes(at repoPath: String) -> [String] {
        guard let output = try? runGit(at: repoPath, arguments: ["remote"], allowNonZeroExit: true),
              output.exitCode == 0,
              let text = String(data: output.stdout, encoding: .utf8) else {
            return []
        }
        return text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func resolveGitDirectory(at repoPath: String) -> URL? {
        let fm = FileManager.default
        let dotGit = URL(fileURLWithPath: repoPath, isDirectory: true).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dotGit.path, isDirectory: &isDir) else {
            return nil
        }
        if isDir.boolValue {
            return dotGit
        }
        guard let content = try? String(contentsOf: dotGit, encoding: .utf8),
              let firstLine = content
                  .components(separatedBy: .newlines)
                  .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                  .first(where: { $0.hasPrefix("gitdir:") }) else {
            return nil
        }
        let raw = String(firstLine.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("/") {
            return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
        }
        return URL(fileURLWithPath: repoPath, isDirectory: true)
            .appendingPathComponent(raw, isDirectory: true)
            .standardizedFileURL
    }

    public static func operationFlags(at repoPath: String) -> (isMerging: Bool, isRebasing: Bool, isCherryPicking: Bool) {
        guard let gitDir = resolveGitDirectory(at: repoPath) else {
            return (false, false, false)
        }
        let fm = FileManager.default
        let isMerging = fm.fileExists(atPath: gitDir.appendingPathComponent("MERGE_HEAD").path)
        let isRebasing = fm.fileExists(atPath: gitDir.appendingPathComponent("rebase-merge").path)
            || fm.fileExists(atPath: gitDir.appendingPathComponent("rebase-apply").path)
        let isCherryPicking = fm.fileExists(atPath: gitDir.appendingPathComponent("CHERRY_PICK_HEAD").path)
        return (isMerging, isRebasing, isCherryPicking)
    }

    private struct RawPorcelainEntry {
        let code: String
        let path: String
    }

    private static func parsePorcelainZ(at repoPath: String) throws -> [RawPorcelainEntry] {
        let output = try runGit(at: repoPath, arguments: ["status", "--porcelain=v1", "-z", "--untracked-files=all"])
        let tokens = output.stdout.split(separator: 0x00, omittingEmptySubsequences: false)
        var entries: [RawPorcelainEntry] = []
        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            i += 1
            guard token.count >= 4, let line = String(data: Data(token), encoding: .utf8) else { continue }
            let code = String(line.prefix(2))
            let path = String(line.dropFirst(3))
            // Rename/copy entries include an extra NUL-terminated original path token.
            if code.contains("R") || code.contains("C") {
                if i < tokens.count {
                    i += 1
                }
            }
            if !path.isEmpty {
                entries.append(RawPorcelainEntry(code: code, path: path))
            }
        }
        return entries
    }

    public static func status(at repoPath: String) throws -> IPCStatusResult {
        let entries = try parsePorcelainZ(at: repoPath)
        let changes: [IPCFileChange] = entries.map { entry in
            let isUntracked = entry.code == "??"
            let isConflicted = unmergedCodes.contains(entry.code)
            let statusLabel: String
            if isConflicted {
                statusLabel = "conflict"
            } else if isUntracked {
                statusLabel = "untracked"
            } else if entry.code.contains("D") {
                statusLabel = "deleted"
            } else if entry.code.contains("A") {
                statusLabel = "added"
            } else if entry.code.contains("R") {
                statusLabel = "renamed"
            } else {
                statusLabel = "modified"
            }
            return IPCFileChange(
                path: entry.path,
                status: statusLabel,
                checked: !isUntracked,
                isConflicted: isConflicted
            )
        }
        let flags = operationFlags(at: repoPath)
        return IPCStatusResult(
            repoPath: repoPath,
            repoName: (repoPath as NSString).lastPathComponent,
            branch: currentBranch(at: repoPath),
            isMerging: flags.isMerging,
            isRebasing: flags.isRebasing,
            isCherryPicking: flags.isCherryPicking,
            hasConflicts: changes.contains(where: \.isConflicted),
            changes: changes,
            source: "standalone"
        )
    }

    public static func commitContext(
        at repoPath: String,
        amend: Bool,
        paths: [String]?,
        config: AgentConfig = AgentConfig.load(),
        maxChars: Int = 16_000
    ) throws -> IPCCommitContextResult {
        let statusResult = try status(at: repoPath)
        let selectedChanges: [IPCFileChange]
        if let paths, !paths.isEmpty {
            let pathSet = Set(paths)
            selectedChanges = statusResult.changes.filter { pathSet.contains($0.path) }
        } else {
            let checked = statusResult.changes.filter(\.checked)
            selectedChanges = checked.isEmpty ? statusResult.changes : checked
        }

        let headCheck = try runGit(at: repoPath, arguments: ["rev-parse", "--verify", "HEAD"], allowNonZeroExit: true)
        let hasHEAD = headCheck.exitCode == 0

        var previousMessage: String?
        if amend && hasHEAD {
            if let logOut = try? runGit(at: repoPath, arguments: ["log", "-1", "--pretty=%B"], allowNonZeroExit: true),
               logOut.exitCode == 0 {
                let text = String(data: logOut.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !text.isEmpty { previousMessage = text }
            }
        }

        var sections: [String] = []
        if !selectedChanges.isEmpty {
            let summaryLines = selectedChanges.map { "- [\($0.status)] \($0.path)" }
            sections.append("Changed files:\n" + summaryLines.joined(separator: "\n"))
        }

        let trackedPaths = selectedChanges.filter { $0.status != "untracked" }.map(\.path)
        if !trackedPaths.isEmpty {
            let diffArgs = hasHEAD
                ? ["diff", "HEAD", "--no-color", "--unified=3", "--"] + trackedPaths
                : ["diff", "--no-color", "--unified=3", "--"] + trackedPaths
            let diffOut = try runGit(at: repoPath, arguments: diffArgs, allowNonZeroExit: true)
            let diffText = String(data: diffOut.stdout, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !diffText.isEmpty {
                sections.append(diffText)
            }
        }

        let untrackedPaths = selectedChanges.filter { $0.status == "untracked" }.map(\.path)
        for rel in untrackedPaths {
            let fileURL = URL(fileURLWithPath: repoPath).appendingPathComponent(rel)
            if let data = try? Data(contentsOf: fileURL),
               let content = String(data: data.prefix(4000), encoding: .utf8) {
                sections.append("--- /dev/null\n+++ b/\(rel)\n\(content)")
            } else {
                sections.append("--- /dev/null\n+++ b/\(rel)\n(binary or unreadable file)")
            }
        }

        var combined = sections.joined(separator: "\n\n")
        if combined.count > maxChars {
            combined = String(combined.prefix(maxChars)) + "\n\n... (truncated)"
        }

        return IPCCommitContextResult(
            repoPath: repoPath,
            branch: statusResult.branch,
            amend: amend,
            checkedPaths: selectedChanges.map(\.path),
            diffText: combined,
            previousMessage: previousMessage,
            language: config.language,
            useConventionalCommits: config.useConventionalCommits,
            source: "standalone"
        )
    }

    public static func listConflicts(at repoPath: String) throws -> IPCConflictsListResult {
        let entries = try parsePorcelainZ(at: repoPath)
        let conflicts = entries
            .filter { unmergedCodes.contains($0.code) }
            .map { entry in
                IPCConflictFileItem(
                    path: entry.path,
                    code: entry.code,
                    description: describeConflictCode(entry.code)
                )
            }
        return IPCConflictsListResult(
            repoPath: repoPath,
            branch: currentBranch(at: repoPath),
            conflicts: conflicts
        )
    }

    public static func describeConflictCode(_ code: String) -> String {
        switch code {
        case "UU": return "both modified"
        case "AA": return "both added"
        case "DD": return "both deleted"
        case "AU": return "added by us"
        case "UA": return "added by them"
        case "DU": return "deleted by us"
        case "UD": return "deleted by them"
        default: return "unmerged"
        }
    }

    public static func showConflict(at repoPath: String, relativePath: String) throws -> IPCConflictShowResult {
        func readStage(_ stage: Int) -> String? {
            guard let out = try? runGit(
                at: repoPath,
                arguments: ["show", ":\(stage):\(relativePath)"],
                allowNonZeroExit: true
            ), out.exitCode == 0 else {
                return nil
            }
            return String(data: out.stdout, encoding: .utf8)
        }

        let base = readStage(1)
        let ours = readStage(2)
        let theirs = readStage(3)

        let fileURL = URL(fileURLWithPath: repoPath).appendingPathComponent(relativePath)
        let workingContent = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        let hunks = parseConflictHunks(from: workingContent)

        return IPCConflictShowResult(
            repoPath: repoPath,
            path: relativePath,
            ours: ours,
            theirs: theirs,
            base: base,
            workingContent: workingContent,
            hunks: hunks
        )
    }

    public static func parseConflictHunks(from content: String) -> [IPCConflictHunk] {
        let lines = content.components(separatedBy: "\n")
        var hunks: [IPCConflictHunk] = []
        var i = 0
        while i < lines.count {
            if lines[i].hasPrefix("<<<<<<<") {
                let startLine = i + 1
                var rawLines: [String] = [lines[i]]
                var oursLines: [String] = []
                var baseLines: [String] = []
                var theirsLines: [String] = []
                var hasBase = false

                enum Section { case ours, base, theirs }
                var section: Section = .ours
                var j = i + 1
                var closed = false

                while j < lines.count {
                    let line = lines[j]
                    rawLines.append(line)
                    if line.hasPrefix("|||||||") {
                        hasBase = true
                        section = .base
                    } else if line.hasPrefix("=======") {
                        section = .theirs
                    } else if line.hasPrefix(">>>>>>>") {
                        closed = true
                        break
                    } else {
                        switch section {
                        case .ours: oursLines.append(line)
                        case .base: baseLines.append(line)
                        case .theirs: theirsLines.append(line)
                        }
                    }
                    j += 1
                }

                if closed {
                    hunks.append(IPCConflictHunk(
                        startLine: startLine,
                        endLine: j + 1,
                        ours: oursLines.joined(separator: "\n"),
                        base: hasBase ? baseLines.joined(separator: "\n") : nil,
                        theirs: theirsLines.joined(separator: "\n"),
                        raw: rawLines.joined(separator: "\n")
                    ))
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        return hunks
    }

    public static func hasConflictMarkers(in content: String) -> Bool {
        for line in content.components(separatedBy: .newlines) {
            if line.hasPrefix("<<<<<<<") || line.hasPrefix("=======") || line.hasPrefix(">>>>>>>") {
                return true
            }
        }
        return false
    }

    public static func markResolved(at repoPath: String, relativePath: String) throws -> IPCConflictMarkResolvedResult {
        let fileURL = URL(fileURLWithPath: repoPath).appendingPathComponent(relativePath)
        if FileManager.default.fileExists(atPath: fileURL.path),
           let content = try? String(contentsOf: fileURL, encoding: .utf8),
           hasConflictMarkers(in: content) {
            throw StandaloneGitError.conflictMarkersRemaining(relativePath)
        }

        // Only stage the resolved file; never commit or continue merge/rebase automatically.
        _ = try runGit(at: repoPath, arguments: ["add", "--", relativePath])
        let remaining = (try? listConflicts(at: repoPath).conflicts.count) ?? 0

        return IPCConflictMarkResolvedResult(
            repoPath: repoPath,
            path: relativePath,
            staged: true,
            remainingConflicts: remaining
        )
    }
}
