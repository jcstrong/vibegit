import Foundation

struct SSHCommandOutput: Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data

    var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

struct SSHConfigEntry: Identifiable, Hashable, Sendable {
    var id: String { alias }
    let alias: String
    let hostName: String?
    let user: String?
    let port: Int?
    let identityFile: String?

    var subtitle: String {
        var parts: [String] = []
        if let user, !user.isEmpty, let hostName, !hostName.isEmpty {
            parts.append("\(user)@\(hostName)")
        } else if let hostName, !hostName.isEmpty {
            parts.append(hostName)
        } else if let user, !user.isEmpty {
            parts.append(user)
        }
        if let port, port != 22 {
            parts.append(":\(port)")
        }
        return parts.joined()
    }

    func toHostConfig() -> SSHHostConfig {
        SSHHostConfig(host: alias, user: nil, port: nil, identityFile: nil)
    }
}

struct SSHConnectionTestResult: Sendable {
    let isSuccess: Bool
    let remoteHostname: String?
    let homeDirectory: String?
    let gitVersion: String?
    let message: String
}

struct RemoteDirectoryEntry: Identifiable, Hashable, Sendable {
    var id: String { relativePath }
    let name: String
    let relativePath: String
    let isDirectory: Bool
}

struct SSHTransport: Sendable {
    let sshExecutable: String

    static let remotePathBootstrap = #"export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH""#
    static let controlSocketPattern = "/tmp/vg-ssh-%C"

    init(sshExecutable: String = "/usr/bin/ssh") {
        self.sshExecutable = sshExecutable
    }

    // MARK: - Escaping & Command Construction

    /// POSIX single-quote escaping safe for any filename, path, or git argument.
    static func shellEscape(_ value: String) -> String {
        if value.isEmpty {
            return "''"
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Expands leading `~` for remote shell evaluation while keeping the rest safely escaped.
    static func remotePathExpression(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "~" {
            return "\"$HOME\""
        }
        if trimmed.hasPrefix("~/") {
            let suffix = String(trimmed.dropFirst(2))
            return "\"$HOME\"/" + shellEscape(suffix)
        }
        return shellEscape(trimmed)
    }

    static func expandLocalTilde(_ path: String) -> String {
        if path == "~" {
            return NSHomeDirectory()
        }
        if path.hasPrefix("~/") {
            return NSHomeDirectory() + String(path.dropFirst(1))
        }
        return path
    }

    static func baseSSHArguments(
        for host: SSHHostConfig,
        interactiveTTY: Bool = false,
        forceTTY: Bool = false
    ) -> [String] {
        var args: [String] = []
        if forceTTY {
            args.append("-tt")
        } else if interactiveTTY {
            args.append("-t")
        } else {
            args.append(contentsOf: ["-o", "BatchMode=yes"])
        }

        args.append(contentsOf: [
            "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=600",
            "-o", "ControlPath=\(controlSocketPattern)"
        ])

        if let port = host.port {
            args.append(contentsOf: ["-p", "\(port)"])
        }
        if let identityFile = host.identityFile, !identityFile.isEmpty {
            args.append(contentsOf: ["-i", expandLocalTilde(identityFile)])
        }

        args.append(host.destination)
        return args
    }

    static func buildRemoteCommand(
        _ command: String,
        extraEnv: [String: String] = [:]
    ) -> String {
        var prefixParts: [String] = [remotePathBootstrap]
        for key in extraEnv.keys.sorted() {
            guard let val = extraEnv[key], !key.isEmpty else { continue }
            prefixParts.append("export \(key)=\(shellEscape(val))")
        }
        return (prefixParts + [command]).joined(separator: "; ")
    }

    static func buildRemoteGitCommand(
        remotePath: String,
        arguments: [String],
        extraEnv: [String: String] = [:]
    ) -> String {
        let escapedArgs = arguments.map(shellEscape).joined(separator: " ")
        let dirExpr = remotePathExpression(remotePath)
        let gitCmd = "cd \(dirExpr) && git \(escapedArgs)"
        return buildRemoteCommand(gitCmd, extraEnv: extraEnv)
    }

    // MARK: - Core Process Execution

    func runRemoteShell(
        host: SSHHostConfig,
        command: String,
        stdinData: Data? = nil,
        extraEnv: [String: String] = [:]
    ) async throws -> SSHCommandOutput {
        let fullCommand = Self.buildRemoteCommand(command, extraEnv: extraEnv)
        let sshArgs = Self.baseSSHArguments(for: host, interactiveTTY: false) + [fullCommand]
        return try await runSSHProcess(arguments: sshArgs, stdinData: stdinData)
    }

    func runGit(
        host: SSHHostConfig,
        remotePath: String,
        arguments: [String],
        stdinData: Data? = nil,
        extraEnv: [String: String] = [:]
    ) async throws -> SSHCommandOutput {
        let fullCommand = Self.buildRemoteGitCommand(
            remotePath: remotePath,
            arguments: arguments,
            extraEnv: extraEnv
        )
        let sshArgs = Self.baseSSHArguments(for: host, interactiveTTY: false) + [fullCommand]
        return try await runSSHProcess(arguments: sshArgs, stdinData: stdinData)
    }

    private func runSSHProcess(
        arguments: [String],
        stdinData: Data? = nil
    ) async throws -> SSHCommandOutput {
        let executable = self.sshExecutable
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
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
                } else {
                    process.standardInput = FileHandle.nullDevice
                }

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                if let data = stdinData, let pipe = stdinPipe {
                    DispatchQueue.global(qos: .userInitiated).async {
                        pipe.fileHandleForWriting.write(data)
                        try? pipe.fileHandleForWriting.close()
                    }
                }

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

                continuation.resume(returning: SSHCommandOutput(
                    exitCode: process.terminationStatus,
                    stdout: outBox.data,
                    stderr: errBox.data
                ))
            }
        }
    }

    // MARK: - Connection Testing & Path Resolution

    func testConnection(host: SSHHostConfig) async -> SSHConnectionTestResult {
        let probe = #"printf '%s\n%s\n%s\n' "$(hostname)" "$HOME" "$(git --version 2>/dev/null || echo 'no-git')""#
        do {
            let output = try await runRemoteShell(host: host, command: probe)
            if output.exitCode == 0 {
                let lines = output.stdoutString
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                let hostname = lines.indices.contains(0) && !lines[0].isEmpty ? lines[0] : host.host
                let homeDir = lines.indices.contains(1) && !lines[1].isEmpty ? lines[1] : nil
                let gitVer = lines.indices.contains(2) && !lines[2].isEmpty ? lines[2] : nil
                return SSHConnectionTestResult(
                    isSuccess: true,
                    remoteHostname: hostname,
                    homeDirectory: homeDir,
                    gitVersion: gitVer,
                    message: "连接成功（\(hostname)\(gitVer.map { " · \($0)" } ?? "")）"
                )
            } else {
                let err = Self.friendlySSHError(output.stderrString, exitCode: output.exitCode)
                return SSHConnectionTestResult(
                    isSuccess: false,
                    remoteHostname: nil,
                    homeDirectory: nil,
                    gitVersion: nil,
                    message: err
                )
            }
        } catch {
            return SSHConnectionTestResult(
                isSuccess: false,
                remoteHostname: nil,
                homeDirectory: nil,
                gitVersion: nil,
                message: "无法启动 SSH 进程：\(error.localizedDescription)"
            )
        }
    }

    static func friendlySSHError(_ stderr: String, exitCode: Int32) -> String {
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("operation not permitted") {
            return "远端 macOS 权限受限（Operation not permitted）：请在 Mac mini 打开「系统设置 → 通用 → 共享 → 远程登录 → ⓘ」，开启「允许远程用户完全访问磁盘」，即可访问外置盘与 iCloud / Library 目录。"
        }
        if lower.contains("permission denied") {
            return "SSH 认证失败（Permission denied）：请确认已配置免密公钥或检查用户名/私钥。"
        }
        if lower.contains("host key verification failed") {
            return "主机指纹未受信任：请先在终端执行一次 `ssh <host>` 确认主机指纹。"
        }
        if lower.contains("could not resolve hostname") || lower.contains("nodename nor servname") {
            return "无法解析主机名：请检查 Tailscale 是否已连接或主机名是否拼写正确。"
        }
        if lower.contains("operation timed out") || lower.contains("connection timed out") {
            return "SSH 连接超时：请确认 Mac mini 已开机、Tailscale 在线且已开启「远程登录」。"
        }
        if lower.contains("connection refused") {
            return "连接被拒绝：请确认远端已开启「系统设置 → 通用 → 共享 → 远程登录」且端口正确。"
        }
        if trimmed.isEmpty {
            return "SSH 连接失败（退出码 \(exitCode)）"
        }
        return trimmed
    }

    func resolveRemotePath(host: SSHHostConfig, path: String) async throws -> String {
        let expr = Self.remotePathExpression(path)
        let output = try await runRemoteShell(host: host, command: "cd \(expr) && pwd -P")
        guard output.exitCode == 0 else {
            let rawErr = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = rawErr.isEmpty ? "远端目录不存在：\(path)" : Self.friendlySSHError(rawErr, exitCode: output.exitCode)
            throw GitError.fileIOFailed(msg)
        }
        let resolved = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return resolved.isEmpty ? path : resolved
    }

    // MARK: - Remote File IO & Directory Listing

    func remoteFileExists(host: SSHHostConfig, remoteFilePath: String) async -> Bool {
        let expr = Self.remotePathExpression(remoteFilePath)
        guard let output = try? await runRemoteShell(host: host, command: "test -e \(expr)") else {
            return false
        }
        return output.exitCode == 0
    }

    func remoteDirectoryExists(host: SSHHostConfig, remoteDirPath: String) async -> Bool {
        let expr = Self.remotePathExpression(remoteDirPath)
        guard let output = try? await runRemoteShell(host: host, command: "test -d \(expr)") else {
            return false
        }
        return output.exitCode == 0
    }

    func remoteFileSize(host: SSHHostConfig, remoteFilePath: String) async -> Int? {
        let expr = Self.remotePathExpression(remoteFilePath)
        guard let output = try? await runRemoteShell(host: host, command: "wc -c < \(expr)"),
              output.exitCode == 0 else {
            return nil
        }
        let trimmed = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(trimmed)
    }

    func readRemoteFile(
        host: SSHHostConfig,
        remoteFilePath: String,
        maxBytes: Int? = nil
    ) async throws -> Data {
        let expr = Self.remotePathExpression(remoteFilePath)
        let cmd: String
        if let maxBytes {
            cmd = "head -c \(maxBytes) < \(expr)"
        } else {
            cmd = "cat < \(expr)"
        }
        let output = try await runRemoteShell(host: host, command: cmd)
        guard output.exitCode == 0 else {
            let err = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError.fileIOFailed(err.isEmpty ? "读取远端文件失败：\(remoteFilePath)" : err)
        }
        return output.stdout
    }

    @discardableResult
    func writeRemoteFile(
        host: SSHHostConfig,
        remoteFilePath: String,
        data: Data,
        expectedSHA256: String? = nil
    ) async throws -> String {
        let escaped = Self.shellEscape(remoteFilePath)
        let expectedEscaped = Self.shellEscape(expectedSHA256 ?? "")
        // Resolve symlink target, optionally verify CAS SHA-256 (exit 42 on mismatch),
        // preserve POSIX mode via `cp -p` for single-link files, and fall back to in-place write for hard links.
        let cmd = """
        __vg_dst=\(escaped)
        __vg_exp=\(expectedEscaped)
        __vg_real="$__vg_dst"
        if [ -L "$__vg_dst" ]; then
            if command -v python3 >/dev/null 2>&1; then
                __vg_real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$__vg_dst")"
            elif command -v realpath >/dev/null 2>&1; then
                __vg_real="$(realpath "$__vg_dst")"
            fi
        fi
        if [ -n "$__vg_exp" ] && [ -f "$__vg_real" ]; then
            __vg_cur=""
            if command -v shasum >/dev/null 2>&1; then
                __vg_cur="$(shasum -a 256 "$__vg_real" | awk '{print $1}')"
            elif command -v sha256sum >/dev/null 2>&1; then
                __vg_cur="$(sha256sum "$__vg_real" | awk '{print $1}')"
            fi
            if [ -n "$__vg_cur" ] && [ "$__vg_cur" != "$__vg_exp" ]; then
                echo "__VG_CAS_CONFLICT__:$__vg_cur" >&2
                exit 42
            fi
        fi
        __vg_nlink=1
        if [ -f "$__vg_real" ]; then
            __vg_nlink="$(ls -ld "$__vg_real" 2>/dev/null | awk '{print $2}' || echo 1)"
        fi
        if [ "$__vg_nlink" -gt 1 ] 2>/dev/null; then
            cat > "$__vg_real" || exit 1
        else
            __vg_tmp="${__vg_real}.vibegit.tmp.$$"
            if [ -f "$__vg_real" ]; then
                cp -p "$__vg_real" "$__vg_tmp" 2>/dev/null || : > "$__vg_tmp"
            fi
            cat > "$__vg_tmp" && mv -f "$__vg_tmp" "$__vg_real" || { rm -f "$__vg_tmp"; exit 1; }
        fi
        """
        let output = try await runRemoteShell(host: host, command: cmd, stdinData: data)
        if output.exitCode == 42 {
            let err = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let actual = err.replacingOccurrences(of: "__VG_CAS_CONFLICT__:", with: "")
            throw FaithfulWriteError.diskConflict(
                expectedSHA256: expectedSHA256 ?? "",
                actualSHA256: actual
            )
        }
        guard output.exitCode == 0 else {
            let err = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError.fileIOFailed(err.isEmpty ? "写入远端文件失败：\(remoteFilePath)" : err)
        }
        return FaithfulTextFile.sha256Hex(of: data)
    }

    func deleteRemoteFile(host: SSHHostConfig, remoteFilePath: String) async throws {
        let escaped = Self.shellEscape(remoteFilePath)
        // Prefer moving to remote macOS ~/.Trash when available; fallback to rm -rf
        let cmd = """
        __vg_target=\(escaped); if [ -d "$HOME/.Trash" ]; then __vg_base="$(basename "$__vg_target")"; __vg_dest="$HOME/.Trash/${__vg_base}"; if [ -e "$__vg_dest" ]; then __vg_dest="$HOME/.Trash/${__vg_base}.$(date +%s).$$"; fi; mv "$__vg_target" "$__vg_dest"; else rm -rf "$__vg_target"; fi
        """
        let output = try await runRemoteShell(host: host, command: cmd)
        guard output.exitCode == 0 else {
            let err = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError.fileIOFailed(err.isEmpty ? "删除远端文件失败：\(remoteFilePath)" : err)
        }
    }

    func listRemoteDirectory(
        host: SSHHostConfig,
        basePath: String,
        relativeDir: String = "",
        ignoredNames: Set<String> = [],
        directoriesOnly: Bool = false
    ) async throws -> [RemoteDirectoryEntry] {
        let targetPath: String
        if relativeDir.isEmpty {
            targetPath = basePath
        } else {
            let trimmedBase = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
            targetPath = "\(trimmedBase)/\(relativeDir)"
        }
        let expr = Self.remotePathExpression(targetPath)
        // Use a POSIX shell loop instead of `ls -1Ap` so symlinks pointing to directories
        // (e.g. under /Volumes or iCloud containers) are accurately recognized as directories,
        // while preserving spaces and special characters like `~` in folder names.
        let listScript = #"for __vg_e in ./* ./.[!.]* ./..?*; do [ -e "$__vg_e" ] || continue; __vg_n="${__vg_e#./}"; if [ -d "$__vg_e" ]; then printf '%s/\n' "$__vg_n"; else printf '%s\n' "$__vg_n"; fi; done"#
        let output = try await runRemoteShell(host: host, command: "cd \(expr) && \(listScript)")
        guard output.exitCode == 0 else {
            let rawErr = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = rawErr.isEmpty ? "无法读取远端目录：\(targetPath)" : Self.friendlySSHError(rawErr, exitCode: output.exitCode)
            throw GitError.fileIOFailed(msg)
        }

        let lines = output.stdoutString.components(separatedBy: .newlines)
        var entries: [RemoteDirectoryEntry] = []
        for rawLine in lines {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            guard !line.isEmpty else { continue }
            let isDir = line.hasSuffix("/")
            let name = isDir ? String(line.dropLast()) : line
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            if ignoredNames.contains(name) { continue }
            if directoriesOnly && !isDir { continue }
            let relPath = relativeDir.isEmpty ? name : "\(relativeDir)/\(name)"
            entries.append(RemoteDirectoryEntry(name: name, relativePath: relPath, isDirectory: isDir))
        }

        entries.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return entries
    }

    // MARK: - ~/.ssh/config Parsing

    static func loadUserSSHConfigEntries() -> [SSHConfigEntry] {
        let configURL = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".ssh/config")
        guard let content = try? String(contentsOf: configURL, encoding: .utf8) else {
            return []
        }
        return parseSSHConfig(content: content)
    }

    static func parseSSHConfig(content: String) -> [SSHConfigEntry] {
        struct Builder {
            let alias: String
            var hostName: String?
            var user: String?
            var port: Int?
            var identityFile: String?
        }

        var builders: [Builder] = []
        var activeIndices: [Int] = []

        for rawLine in content.components(separatedBy: .newlines) {
            let stripped = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
                .map(String.init) ?? ""
            let line = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            // Split key and value by whitespace or '='
            let key: String
            let value: String
            if let eqIdx = line.firstIndex(of: "="),
               let wsIdx = line.firstIndex(where: { $0.isWhitespace }) {
                if eqIdx < wsIdx {
                    key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                    value = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
                } else {
                    key = String(line[..<wsIdx])
                    value = String(line[wsIdx...]).trimmingCharacters(in: .whitespaces)
                }
            } else if let eqIdx = line.firstIndex(of: "=") {
                key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                value = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            } else if let wsIdx = line.firstIndex(where: { $0.isWhitespace }) {
                key = String(line[..<wsIdx])
                value = String(line[wsIdx...]).trimmingCharacters(in: .whitespaces)
            } else {
                continue
            }

            let lowerKey = key.lowercased()
            if lowerKey == "host" {
                activeIndices = []
                let patterns = value.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                for pattern in patterns {
                    // Skip wildcard / negation patterns
                    if pattern.contains("*") || pattern.contains("?") || pattern.hasPrefix("!") {
                        continue
                    }
                    if let existing = builders.firstIndex(where: { $0.alias == pattern }) {
                        activeIndices.append(existing)
                    } else {
                        builders.append(Builder(alias: pattern))
                        activeIndices.append(builders.count - 1)
                    }
                }
            } else if lowerKey == "match" {
                activeIndices = []
            } else {
                let cleanValue = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                for idx in activeIndices {
                    switch lowerKey {
                    case "hostname":
                        if builders[idx].hostName == nil { builders[idx].hostName = cleanValue }
                    case "user":
                        if builders[idx].user == nil { builders[idx].user = cleanValue }
                    case "port":
                        if builders[idx].port == nil, let p = Int(cleanValue) { builders[idx].port = p }
                    case "identityfile":
                        if builders[idx].identityFile == nil { builders[idx].identityFile = cleanValue }
                    default:
                        break
                    }
                }
            }
        }

        return builders.map {
            SSHConfigEntry(
                alias: $0.alias,
                hostName: $0.hostName,
                user: $0.user,
                port: $0.port,
                identityFile: $0.identityFile
            )
        }
    }
}
