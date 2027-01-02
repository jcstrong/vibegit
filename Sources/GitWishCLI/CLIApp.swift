import Foundation
import GitWishCore

public struct CLIResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CLIApp {
    public static let version = "0.1.0"

    private enum OutputFormat: String {
        case json
        case text
    }

    private struct ParsedArgs {
        var repoPath: String?
        var format: OutputFormat?
        var standalone = false
        var socketPath: String?
        var amend = false
        var paths: [String]?
        var useStdin = false
        var replaceExisting = false
        var name: String?
        var command: String?
        var mode: RunTaskMode?
        var port: Int?
        var workingDirectory: String?
        var showHelp = false
        var showVersion = false
        var positionals: [String] = []
    }

    public static let helpText = """
    gitwish — GitWish 命令行桥梁（供外部 Agent CLI 调用）

    用法:
      gitwish [全局参数] <命令> [参数]

    全局参数:
      --repo <path>          指定仓库路径（默认读取 $GITWISH_REPO 或当前目录）
      --format json|text     输出格式（默认 json；prompt / agent-guide 默认 text）
      --standalone           跳过 GUI IPC，直接以独立模式访问本地 Git 仓库
      --socket <path>        覆盖 IPC Unix Socket 路径
      --version              显示版本
      -h, --help             显示帮助

    命令:
      status                                           查看仓库状态（含 GUI 勾选状态）
      commit context [--amend] [--paths p1,p2]         读取待提交变更的 diff 上下文
      commit message set [<msg> | --stdin]             将提交信息填入 GUI 输入框（不提交）
      conflicts list                                   列出当前冲突文件
      conflicts show <path>                            查看冲突文件的三方内容与冲突块
      conflicts mark-resolved <path>                   校验无冲突标记后执行 git add（不 commit）
      error last                                       读取 GUI 最近一次 Git 报错
      error explain set [<markdown> | --stdin]         将报错解释写回 GUI 报错详情面板
      run-config list                                  列出仓库运行配置
      run-config propose [--stdin | <json-file>]       向 GUI 提交运行配置提案弹窗确认
      run-config add (--stdin | --name <n> --command <c> [--mode oneshot|service] [--port <p>] [--cwd <d>]) [--replace]
      prompt <commit|conflict|error>                   打印对应任务的标准 Prompt
      agent-guide                                      打印给 Agent 使用的 Markdown 指南

    安全边界:
      gitwish 不保存任何 API Key/Token，也不提供 commit / push / reset / checkout 等写操作。
    """

    public static func run(
        arguments: [String],
        stdinData: Data? = nil,
        defaultSocketURL: URL = IPCProtocol.defaultSocketURL(),
        runConfigStore: RunConfigurationStore = RunConfigurationStore()
    ) async -> CLIResult {
        let parsed: ParsedArgs
        do {
            parsed = try parseArguments(arguments)
        } catch {
            return CLIResult(exitCode: 2, stderr: "参数错误：\(error.localizedDescription)\n使用 `gitwish --help` 查看用法。")
        }

        if parsed.showVersion {
            return CLIResult(exitCode: 0, stdout: "gitwish \(version)")
        }
        if parsed.showHelp || parsed.positionals.isEmpty {
            return CLIResult(exitCode: 0, stdout: helpText)
        }

        let socketURL = parsed.socketPath.map { URL(fileURLWithPath: $0) } ?? defaultSocketURL
        let client = IPCClient(socketURL: socketURL)
        let explicitRepo = parsed.repoPath
            ?? nonEmptyEnv(IPCProtocol.envRepoKey)
        let cwdRepo = explicitRepo ?? FileManager.default.currentDirectoryPath
        let cmd = parsed.positionals
        let format = parsed.format ?? ((cmd[0] == "prompt" || cmd[0] == "agent-guide") ? .text : .json)

        do {
            switch cmd[0] {
            case "agent-guide":
                return CLIResult(exitCode: 0, stdout: AgentPromptBuilder.agentGuideMarkdown)

            case "status":
                let result = try fetchStatus(client: client, standalone: parsed.standalone, explicitRepo: explicitRepo, cwdRepo: cwdRepo)
                return formatOutput(result, format: format, text: renderStatusText(result))

            case "commit":
                return try handleCommit(cmd: cmd, parsed: parsed, stdinData: stdinData, client: client, explicitRepo: explicitRepo, cwdRepo: cwdRepo, format: format)

            case "conflicts":
                return try handleConflicts(cmd: cmd, parsed: parsed, client: client, explicitRepo: explicitRepo, cwdRepo: cwdRepo, format: format)

            case "error":
                return try handleError(cmd: cmd, parsed: parsed, stdinData: stdinData, client: client, explicitRepo: explicitRepo, format: format)

            case "run-config":
                return try handleRunConfig(cmd: cmd, parsed: parsed, stdinData: stdinData, client: client, runConfigStore: runConfigStore, explicitRepo: explicitRepo, cwdRepo: cwdRepo, format: format)

            case "prompt":
                return try handlePrompt(cmd: cmd, parsed: parsed, client: client, explicitRepo: explicitRepo, cwdRepo: cwdRepo)

            default:
                return CLIResult(exitCode: 2, stderr: "未知命令：\(cmd.joined(separator: " "))\n使用 `gitwish --help` 查看用法。")
            }
        } catch {
            return CLIResult(exitCode: 1, stderr: error.localizedDescription)
        }
    }

    // MARK: - Subcommand Handlers

    private static func handleCommit(
        cmd: [String],
        parsed: ParsedArgs,
        stdinData: Data?,
        client: IPCClient,
        explicitRepo: String?,
        cwdRepo: String,
        format: OutputFormat
    ) throws -> CLIResult {
        guard cmd.count >= 2 else {
            return CLIResult(exitCode: 2, stderr: "用法：gitwish commit <context|message set>")
        }
        switch cmd[1] {
        case "context":
            let result = try fetchCommitContext(
                client: client,
                standalone: parsed.standalone,
                explicitRepo: explicitRepo,
                cwdRepo: cwdRepo,
                amend: parsed.amend,
                paths: parsed.paths
            )
            return formatOutput(result, format: format, text: renderCommitContextText(result))

        case "message":
            guard cmd.count >= 3, cmd[2] == "set" else {
                return CLIResult(exitCode: 2, stderr: "用法：gitwish commit message set [<msg> | --stdin]")
            }
            let message = try resolveTextArgument(
                positional: cmd.count >= 4 ? cmd[3...].joined(separator: " ") : nil,
                useStdin: parsed.useStdin,
                stdinData: stdinData,
                label: "提交信息"
            )
            let payload = try client.send(.setCommitMessage(repoPath: explicitRepo, message: message))
            if case let .message(res) = payload {
                return formatOutput(res, format: format, text: res.message)
            }
            return CLIResult(exitCode: 0, stdout: "ok")

        default:
            return CLIResult(exitCode: 2, stderr: "未知 commit 子命令：\(cmd[1])")
        }
    }

    private static func handleConflicts(
        cmd: [String],
        parsed: ParsedArgs,
        client: IPCClient,
        explicitRepo: String?,
        cwdRepo: String,
        format: OutputFormat
    ) throws -> CLIResult {
        guard cmd.count >= 2 else {
            return CLIResult(exitCode: 2, stderr: "用法：gitwish conflicts <list|show|mark-resolved>")
        }
        switch cmd[1] {
        case "list":
            let result = try fetchConflictsList(client: client, standalone: parsed.standalone, explicitRepo: explicitRepo, cwdRepo: cwdRepo)
            return formatOutput(result, format: format, text: renderConflictsListText(result))

        case "show":
            guard cmd.count >= 3 else {
                return CLIResult(exitCode: 2, stderr: "用法：gitwish conflicts show <path>")
            }
            let filePath = cmd[2]
            if !parsed.standalone {
                do {
                    if case let .conflictShow(res) = try client.send(.conflictsShow(repoPath: explicitRepo, path: filePath)) {
                        return formatOutput(res, format: format, text: renderConflictShowText(res))
                    }
                } catch let err as IPCClientError where err.isGUIUnavailable {
                    // Fall through to standalone.
                }
            }
            let root = try StandaloneGitHelper.resolveRepoRoot(from: cwdRepo)
            let res = try StandaloneGitHelper.showConflict(at: root, relativePath: filePath)
            return formatOutput(res, format: format, text: renderConflictShowText(res))

        case "mark-resolved":
            guard cmd.count >= 3 else {
                return CLIResult(exitCode: 2, stderr: "用法：gitwish conflicts mark-resolved <path>")
            }
            let filePath = cmd[2]
            if !parsed.standalone {
                do {
                    if case let .conflictMarkResolved(res) = try client.send(.conflictsMarkResolved(repoPath: explicitRepo, path: filePath)) {
                        return formatOutput(res, format: format, text: "已标记解决：\(res.path)（剩余 \(res.remainingConflicts) 个冲突）")
                    }
                } catch let err as IPCClientError where err.isGUIUnavailable {
                    // Fall through to standalone.
                }
            }
            let root = try StandaloneGitHelper.resolveRepoRoot(from: cwdRepo)
            let res = try StandaloneGitHelper.markResolved(at: root, relativePath: filePath)
            return formatOutput(res, format: format, text: "已标记解决：\(res.path)（剩余 \(res.remainingConflicts) 个冲突）")

        default:
            return CLIResult(exitCode: 2, stderr: "未知 conflicts 子命令：\(cmd[1])")
        }
    }

    private static func handleError(
        cmd: [String],
        parsed: ParsedArgs,
        stdinData: Data?,
        client: IPCClient,
        explicitRepo: String?,
        format: OutputFormat
    ) throws -> CLIResult {
        guard cmd.count >= 2 else {
            return CLIResult(exitCode: 2, stderr: "用法：gitwish error <last|explain set>")
        }
        switch cmd[1] {
        case "last":
            if case let .errorLast(res) = try client.send(.errorLast(repoPath: explicitRepo)) {
                return formatOutput(res, format: format, text: renderErrorLastText(res))
            }
            return CLIResult(exitCode: 1, stderr: "未收到有效的报错信息")

        case "explain":
            guard cmd.count >= 3, cmd[2] == "set" else {
                return CLIResult(exitCode: 2, stderr: "用法：gitwish error explain set [<markdown> | --stdin]")
            }
            let markdown = try resolveTextArgument(
                positional: cmd.count >= 4 ? cmd[3...].joined(separator: " ") : nil,
                useStdin: parsed.useStdin,
                stdinData: stdinData,
                label: "报错解释"
            )
            if case let .message(res) = try client.send(.setErrorExplanation(repoPath: explicitRepo, markdown: markdown)) {
                return formatOutput(res, format: format, text: res.message)
            }
            return CLIResult(exitCode: 0, stdout: "ok")

        default:
            return CLIResult(exitCode: 2, stderr: "未知 error 子命令：\(cmd[1])")
        }
    }

    private static func handleRunConfig(
        cmd: [String],
        parsed: ParsedArgs,
        stdinData: Data?,
        client: IPCClient,
        runConfigStore: RunConfigurationStore,
        explicitRepo: String?,
        cwdRepo: String,
        format: OutputFormat
    ) throws -> CLIResult {
        guard cmd.count >= 2 else {
            return CLIResult(exitCode: 2, stderr: "用法：gitwish run-config <list|propose|add>")
        }
        switch cmd[1] {
        case "list":
            if !parsed.standalone {
                do {
                    if case let .runConfigList(res) = try client.send(.runConfigList(repoPath: explicitRepo)) {
                        return formatOutput(res, format: format, text: renderRunConfigListText(res))
                    }
                } catch let err as IPCClientError where err.isGUIUnavailable {
                    // Fall through to standalone.
                }
            }
            let root = try StandaloneGitHelper.resolveRepoRoot(from: cwdRepo)
            let configs = runConfigStore.state(for: root)?.configurations ?? []
            let res = IPCRunConfigListResult(repoPath: root, configurations: configs)
            return formatOutput(res, format: format, text: renderRunConfigListText(res))

        case "propose":
            let rawData = try readJSONInput(
                filePath: cmd.count >= 3 ? cmd[2] : nil,
                useStdin: parsed.useStdin,
                stdinData: stdinData
            )
            let proposal = try decodeProposal(from: rawData)
            do {
                if case let .runConfigAction(res) = try client.send(.runConfigPropose(repoPath: explicitRepo, proposal: proposal)) {
                    return formatOutput(res, format: format, text: "已向 GitWish 提交 \(res.count) 个运行配置提案：\(res.names.joined(separator: ", "))")
                }
                return CLIResult(exitCode: 0, stdout: "proposed")
            } catch let err as IPCClientError where err.isGUIUnavailable {
                return CLIResult(
                    exitCode: 1,
                    stderr: "未检测到运行中的 GitWish GUI，无法弹出提案确认框。请先打开 GitWish，或改用 `gitwish run-config add` 直接写入 `.gitwish/run-configs.json`。"
                )
            }

        case "add":
            let input: RunConfigCLIInput
            if parsed.useStdin {
                let rawData = try readJSONInput(filePath: nil, useStdin: true, stdinData: stdinData)
                input = try JSONDecoder().decode(RunConfigCLIInput.self, from: rawData)
            } else {
                guard let name = parsed.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                      let command = parsed.command?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty else {
                    return CLIResult(exitCode: 2, stderr: "用法：gitwish run-config add --name <名称> --command <命令> [--mode oneshot|service] [--port <端口>] [--replace] 或 --stdin")
                }
                input = RunConfigCLIInput(
                    name: name,
                    command: command,
                    mode: parsed.mode,
                    port: parsed.port,
                    workingDirectory: parsed.workingDirectory
                )
            }

            if !parsed.standalone {
                do {
                    if case let .runConfigAction(res) = try client.send(.runConfigAdd(repoPath: explicitRepo, config: input, replaceExisting: parsed.replaceExisting)) {
                        return formatOutput(res, format: format, text: "已\(res.status == "updated" ? "更新" : "添加")运行配置：\(res.names.joined(separator: ", "))")
                    }
                } catch let err as IPCClientError where err.isGUIUnavailable {
                    // Fall through to standalone write into `.gitwish/run-configs.json`.
                }
            }

            let root = try StandaloneGitHelper.resolveRepoRoot(from: cwdRepo)
            var cfg = input.toRunConfiguration()
            cfg.source = .agent
            guard cfg.hasExecutableSteps else {
                return CLIResult(exitCode: 2, stderr: "运行配置缺少有效命令")
            }
            let warnings = RunCommandSafetyChecker.inspect(cfg, workspaceRoot: root)
            var configs = runConfigStore.loadSharedProjectConfigurations(for: root)
                ?? runConfigStore.state(for: root)?.configurations.filter { !$0.isLocalOnly }
                ?? []
            let lowerName = cfg.displayName.lowercased()
            let status: String
            if parsed.replaceExisting, let idx = configs.firstIndex(where: { $0.displayName.lowercased() == lowerName }) {
                configs[idx] = cfg
                status = "updated"
            } else {
                configs.append(cfg)
                status = "added"
            }
            runConfigStore.saveProjectConfigurations(configs, for: root)
            let savedURL = RunConfigurationStore.sharedProjectConfigURL(for: root)
            let res = IPCRunConfigActionResult(
                repoPath: root,
                status: status,
                count: 1,
                names: [cfg.displayName],
                warnings: warnings.map(\.reason)
            )
            return formatOutput(res, format: format, text: "已写入 \(savedURL.path)（\(status)）：\(cfg.displayName)")

        default:
            return CLIResult(exitCode: 2, stderr: "未知 run-config 子命令：\(cmd[1])")
        }
    }

    private static func handlePrompt(
        cmd: [String],
        parsed: ParsedArgs,
        client: IPCClient,
        explicitRepo: String?,
        cwdRepo: String
    ) throws -> CLIResult {
        guard cmd.count >= 2 else {
            return CLIResult(exitCode: 2, stderr: "用法：gitwish prompt <commit|conflict|error>")
        }
        let config = AgentConfig.load()
        switch cmd[1] {
        case "commit":
            let ctx = try fetchCommitContext(
                client: client,
                standalone: parsed.standalone,
                explicitRepo: explicitRepo,
                cwdRepo: cwdRepo,
                amend: parsed.amend,
                paths: parsed.paths
            )
            let prompt = AgentPromptBuilder.buildCommitMessagePrompt(
                diffContext: ctx.diffText,
                amendMessage: ctx.previousMessage,
                config: config
            )
            return CLIResult(exitCode: 0, stdout: prompt)

        case "conflict":
            let list = try fetchConflictsList(
                client: client,
                standalone: parsed.standalone,
                explicitRepo: explicitRepo,
                cwdRepo: cwdRepo
            )
            let prompt = AgentPromptBuilder.buildConflictResolutionPrompt(
                conflictPaths: list.conflicts.map(\.path),
                branch: list.branch,
                repoPath: list.repoPath,
                config: config
            )
            return CLIResult(exitCode: 0, stdout: prompt)

        case "error":
            guard case let .errorLast(err) = try client.send(.errorLast(repoPath: explicitRepo)) else {
                return CLIResult(exitCode: 1, stderr: "无法读取 GUI 最近报错")
            }
            guard err.hasError else {
                return CLIResult(exitCode: 1, stderr: "GUI 当前没有记录的 Git 报错")
            }
            let prompt = AgentPromptBuilder.buildErrorAnalysisPrompt(
                title: err.title ?? "Git 操作失败",
                detail: err.detail ?? "",
                branch: err.branch,
                repoPath: err.repoPath,
                config: config
            )
            return CLIResult(exitCode: 0, stdout: prompt)

        default:
            return CLIResult(exitCode: 2, stderr: "未知 prompt 类型：\(cmd[1])（可选：commit / conflict / error）")
        }
    }

    // MARK: - IPC / Standalone Fetchers

    private static func fetchStatus(
        client: IPCClient,
        standalone: Bool,
        explicitRepo: String?,
        cwdRepo: String
    ) throws -> IPCStatusResult {
        if !standalone {
            do {
                if case let .status(res) = try client.send(.status(repoPath: explicitRepo)) {
                    return res
                }
            } catch let err as IPCClientError where err.isGUIUnavailable {
                // Fall through to standalone.
            }
        }
        let root = try StandaloneGitHelper.resolveRepoRoot(from: cwdRepo)
        return try StandaloneGitHelper.status(at: root)
    }

    private static func fetchCommitContext(
        client: IPCClient,
        standalone: Bool,
        explicitRepo: String?,
        cwdRepo: String,
        amend: Bool,
        paths: [String]?
    ) throws -> IPCCommitContextResult {
        if !standalone {
            do {
                if case let .commitContext(res) = try client.send(.commitContext(repoPath: explicitRepo, amend: amend ? true : nil, paths: paths)) {
                    return res
                }
            } catch let err as IPCClientError where err.isGUIUnavailable {
                // Fall through to standalone.
            }
        }
        let root = try StandaloneGitHelper.resolveRepoRoot(from: cwdRepo)
        return try StandaloneGitHelper.commitContext(at: root, amend: amend, paths: paths)
    }

    private static func fetchConflictsList(
        client: IPCClient,
        standalone: Bool,
        explicitRepo: String?,
        cwdRepo: String
    ) throws -> IPCConflictsListResult {
        if !standalone {
            do {
                if case let .conflictsList(res) = try client.send(.conflictsList(repoPath: explicitRepo)) {
                    return res
                }
            } catch let err as IPCClientError where err.isGUIUnavailable {
                // Fall through to standalone.
            }
        }
        let root = try StandaloneGitHelper.resolveRepoRoot(from: cwdRepo)
        return try StandaloneGitHelper.listConflicts(at: root)
    }

    // MARK: - Parsing & Formatting Helpers

    private static func parseArguments(_ args: [String]) throws -> ParsedArgs {
        var parsed = ParsedArgs()
        var i = 0
        func requireValue(flag: String) throws -> String {
            guard i + 1 < args.count else {
                throw NSError(domain: "gitwish", code: 2, userInfo: [NSLocalizedDescriptionKey: "参数 \(flag) 缺少取值"])
            }
            i += 1
            return args[i]
        }

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "-h", "--help":
                parsed.showHelp = true
            case "--version":
                parsed.showVersion = true
            case "--standalone":
                parsed.standalone = true
            case "--amend":
                parsed.amend = true
            case "--stdin":
                parsed.useStdin = true
            case "--replace":
                parsed.replaceExisting = true
            case "--repo":
                parsed.repoPath = try requireValue(flag: arg)
            case "--socket":
                parsed.socketPath = try requireValue(flag: arg)
            case "--format":
                let val = try requireValue(flag: arg).lowercased()
                guard let fmt = OutputFormat(rawValue: val) else {
                    throw NSError(domain: "gitwish", code: 2, userInfo: [NSLocalizedDescriptionKey: "--format 仅支持 json 或 text"])
                }
                parsed.format = fmt
            case "--paths":
                let raw = try requireValue(flag: arg)
                parsed.paths = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "--name":
                parsed.name = try requireValue(flag: arg)
            case "--command":
                parsed.command = try requireValue(flag: arg)
            case "--cwd":
                parsed.workingDirectory = try requireValue(flag: arg)
            case "--mode":
                let raw = try requireValue(flag: arg).lowercased()
                guard let m = RunTaskMode(rawValue: raw) else {
                    throw NSError(domain: "gitwish", code: 2, userInfo: [NSLocalizedDescriptionKey: "--mode 仅支持 oneshot 或 service"])
                }
                parsed.mode = m
            case "--port":
                let raw = try requireValue(flag: arg)
                guard let p = Int(raw), p > 0, p <= 65535 else {
                    throw NSError(domain: "gitwish", code: 2, userInfo: [NSLocalizedDescriptionKey: "--port 必须是 1..65535 的整数"])
                }
                parsed.port = p
            default:
                parsed.positionals.append(arg)
            }
            i += 1
        }
        return parsed
    }

    private static func resolveTextArgument(
        positional: String?,
        useStdin: Bool,
        stdinData: Data?,
        label: String
    ) throws -> String {
        let raw: String
        if useStdin {
            guard let stdinData, let str = String(data: stdinData, encoding: .utf8) else {
                throw NSError(domain: "gitwish", code: 2, userInfo: [NSLocalizedDescriptionKey: "未从 stdin 读取到\(label)"])
            }
            raw = str
        } else if let positional {
            raw = positional
        } else {
            throw NSError(domain: "gitwish", code: 2, userInfo: [NSLocalizedDescriptionKey: "请传入\(label)内容或使用 --stdin"])
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "gitwish", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(label)不能为空"])
        }
        return trimmed
    }

    private static func readJSONInput(filePath: String?, useStdin: Bool, stdinData: Data?) throws -> Data {
        if useStdin {
            guard let stdinData, !stdinData.isEmpty else {
                throw NSError(domain: "gitwish", code: 2, userInfo: [NSLocalizedDescriptionKey: "stdin JSON 数据为空"])
            }
            return stdinData
        }
        if let filePath {
            return try Data(contentsOf: URL(fileURLWithPath: filePath))
        }
        throw NSError(domain: "gitwish", code: 2, userInfo: [NSLocalizedDescriptionKey: "请指定 JSON 文件路径或使用 --stdin"])
    }

    private static func decodeProposal(from data: Data) throws -> RunConfigCLIProposal {
        let decoder = JSONDecoder()
        if let proposal = try? decoder.decode(RunConfigCLIProposal.self, from: data) {
            return proposal
        }
        if let array = try? decoder.decode([RunConfigCLIInput].self, from: data) {
            return RunConfigCLIProposal(summary: nil, configurations: array)
        }
        if let single = try? decoder.decode(RunConfigCLIInput.self, from: data) {
            return RunConfigCLIProposal(summary: nil, configurations: [single])
        }
        throw NSError(
            domain: "gitwish",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "无法解析运行配置提案 JSON（期望 {\"summary\"?, \"configurations\":[...]} 或单个配置对象/数组）"]
        )
    }

    private static func nonEmptyEnv(_ key: String) -> String? {
        guard let val = ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !val.isEmpty else {
            return nil
        }
        return val
    }

    private static func formatOutput<T: Encodable>(_ value: T, format: OutputFormat, text: String) -> CLIResult {
        switch format {
        case .text:
            return CLIResult(exitCode: 0, stdout: text)
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(value),
                  let json = String(data: data, encoding: .utf8) else {
                return CLIResult(exitCode: 1, stderr: "JSON 序列化失败")
            }
            return CLIResult(exitCode: 0, stdout: json)
        }
    }

    private static func renderStatusText(_ s: IPCStatusResult) -> String {
        var lines = [
            "Repo: \(s.repoName) (\(s.repoPath))",
            "Branch: \(s.branch) [source: \(s.source)]"
        ]
        if s.changes.isEmpty {
            lines.append("Working tree: clean")
        } else {
            lines.append("Changes (\(s.changes.count)):")
            for c in s.changes {
                let mark = c.checked ? "[x]" : "[ ]"
                let conflictTag = c.isConflicted ? " (CONFLICT)" : ""
                lines.append("  \(mark) [\(c.status)] \(c.path)\(conflictTag)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func renderCommitContextText(_ c: IPCCommitContextResult) -> String {
        var parts = [
            "Repo: \(c.repoPath) | Branch: \(c.branch) | Source: \(c.source) | Amend: \(c.amend)"
        ]
        if let prev = c.previousMessage, !prev.isEmpty {
            parts.append("Previous message:\n\(prev)")
        }
        parts.append(c.diffText)
        return parts.joined(separator: "\n\n")
    }

    private static func renderConflictsListText(_ r: IPCConflictsListResult) -> String {
        guard !r.conflicts.isEmpty else { return "没有冲突文件。" }
        return r.conflicts.map { "[\($0.code)] \($0.path) — \($0.description)" }.joined(separator: "\n")
    }

    private static func renderConflictShowText(_ r: IPCConflictShowResult) -> String {
        var lines = ["Conflict file: \(r.path) (\(r.hunks.count) hunks)"]
        for (idx, h) in r.hunks.enumerated() {
            lines.append("\n--- Hunk #\(idx + 1) (L\(h.startLine)-L\(h.endLine)) ---\n\(h.raw)")
        }
        return lines.joined(separator: "\n")
    }

    private static func renderErrorLastText(_ r: IPCErrorLastResult) -> String {
        guard r.hasError else { return "GUI 当前没有记录的 Git 报错。" }
        return "Title: \(r.title ?? "")\nBranch: \(r.branch ?? "")\nDetail:\n\(r.detail ?? "")"
    }

    private static func renderRunConfigListText(_ r: IPCRunConfigListResult) -> String {
        guard !r.configurations.isEmpty else { return "没有运行配置。" }
        return r.configurations.map { cfg in
            let port = cfg.targetPort.map { " :\($0)" } ?? ""
            return "- \(cfg.displayName) [\(cfg.mode.rawValue)\(port)] — \(cfg.commandSummary)"
        }.joined(separator: "\n")
    }
}
