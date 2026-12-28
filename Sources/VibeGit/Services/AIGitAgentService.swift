import Foundation

enum AIDecisionResult: Equatable, Sendable {
    /// Safe, unambiguous action list -> run immediately and close the loop.
    case autoExecute(explanation: String, operations: [AIGitOperation])
    /// Multi-branch user intent or destructive action -> ask the user once via an interactive option card.
    case askOnce(explanation: String, prompt: AIChoicePrompt)
    /// Proposed Run Configurations (create/update/discover/freeze/diagnose) -> render inline confirmation card.
    case proposeRunConfigs(explanation: String, proposal: AIRunConfigProposal)
    /// Pure explanation or conversational reply without pending actions.
    case messageOnly(reply: String)
}

/// Diagnoses Git tasks/errors, enforces destructive-command safety guardrails, and drives multi-turn follow-up chat.
struct AIGitAgentService: Sendable {
    // MARK: - Safety Classification

    /// Allowed top-level git subcommands that AI is permitted to construct.
    private static let allowedGitSubcommands: Set<String> = [
        "status", "fetch", "pull", "push", "remote", "branch", "switch", "checkout",
        "rebase", "merge", "stash", "reset", "clean", "cherry-pick", "revert",
        "add", "commit", "tag", "restore", "rm", "mv", "submodule", "lfs"
    ]

    /// Shell/config injection flags that must never be executed automatically from untrusted model output.
    private static let forbiddenArgPrefixes: [String] = [
        "--upload-pack", "--receive-pack", "--exec=", "-c", "--config"
    ]

    /// Returns `true` when an operation overwrites history, discards uncommitted work, or force-pushes,
    /// requiring a single user confirmation card before execution.
    static func isDestructiveOperation(_ operation: AIGitOperation) -> Bool {
        switch operation {
        case .createRemoteAndPush, .setRemoteAndPush:
            return false
        case let .git(arguments):
            guard let sub = arguments.first?.lowercased() else { return false }
            let lowerArgs = arguments.map { $0.lowercased() }

            // Force push
            if sub == "push" {
                if lowerArgs.contains("-f") ||
                   lowerArgs.contains("--force") ||
                   lowerArgs.contains("--force-with-lease") ||
                   lowerArgs.contains("--force-if-includes") ||
                   arguments.contains(where: { $0.hasPrefix("+") && $0.contains(":") }) {
                    return true
                }
            }

            // Hard reset
            if sub == "reset" && lowerArgs.contains("--hard") {
                return true
            }

            // Untracked file deletion
            if sub == "clean" && lowerArgs.contains(where: { $0.contains("f") && $0.hasPrefix("-") }) {
                return true
            }

            // Force branch delete
            if sub == "branch" && (lowerArgs.contains("-d") && arguments.contains("-D") || lowerArgs.contains("--force")) {
                return true
            }

            // Discarding working tree modifications via checkout/restore
            if (sub == "checkout" || sub == "restore"),
               (lowerArgs.contains("--") || lowerArgs.contains(".") || lowerArgs.contains("--worktree")) {
                return true
            }

            // Dropping stash
            if sub == "stash" && (lowerArgs.contains("drop") || lowerArgs.contains("clear")) {
                return true
            }

            return false
        }
    }

    /// Sanitizes and validates model-proposed git arguments so unsafe flags or shell metacharacters are rejected.
    static func validateGitArguments(_ arguments: [String]) -> [String]? {
        var cleaned = arguments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if cleaned.first?.lowercased() == "git" {
            cleaned.removeFirst()
        }
        guard let sub = cleaned.first?.lowercased(),
              allowedGitSubcommands.contains(sub) else {
            return nil
        }
        for arg in cleaned {
            let lower = arg.lowercased()
            if forbiddenArgPrefixes.contains(where: { lower == $0 || lower.hasPrefix($0 + "=") }) {
                return nil
            }
        }
        return cleaned
    }

    /// Enforces safety policy: if `autoExecute` contains any destructive operation, automatically downgrades it
    /// to an `askOnce` confirmation card so high-risk commands never run silently.
    static func enforceSafetyGuardrails(_ decision: AIDecisionResult) -> AIDecisionResult {
        guard case let .autoExecute(explanation, operations) = decision else {
            return decision
        }
        guard !operations.isEmpty else {
            return .messageOnly(reply: explanation)
        }
        let hasDestructive = operations.contains(where: isDestructiveOperation)
        guard hasDestructive else {
            return decision
        }

        let cmdSummary = operations.map(\.displayCommandPreview).joined(separator: " && ")
        let confirmOption = AIChoiceOption(
            id: "confirm_destructive",
            title: "确认执行高危操作",
            subtitle: cmdSummary,
            isDestructive: true,
            inputKind: .none,
            operations: operations
        )
        let prompt = AIChoicePrompt(
            question: "该修复包含会改写历史或丢弃本地更改的高危操作，请确认后再执行：",
            options: [confirmOption]
        )
        return .askOnce(explanation: explanation, prompt: prompt)
    }

    // MARK: - Instant Deterministic Fast-Path for Well-Known Git Errors

    /// Recognizes unambiguous classic Git errors (like missing remote on push) immediately so the option card
    /// appears with zero latency and 100% reliability even before/without an LLM round-trip.
    static func deterministicFastDecision(
        for source: AIActionSource,
        repoName: String,
        currentBranch: String,
        remotes: [GitRunner.RemoteInfo],
        capabilities: [RemoteHostingProvider: CLIHostingCapability]
    ) -> AIDecisionResult? {
        guard case let .commandError(_, detail) = source else {
            return nil
        }
        let lower = detail.lowercased()

        // Case 1: Push failed because remote `origin` does not exist or no configured push destination
        let isMissingRemoteError =
            lower.contains("does not appear to be a git repository") && remotes.isEmpty ||
            lower.contains("no configured push destination") ||
            lower.contains("no such remote") ||
            (lower.contains("'origin'") && lower.contains("could not read from remote repository") && remotes.isEmpty)

        if isMissingRemoteError {
            let preferredProvider: RemoteHostingProvider = {
                if capabilities[.github]?.isAuthenticated == true { return .github }
                if capabilities[.gitlab]?.isAuthenticated == true { return .gitlab }
                return .github
            }()
            let ghReady = capabilities[.github]?.isAuthenticated == true
            let glabReady = capabilities[.gitlab]?.isAuthenticated == true
            let cliHint: String
            if ghReady {
                cliHint = "已检测到本机已登录 gh CLI，可一键在 GitHub 建仓并推送"
            } else if glabReady {
                cliHint = "已检测到本机已登录 glab CLI，可一键在 GitLab 建仓并推送"
            } else {
                cliHint = "支持通过 GitHub / GitLab Token 直接创建并关联 origin 推送"
            }

            let createOpt = AIChoiceOption(
                id: "create_remote_repo",
                title: "在远端新建仓库并推送",
                subtitle: cliHint,
                isDestructive: false,
                inputKind: .createRemoteRepo(
                    defaultName: repoName,
                    defaultVisibility: .private,
                    defaultProvider: preferredProvider
                ),
                operations: []
            )
            let bindOpt = AIChoiceOption(
                id: "bind_existing_remote",
                title: "推送到指定已有仓库",
                subtitle: "填入已创建的 Git 仓库地址 (HTTPS 或 SSH)，自动关联 origin 并推送",
                isDestructive: false,
                inputKind: .existingRemoteURL(
                    placeholder: "https://github.com/user/\(repoName).git 或 git@github.com:user/\(repoName).git",
                    defaultRemoteName: "origin"
                ),
                operations: []
            )

            return .askOnce(
                explanation: "当前本地仓库尚未配置可用的远端仓库（`origin`），导致推送失败。请选择处理方式：",
                prompt: AIChoicePrompt(
                    question: "希望如何关联并推送当前分支（\(currentBranch)）？",
                    options: [createOpt, bindOpt]
                )
            )
        }

        // Case 2: Remote exists, but current branch has no upstream branch configured
        if !remotes.isEmpty,
           (lower.contains("has no upstream branch") || lower.contains("set-upstream")) {
            let remoteName = remotes.first(where: { $0.name == "origin" })?.name ?? remotes[0].name
            if currentBranch != "unborn" && !currentBranch.hasPrefix("HEAD (") {
                return .autoExecute(
                    explanation: "当前分支 `\(currentBranch)` 尚未关联远程上游分支，正在自动设置上游并推送到 `\(remoteName)`。",
                    operations: [.git(arguments: ["push", "-u", remoteName, currentBranch])]
                )
            }
        }

        return nil
    }

    // MARK: - LLM Diagnosis & Multi-Turn Conversation

    private struct ChatRequestPayload: Encodable {
        struct Msg: Encodable {
            let role: String
            let content: String
        }
        let model: String
        let messages: [Msg]
        let temperature: Double
    }

    private struct RawModelEnvelope: Decodable {
        struct RawOperation: Decodable {
            let type: String
            let args: [String]?
            let provider: String?
            let repoName: String?
            let visibility: String?
            let remoteName: String?
            let remoteURL: String?
        }

        struct RawOption: Decodable {
            let id: String?
            let title: String
            let subtitle: String?
            let isDestructive: Bool?
            let inputType: String?
            let defaultRepoName: String?
            let defaultVisibility: String?
            let defaultProvider: String?
            let placeholder: String?
            let operations: [RawOperation]?
        }

        let mode: String
        let explanation: String
        let question: String?
        let operations: [RawOperation]?
        let options: [RawOption]?
        let runConfigProposal: RawRunConfigProposal?
    }

    private struct RawRunConfigProposal: Decodable {
        struct RawEnv: Decodable {
            let key: String
            let value: String
            let isEnabled: Bool?
        }

        struct RawStep: Decodable {
            let name: String?
            let command: String
            let workingDirectory: String?
            let onFailure: String?
            let timeoutSeconds: Int?
            let env: [RawEnv]?
        }

        struct RawLifecycle: Decodable {
            let port: Int?
            let processName: String?
            let restartPolicy: String?
            let gracefulTimeoutSeconds: Int?
            let healthCheckURL: String?
            let healthCheckTimeoutSeconds: Int?
            let openURLOnReady: String?
            let notifyOnComplete: Bool?
        }

        struct RawTriggers: Decodable {
            let watchPaths: [String]?
            let watchAction: String?
            let onGitCommit: Bool?
            let onBranchSwitch: Bool?
        }

        struct RawConfig: Decodable {
            let action: String?
            let targetConfigID: String?
            let id: String?
            let name: String
            let description: String?
            let mode: String?
            let workingDirectory: String?
            let steps: [RawStep]?
            let command: String?
            let env: [RawEnv]?
            let lifecycle: RawLifecycle?
            let triggers: RawTriggers?
        }

        let summary: String?
        let warnings: [String]?
        let configurations: [RawConfig]?
    }

    static func buildSystemPrompt(
        language: CommitMessageLanguage,
        repoName: String,
        capabilities: [RemoteHostingProvider: CLIHostingCapability],
        customCorePrompt: String? = nil
    ) -> String {
        let ghAuth = capabilities[.github]?.isAuthenticated == true
        let glabAuth = capabilities[.gitlab]?.isAuthenticated == true
        let corePrompt: String
        if let custom = customCorePrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            corePrompt = custom
        } else {
            corePrompt = AIPromptOperation.gitAgent.defaultPrompt(
                language: language,
                useConventionalCommits: false
            )
        }

        let builtInFormat = AIPromptOperation.gitAgent.builtInFormatPrompt ?? ""

        return """
        \(corePrompt)

        \(builtInFormat)

        Environment capabilities:
        - Default repository name: \(repoName)
        - Local GitHub CLI (`gh`) authenticated: \(ghAuth)
        - Local GitLab CLI (`glab`) authenticated: \(glabAuth)

        Run Configuration Capability (IMPORTANT):
        When the user asks to create, modify, discover, freeze (from terminal logs or prior chat commands), or diagnose/fix a Run Configuration (运行配置 / 启动 / 重启 / 构建流程 / 端口服务), respond with `"mode": "propose_run_configs"` and populate `"runConfigProposal"`.
        - Never pretend you already saved the configuration; the UI renders an inline confirmation card where the user clicks to save or run.
        - Reuse `${WORKSPACE_ROOT}`, `${REPO_NAME}`, `${BRANCH}`, and `${PORT}` variables where appropriate.
        - When updating an existing configuration from `[Project Context & Existing Run Configurations]`, set `"action": "update"` and `"targetConfigID"` to its exact UUID.
        - When freezing terminal history, denoise exploratory commands (`ls`, `pwd`, `cd` retries, failed attempts) and keep only the clean reproducible steps.

        JSON Schema:
        {
          "mode": "auto_execute" | "ask_once" | "propose_run_configs" | "message_only",
          "explanation": "Concise diagnosis or response",
          "operations": [
            { "type": "git", "args": ["pull", "--rebase"] }
          ],
          "question": "Short question when mode == ask_once",
          "options": [
            {
              "id": "opt_1",
              "title": "Short button label",
              "subtitle": "What this option will execute",
              "isDestructive": false,
              "inputType": "none" | "create_remote_repo" | "existing_remote_url",
              "defaultRepoName": "\(repoName)",
              "defaultVisibility": "private",
              "defaultProvider": "github",
              "placeholder": "https://github.com/user/\(repoName).git",
              "operations": [
                { "type": "git", "args": ["pull", "--rebase"] },
                { "type": "git", "args": ["push"] }
              ]
            }
          ],
          "runConfigProposal": {
            "summary": "Brief summary of proposed run configurations",
            "warnings": ["Optional prerequisite or risk note"],
            "configurations": [
              {
                "action": "create" | "update",
                "targetConfigID": "exact existing UUID when action == update",
                "name": "Build & Restart API",
                "description": "Short purpose",
                "mode": "oneshot" | "service",
                "workingDirectory": ".",
                "steps": [
                  { "name": "Build", "command": "go build .", "workingDirectory": "", "onFailure": "abort" | "continue", "timeoutSeconds": 120 }
                ],
                "env": [{ "key": "PORT", "value": "8080" }],
                "lifecycle": {
                  "port": 8080,
                  "processName": null,
                  "restartPolicy": "gracefulPortKill" | "processNameKill" | "none",
                  "healthCheckURL": "http://127.0.0.1:${PORT}/health",
                  "openURLOnReady": null,
                  "notifyOnComplete": false
                },
                "triggers": {
                  "watchPaths": ["src/"],
                  "watchAction": "prompt" | "autoRun",
                  "onGitCommit": false,
                  "onBranchSwitch": false
                }
              }
            ]
          }
        }

        Supported operation objects in `operations`:
        - `{ "type": "git", "args": ["subcommand", "arg1", ...] }` (NEVER include the leading `"git"` word in `args`)
        - `{ "type": "create_remote_and_push", "provider": "github"|"gitlab", "repoName": "...", "visibility": "private"|"public", "remoteName": "origin" }`
        - `{ "type": "set_remote_and_push", "remoteName": "origin", "remoteURL": "https://..." }`
        Note: If an option uses `"inputType": "create_remote_repo"` or `"existing_remote_url"`, the UI collects the parameters and constructs the operation automatically, so `operations` on that option can be `[]`.
        """
    }

    func evaluateSessionTurn(
        session: AISessionDetail,
        latestSnapshot: String,
        capabilities: [RemoteHostingProvider: CLIHostingCapability],
        config: AIConfig,
        projectContext: String? = nil,
        existingRunConfigs: [RunConfiguration] = [],
        urlSession: URLSession = .shared
    ) async throws -> AIDecisionResult {
        let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw CommitMessageError.missingConfiguration("请先配置 AI 模型名称")
        }

        let endpointURL = try CommitMessageGenerator.buildChatCompletionsURL(from: config.baseURL)
        let apiKey = config.effectiveAPIKey
        if apiKey.isEmpty && !CommitMessageGenerator.isLocalEndpoint(endpointURL) {
            throw CommitMessageError.missingConfiguration("请先配置 AI API Key")
        }

        let systemPrompt = Self.buildSystemPrompt(
            language: config.language,
            repoName: session.repoName,
            capabilities: capabilities,
            customCorePrompt: config.promptOverrides[.gitAgent]
        )

        var chatMessages: [ChatRequestPayload.Msg] = [
            .init(role: "system", content: systemPrompt)
        ]

        // Build conversation history including execution outputs so follow-up turns preserve full context
        let trimmedProjectContext = projectContext?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        for (idx, msg) in session.messages.enumerated() {
            switch msg.role {
            case .user:
                var content = msg.content
                if idx == 0 {
                    content += "\n\n[Repository Snapshot]\n\(session.initialRepoSnapshot)"
                } else if idx == session.messages.count - 1 {
                    content += "\n\n[Latest Repository Snapshot]\n\(latestSnapshot)"
                }
                if idx == session.messages.count - 1 && !trimmedProjectContext.isEmpty {
                    content += "\n\n[Project Context & Existing Run Configurations]\n\(trimmedProjectContext)"
                }
                chatMessages.append(.init(role: "user", content: content))

            case .assistant:
                var parts: [String] = [msg.content]
                if let choice = msg.choicePrompt, let selectedID = choice.selectedOptionID,
                   let selectedOpt = choice.options.first(where: { $0.id == selectedID }) {
                    parts.append("[User selected option: \(selectedOpt.title)]")
                }
                if let proposal = msg.runConfigProposal, !proposal.items.isEmpty {
                    let names = proposal.items.map { "\($0.action.rawValue):\($0.configuration.displayName)" }.joined(separator: ", ")
                    parts.append("[Proposed run configs: \(names)]")
                }
                if !msg.executions.isEmpty {
                    let execSummary = msg.executions.map {
                        "$ \($0.commandDisplay) -> exit \($0.exitCode)\n\($0.output)"
                    }.joined(separator: "\n")
                    parts.append("[Executed commands]\n\(execSummary)")
                }
                chatMessages.append(.init(role: "assistant", content: parts.joined(separator: "\n\n")))

            case .system:
                chatMessages.append(.init(role: "user", content: "[System Event]\n\(msg.content)"))
            }
        }

        let payload = ChatRequestPayload(
            model: trimmedModel,
            messages: chatMessages,
            temperature: 0.1
        )

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CommitMessageError.invalidResponse("无效的 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw CommitMessageError.httpError(
                statusCode: http.statusCode,
                message: raw.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: http.statusCode) : String(raw.prefix(240))
            )
        }

        let rawContent = try CommitMessageGenerator.parseChatCompletionResponse(data, sanitize: false)
        let parsed = Self.parseModelDecision(
            rawContent,
            defaultRepoName: session.repoName,
            existingRunConfigs: existingRunConfigs,
            workspaceRoot: session.repoPath
        )
        return Self.enforceSafetyGuardrails(parsed)
    }

    // MARK: - Resilient JSON Decision Parser

    static func parseModelDecision(
        _ rawText: String,
        defaultRepoName: String,
        existingRunConfigs: [RunConfiguration] = [],
        workspaceRoot: String? = nil
    ) -> AIDecisionResult {
        let extractedJSON = extractJSONObjectString(from: rawText)
        guard let jsonData = extractedJSON.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(RawModelEnvelope.self, from: jsonData) else {
            // Fallback: if a local/custom model answered with plain markdown instead of JSON, render as messageOnly
            let cleaned = CommitMessageGenerator.sanitizeGeneratedMessage(rawText)
            return .messageOnly(reply: cleaned.isEmpty ? rawText : cleaned)
        }

        let explanation = envelope.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = envelope.mode.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        switch mode {
        case "auto_execute":
            let ops = (envelope.operations ?? []).compactMap { convertOperation($0, defaultRepoName: defaultRepoName) }
            if ops.isEmpty {
                return .messageOnly(reply: explanation)
            }
            return .autoExecute(explanation: explanation, operations: ops)

        case "ask_once":
            let mappedOptions: [AIChoiceOption] = (envelope.options ?? []).enumerated().compactMap { idx, rawOpt in
                let ops = (rawOpt.operations ?? []).compactMap { convertOperation($0, defaultRepoName: defaultRepoName) }
                let inputKind = convertInputKind(rawOpt, defaultRepoName: defaultRepoName)
                // Skip invalid options that have neither an interactive input form nor executable operations
                if inputKind == .none && ops.isEmpty {
                    return nil
                }
                let destructive = (rawOpt.isDestructive == true) || ops.contains(where: isDestructiveOperation)
                return AIChoiceOption(
                    id: rawOpt.id ?? "opt_\(idx + 1)",
                    title: rawOpt.title,
                    subtitle: rawOpt.subtitle ?? ops.map(\.displayCommandPreview).joined(separator: " && "),
                    isDestructive: destructive,
                    inputKind: inputKind,
                    operations: ops
                )
            }

            if mappedOptions.isEmpty {
                return .messageOnly(reply: explanation)
            }

            let prompt = AIChoicePrompt(
                question: (envelope.question?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                    ?? "请选择处理方式：",
                options: mappedOptions
            )
            return .askOnce(explanation: explanation, prompt: prompt)

        case "propose_run_configs":
            guard let rawProposal = envelope.runConfigProposal,
                  let rawConfigs = rawProposal.configurations,
                  !rawConfigs.isEmpty else {
                return .messageOnly(reply: explanation.isEmpty ? rawText : explanation)
            }

            let items: [AIRunConfigProposalItem] = rawConfigs.compactMap { rawCfg in
                convertRunConfigProposalItem(
                    rawCfg,
                    existingRunConfigs: existingRunConfigs,
                    workspaceRoot: workspaceRoot
                )
            }
            guard !items.isEmpty else {
                return .messageOnly(reply: explanation.isEmpty ? rawText : explanation)
            }

            let summary = rawProposal.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let proposal = AIRunConfigProposal(
                summary: summary.isEmpty ? explanation : summary,
                items: items,
                warnings: (rawProposal.warnings ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            )
            return .proposeRunConfigs(
                explanation: explanation.isEmpty ? proposal.summary : explanation,
                proposal: proposal
            )

        default:
            return .messageOnly(reply: explanation.isEmpty ? rawText : explanation)
        }
    }

    private static func convertRunConfigProposalItem(
        _ raw: RawRunConfigProposal.RawConfig,
        existingRunConfigs: [RunConfiguration],
        workspaceRoot: String?
    ) -> AIRunConfigProposalItem? {
        let trimmedName = raw.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }

        let steps: [RunStep]
        if let rawSteps = raw.steps, !rawSteps.isEmpty {
            steps = rawSteps.enumerated().compactMap { idx, rawStep in
                let cmd = rawStep.command.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cmd.isEmpty else { return nil }
                let stepName = rawStep.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let policy = RunStepFailurePolicy(rawValue: (rawStep.onFailure ?? "abort").lowercased()) ?? .abort
                let stepEnv = (rawStep.env ?? []).compactMap { env -> RunEnvVar? in
                    let k = env.key.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !k.isEmpty else { return nil }
                    return RunEnvVar(key: k, value: env.value, isEnabled: env.isEnabled ?? true)
                }
                return RunStep(
                    name: stepName.isEmpty ? "步骤 \(idx + 1)" : stepName,
                    command: cmd,
                    workingDirectory: rawStep.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                    environmentVariables: stepEnv,
                    onFailure: policy,
                    timeoutSeconds: (rawStep.timeoutSeconds ?? 0) > 0 ? rawStep.timeoutSeconds : nil
                )
            }
        } else if let singleCmd = raw.command?.trimmingCharacters(in: .whitespacesAndNewlines), !singleCmd.isEmpty {
            steps = [RunStep(name: trimmedName, command: singleCmd)]
        } else {
            return nil
        }

        guard !steps.isEmpty else { return nil }

        let requestedAction = (raw.action ?? "create").lowercased()
        let rawTargetID = (raw.targetConfigID ?? raw.id).flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }

        var matchedPrevious: RunConfiguration?
        if requestedAction == "update" || rawTargetID != nil {
            if let rawTargetID,
               let byID = existingRunConfigs.first(where: { $0.id == rawTargetID }) {
                matchedPrevious = byID
            } else if let byName = existingRunConfigs.first(where: {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmedName) == .orderedSame
            }) {
                matchedPrevious = byName
            }
        }

        let resolvedAction: AIRunConfigProposalAction = matchedPrevious != nil ? .update : .create
        let configID = matchedPrevious?.id ?? UUID()

        let taskMode = RunTaskMode(rawValue: (raw.mode ?? "oneshot").lowercased()) ?? .oneshot
        let envVars = (raw.env ?? []).compactMap { env -> RunEnvVar? in
            let k = env.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty else { return nil }
            return RunEnvVar(key: k, value: env.value, isEnabled: env.isEnabled ?? true)
        }

        let lifecycle: RunLifecycleConfig? = raw.lifecycle.flatMap { lc in
            let port = (lc.port ?? 0) > 0 && (lc.port ?? 0) <= 65535 ? lc.port : nil
            let procName = lc.processName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedProc = (procName?.isEmpty == false) ? procName : nil
            let restartPolicy = RunRestartPolicy(rawValue: lc.restartPolicy ?? "") ?? .gracefulPortKill
            let healthURL = lc.healthCheckURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            let openURL = lc.openURLOnReady?.trimmingCharacters(in: .whitespacesAndNewlines)
            let notify = lc.notifyOnComplete ?? false
            let postStart: RunPostStartAction? = (healthURL?.isEmpty == false || openURL?.isEmpty == false || notify)
                ? RunPostStartAction(
                    healthCheckURL: (healthURL?.isEmpty == false) ? healthURL : nil,
                    healthCheckTimeoutSeconds: max(5, lc.healthCheckTimeoutSeconds ?? 30),
                    openURLOnReady: (openURL?.isEmpty == false) ? openURL : nil,
                    notifyOnComplete: notify
                )
                : nil
            if port == nil && normalizedProc == nil && postStart == nil {
                return nil
            }
            return RunLifecycleConfig(
                port: port,
                processName: normalizedProc,
                restartPolicy: restartPolicy,
                gracefulTimeoutSeconds: max(1, lc.gracefulTimeoutSeconds ?? 3),
                postStart: postStart
            )
        }

        let triggers: RunTriggerConfig? = raw.triggers.flatMap { tr in
            let paths = (tr.watchPaths ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let action = RunWatchAction(rawValue: tr.watchAction ?? "") ?? .prompt
            let onCommit = tr.onGitCommit ?? false
            let onBranch = tr.onBranchSwitch ?? false
            if paths.isEmpty && !onCommit && !onBranch {
                return nil
            }
            return RunTriggerConfig(
                watchPaths: paths,
                watchAction: action,
                onGitCommit: onCommit,
                onBranchSwitch: onBranch
            )
        }

        let config = RunConfiguration(
            id: configID,
            name: trimmedName,
            description: raw.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            mode: taskMode,
            steps: steps,
            workingDirectory: raw.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            environmentVariables: envVars,
            lifecycle: lifecycle,
            triggers: triggers,
            source: .ai
        )
        let warnings = RunCommandSafetyChecker.inspect(config, workspaceRoot: workspaceRoot)

        return AIRunConfigProposalItem(
            action: resolvedAction,
            targetConfigID: matchedPrevious?.id,
            configuration: config,
            previousConfiguration: matchedPrevious,
            warnings: warnings
        )
    }

    private static func convertOperation(_ raw: RawModelEnvelope.RawOperation, defaultRepoName: String) -> AIGitOperation? {
        switch raw.type.lowercased() {
        case "git":
            guard let args = raw.args, let valid = validateGitArguments(args) else { return nil }
            return .git(arguments: valid)

        case "create_remote_and_push":
            let provider = RemoteHostingProvider(rawValue: (raw.provider ?? "github").lowercased()) ?? .github
            let vis = RemoteRepoVisibility(rawValue: (raw.visibility ?? "private").lowercased()) ?? .private
            let name = (raw.repoName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? defaultRepoName
            let remote = (raw.remoteName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "origin"
            return .createRemoteAndPush(provider: provider, repoName: name, visibility: vis, remoteName: remote)

        case "set_remote_and_push":
            guard let url = raw.remoteURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
                return nil
            }
            let remote = (raw.remoteName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "origin"
            return .setRemoteAndPush(remoteName: remote, remoteURL: url)

        default:
            return nil
        }
    }

    private static func convertInputKind(_ raw: RawModelEnvelope.RawOption, defaultRepoName: String) -> AIChoiceInputKind {
        switch (raw.inputType ?? "none").lowercased() {
        case "create_remote_repo":
            let name = (raw.defaultRepoName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? defaultRepoName
            let vis = RemoteRepoVisibility(rawValue: (raw.defaultVisibility ?? "private").lowercased()) ?? .private
            let prov = RemoteHostingProvider(rawValue: (raw.defaultProvider ?? "github").lowercased()) ?? .github
            return .createRemoteRepo(defaultName: name, defaultVisibility: vis, defaultProvider: prov)

        case "existing_remote_url":
            let ph = raw.placeholder ?? "https://github.com/user/\(defaultRepoName).git"
            return .existingRemoteURL(placeholder: ph, defaultRemoteName: "origin")

        default:
            return .none
        }
    }

    private static func extractJSONObjectString(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
            return trimmed
        }
        if let firstBrace = trimmed.firstIndex(of: "{"),
           let lastBrace = trimmed.lastIndex(of: "}"),
           firstBrace < lastBrace {
            return String(trimmed[firstBrace...lastBrace])
        }
        return trimmed
    }
}
