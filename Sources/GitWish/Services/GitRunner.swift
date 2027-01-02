import Foundation
import CoreFoundation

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

    var fullDetail: String {
        switch self {
        case let .commandFailed(command, code, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "$ \(command)\nExit code: \(code)\n\n\(trimmed.isEmpty ? "(无 stderr 输出)" : trimmed)"
        case let .invalidInput(msg):
            return msg
        case let .fileIOFailed(msg):
            return msg
        }
    }
}

struct GitRunner: Sendable {
    let gitExecutable: String
    let sshTransport: SSHTransport
    let sshHost: SSHHostConfig?

    static let maxDiffFileSizeBytes = 1_048_576 // 1 MB
    static let maxSingleLineLength = 4_000
    static let forcePreviewMaxBytes = 200_000 // 200 KB
    static let binaryProbeBytes = 8_192 // 8 KB

    init(
        gitExecutable: String = "/usr/bin/git",
        sshTransport: SSHTransport = SSHTransport(),
        sshHost: SSHHostConfig? = nil
    ) {
        self.gitExecutable = gitExecutable
        self.sshTransport = sshTransport
        self.sshHost = sshHost
    }

    func scoped(to sshHost: SSHHostConfig?) -> GitRunner {
        GitRunner(gitExecutable: gitExecutable, sshTransport: sshTransport, sshHost: sshHost)
    }

    var isRemote: Bool { sshHost != nil }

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
        if let sshHost {
            let output = try await sshTransport.runGit(
                host: sshHost,
                remotePath: directory,
                arguments: arguments,
                stdinData: stdinData
            )
            return CommandOutput(
                exitCode: output.exitCode,
                stdout: output.stdout,
                stderr: output.stderr
            )
        }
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

    // MARK: - Safe Text Decoding & Guard Helpers

    private enum DecodedDataResult: Sendable {
        case text(String, encodingName: String?)
        case guarded(DiffGuardReason)
    }

    static func decodeTextSafely(
        _ data: Data,
        checkLongLines: Bool
    ) -> (text: String?, encodingName: String?, guardReason: DiffGuardReason?) {
        if data.isEmpty {
            return ("", nil, nil)
        }

        // Detect UTF-16 BOM before NUL-byte binary check (UTF-16 contains NUL bytes for ASCII).
        let hasUTF16LEBOM = data.count >= 2 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE
        let hasUTF16BEBOM = data.count >= 2 && data[data.startIndex] == 0xFE && data[data.startIndex + 1] == 0xFF
        let hasUTF16BOM = hasUTF16LEBOM || hasUTF16BEBOM

        if !hasUTF16BOM {
            let probe = data.prefix(binaryProbeBytes)
            if probe.contains(0) {
                return (nil, nil, .binary)
            }
        }

        let decoded: String
        let encodingName: String?

        if hasUTF16BOM, let utf16 = String(data: data, encoding: .utf16) {
            decoded = utf16
            encodingName = "UTF-16"
        } else if let utf8 = String(data: data, encoding: .utf8) {
            decoded = utf8
            encodingName = nil
        } else if let gb18030 = decodeGB18030(data) {
            decoded = gb18030
            encodingName = "GB18030"
        } else if let latin1 = String(data: data, encoding: .isoLatin1) {
            decoded = latin1
            encodingName = "ISO-Latin-1"
        } else {
            return (nil, nil, .unreadable("不支持的文件字符编码"))
        }

        if checkLongLines {
            let maxLineLen = maxLineLength(in: decoded)
            if maxLineLen > maxSingleLineLength {
                return (nil, encodingName, .longLine(maxLineLength: maxLineLen))
            }
        }

        return (decoded, encodingName, nil)
    }

    private static func decodeGB18030(_ data: Data) -> String? {
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        return String(data: data, encoding: String.Encoding(rawValue: nsEncoding))
    }

    private static func maxLineLength(in text: String) -> Int {
        var maxLen = 0
        var currentLen = 0
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                if currentLen > maxLen { maxLen = currentLen }
                currentLen = 0
            } else {
                currentLen += 1
            }
        }
        return max(maxLen, currentLen)
    }

    private static func joinPath(_ base: String, _ relative: String) -> String {
        let trimmedBase = base.hasSuffix("/") && base.count > 1 ? String(base.dropLast()) : base
        let trimmedRel = relative.hasPrefix("/") ? String(relative.dropFirst()) : relative
        return trimmedRel.isEmpty ? trimmedBase : "\(trimmedBase)/\(trimmedRel)"
    }

    private func readWorkingFileSafely(
        in directory: String,
        relativePath: String,
        forcePreview: Bool
    ) async -> (data: Data?, sizeBytes: Int, guardReason: DiffGuardReason?) {
        if let sshHost {
            let remoteFilePath = Self.joinPath(directory, relativePath)
            guard await sshTransport.remoteFileExists(host: sshHost, remoteFilePath: remoteFilePath) else {
                return (nil, 0, .unreadable("文件在远端磁盘上不存在"))
            }
            guard let size = await sshTransport.remoteFileSize(host: sshHost, remoteFilePath: remoteFilePath) else {
                return (nil, 0, .unreadable("无法获取远端文件大小"))
            }
            if !forcePreview && size > Self.maxDiffFileSizeBytes {
                return (nil, size, .tooLarge(bytes: size))
            }
            do {
                let limit = (forcePreview && size > Self.forcePreviewMaxBytes) ? Self.forcePreviewMaxBytes : nil
                let data = try await sshTransport.readRemoteFile(
                    host: sshHost,
                    remoteFilePath: remoteFilePath,
                    maxBytes: limit
                )
                return (data, size, nil)
            } catch {
                return (nil, size, .unreadable("读取远端文件失败: \(error.localizedDescription)"))
            }
        }

        let fullURL = URL(fileURLWithPath: directory).appendingPathComponent(relativePath)
        let path = fullURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            return (nil, 0, .unreadable("文件在磁盘上不存在"))
        }

        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if !forcePreview && size > Self.maxDiffFileSizeBytes {
                return (nil, size, .tooLarge(bytes: size))
            }

            if forcePreview && size > Self.forcePreviewMaxBytes {
                let handle = try FileHandle(forReadingFrom: fullURL)
                defer { try? handle.close() }
                let chunk = try handle.read(upToCount: Self.forcePreviewMaxBytes) ?? Data()
                return (chunk, size, nil)
            } else {
                let data = try Data(contentsOf: fullURL)
                return (data, size, nil)
            }
        } catch {
            return (nil, 0, .unreadable("读取文件失败: \(error.localizedDescription)"))
        }
    }

    func readWorkingFileRawData(
        in directory: String,
        relativePath: String,
        maxBytes: Int? = nil
    ) async throws -> Data {
        if let sshHost {
            let remoteFilePath = Self.joinPath(directory, relativePath)
            return try await sshTransport.readRemoteFile(
                host: sshHost,
                remoteFilePath: remoteFilePath,
                maxBytes: maxBytes
            )
        }
        let fileURL = URL(fileURLWithPath: directory).appendingPathComponent(relativePath)
        if let maxBytes {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            return try handle.read(upToCount: maxBytes) ?? Data()
        }
        return try Data(contentsOf: fileURL)
    }

    @discardableResult
    func writeWorkingFileData(
        in directory: String,
        relativePath: String,
        data: Data,
        expectedSHA256: String? = nil
    ) async throws -> String {
        if let sshHost {
            let remoteFilePath = Self.joinPath(directory, relativePath)
            return try await sshTransport.writeRemoteFile(
                host: sshHost,
                remoteFilePath: remoteFilePath,
                data: data,
                expectedSHA256: expectedSHA256
            )
        }
        let fileURL = URL(fileURLWithPath: directory).appendingPathComponent(relativePath)
        return try FaithfulTextFile.writeDataSafely(
            data,
            to: fileURL,
            expectedSHA256: expectedSHA256
        )
    }

    func writeWorkingFile(in directory: String, relativePath: String, content: String) async throws {
        guard let data = content.data(using: .utf8) else {
            throw GitError.invalidInput("无效的 UTF-8 内容")
        }
        _ = try await writeWorkingFileData(
            in: directory,
            relativePath: relativePath,
            data: data
        )
    }

    func workingFileExists(in directory: String, relativePath: String) async -> Bool {
        if let sshHost {
            let remoteFilePath = Self.joinPath(directory, relativePath)
            return await sshTransport.remoteFileExists(host: sshHost, remoteFilePath: remoteFilePath)
        }
        let fileURL = URL(fileURLWithPath: directory).appendingPathComponent(relativePath)
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    func listDirectory(
        in directory: String,
        relativeDir: String,
        ignoredNames: Set<String>
    ) async throws -> [RemoteDirectoryEntry] {
        if let sshHost {
            return try await sshTransport.listRemoteDirectory(
                host: sshHost,
                basePath: directory,
                relativeDir: relativeDir,
                ignoredNames: ignoredNames,
                directoriesOnly: false
            )
        }

        let targetURL = relativeDir.isEmpty
            ? URL(fileURLWithPath: directory)
            : URL(fileURLWithPath: directory).appendingPathComponent(relativeDir)
        let contents = try FileManager.default.contentsOfDirectory(
            at: targetURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        return contents.compactMap { url in
            let name = url.lastPathComponent
            if ignoredNames.contains(name) {
                return nil
            }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let relPath = relativeDir.isEmpty ? name : "\(relativeDir)/\(name)"
            return RemoteDirectoryEntry(name: name, relativePath: relPath, isDirectory: isDir)
        }.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private func gitObjectSize(in directory: String, spec: String) async -> Int? {
        let output = try? await run(in: directory, arguments: ["cat-file", "-s", spec])
        guard let output, output.exitCode == 0 else { return nil }
        let str = String(data: output.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Int(str)
    }

    private func readGitBlobSafely(
        in directory: String,
        spec: String,
        forcePreview: Bool
    ) async -> (data: Data?, sizeBytes: Int, exists: Bool, guardReason: DiffGuardReason?) {
        guard let size = await gitObjectSize(in: directory, spec: spec) else {
            return (nil, 0, false, nil)
        }
        if !forcePreview && size > Self.maxDiffFileSizeBytes {
            return (nil, size, true, .tooLarge(bytes: size))
        }
        guard let output = try? await run(in: directory, arguments: ["cat-file", "-p", spec]),
              output.exitCode == 0 else {
            return (nil, size, false, nil)
        }
        if forcePreview && output.stdout.count > Self.forcePreviewMaxBytes {
            return (Data(output.stdout.prefix(Self.forcePreviewMaxBytes)), size, true, nil)
        }
        return (output.stdout, size, true, nil)
    }

    // MARK: - Repository Inspection

    func initRepo(at path: String) async throws {
        _ = try await runString(in: path, arguments: ["init"])
    }

    func validateRepo(at path: String) async -> String? {
        if sshHost == nil {
            guard FileManager.default.fileExists(atPath: path) else { return nil }
        }
        let args = ["rev-parse", "--show-toplevel"]
        guard let result = try? await runString(in: path, arguments: args) else {
            return nil
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func headHash(at path: String) async -> String? {
        guard let output = try? await run(in: path, arguments: ["rev-parse", "--verify", "HEAD"]),
              output.exitCode == 0 else {
            return nil
        }
        let trimmed = (String(data: output.stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func headCommitDate(at path: String) async -> Date? {
        guard let output = try? await run(in: path, arguments: ["log", "-1", "--format=%ct", "HEAD"]),
              output.exitCode == 0 else {
            return nil
        }
        let trimmed = (String(data: output.stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let seconds = TimeInterval(trimmed), seconds > 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Returns the most recent commit timestamp for each tracked path in `trackedPaths`.
    /// Untracked paths (never committed) are omitted from the returned dictionary.
    func lastCommitDates(
        at path: String,
        forTrackedPaths trackedPaths: Set<String>,
        maxCommits: Int = 200
    ) async -> [String: Date] {
        guard !trackedPaths.isEmpty else { return [:] }
        let marker = "__GITWISH_COMMIT__"
        guard let output = try? await run(
            in: path,
            arguments: ["-c", "core.quotepath=false", "log", "-n", "\(maxCommits)", "--format=\(marker)%ct", "--name-only"]
        ), output.exitCode == 0 else {
            return [:]
        }

        let raw = String(data: output.stdout, encoding: .utf8) ?? ""
        var datesByPath: [String: Date] = [:]
        var currentDate: Date?
        var oldestSeenDate: Date?

        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix(marker) {
                let tsStr = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let sec = TimeInterval(tsStr), sec > 0 {
                    let date = Date(timeIntervalSince1970: sec)
                    currentDate = date
                    oldestSeenDate = date
                } else {
                    currentDate = nil
                }
            } else if !line.isEmpty, let currentDate {
                if trackedPaths.contains(line), datesByPath[line] == nil {
                    datesByPath[line] = currentDate
                    if datesByPath.count >= trackedPaths.count {
                        break
                    }
                }
            }
        }

        // For any tracked file not touched within the last `maxCommits`, query individually (capped)
        // or fall back to the oldest scanned commit date.
        let remaining = trackedPaths.subtracting(datesByPath.keys)
        if !remaining.isEmpty {
            if remaining.count <= 10 {
                for relPath in remaining {
                    if let singleOut = try? await run(
                        in: path,
                        arguments: ["log", "-1", "--format=%ct", "--", relPath]
                    ), singleOut.exitCode == 0 {
                        let tsStr = (String(data: singleOut.stdout, encoding: .utf8) ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if let sec = TimeInterval(tsStr), sec > 0 {
                            datesByPath[relPath] = Date(timeIntervalSince1970: sec)
                        }
                    }
                }
            } else if let oldestSeenDate {
                for relPath in remaining {
                    datesByPath[relPath] = oldestSeenDate
                }
            }
        }

        return datesByPath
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

    func aheadBehind(at path: String) async -> AheadBehind {
        guard let output = try? await run(
            in: path,
            arguments: ["rev-list", "--left-right", "--count", "HEAD...@{upstream}"]
        ), output.exitCode == 0 else {
            return .zero
        }
        let raw = (String(data: output.stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = raw.split(whereSeparator: { $0.isWhitespace })
        guard parts.count >= 2, let ahead = Int(parts[0]), let behind = Int(parts[1]) else {
            return .zero
        }
        return AheadBehind(ahead: ahead, behind: behind)
    }

    func unpushedCommitHashes(at path: String, maxUntrackedCount: Int = 1000) async -> Set<String> {
        if let output = try? await run(
            in: path,
            arguments: ["rev-list", "@{upstream}..HEAD"]
        ), output.exitCode == 0 {
            return parseCommitHashSet(from: output.stdout)
        }

        if let output = try? await run(
            in: path,
            arguments: ["rev-list", "--max-count=\(maxUntrackedCount)", "HEAD", "--not", "--remotes"]
        ), output.exitCode == 0 {
            return parseCommitHashSet(from: output.stdout)
        }

        return []
    }

    private func parseCommitHashSet(from data: Data) -> Set<String> {
        let raw = String(data: data, encoding: .utf8) ?? ""
        var hashes = Set<String>()
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                hashes.insert(trimmed)
            }
        }
        return hashes
    }

    func listBranches(at path: String) async -> [BranchInfo] {
        guard let output = try? await run(
            in: path,
            arguments: [
                "for-each-ref",
                "--sort=-committerdate",
                "--format=%(HEAD)\t%(refname)\t%(refname:short)\t%(upstream:short)\t%(worktreepath)",
                "refs/heads",
                "refs/remotes"
            ]
        ), output.exitCode == 0 else {
            return []
        }

        let raw = String(data: output.stdout, encoding: .utf8) ?? ""
        var branches: [BranchInfo] = []
        for line in raw.components(separatedBy: .newlines) where !line.isEmpty {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 4 else { continue }
            let isCurrent = fields[0] == "*"
            let fullRef = fields[1]
            let shortName = fields[2]
            let upstream = fields[3].isEmpty ? nil : fields[3]
            let rawWorktreePath = fields.count >= 5 ? fields[4] : ""

            // Skip symbolic HEAD refs like origin/HEAD
            if fullRef.hasSuffix("/HEAD") { continue }
            let isRemote = fullRef.hasPrefix("refs/remotes/")
            let worktreePath = (!isCurrent && !isRemote && !rawWorktreePath.isEmpty) ? rawWorktreePath : nil
            branches.append(BranchInfo(
                name: shortName,
                isCurrent: isCurrent,
                isRemote: isRemote,
                upstream: upstream,
                worktreePath: worktreePath
            ))
        }
        return branches
    }

    func switchBranch(at path: String, branch: BranchInfo) async throws {
        if branch.isRemote {
            // e.g. "origin/feature/x" -> local name "feature/x"
            let parts = branch.name.split(separator: "/", maxSplits: 1)
            let localName = parts.count == 2 ? String(parts[1]) : branch.name
            // If local branch already exists, switch directly; otherwise track remote
            let verify = try await run(in: path, arguments: ["show-ref", "--verify", "--quiet", "refs/heads/\(localName)"])
            if verify.exitCode == 0 {
                _ = try await runString(in: path, arguments: ["switch", localName])
            } else {
                _ = try await runString(in: path, arguments: ["switch", "--track", branch.name])
            }
        } else {
            _ = try await runString(in: path, arguments: ["switch", branch.name])
        }
    }

    func createBranch(at path: String, name: String, startPoint: String? = nil) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitError.invalidInput("分支名称不能为空")
        }
        var args = ["switch", "-c", trimmed]
        if let start = startPoint?.trimmingCharacters(in: .whitespacesAndNewlines), !start.isEmpty {
            args.append(start)
        }
        _ = try await runString(in: path, arguments: args)
    }

    func fetch(at path: String) async throws {
        _ = try await runString(in: path, arguments: ["fetch", "--all", "--prune"])
    }

    func pull(at path: String) async throws {
        _ = try await runString(in: path, arguments: ["pull"])
    }

    func push(at path: String) async throws {
        // Check if current branch has an upstream; if not, push with -u origin <branch>
        let upstreamCheck = try await run(in: path, arguments: ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"])
        if upstreamCheck.exitCode == 0 {
            _ = try await runString(in: path, arguments: ["push"])
        } else {
            let branch = await currentBranch(at: path)
            if branch != "unborn" && !branch.hasPrefix("HEAD (") {
                _ = try await runString(in: path, arguments: ["push", "-u", "origin", branch])
            } else {
                _ = try await runString(in: path, arguments: ["push"])
            }
        }
    }

    func listWorktrees(at path: String) async -> [WorktreeInfo] {
        guard let raw = try? await runString(in: path, arguments: ["worktree", "list", "--porcelain"]) else {
            return []
        }

        var result: [WorktreeInfo] = []
        var currentPath: String?
        var currentHead = ""
        var currentBranch = "detached"
        var currentDetached = false
        var currentLocked = false
        var currentLockReason: String?
        var currentPrunable = false
        var currentPrunableReason: String?

        func flush() {
            guard let wtPath = currentPath else { return }
            let isMain = result.isEmpty
            result.append(WorktreeInfo(
                path: wtPath,
                branch: currentBranch,
                head: currentHead,
                isMain: isMain,
                isDetached: currentDetached,
                isLocked: currentLocked,
                lockReason: currentLockReason,
                isPrunable: currentPrunable,
                prunableReason: currentPrunableReason
            ))
            currentPath = nil
            currentHead = ""
            currentBranch = "detached"
            currentDetached = false
            currentLocked = false
            currentLockReason = nil
            currentPrunable = false
            currentPrunableReason = nil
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
                currentDetached = false
            } else if line == "detached" {
                currentBranch = "detached"
                currentDetached = true
            } else if line == "locked" {
                currentLocked = true
                currentLockReason = nil
            } else if line.hasPrefix("locked ") {
                currentLocked = true
                let reason = String(line.dropFirst("locked ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                currentLockReason = reason.isEmpty ? nil : reason
            } else if line == "prunable" {
                currentPrunable = true
                currentPrunableReason = nil
            } else if line.hasPrefix("prunable ") {
                currentPrunable = true
                let reason = String(line.dropFirst("prunable ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                currentPrunableReason = reason.isEmpty ? nil : reason
            }
        }
        flush()
        return result
    }

    func aheadBehindRefs(at path: String, baseRef: String, targetRef: String) async -> AheadBehind {
        guard !baseRef.isEmpty, !targetRef.isEmpty else { return .zero }
        guard let output = try? await run(
            in: path,
            arguments: ["rev-list", "--left-right", "--count", "\(targetRef)...\(baseRef)"]
        ), output.exitCode == 0 else {
            return .zero
        }
        let raw = (String(data: output.stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = raw.split(whereSeparator: { $0.isWhitespace })
        guard parts.count >= 2, let ahead = Int(parts[0]), let behind = Int(parts[1]) else {
            return .zero
        }
        return AheadBehind(ahead: ahead, behind: behind)
    }

    func addWorktree(
        at repoPath: String,
        destinationPath: String,
        newBranch: String? = nil,
        existingBranch: BranchInfo? = nil,
        startPoint: String? = nil
    ) async throws {
        let trimmedDest = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDest.isEmpty else {
            throw GitError.invalidInput("Worktree 目录路径不能为空")
        }

        if !isRemote {
            let parentURL = URL(fileURLWithPath: trimmedDest).deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parentURL.path) {
                do {
                    try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
                } catch {
                    throw GitError.fileIOFailed("无法创建父目录 \(parentURL.path)：\(error.localizedDescription)")
                }
            }
        }

        if let newBranch = newBranch?.trimmingCharacters(in: .whitespacesAndNewlines), !newBranch.isEmpty {
            guard !newBranch.hasPrefix("-") else {
                throw GitError.invalidInput("分支名称不能以 '-' 开头")
            }
            var args = ["worktree", "add", "-b", newBranch, trimmedDest]
            if let start = startPoint?.trimmingCharacters(in: .whitespacesAndNewlines), !start.isEmpty {
                args.append(start)
            }
            _ = try await runString(in: repoPath, arguments: args)
            return
        }

        if let existingBranch {
            if existingBranch.isRemote {
                let parts = existingBranch.name.split(separator: "/", maxSplits: 1)
                let localName = parts.count == 2 ? String(parts[1]) : existingBranch.name
                let verify = try await run(
                    in: repoPath,
                    arguments: ["show-ref", "--verify", "--quiet", "refs/heads/\(localName)"]
                )
                if verify.exitCode == 0 {
                    _ = try await runString(in: repoPath, arguments: ["worktree", "add", trimmedDest, localName])
                } else {
                    _ = try await runString(
                        in: repoPath,
                        arguments: ["worktree", "add", "--track", "-b", localName, trimmedDest, existingBranch.name]
                    )
                }
            } else {
                _ = try await runString(in: repoPath, arguments: ["worktree", "add", trimmedDest, existingBranch.name])
            }
            return
        }

        throw GitError.invalidInput("请指定新分支名或已有分支")
    }

    func renameBranch(at repoPath: String, oldName: String, newName: String) async throws {
        let trimmedOld = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOld.isEmpty, !trimmedNew.isEmpty else {
            throw GitError.invalidInput("分支名称不能为空")
        }
        guard !trimmedOld.hasPrefix("-"), !trimmedNew.hasPrefix("-") else {
            throw GitError.invalidInput("分支名称不能以 '-' 开头")
        }
        guard trimmedOld != trimmedNew else {
            throw GitError.invalidInput("新分支名与当前分支名相同")
        }
        _ = try await runString(in: repoPath, arguments: ["branch", "-m", trimmedOld, trimmedNew])
    }

    func moveWorktree(at mainRepoPath: String, from sourcePath: String, to destinationPath: String) async throws {
        let trimmedSource = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDest = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty, !trimmedDest.isEmpty else {
            throw GitError.invalidInput("Worktree 路径不能为空")
        }
        guard WorktreePathHelper.normalizePath(trimmedSource) != WorktreePathHelper.normalizePath(trimmedDest) else {
            throw GitError.invalidInput("新目录路径与当前路径相同")
        }
        if !isRemote {
            let parentURL = URL(fileURLWithPath: trimmedDest).deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parentURL.path) {
                do {
                    try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
                } catch {
                    throw GitError.fileIOFailed("无法创建父目录 \(parentURL.path)：\(error.localizedDescription)")
                }
            }
        }
        _ = try await runString(in: mainRepoPath, arguments: ["worktree", "move", trimmedSource, trimmedDest])
    }

    func removeWorktree(at mainRepoPath: String, worktreePath: String, force: Bool = false) async throws {
        let trimmedPath = worktreePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw GitError.invalidInput("Worktree 路径不能为空")
        }
        var args = ["worktree", "remove"]
        if force {
            args.append("--force")
        }
        args.append(trimmedPath)
        _ = try await runString(in: mainRepoPath, arguments: args)
    }

    func pruneWorktrees(at repoPath: String) async throws {
        _ = try await runString(in: repoPath, arguments: ["worktree", "prune"])
    }

    func deleteBranch(at repoPath: String, name: String, force: Bool = false) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitError.invalidInput("分支名称不能为空")
        }
        guard !trimmed.hasPrefix("-") else {
            throw GitError.invalidInput("分支名称不能以 '-' 开头")
        }
        _ = try await runString(in: repoPath, arguments: ["branch", force ? "-D" : "-d", trimmed])
    }

    struct StatusGuardResult: Sendable {
        let changes: [FileChange]
        let collapsedUntrackedDirs: Bool
    }

    static let maxUntrackedFilesBeforeCollapse = 1_000

    func status(at path: String) async throws -> [FileChange] {
        try await statusWithGuard(at: path).changes
    }

    func statusWithGuard(
        at path: String,
        maxUntrackedFiles: Int = maxUntrackedFilesBeforeCollapse
    ) async throws -> StatusGuardResult {
        // -z avoids path quoting/escaping issues with non-ASCII or space-containing filenames
        let output = try await run(in: path, arguments: ["status", "--porcelain=v1", "-uall", "-z"])
        if output.exitCode != 0 {
            let errText = String(data: output.stderr, encoding: .utf8) ?? ""
            throw GitError.commandFailed(command: "git status", code: output.exitCode, stderr: errText)
        }

        let raw = String(data: output.stdout, encoding: .utf8) ?? ""
        let parsed = parsePorcelainStatus(raw)
        let untrackedCount = parsed.reduce(0) { $0 + ($1.status == .untracked ? 1 : 0) }

        if untrackedCount > maxUntrackedFiles {
            // Fall back to -unormal directory aggregation so unignored node_modules/.venv cannot blow up memory/UI
            let normalOutput = try await run(in: path, arguments: ["status", "--porcelain=v1", "-unormal", "-z"])
            if normalOutput.exitCode == 0 {
                let normalRaw = String(data: normalOutput.stdout, encoding: .utf8) ?? ""
                return StatusGuardResult(changes: parsePorcelainStatus(normalRaw), collapsedUntrackedDirs: true)
            }
        }
        return StatusGuardResult(changes: parsed, collapsedUntrackedDirs: false)
    }

    private func parsePorcelainStatus(_ raw: String) -> [FileChange] {
        let entries = raw.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var changes: [FileChange] = []
        var indexByPath: [String: Int] = [:]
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

            if let existingIdx = indexByPath[filePath] {
                let existing = changes[existingIdx]
                if existing.status == .deleted && status == .untracked {
                    changes[existingIdx].hasUntrackedLocalCopy = true
                } else if existing.status == .untracked && status == .deleted {
                    changes[existingIdx] = FileChange(
                        path: filePath,
                        status: .deleted,
                        isChecked: true,
                        oldPath: oldPath,
                        hasUntrackedLocalCopy: true
                    )
                }
            } else {
                indexByPath[filePath] = changes.count
                changes.append(FileChange(
                    path: filePath,
                    status: status,
                    isChecked: status != .untracked,
                    oldPath: oldPath
                ))
            }
            idx += 1
        }
        return changes
    }

    func log(
        at path: String,
        limit: Int = 300,
        skip: Int = 0,
        grep: String? = nil,
        branchScope: LogBranchScope = .currentBranch
    ) async throws -> [CommitEntry] {
        let format = "%H%x1f%h%x1f%P%x1f%an%x1f%ar%x1f%s%x1f%b%x1e"
        var args = ["log", "-n", "\(limit)", "--skip=\(skip)", "--format=\(format)"]
        if let query = grep?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            args.append("--regexp-ignore-case")
            args.append("--grep=\(query)")
        }
        switch branchScope {
        case .currentBranch:
            break
        case .allBranches:
            args.append("--all")
        case .branch(let name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                args.append(trimmed)
            }
        }

        let output = try await run(in: path, arguments: args)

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
            let hasBody = fields.count >= 7 && !fields[6].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let singleLineSubject = fields[5]
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            commits.append(CommitEntry(
                hash: fields[0],
                shortHash: fields[1],
                parents: parents,
                author: fields[3],
                relativeDate: fields[4],
                subject: singleLineSubject,
                hasBody: hasBody
            ))
        }
        return commits
    }

    func commitDetail(at path: String, commitHash: String) async throws -> CommitDetail {
        let format = "%H%x1f%h%x1f%P%x1f%an%x1f%ae%x1f%ai%x1f%B"
        let raw = try await runString(
            in: path,
            arguments: ["show", "-s", "--format=\(format)", commitHash]
        )
        let fields = raw.split(separator: "\u{1f}", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 7 else {
            throw GitError.invalidInput("无法解析提交详情: \(commitHash)")
        }
        let parents = fields[2].split(separator: " ").map(String.init)
        let fullMessage = fields[6].trimmingCharacters(in: .newlines)
        return CommitDetail(
            hash: fields[0],
            shortHash: fields[1],
            parents: parents,
            author: fields[3],
            authorEmail: fields[4],
            dateISO: fields[5],
            fullMessage: fullMessage
        )
    }

    func latestCommitMessage(at path: String) async -> String? {
        guard let output = try? await run(in: path, arguments: ["log", "-1", "--format=%B"]),
              output.exitCode == 0 else {
            return nil
        }
        let msg = (String(data: output.stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .newlines)
        return msg.isEmpty ? nil : msg
    }

    // MARK: - Diff Inspection

    func workingDiff(
        at path: String,
        filePath: String,
        status: FileChangeStatus = .modified,
        forcePreview: Bool = false,
        suppressDiff: Bool = false
    ) async throws -> DiffSideResult {
        // Deleted file: right side is empty, left side comes from HEAD
        if status == .deleted {
            async let headBlobTask = readGitBlobSafely(in: path, spec: "HEAD:\(filePath)", forcePreview: forcePreview)
            async let diffTask: String = {
                guard !forcePreview else { return "" }
                return (try? await runString(
                    in: path,
                    arguments: ["diff", "--no-color", "HEAD", "--", filePath],
                    allowNonZeroExit: true
                )) ?? ""
            }()

            let headBlob = await headBlobTask
            if let reason = headBlob.guardReason {
                return .largeOrBinary(reason: reason, fileSizeBytes: headBlob.sizeBytes)
            }
            let decodedHead = Self.decodeTextSafely(headBlob.data ?? Data(), checkLongLines: !forcePreview)
            if let reason = decodedHead.guardReason {
                return .largeOrBinary(reason: reason, fileSizeBytes: headBlob.sizeBytes)
            }
            let unifiedDiff = await diffTask
            return DiffParser.buildSideBySide(
                leftContent: decodedHead.text ?? "",
                rightContent: "",
                unifiedDiff: unifiedDiff,
                isTruncatedPreview: forcePreview && headBlob.sizeBytes > Self.forcePreviewMaxBytes,
                fileSizeBytes: headBlob.sizeBytes,
                detectedEncodingName: decodedHead.encodingName
            )
        }

        // Read working tree file safely with size, binary, encoding, and long-line guards
        let workingRead = await readWorkingFileSafely(in: path, relativePath: filePath, forcePreview: forcePreview)
        if let reason = workingRead.guardReason {
            return .largeOrBinary(reason: reason, fileSizeBytes: workingRead.sizeBytes)
        }
        let decodedWorking = Self.decodeTextSafely(workingRead.data ?? Data(), checkLongLines: !forcePreview)
        if let reason = decodedWorking.guardReason {
            return .largeOrBinary(reason: reason, fileSizeBytes: workingRead.sizeBytes)
        }
        let isTruncated = forcePreview && workingRead.sizeBytes > Self.forcePreviewMaxBytes
        let workingFaithfulFile: FaithfulTextFile? = (!isTruncated && decodedWorking.encodingName == nil)
            ? FaithfulTextFile.parseUTF8(data: workingRead.data ?? Data())
            : nil
        let workingContent = workingFaithfulFile?.normalizedText ?? (decodedWorking.text ?? "")

        if suppressDiff {
            return DiffSideResult(
                leftContent: "",
                rightContent: workingContent,
                leftHighlights: [:],
                rightHighlights: [:],
                leftInlineRanges: [:],
                rightInlineRanges: [:],
                sideLines: [],
                hunks: [],
                unifiedDiff: "",
                guardReason: nil,
                isTruncatedPreview: isTruncated,
                fileSizeBytes: workingRead.sizeBytes,
                detectedEncodingName: decodedWorking.encodingName,
                workingFaithfulFile: workingFaithfulFile
            )
        }

        // Untracked or newly added (including unborn HEAD): left is empty, all right lines are added
        if status == .untracked || status == .added {
            return DiffParser.buildSideBySide(
                leftContent: "",
                rightContent: workingContent,
                unifiedDiff: "",
                isTruncatedPreview: isTruncated,
                fileSizeBytes: workingRead.sizeBytes,
                detectedEncodingName: decodedWorking.encodingName,
                workingFaithfulFile: workingFaithfulFile
            )
        }

        // Fetch HEAD blob and unified diff concurrently to minimize file-switch latency
        async let headBlobTask = readGitBlobSafely(in: path, spec: "HEAD:\(filePath)", forcePreview: forcePreview)
        async let headDiffTask: String = {
            guard !forcePreview else { return "" }
            return (try? await runString(
                in: path,
                arguments: ["diff", "--no-color", "HEAD", "--", filePath],
                allowNonZeroExit: true
            )) ?? ""
        }()

        let headBlob = await headBlobTask
        if let reason = headBlob.guardReason {
            return .largeOrBinary(reason: reason, fileSizeBytes: max(workingRead.sizeBytes, headBlob.sizeBytes))
        }

        let headContent: String
        if headBlob.exists, let headData = headBlob.data {
            let decodedHead = Self.decodeTextSafely(headData, checkLongLines: !forcePreview)
            if let reason = decodedHead.guardReason {
                return .largeOrBinary(reason: reason, fileSizeBytes: max(workingRead.sizeBytes, headBlob.sizeBytes))
            }
            headContent = decodedHead.text ?? ""
        } else {
            headContent = ""
        }

        var unifiedDiff = ""
        if !forcePreview {
            if headBlob.exists {
                unifiedDiff = await headDiffTask
            }
            if unifiedDiff.isEmpty {
                unifiedDiff = (try? await runString(
                    in: path,
                    arguments: ["diff", "--no-color", "--", filePath],
                    allowNonZeroExit: true
                )) ?? ""
            }
        }

        return DiffParser.buildSideBySide(
            leftContent: headContent,
            rightContent: workingContent,
            unifiedDiff: unifiedDiff,
            isTruncatedPreview: isTruncated || (forcePreview && headBlob.sizeBytes > Self.forcePreviewMaxBytes),
            fileSizeBytes: workingRead.sizeBytes,
            detectedEncodingName: decodedWorking.encodingName,
            workingFaithfulFile: workingFaithfulFile
        )
    }

    func commitFiles(at path: String, commitHash: String) async throws -> [FileChange] {
        // Use -z so filenames containing spaces, quotes, or non-ASCII (Chinese) characters are never escaped.
        let output = try await run(
            in: path,
            arguments: ["diff-tree", "--no-commit-id", "--name-status", "-r", "--root", "-z", commitHash]
        )
        if output.exitCode != 0 {
            let errText = String(data: output.stderr, encoding: .utf8) ?? ""
            throw GitError.commandFailed(command: "git diff-tree", code: output.exitCode, stderr: errText)
        }

        let raw = String(data: output.stdout, encoding: .utf8) ?? ""
        let tokens = raw.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var files: [FileChange] = []
        var idx = 0

        while idx < tokens.count {
            let statusToken = tokens[idx]
            let code = statusToken.first ?? "M"

            if code == "R" || code == "C" {
                guard idx + 2 < tokens.count else { break }
                let oldPath = tokens[idx + 1]
                let newPath = tokens[idx + 2]
                let status: FileChangeStatus = (code == "R") ? .renamed : .copied
                files.append(FileChange(path: newPath, status: status, isChecked: false, oldPath: oldPath))
                idx += 3
            } else {
                guard idx + 1 < tokens.count else { break }
                let filePath = tokens[idx + 1]
                let status: FileChangeStatus
                switch code {
                case "A": status = .added
                case "D": status = .deleted
                case "U": status = .unmerged
                default: status = .modified
                }
                files.append(FileChange(path: filePath, status: status, isChecked: false))
                idx += 2
            }
        }
        return files
    }

    func commitFileDiff(
        at path: String,
        commitHash: String,
        filePath: String,
        oldPath: String? = nil,
        forcePreview: Bool = false
    ) async throws -> DiffSideResult {
        let parentPath = oldPath ?? filePath
        async let parentBlobTask = readGitBlobSafely(in: path, spec: "\(commitHash)^:\(parentPath)", forcePreview: forcePreview)
        async let currentBlobTask = readGitBlobSafely(in: path, spec: "\(commitHash):\(filePath)", forcePreview: forcePreview)

        let parentBlob = await parentBlobTask
        let currentBlob = await currentBlobTask
        let maxBytes = max(parentBlob.sizeBytes, currentBlob.sizeBytes)

        if let reason = currentBlob.guardReason {
            return .largeOrBinary(reason: reason, fileSizeBytes: maxBytes)
        }
        if let reason = parentBlob.guardReason {
            return .largeOrBinary(reason: reason, fileSizeBytes: maxBytes)
        }

        let parentContent: String
        if parentBlob.exists, let data = parentBlob.data {
            let decoded = Self.decodeTextSafely(data, checkLongLines: !forcePreview)
            if let reason = decoded.guardReason {
                return .largeOrBinary(reason: reason, fileSizeBytes: maxBytes)
            }
            parentContent = decoded.text ?? ""
        } else {
            parentContent = ""
        }

        let commitContent: String
        var encodingName: String?
        if currentBlob.exists, let data = currentBlob.data {
            let decoded = Self.decodeTextSafely(data, checkLongLines: !forcePreview)
            if let reason = decoded.guardReason {
                return .largeOrBinary(reason: reason, fileSizeBytes: maxBytes)
            }
            commitContent = decoded.text ?? ""
            encodingName = decoded.encodingName
        } else {
            commitContent = ""
        }

        let unifiedDiff: String
        if !forcePreview {
            unifiedDiff = (try? await runString(
                in: path,
                arguments: ["show", "--no-color", "--format=", commitHash, "--", filePath],
                allowNonZeroExit: true
            )) ?? ""
        } else {
            unifiedDiff = ""
        }

        return DiffParser.buildSideBySide(
            leftContent: parentContent,
            rightContent: commitContent,
            unifiedDiff: unifiedDiff,
            isTruncatedPreview: forcePreview && maxBytes > Self.forcePreviewMaxBytes,
            fileSizeBytes: maxBytes,
            detectedEncodingName: encodingName
        )
    }

    struct CommitDiffFileStat: Sendable {
        var added: Int
        var deleted: Int
        var isBinary: Bool

        var badge: String {
            if isBinary { return "[binary]" }
            return "(+\(added)/-\(deleted))"
        }
    }

    private static let lockfileNames: Set<String> = [
        "package-lock.json",
        "yarn.lock",
        "pnpm-lock.yaml",
        "package.resolved",
        "podfile.lock",
        "cargo.lock",
        "gemfile.lock",
        "poetry.lock",
        "uv.lock",
        "composer.lock",
        "go.sum",
        "flake.lock",
        "bun.lockb",
        "bun.lock"
    ]

    private static let lowValueExtensions: Set<String> = [
        // Styles / CSS
        "css", "scss", "sass", "less", "styl", "pcss",
        // Snapshots / sourcemaps
        "snap", "map",
        // Static / media / font / binary / archive / db assets
        "png", "jpg", "jpeg", "gif", "webp", "ico", "icns", "svg", "pdf",
        "woff", "woff2", "ttf", "otf", "eot",
        "mp3", "wav", "m4a", "mp4", "mov", "webm",
        "zip", "tar", "gz", "tgz", "7z", "rar",
        "sqlite", "sqlite3", "db"
    ]

    private static let lowValueDirectoryNames: Set<String> = [
        "tests", "test", "__tests__", "spec", "specs", "uitests", "unittests",
        "generated", "__generated__", "dist", "build", "snapshots", "__snapshots__"
    ]

    /// Classifies files whose full diff adds very little signal for summarizing core commit intent.
    static func isLowValueForCommitMessage(_ path: String) -> Bool {
        let lowerPath = path.lowercased()
        let components = lowerPath.split(separator: "/").map(String.init)
        let fileName = components.last ?? lowerPath

        if lockfileNames.contains(fileName) {
            return true
        }
        if fileName.hasSuffix(".min.js") ||
            fileName.hasSuffix(".min.css") ||
            fileName.hasSuffix(".d.ts") ||
            fileName.hasSuffix(".g.dart") ||
            fileName.hasSuffix(".pb.go") ||
            fileName.hasSuffix(".pb.swift") ||
            fileName.hasSuffix("_pb2.py") ||
            fileName.contains(".generated.") ||
            fileName.contains(".gen.") {
            return true
        }
        if components.contains(where: { $0.hasSuffix(".xcassets") || lowValueDirectoryNames.contains($0) }) {
            return true
        }

        // Common test filename patterns
        let stem: String
        let ext: String
        if let dotIndex = fileName.lastIndex(of: ".") {
            stem = String(fileName[..<dotIndex])
            ext = String(fileName[fileName.index(after: dotIndex)...])
        } else {
            stem = fileName
            ext = ""
        }
        if lowValueExtensions.contains(ext) {
            return true
        }
        if stem.hasSuffix("tests") ||
            stem.hasSuffix("test") ||
            stem.hasPrefix("test_") ||
            stem.hasSuffix("_test") ||
            stem.hasSuffix(".test") ||
            stem.hasSuffix(".spec") ||
            stem.hasSuffix("_spec") {
            return true
        }
        return false
    }

    static func parseNumstat(_ raw: String) -> [String: CommitDiffFileStat] {
        var result: [String: CommitDiffFileStat] = [:]
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let addedStr = parts[0]
            let deletedStr = parts[1]
            let filePath = String(parts[2])
            if addedStr == "-" || deletedStr == "-" {
                result[filePath] = CommitDiffFileStat(added: 0, deleted: 0, isBinary: true)
            } else {
                result[filePath] = CommitDiffFileStat(
                    added: Int(addedStr) ?? 0,
                    deleted: Int(deletedStr) ?? 0,
                    isBinary: false
                )
            }
        }
        return result
    }

    /// Strips redundant git metadata headers from unified diffs to preserve prompt budget for code changes.
    static func compactUnifiedDiff(_ raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines)
        var out: [String] = []
        out.reserveCapacity(lines.count)
        var pendingFileHeader: String?

        for line in lines {
            if line.hasPrefix("diff --git ") {
                let parts = line.split(separator: " ")
                if let bPart = parts.last {
                    let path = bPart.hasPrefix("b/") ? String(bPart.dropFirst(2)) : String(bPart)
                    pendingFileHeader = "=== \(path) ==="
                }
                continue
            }
            if line.hasPrefix("index ") ||
                line.hasPrefix("old mode ") ||
                line.hasPrefix("new mode ") ||
                line.hasPrefix("deleted file mode ") ||
                line.hasPrefix("new file mode ") ||
                line.hasPrefix("similarity index ") ||
                line.hasPrefix("dissimilarity index ") ||
                line.hasPrefix("copy from ") ||
                line.hasPrefix("copy to ") ||
                line.hasPrefix("rename from ") ||
                line.hasPrefix("rename to ") ||
                line.hasPrefix("--- ") ||
                line.hasPrefix("+++ ") ||
                line == "\\ No newline at end of file" {
                continue
            }
            if line.hasPrefix("Binary files ") {
                if let header = pendingFileHeader {
                    out.append(header)
                    pendingFileHeader = nil
                }
                out.append("[binary changed]")
                continue
            }
            if let header = pendingFileHeader {
                out.append(header)
                pendingFileHeader = nil
            }
            if line.hasPrefix("@@ ") {
                if let closing = line.range(of: " @@") {
                    out.append(String(line[..<closing.upperBound]))
                    continue
                }
            }
            out.append(line)
        }

        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func truncateAtLineBoundary(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let marker = "\n... [diff truncated]"
        let budget = max(0, maxChars - marker.count)
        let prefix = String(text.prefix(budget))
        if let lastNewline = prefix.lastIndex(of: "\n"), lastNewline > prefix.startIndex {
            return String(prefix[..<lastNewline]) + marker
        }
        return prefix + marker
    }

    func commitDiffContext(
        at path: String,
        files: [FileChange],
        amend: Bool,
        maxChars: Int = 6_000
    ) async throws -> (diffText: String, previousMessage: String?) {
        let headRef = (try? await runString(
            in: path,
            arguments: ["rev-parse", "--verify", "HEAD"],
            allowNonZeroExit: true
        ))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasHEAD = !headRef.isEmpty

        var previousMessage: String?
        if amend && hasHEAD {
            previousMessage = await latestCommitMessage(at: path)
        }

        let trackedFiles = files.filter { $0.status != .untracked }
        let untrackedFiles = files.filter { $0.status == .untracked }

        let coreFiles = files.filter { !Self.isLowValueForCommitMessage($0.path) }
        let lowValueFiles = files.filter { Self.isLowValueForCommitMessage($0.path) }

        // Gather compact --numstat stats for tracked files so omitted files still convey change scale.
        var statsByPath: [String: CommitDiffFileStat] = [:]
        if !trackedFiles.isEmpty {
            let paths = trackedFiles.map(\.path)
            let numstatArgs: [String] = if hasHEAD {
                ["diff", "HEAD", "--numstat", "--"] + paths
            } else {
                ["diff", "--numstat", "--"] + paths
            }
            if let numstatOut = try? await runString(in: path, arguments: numstatArgs, allowNonZeroExit: true) {
                statsByPath = Self.parseNumstat(numstatOut)
            }
        }

        var sections: [String] = []
        if !files.isEmpty {
            let summaryLines = files.map { file in
                let statPart = statsByPath[file.path].map { " \($0.badge)" } ?? ""
                let omittedPart = Self.isLowValueForCommitMessage(file.path) ? " [diff omitted]" : ""
                return "- [\(file.status.label)] \(file.path)\(statPart)\(omittedPart)"
            }
            sections.append("Changed files:\n" + summaryLines.joined(separator: "\n"))
        }

        let coreTracked = coreFiles.filter { $0.status != .untracked }
        let coreCachedDeleted = coreTracked.filter { $0.status == .deleted && $0.hasUntrackedLocalCopy }
        let coreStandardTracked = coreTracked.filter { !($0.status == .deleted && $0.hasUntrackedLocalCopy) }
        let coreUntracked = coreFiles.filter { $0.status == .untracked }

        var diffSections: [String] = []

        if !coreStandardTracked.isEmpty {
            let paths = coreStandardTracked.map(\.path)
            let diffArgs: [String] = if hasHEAD {
                ["diff", "HEAD", "--no-color", "--unified=1", "--"] + paths
            } else {
                ["diff", "--no-color", "--unified=1", "--"] + paths
            }
            let diff = (try? await runString(in: path, arguments: diffArgs, allowNonZeroExit: true)) ?? ""
            let compacted = Self.compactUnifiedDiff(diff)
            if !compacted.isEmpty {
                diffSections.append(compacted)
            } else if !hasHEAD {
                for file in coreStandardTracked where file.status != .deleted {
                    diffSections.append(await readNewFileSnippet(repoPath: path, relativePath: file.path))
                }
            }
        }
        if !coreCachedDeleted.isEmpty {
            let paths = coreCachedDeleted.map(\.path)
            let cachedDiff = (try? await runString(
                in: path,
                arguments: ["diff", "--cached", "--no-color", "--unified=1", "--"] + paths,
                allowNonZeroExit: true
            )) ?? ""
            let compacted = Self.compactUnifiedDiff(cachedDiff)
            if !compacted.isEmpty {
                diffSections.append(compacted)
            }
        }
        if trackedFiles.isEmpty && files.isEmpty && amend && hasHEAD {
            let headShow = (try? await runString(
                in: path,
                arguments: ["show", "--no-color", "--format=", "--unified=1", "HEAD"],
                allowNonZeroExit: true
            )) ?? ""
            let compacted = Self.compactUnifiedDiff(headShow)
            if !compacted.isEmpty {
                diffSections.append(compacted)
            }
        }

        for file in coreUntracked {
            diffSections.append(await readNewFileSnippet(repoPath: path, relativePath: file.path))
        }

        // Fallback: if all changed files were low-value (e.g. a pure test or CSS commit),
        // include a tightly capped diff of non-lockfile low-value files so the model isn't blind.
        if diffSections.isEmpty && !lowValueFiles.isEmpty {
            let fallbackTracked = lowValueFiles.filter { file in
                guard file.status != .untracked else { return false }
                let fileName = (file.path as NSString).lastPathComponent.lowercased()
                return !Self.lockfileNames.contains(fileName)
            }
            if !fallbackTracked.isEmpty {
                let paths = fallbackTracked.map(\.path)
                let diffArgs: [String] = if hasHEAD {
                    ["diff", "HEAD", "--no-color", "--unified=1", "--"] + paths
                } else {
                    ["diff", "--no-color", "--unified=1", "--"] + paths
                }
                let diff = (try? await runString(in: path, arguments: diffArgs, allowNonZeroExit: true)) ?? ""
                let compacted = Self.compactUnifiedDiff(diff)
                if !compacted.isEmpty {
                    diffSections.append(Self.truncateAtLineBoundary(compacted, maxChars: min(2_000, maxChars)))
                }
            }
            if diffSections.isEmpty {
                let fallbackUntracked = untrackedFiles.filter { file in
                    let fileName = (file.path as NSString).lastPathComponent.lowercased()
                    return !Self.lockfileNames.contains(fileName)
                }
                for file in fallbackUntracked.prefix(2) {
                    diffSections.append(await readNewFileSnippet(repoPath: path, relativePath: file.path, perFileLimit: 800))
                }
            }
        }

        sections.append(contentsOf: diffSections)
        let combined = sections.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (Self.truncateAtLineBoundary(combined, maxChars: maxChars), previousMessage)
    }

    private func readNewFileSnippet(repoPath: String, relativePath: String, perFileLimit: Int = 1200) async -> String {
        let readResult = await readWorkingFileSafely(in: repoPath, relativePath: relativePath, forcePreview: true)
        guard let data = readResult.data else {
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

    func stageFiles(at path: String, paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        _ = try await runString(in: path, arguments: ["add", "--"] + paths)
    }

    func unstageFiles(at path: String, paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        let resetOutput = try await run(in: path, arguments: ["reset", "HEAD", "--"] + paths)
        if resetOutput.exitCode != 0 {
            _ = try await runString(in: path, arguments: ["rm", "--cached", "--"] + paths)
        }
    }

    func removeFromIndexCached(at path: String, paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        _ = try await runString(in: path, arguments: ["rm", "--cached", "--"] + paths)
    }

    func commit(
        at path: String,
        files: [String],
        removeCachedFiles: [String] = [],
        uncheckedCachedDeletions: [String] = [],
        message: String,
        amend: Bool
    ) async throws {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else {
            throw GitError.invalidInput("提交信息不能为空")
        }
        guard !files.isEmpty || !removeCachedFiles.isEmpty || amend else {
            throw GitError.invalidInput("请至少勾选一个要提交的文件")
        }

        // Clear any leftover staged entries so only checked files are committed (IDEA model)
        _ = try await runString(in: path, arguments: ["reset", "--quiet"], allowNonZeroExit: true)

        if !files.isEmpty {
            _ = try await runString(in: path, arguments: ["add", "--"] + files)
        }
        if !removeCachedFiles.isEmpty {
            _ = try await runString(in: path, arguments: ["rm", "--cached", "--"] + removeCachedFiles)
        }

        var args = ["commit", "-m", trimmedMessage]
        if amend {
            args.append("--amend")
        }
        _ = try await runString(in: path, arguments: args)

        if !uncheckedCachedDeletions.isEmpty {
            _ = try await runString(
                in: path,
                arguments: ["rm", "--cached", "--"] + uncheckedCachedDeletions,
                allowNonZeroExit: true
            )
        }
    }

    func revertFile(at path: String, file: FileChange) async throws {
        if file.status == .untracked {
            if let sshHost {
                do {
                    try await sshTransport.deleteRemoteFile(host: sshHost, remoteFilePath: Self.joinPath(path, file.path))
                } catch {
                    throw GitError.fileIOFailed("无法删除远端未跟踪文件: \(error.localizedDescription)")
                }
                return
            }
            let fullURL = URL(fileURLWithPath: path).appendingPathComponent(file.path)
            do {
                try FileManager.default.trashItem(at: fullURL, resultingItemURL: nil)
            } catch {
                throw GitError.fileIOFailed("无法将未跟踪文件移至废纸篓: \(error.localizedDescription)")
            }
            return
        }

        if file.status == .added {
            // Unstage newly added file (may not exist in HEAD)
            _ = try await runString(in: path, arguments: ["reset", "HEAD", "--", file.path], allowNonZeroExit: true)
            if let sshHost {
                let remoteFilePath = Self.joinPath(path, file.path)
                if await sshTransport.remoteFileExists(host: sshHost, remoteFilePath: remoteFilePath) {
                    try await sshTransport.deleteRemoteFile(host: sshHost, remoteFilePath: remoteFilePath)
                }
                return
            }
            let fullURL = URL(fileURLWithPath: path).appendingPathComponent(file.path)
            if FileManager.default.fileExists(atPath: fullURL.path) {
                try FileManager.default.trashItem(at: fullURL, resultingItemURL: nil)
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

    /// Soft-resets HEAD to HEAD~1 (keeping all changes in the working tree / index)
    /// and returns the undone commit's full message so it can be restored into the commit box.
    func undoLastCommitSoft(at path: String) async throws -> String? {
        let parentCheck = try await run(in: path, arguments: ["rev-parse", "--verify", "HEAD~1"])
        guard parentCheck.exitCode == 0 else {
            throw GitError.invalidInput("当前提交为仓库首次提交，无法撤销到上一版本")
        }
        let previousMessage = await latestCommitMessage(at: path)
        _ = try await runString(in: path, arguments: ["reset", "--soft", "HEAD~1"])
        return previousMessage
    }

    // MARK: - Cherry-Pick

    func isCherryPickInProgress(at path: String) async -> Bool {
        guard let output = try? await run(in: path, arguments: ["rev-parse", "--verify", "-q", "CHERRY_PICK_HEAD"]) else {
            return false
        }
        return output.exitCode == 0
    }

    func cherryPick(
        at path: String,
        commitHash: String,
        noCommit: Bool = false,
        mainline: Int? = nil
    ) async throws -> CherryPickOutcome {
        let trimmedHash = commitHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHash.isEmpty else {
            throw GitError.invalidInput("提交 Hash 不能为空")
        }

        var effectiveMainline = mainline
        if effectiveMainline == nil,
           let parentOutput = try? await run(in: path, arguments: ["rev-list", "--parents", "-n", "1", trimmedHash]),
           parentOutput.exitCode == 0 {
            let parentLine = String(data: parentOutput.stdout, encoding: .utf8) ?? ""
            let tokens = parentLine.split(whereSeparator: { $0.isWhitespace })
            if tokens.count > 2 {
                effectiveMainline = 1
            }
        }

        var args = ["cherry-pick"]
        if noCommit {
            args.append("-n")
        }
        if let effectiveMainline {
            args.append(contentsOf: ["-m", "\(effectiveMainline)"])
        }
        args.append(trimmedHash)

        let output = try await run(in: path, arguments: args)
        if output.exitCode == 0 {
            return .succeeded
        }

        let errText = String(data: output.stderr, encoding: .utf8) ?? ""
        let outText = String(data: output.stdout, encoding: .utf8) ?? ""
        let combined = [outText, errText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        if await isCherryPickInProgress(at: path) || (noCommit && combined.localizedCaseInsensitiveContains("CONFLICT")) {
            return .conflicts(errText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? combined : errText)
        }

        throw GitError.commandFailed(
            command: "git cherry-pick \(trimmedHash)",
            code: output.exitCode,
            stderr: errText
        )
    }

    func cherryPickContinue(at path: String) async throws {
        let unmergedOutput = try await run(in: path, arguments: ["diff", "--name-only", "--diff-filter=U", "-z"])
        if unmergedOutput.exitCode == 0, !unmergedOutput.stdout.isEmpty {
            let rawPaths = unmergedOutput.stdout
                .split(separator: 0, omittingEmptySubsequences: true)
                .compactMap { String(data: $0, encoding: .utf8) }

            var conflictedFiles: [String] = []
            var existingResolvedFiles: [String] = []
            var deletedResolvedFiles: [String] = []

            for relativePath in rawPaths {
                if await workingFileExists(in: path, relativePath: relativePath) {
                    let readResult = await readWorkingFileSafely(in: path, relativePath: relativePath, forcePreview: true)
                    if let data = readResult.data, let content = String(data: data, encoding: .utf8),
                       Self.containsConflictMarkers(content) {
                        conflictedFiles.append(relativePath)
                    } else {
                        existingResolvedFiles.append(relativePath)
                    }
                } else {
                    deletedResolvedFiles.append(relativePath)
                }
            }

            if !conflictedFiles.isEmpty {
                throw GitError.invalidInput("以下文件仍包含冲突标记，请先解决冲突：\(conflictedFiles.joined(separator: ", "))")
            }

            if !existingResolvedFiles.isEmpty {
                _ = try await runString(in: path, arguments: ["add", "--"] + existingResolvedFiles)
            }
            if !deletedResolvedFiles.isEmpty {
                _ = try await runString(in: path, arguments: ["rm", "--"] + deletedResolvedFiles)
            }
        }

        _ = try await runString(in: path, arguments: ["-c", "core.editor=true", "cherry-pick", "--continue"])
    }

    func cherryPickAbort(at path: String) async throws {
        _ = try await runString(in: path, arguments: ["cherry-pick", "--abort"])
    }

    private static func containsConflictMarkers(_ content: String) -> Bool {
        for line in content.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
            if trimmed.hasPrefix("<<<<<<<") || trimmed == "=======" || trimmed.hasPrefix(">>>>>>>") {
                return true
            }
        }
        return false
    }

    // MARK: - Remotes & Controlled AI Command Execution

    struct RemoteInfo: Equatable, Hashable, Sendable {
        let name: String
        let fetchURL: String
        let pushURL: String
    }

    func listRemotes(at path: String) async -> [RemoteInfo] {
        guard let output = try? await run(in: path, arguments: ["remote", "-v"]),
              output.exitCode == 0 else {
            return []
        }
        let raw = String(data: output.stdout, encoding: .utf8) ?? ""
        var fetchMap: [String: String] = [:]
        var pushMap: [String: String] = [:]
        var orderedNames: [String] = []

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard parts.count >= 2 else { continue }
            let name = parts[0]
            let url = parts[1]
            let kind = parts.count >= 3 ? parts[2] : ""
            if !orderedNames.contains(name) {
                orderedNames.append(name)
            }
            if kind.contains("push") {
                pushMap[name] = url
            } else {
                fetchMap[name] = url
            }
        }

        return orderedNames.map { name in
            let fetch = fetchMap[name] ?? pushMap[name] ?? ""
            let push = pushMap[name] ?? fetchMap[name] ?? ""
            return RemoteInfo(name: name, fetchURL: fetch, pushURL: push)
        }
    }

    func upsertRemote(at path: String, name: String, url: String) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedURL.isEmpty else {
            throw GitError.invalidInput("远端名称与仓库地址不能为空")
        }
        let existing = await listRemotes(at: path)
        if existing.contains(where: { $0.name == trimmedName }) {
            _ = try await runString(in: path, arguments: ["remote", "set-url", trimmedName, trimmedURL])
        } else {
            _ = try await runString(in: path, arguments: ["remote", "add", trimmedName, trimmedURL])
        }
    }
}
