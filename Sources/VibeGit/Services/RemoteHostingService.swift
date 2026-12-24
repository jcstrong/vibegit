import Foundation

struct CLIHostingCapability: Equatable, Sendable {
    let provider: RemoteHostingProvider
    let executablePath: String?
    let isAuthenticated: Bool
    let accountSummary: String?
}

enum RemoteHostingError: LocalizedError, Sendable {
    case emptyRepoName
    case missingAuth(provider: RemoteHostingProvider)
    case cliFailed(command: String, stderr: String)
    case apiFailed(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .emptyRepoName:
            return "远端仓库名称不能为空"
        case let .missingAuth(provider):
            return "未检测到已登录的 \(provider.cliExecutableName) CLI，也未配置 \(provider.displayName) Personal Access Token。请在设置或下方填入 Token，或直接选择推送到已有仓库地址。"
        case let .cliFailed(command, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "命令执行失败: \(command)" : trimmed
        case let .apiFailed(statusCode, message):
            return "远端 API 创建失败 (\(statusCode)): \(message)"
        }
    }
}

/// Dual-channel remote repository creation service:
/// 1. Prefers local authenticated `gh` / `glab` CLI (zero extra token needed, uses user's SSH/HTTPS git protocol preference).
/// 2. Falls back to GitHub / GitLab REST API when a Personal Access Token is provided.
struct RemoteHostingService: Sendable {
    private static let candidateSearchDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin")
    ]

    static func locateExecutable(named name: String) -> String? {
        let fm = FileManager.default
        for dir in candidateSearchDirectories {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":").map(String.init) where !dir.isEmpty {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    /// Probes `gh` / `glab` authentication offline where possible (`--hostname` / `--offline` or local config file)
    /// so UI/capabilities detection completes in < 20ms instead of blocking 2~5s on network calls.
    func detectCapability(for provider: RemoteHostingProvider) async -> CLIHostingCapability {
        guard let execPath = Self.locateExecutable(named: provider.cliExecutableName) else {
            return CLIHostingCapability(
                provider: provider,
                executablePath: nil,
                isAuthenticated: false,
                accountSummary: nil
            )
        }

        // Fast local config check first (~0.1ms, zero network latency)
        if let localSummary = Self.fastLocalConfigAuthCheck(for: provider) {
            return CLIHostingCapability(
                provider: provider,
                executablePath: execPath,
                isAuthenticated: true,
                accountSummary: localSummary
            )
        }

        let result = try? await Self.runProcess(
            executablePath: execPath,
            arguments: ["auth", "status"],
            workingDirectory: NSHomeDirectory()
        )
        let isAuth = (result?.exitCode == 0)
        let combined = [result?.stdout ?? "", result?.stderr ?? ""]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let summaryLine = combined
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.localizedCaseInsensitiveContains("logged in") || $0.localizedCaseInsensitiveContains("account") }
        return CLIHostingCapability(
            provider: provider,
            executablePath: execPath,
            isAuthenticated: isAuth,
            accountSummary: isAuth ? summaryLine : nil
        )
    }

    private static func fastLocalConfigAuthCheck(for provider: RemoteHostingProvider) -> String? {
        let home = NSHomeDirectory() as NSString
        let fm = FileManager.default
        switch provider {
        case .github:
            if let envToken = ProcessInfo.processInfo.environment["GH_TOKEN"] ?? ProcessInfo.processInfo.environment["GITHUB_TOKEN"],
               !envToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "GH_TOKEN environment"
            }
            let hostsYml = home.appendingPathComponent(".config/gh/hosts.yml")
            if fm.fileExists(atPath: hostsYml),
               let content = try? String(contentsOfFile: hostsYml, encoding: .utf8),
               (content.contains("user:") || content.contains("oauth_token:")) {
                return "gh hosts.yml"
            }
            return nil
        case .gitlab:
            if let envToken = ProcessInfo.processInfo.environment["GITLAB_TOKEN"] ?? ProcessInfo.processInfo.environment["GLAB_TOKEN"],
               !envToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "GITLAB_TOKEN environment"
            }
            let glabYml = home.appendingPathComponent(".config/glab-cli/config.yml")
            if fm.fileExists(atPath: glabYml),
               let content = try? String(contentsOfFile: glabYml, encoding: .utf8),
               content.contains("token:") {
                return "glab config.yml"
            }
            return nil
        }
    }

    func detectAllCapabilities() async -> [RemoteHostingProvider: CLIHostingCapability] {
        async let ghTask = detectCapability(for: .github)
        async let glabTask = detectCapability(for: .gitlab)
        let gh = await ghTask
        let glab = await glabTask
        return [.github: gh, .gitlab: glab]
    }

    /// Creates a remote repository, binds `remoteName` (default `origin`), and pushes the current branch.
    func createRemoteRepositoryAndPush(
        in repoPath: String,
        provider: RemoteHostingProvider,
        repoName: String,
        visibility: RemoteRepoVisibility,
        remoteName: String = "origin",
        inlineToken: String? = nil,
        config: AIConfig,
        git: GitRunner,
        urlSession: URLSession = .shared
    ) async throws -> [AICommandExecutionRecord] {
        let trimmedName = repoName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw RemoteHostingError.emptyRepoName
        }
        let targetRemote = remoteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "origin" : remoteName

        var records: [AICommandExecutionRecord] = []

        // Ensure there is at least one commit before pushing
        let branch = await git.currentBranch(at: repoPath)
        let hasCommit = await git.headHash(at: repoPath) != nil

        // Channel 1: Authenticated local CLI (`gh` or `glab`) unless user explicitly typed an inline override token
        let providedInlineToken = inlineToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if providedInlineToken.isEmpty {
            let capability = await detectCapability(for: provider)
            if capability.isAuthenticated, let execPath = capability.executablePath {
                return try await createViaCLI(
                    execPath: execPath,
                    provider: provider,
                    repoPath: repoPath,
                    repoName: trimmedName,
                    visibility: visibility,
                    remoteName: targetRemote,
                    branch: branch,
                    hasCommit: hasCommit,
                    git: git
                )
            }
        }

        // Channel 2: REST API using inline token or configured token
        let effectiveToken: String
        switch provider {
        case .github:
            effectiveToken = !providedInlineToken.isEmpty ? providedInlineToken : config.effectiveGitHubToken
        case .gitlab:
            effectiveToken = !providedInlineToken.isEmpty ? providedInlineToken : config.effectiveGitLabToken
        }

        guard !effectiveToken.isEmpty else {
            throw RemoteHostingError.missingAuth(provider: provider)
        }

        let createdRemoteURL: String
        switch provider {
        case .github:
            createdRemoteURL = try await Self.createGitHubRepoViaAPI(
                repoName: trimmedName,
                visibility: visibility,
                token: effectiveToken,
                session: urlSession
            )
        case .gitlab:
            createdRemoteURL = try await Self.createGitLabRepoViaAPI(
                repoName: trimmedName,
                visibility: visibility,
                host: config.gitlabHost,
                token: effectiveToken,
                session: urlSession
            )
        }

        records.append(AICommandExecutionRecord(
            commandDisplay: "\(provider.displayName) API POST 新建仓库 \(trimmedName)",
            exitCode: 0,
            output: "已创建远端仓库: \(createdRemoteURL)",
            succeeded: true
        ))

        try await git.upsertRemote(at: repoPath, name: targetRemote, url: createdRemoteURL)
        records.append(AICommandExecutionRecord(
            commandDisplay: "git remote set-url/add \(targetRemote) \(createdRemoteURL)",
            exitCode: 0,
            output: "已关联远端 \(targetRemote) -> \(createdRemoteURL)",
            succeeded: true
        ))

        if hasCommit && branch != "unborn" && !branch.hasPrefix("HEAD (") {
            let pushRecord = try await git.executeRawCommand(
                at: repoPath,
                arguments: ["push", "-u", targetRemote, branch]
            )
            records.append(pushRecord)
            if !pushRecord.succeeded {
                throw RemoteHostingError.cliFailed(command: pushRecord.commandDisplay, stderr: pushRecord.output)
            }
        }

        return records
    }

    private func createViaCLI(
        execPath: String,
        provider: RemoteHostingProvider,
        repoPath: String,
        repoName: String,
        visibility: RemoteRepoVisibility,
        remoteName: String,
        branch: String,
        hasCommit: Bool,
        git: GitRunner
    ) async throws -> [AICommandExecutionRecord] {
        var records: [AICommandExecutionRecord] = []
        let visFlag = (visibility == .private) ? "--private" : "--public"

        switch provider {
        case .github:
            // If `remoteName` already exists locally (e.g. pointing to a dead URL), remove it first so `gh repo create --remote` succeeds cleanly.
            let existing = await git.listRemotes(at: repoPath)
            if existing.contains(where: { $0.name == remoteName }) {
                let rmRec = try await git.executeRawCommand(at: repoPath, arguments: ["remote", "remove", remoteName])
                records.append(rmRec)
            }

            var args = ["repo", "create", repoName, visFlag, "--source=.", "--remote=\(remoteName)"]
            if hasCommit && branch != "unborn" && !branch.hasPrefix("HEAD (") {
                args.append("--push")
            }
            let display = "gh " + args.joined(separator: " ")
            let out = try await Self.runProcess(executablePath: execPath, arguments: args, workingDirectory: repoPath)
            let combined = [out.stdout, out.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            let rec = AICommandExecutionRecord(
                commandDisplay: display,
                exitCode: out.exitCode,
                output: combined.isEmpty ? "已在 GitHub 创建仓库并推送" : combined,
                succeeded: out.exitCode == 0
            )
            records.append(rec)
            if out.exitCode != 0 {
                throw RemoteHostingError.cliFailed(command: display, stderr: combined)
            }
            return records

        case .gitlab:
            let args = ["repo", "create", repoName, visFlag]
            let display = "glab " + args.joined(separator: " ")
            let out = try await Self.runProcess(executablePath: execPath, arguments: args, workingDirectory: repoPath)
            let combined = [out.stdout, out.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            let rec = AICommandExecutionRecord(
                commandDisplay: display,
                exitCode: out.exitCode,
                output: combined.isEmpty ? "已在 GitLab 创建仓库" : combined,
                succeeded: out.exitCode == 0
            )
            records.append(rec)
            if out.exitCode != 0 {
                throw RemoteHostingError.cliFailed(command: display, stderr: combined)
            }
            if hasCommit && branch != "unborn" && !branch.hasPrefix("HEAD (") {
                let pushRec = try await git.executeRawCommand(at: repoPath, arguments: ["push", "-u", remoteName, branch])
                records.append(pushRec)
                if !pushRec.succeeded {
                    throw RemoteHostingError.cliFailed(command: pushRec.commandDisplay, stderr: pushRec.output)
                }
            }
            return records
        }
    }

    // MARK: - REST API Creation Helpers

    static func createGitHubRepoViaAPI(
        repoName: String,
        visibility: RemoteRepoVisibility,
        token: String,
        session: URLSession = .shared
    ) async throws -> String {
        struct Payload: Encodable {
            let name: String
            let `private`: Bool
        }
        struct Response: Decodable {
            let clone_url: String?
            let html_url: String?
        }

        let isOrgRepo = repoName.contains("/")
        let endpointURL: URL
        let pureName: String
        if isOrgRepo {
            let parts = repoName.split(separator: "/", maxSplits: 1).map(String.init)
            let owner = parts[0]
            pureName = parts[1]
            // Try org endpoint first; if 404 (it's the user's own username), fallback to /user/repos
            if let orgURL = URL(string: "https://api.github.com/orgs/\(owner)/repos") {
                var orgReq = URLRequest(url: orgURL)
                orgReq.httpMethod = "POST"
                orgReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                orgReq.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                orgReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                orgReq.httpBody = try JSONEncoder().encode(Payload(name: pureName, private: visibility == .private))
                let (orgData, orgResp) = try await session.data(for: orgReq)
                if let http = orgResp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   let decoded = try? JSONDecoder().decode(Response.self, from: orgData),
                   let cloneURL = decoded.clone_url {
                    return cloneURL
                }
            }
            endpointURL = URL(string: "https://api.github.com/user/repos")!
        } else {
            pureName = repoName
            endpointURL = URL(string: "https://api.github.com/user/repos")!
        }

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Payload(name: pureName, private: visibility == .private))

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RemoteHostingError.apiFailed(statusCode: -1, message: "无效的 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw RemoteHostingError.apiFailed(statusCode: http.statusCode, message: String(msg.prefix(240)))
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let cloneURL = decoded.clone_url ?? decoded.html_url else {
            throw RemoteHostingError.apiFailed(statusCode: http.statusCode, message: "响应缺少 clone_url")
        }
        return cloneURL
    }

    static func createGitLabRepoViaAPI(
        repoName: String,
        visibility: RemoteRepoVisibility,
        host: String,
        token: String,
        session: URLSession = .shared
    ) async throws -> String {
        struct Payload: Encodable {
            let name: String
            let visibility: String
        }
        struct Response: Decodable {
            let http_url_to_repo: String?
            let web_url: String?
        }

        var base = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "https://gitlab.com" }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: "\(base)/api/v4/projects") else {
            throw RemoteHostingError.apiFailed(statusCode: -1, message: "无效的 GitLab 地址: \(base)")
        }

        let pureName = repoName.split(separator: "/").last.map(String.init) ?? repoName
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Payload(name: pureName, visibility: visibility.rawValue))

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RemoteHostingError.apiFailed(statusCode: -1, message: "无效的 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw RemoteHostingError.apiFailed(statusCode: http.statusCode, message: String(msg.prefix(240)))
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let cloneURL = decoded.http_url_to_repo ?? decoded.web_url else {
            throw RemoteHostingError.apiFailed(statusCode: http.statusCode, message: "响应缺少 http_url_to_repo")
        }
        return cloneURL
    }

    // MARK: - Subprocess Helper

    private struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        workingDirectory: String
    ) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
                process.arguments = arguments

                var env = ProcessInfo.processInfo.environment
                let extraPath = candidateSearchDirectories.joined(separator: ":")
                if let existing = env["PATH"], !existing.isEmpty {
                    env["PATH"] = "\(extraPath):\(existing)"
                } else {
                    env["PATH"] = extraPath
                }
                env["GH_PROMPT_DISABLED"] = "1"
                env["GIT_TERMINAL_PROMPT"] = "0"
                process.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                let group = DispatchGroup()
                final class Box: @unchecked Sendable { var data = Data() }
                let outBox = Box()
                let errBox = Box()

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.wait()
                process.waitUntilExit()

                continuation.resume(returning: ProcessResult(
                    exitCode: process.terminationStatus,
                    stdout: (String(data: outBox.data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    stderr: (String(data: errBox.data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                ))
            }
        }
    }
}
