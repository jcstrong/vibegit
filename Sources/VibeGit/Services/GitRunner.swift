import Foundation

enum GitError: LocalizedError, Sendable {
    case commandFailed(command: String, code: Int32, stderr: String)
    case invalidInput(String)
    case fileIOFailed(String)

    var errorDescription: String? {
        switch self {
        case let .commandFailed(command, code, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Git 命令失败 (\(code)): \(command)"
            }
            return trimmed
        case let .invalidInput(msg):
            return msg
        case let .fileIOFailed(msg):
            return msg
        }
    }
}

struct GitRunner: Sendable {
    let gitExecutable: String

    init(gitExecutable: String = "/usr/bin/git") {
        self.gitExecutable = gitExecutable
    }

    // MARK: - Core Process Execution

    private struct CommandOutput: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
    }

    private func run(
        in directory: String,
        arguments: [String],
        stdinData: Data? = nil
    ) async throws -> CommandOutput {
        let executable = self.gitExecutable
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.currentDirectoryURL = URL(fileURLWithPath: directory)
                process.arguments = arguments

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                var stdinPipe: Pipe?
                if stdinData != nil {
                    let pipe = Pipe()
                    process.standardInput = pipe
                    stdinPipe = pipe
                }

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                // Write stdin if provided, then close EOF so git does not hang.
                if let data = stdinData, let pipe = stdinPipe {
                    DispatchQueue.global(qos: .userInitiated).async {
                        pipe.fileHandleForWriting.write(data)
                        try? pipe.fileHandleForWriting.close()
                    }
                }

                // Drain stdout and stderr concurrently BEFORE waitUntilExit() to prevent pipe buffer deadlock.
                let group = DispatchGroup()
                final class DataBox: @unchecked Sendable {
                    var data = Data()
                }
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

                continuation.resume(returning: CommandOutput(
                    exitCode: process.terminationStatus,
                    stdout: outBox.data,
                    stderr: errBox.data
                ))
            }
        }
    }

    private func runString(
        in directory: String,
        arguments: [String],
        stdinData: Data? = nil,
        allowNonZeroExit: Bool = false
    ) async throws -> String {
        let output = try await run(in: directory, arguments: arguments, stdinData: stdinData)
        if output.exitCode != 0 && !allowNonZeroExit {
            let errText = String(data: output.stderr, encoding: .utf8) ?? ""
            throw GitError.commandFailed(
                command: "git " + arguments.joined(separator: " "),
                code: output.exitCode,
                stderr: errText
            )
        }
        return String(data: output.stdout, encoding: .utf8) ?? ""
    }

    // MARK: - Repository Inspection

    func initRepo(at path: String) async throws {
        _ = try await runString(in: path, arguments: ["init"])
    }

    func validateRepo(at path: String) async -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let args = ["rev-parse", "--show-toplevel"]
        guard let result = try? await runString(in: path, arguments: args) else {
            return nil
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func currentBranch(at path: String) async -> String {
        if let branch = try? await runString(in: path, arguments: ["symbolic-ref", "--short", "HEAD"]) {
            let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let head = try? await runString(in: path, arguments: ["rev-parse", "--short", "HEAD"]) {
            let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return "HEAD (\(trimmed))" }
        }
        return "unborn"
    }

    func listWorktrees(at path: String) async -> [WorktreeInfo] {
        guard let raw = try? await runString(in: path, arguments: ["worktree", "list", "--porcelain"]) else {
            return []
        }

        var result: [WorktreeInfo] = []
        var currentPath: String?
        var currentHead = ""
        var currentBranch = "detached"

        func flush() {
            guard let wtPath = currentPath else { return }
            let isMain = result.isEmpty
            result.append(WorktreeInfo(
                path: wtPath,
                branch: currentBranch,
                head: currentHead,
                isMain: isMain
            ))
            currentPath = nil
            currentHead = ""
            currentBranch = "detached"
        }

        for line in raw.components(separatedBy: .newlines) {
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix("worktree ") {
                currentPath = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("HEAD ") {
                currentHead = String(line.dropFirst("HEAD ".count).prefix(7))
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                if ref.hasPrefix("refs/heads/") {
                    currentBranch = String(ref.dropFirst("refs/heads/".count))
                } else {
                    currentBranch = ref
                }
            } else if line == "detached" {
                currentBranch = "detached"
            }
        }
        flush()
        return result
    }

    func status(at path: String) async throws -> [FileChange] {
        // -z avoids path quoting/escaping issues with non-ASCII or space-containing filenames
        let output = try await run(in: path, arguments: ["status", "--porcelain=v1", "-uall", "-z"])
        if output.exitCode != 0 {
            let errText = String(data: output.stderr, encoding: .utf8) ?? ""
            throw GitError.commandFailed(command: "git status", code: output.exitCode, stderr: errText)
        }

        let raw = String(data: output.stdout, encoding: .utf8) ?? ""
        let entries = raw.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var changes: [FileChange] = []
        var idx = 0

        while idx < entries.count {
            let entry = entries[idx]
            guard entry.count >= 4 else {
                idx += 1
                continue
            }
            let x = entry[entry.startIndex]
            let y = entry[entry.index(after: entry.startIndex)]
            let filePath = String(entry.dropFirst(3))

            let status: FileChangeStatus
            var oldPath: String?

            if x == "?" && y == "?" {
                status = .untracked
            } else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                status = .unmerged
            } else if x == "R" || y == "R" {
                status = .renamed
                if idx + 1 < entries.count {
                    oldPath = entries[idx + 1]
                    idx += 1
                }
            } else if x == "C" || y == "C" {
                status = .copied
                if idx + 1 < entries.count {
                    oldPath = entries[idx + 1]
                    idx += 1
                }
            } else if x == "A" || y == "A" {
                status = .added
            } else if x == "D" || y == "D" {
                status = .deleted
            } else {
                status = .modified
            }

            changes.append(FileChange(
                path: filePath,
                status: status,
                isChecked: true,
                oldPath: oldPath
            ))
            idx += 1
        }
        return changes
    }

    func log(at path: String, limit: Int = 5000) async throws -> [CommitEntry] {
        let format = "%H%x1f%h%x1f%P%x1f%an%x1f%ar%x1f%s%x1e"
        let output = try await run(
            in: path,
            arguments: ["log", "-n", "\(limit)", "--format=\(format)"]
        )

        // Empty repository with no commits returns exit 128 ("your current branch 'main' does not have any commits yet")
        if output.exitCode != 0 {
            let errText = String(data: output.stderr, encoding: .utf8) ?? ""
            if errText.contains("does not have any commits yet") || errText.contains("bad default revision") {
                return []
            }
            throw GitError.commandFailed(command: "git log", code: output.exitCode, stderr: errText)
        }

        let raw = String(data: output.stdout, encoding: .utf8) ?? ""
        let records = raw.split(separator: "\u{1e}", omittingEmptySubsequences: true)
        var commits: [CommitEntry] = []
        commits.reserveCapacity(records.count)

        for record in records {
            let cleaned = record.trimmingCharacters(in: .newlines)
            let fields = cleaned.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 6 else { continue }
            let parents = fields[2].split(separator: " ").map(String.init)
            commits.append(CommitEntry(
                hash: fields[0],
                shortHash: fields[1],
                parents: parents,
                author: fields[3],
                relativeDate: fields[4],
                subject: fields[5]
            ))
        }
        return commits
    }

    // MARK: - Diff Inspection

    func workingDiff(
        at path: String,
        filePath: String,
        isUntracked: Bool
    ) async throws -> (headContent: String, workingContent: String, unifiedDiff: String) {
        let fullURL = URL(fileURLWithPath: path).appendingPathComponent(filePath)
        let workingContent = (try? String(contentsOf: fullURL, encoding: .utf8)) ?? ""

        if isUntracked {
            return ("", workingContent, "")
        }

        async let headTask = runString(
            in: path,
            arguments: ["show", "HEAD:\(filePath)"],
            allowNonZeroExit: true
        )
        // Diff against HEAD so both staged and unstaged changes appear uniformly (IDEA mental model)
        async let diffTask = runString(
            in: path,
            arguments: ["diff", "--no-color", "HEAD", "--", filePath],
            allowNonZeroExit: true
        )

        let headContent = (try? await headTask) ?? ""
        var unifiedDiff = (try? await diffTask) ?? ""
        if unifiedDiff.isEmpty {
            unifiedDiff = (try? await runString(
                in: path,
                arguments: ["diff", "--no-color", "--", filePath],
                allowNonZeroExit: true
            )) ?? ""
        }
        return (headContent, workingContent, unifiedDiff)
    }

    func commitFiles(at path: String, commitHash: String) async throws -> [FileChange] {
        let raw = try await runString(
            in: path,
            arguments: ["diff-tree", "--no-commit-id", "--name-status", "-r", "--root", commitHash]
        )

        var files: [FileChange] = []
        for line in raw.components(separatedBy: .newlines) where !line.isEmpty {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { continue }
            let code = parts[0].first ?? "M"
            let status: FileChangeStatus
            switch code {
            case "A": status = .added
            case "D": status = .deleted
            case "R": status = .renamed
            case "C": status = .copied
            default: status = .modified
            }
            let targetPath = parts.last ?? parts[1]
            files.append(FileChange(path: targetPath, status: status, isChecked: false))
        }
        return files
    }

    func commitFileDiff(
        at path: String,
        commitHash: String,
        filePath: String
    ) async throws -> (parentContent: String, commitContent: String, unifiedDiff: String) {
        async let parentTask = runString(
            in: path,
            arguments: ["show", "\(commitHash)^:\(filePath)"],
            allowNonZeroExit: true
        )
        async let currentTask = runString(
            in: path,
            arguments: ["show", "\(commitHash):\(filePath)"],
            allowNonZeroExit: true
        )
        async let diffTask = runString(
            in: path,
            arguments: ["show", "--no-color", "--format=", commitHash, "--", filePath],
            allowNonZeroExit: true
        )

        let parentContent = (try? await parentTask) ?? ""
        let commitContent = (try? await currentTask) ?? ""
        let unifiedDiff = (try? await diffTask) ?? ""
        return (parentContent, commitContent, unifiedDiff)
    }

    func commitDiffContext(
        at path: String,
        files: [FileChange],
        amend: Bool,
        maxChars: Int = 16_000
    ) async throws -> (diffText: String, previousMessage: String?) {
        let headRef = (try? await runString(
            in: path,
            arguments: ["rev-parse", "--verify", "HEAD"],
            allowNonZeroExit: true
        ))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasHEAD = !headRef.isEmpty

        var previousMessage: String?
        if amend && hasHEAD {
            let msg = try? await runString(
                in: path,
                arguments: ["log", "-1", "--format=%B"],
                allowNonZeroExit: true
            )
            let trimmed = msg?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                previousMessage = trimmed
            }
        }

        var sections: [String] = []
        if !files.isEmpty {
            let summaryLines = files.map { "- [\($0.status.label)] \($0.path)" }
            sections.append("Changed files:\n" + summaryLines.joined(separator: "\n"))
        }

        let trackedFiles = files.filter { $0.status != .untracked }
        if !trackedFiles.isEmpty {
            let paths = trackedFiles.map(\.path)
            let diffArgs: [String] = if hasHEAD {
                ["diff", "HEAD", "--no-color", "--unified=3", "--"] + paths
            } else {
                ["diff", "--no-color", "--unified=3", "--"] + paths
            }
            let diff = (try? await runString(in: path, arguments: diffArgs, allowNonZeroExit: true)) ?? ""
            let trimmedDiff = diff.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDiff.isEmpty {
                sections.append(trimmedDiff)
            } else if !hasHEAD {
                for file in trackedFiles where file.status != .deleted {
                    sections.append(readNewFileSnippet(repoPath: path, relativePath: file.path))
                }
            }
        } else if files.isEmpty && amend && hasHEAD {
            let headShow = (try? await runString(
                in: path,
                arguments: ["show", "--no-color", "--format=", "--unified=3", "HEAD"],
                allowNonZeroExit: true
            )) ?? ""
            let trimmedShow = headShow.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedShow.isEmpty {
                sections.append(trimmedShow)
            }
        }

        let untrackedFiles = files.filter { $0.status == .untracked }
        for file in untrackedFiles {
            sections.append(readNewFileSnippet(repoPath: path, relativePath: file.path))
        }

        var combined = sections.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if combined.count > maxChars {
            combined = String(combined.prefix(maxChars)) + "\n... [diff truncated]"
        }
        return (combined, previousMessage)
    }

    private func readNewFileSnippet(repoPath: String, relativePath: String, perFileLimit: Int = 3000) -> String {
        let fileURL = URL(fileURLWithPath: repoPath).appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: fileURL) else {
            return "--- /dev/null\n+++ b/\(relativePath)\n[unreadable file]"
        }
        let probe = data.prefix(4096)
        if probe.contains(0) {
            return "[binary file: \(relativePath)]"
        }
        guard let content = String(data: data, encoding: .utf8) else {
            return "[binary file: \(relativePath)]"
        }
        let snippet = content.count > perFileLimit
            ? String(content.prefix(perFileLimit)) + "\n... [file truncated]"
            : content
        return "--- /dev/null\n+++ b/\(relativePath)\n\(snippet)"
    }

    // MARK: - Write Operations (Always via System Git CLI)

    func commit(at path: String, files: [String], message: String, amend: Bool) async throws {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else {
            throw GitError.invalidInput("提交信息不能为空")
        }
        guard !files.isEmpty || amend else {
            throw GitError.invalidInput("请至少勾选一个要提交的文件")
        }

        // Clear any leftover staged entries so only checked files are committed (IDEA model)
        _ = try await runString(in: path, arguments: ["reset", "--quiet"], allowNonZeroExit: true)

        if !files.isEmpty {
            _ = try await runString(in: path, arguments: ["add", "--"] + files)
        }

        var args = ["commit", "-m", trimmedMessage]
        if amend {
            args.append("--amend")
        }
        _ = try await runString(in: path, arguments: args)
    }

    func revertFile(at path: String, file: FileChange) async throws {
        if file.status == .untracked {
            let fullURL = URL(fileURLWithPath: path).appendingPathComponent(file.path)
            do {
                try FileManager.default.trashItem(at: fullURL, resultingItemURL: nil)
            } catch {
                throw GitError.fileIOFailed("无法将未跟踪文件移至废纸篓: \(error.localizedDescription)")
            }
            return
        }

        _ = try await runString(in: path, arguments: ["reset", "HEAD", "--", file.path], allowNonZeroExit: true)
        _ = try await runString(in: path, arguments: ["checkout", "HEAD", "--", file.path])
    }

    func applyReversePatch(at path: String, patch: String) async throws {
        guard let data = patch.data(using: .utf8) else {
            throw GitError.invalidInput("无效的 Patch 编码")
        }
        _ = try await runString(
            in: path,
            arguments: ["apply", "-R", "--unidiff-zero", "-"],
            stdinData: data
        )
    }
}
