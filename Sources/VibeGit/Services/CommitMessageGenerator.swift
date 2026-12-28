import Foundation

enum CommitMessageLanguage: String, CaseIterable, Identifiable, Sendable, Codable {
    case zh = "zh"
    case en = "en"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zh: return "中文"
        case .en: return "English"
        }
    }
}

enum AIPromptOperation: String, CaseIterable, Identifiable, Codable, Sendable {
    case commitMessage
    case gitAgent
    case errorAnalysis

    var id: String { rawValue }

    var title: String {
        switch self {
        case .commitMessage: return "生成提交信息"
        case .gitAgent: return "AI Git 助手"
        case .errorAnalysis: return "错误原因分析"
        }
    }

    var systemImage: String {
        switch self {
        case .commitMessage: return "text.badge.plus"
        case .gitAgent: return "sparkles"
        case .errorAnalysis: return "exclamationmark.triangle"
        }
    }

    var subtitle: String {
        switch self {
        case .commitMessage:
            return "在提交面板点击 AI 按钮生成提交信息时使用的系统提示词"
        case .gitAgent:
            return "点击报错「AI 解决」或在右侧 AI 抽屉对话时使用的核心决策提示词"
        case .errorAnalysis:
            return "在错误详情弹窗点击「仅分析原因」时使用的诊断提示词"
        }
    }

    var runtimeNote: String? {
        switch self {
        case .commitMessage:
            return "内置输出格式约束（仅输出纯提交信息文本，不含 Markdown 代码块或额外解释）已锁定，会在运行时自动附带，不可修改。"
        case .gitAgent:
            return "内置 JSON 输出协议、模式映射规则及当前仓库/CLI 上下文已锁定，会在运行时自动附带，不可修改。"
        case .errorAnalysis:
            return nil
        }
    }

    /// Built-in output format constraints locked by the app so user edits never break response parsing.
    var builtInFormatPrompt: String? {
        switch self {
        case .commitMessage:
            return "Output ONLY the commit message text. Do not include markdown code fences, backticks, quotes, or any explanation."
        case .gitAgent:
            return """
            Output Format Rules (Built-in, Required):
            - Output STRICTLY a single JSON object (no markdown fences or extra prose outside JSON).
            - Map unambiguous, safe/reversible fixes to `"mode": "auto_execute"` with `"operations"`.
            - Map multi-choice user intents or destructive operations (`--force`, `--hard`, `clean -fd`, `branch -D`) to `"mode": "ask_once"` with `"question"` and 1-3 `"options"`.
            - Map conceptual answers or manual-edit conflicts to `"mode": "message_only"` with `"explanation"`.
            """
        case .errorAnalysis:
            return nil
        }
    }

    func defaultPrompt(language: CommitMessageLanguage, useConventionalCommits: Bool) -> String {
        switch self {
        case .commitMessage:
            var parts: [String] = [
                "You are an expert software engineer writing concise, accurate Git commit messages.",
                "Keep the subject line clear and within 72 characters. Add brief bullet points in the body only when there are multiple distinct changes."
            ]
            switch language {
            case .zh:
                parts.append("Write the commit message in Simplified Chinese (keep technical identifiers/types in English if appropriate).")
            case .en:
                parts.append("Write the commit message in English.")
            }
            if useConventionalCommits {
                parts.append("Use Conventional Commits format for the subject line: <type>(<optional-scope>): <description>, where type is one of feat, fix, refactor, docs, chore, test, style, perf.")
            }
            return parts.joined(separator: "\n")

        case .gitAgent:
            let langInstruction = (language == .zh)
                ? "Use Simplified Chinese for `explanation`, `question`, `title`, and `subtitle` (keep Git commands, branch names, and file paths in English)."
                : "Use English for all user-facing text."
            return """
            You are VibeGit's built-in Git Automation Agent. Your job is to directly resolve Git errors and user Git requests with minimal friction.
            \(langInstruction)

            Behavior Guidelines:
            1. When the fix is unambiguous and safe/reversible (e.g. setting upstream `push -u origin <branch>`, `pull --rebase` when clean, `fetch --prune`), resolve it directly.
            2. When there are multiple valid user intents (e.g., remote missing/404 -> create a new remote repo vs bind an existing URL; or non-fast-forward push -> pull --rebase vs force-with-lease push; or dirty working tree blocking pull/switch -> stash & retry vs commit first) OR when an operation is destructive (`--force`, `--hard`, `clean -fd`, `branch -D`), ask the user at most ONCE with 1-3 clear options.
            3. When the user is just asking a conceptual question, or merge conflicts in file content require manual editing, provide clear guidance.
            """

        case .errorAnalysis:
            var parts: [String] = [
                "You are an expert software engineer and Git specialist diagnosing a Git operation failure.",
                "Concisely explain the likely root cause of the error and provide concrete, actionable resolution steps or Git commands."
            ]
            switch language {
            case .zh:
                parts.append("Respond in Simplified Chinese (keep Git commands, file paths, and technical identifiers in English).")
            case .en:
                parts.append("Respond in English.")
            }
            return parts.joined(separator: "\n")
        }
    }
}

struct AIModelProfile: Identifiable, Equatable, Codable, Sendable {
    var id: UUID
    var name: String
    var baseURL: String
    var model: String
    var apiKey: String

    init(
        id: UUID = UUID(),
        name: String = "",
        baseURL: String = AIConfig.defaultBaseURL,
        model: String = AIConfig.defaultModel,
        apiKey: String = ""
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
    }

    var displayName: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            return trimmedName
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty {
            return trimmedModel
        }
        return "未命名配置"
    }

    var hostSummary: String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        return trimmed
    }

    var effectiveAPIKey: String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return ProcessInfo.processInfo.environment["OPENAI_API_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var isReadyForRequest: Bool {
        guard let url = try? CommitMessageGenerator.buildChatCompletionsURL(from: baseURL) else {
            return false
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            return false
        }
        return !effectiveAPIKey.isEmpty || CommitMessageGenerator.isLocalEndpoint(url)
    }

    func trimmed() -> AIModelProfile {
        AIModelProfile(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    static func inferredName(baseURL: String, model: String) -> String {
        let lowerURL = baseURL.lowercased()
        if lowerURL.contains("deepseek.com") {
            return "DeepSeek"
        } else if lowerURL.contains("localhost:11434") || lowerURL.contains("127.0.0.1:11434") {
            return "Ollama"
        } else if lowerURL.contains("api.openai.com") {
            return "OpenAI"
        } else if lowerURL.contains("anthropic.com") {
            return "Anthropic"
        } else if lowerURL.contains("openrouter.ai") {
            return "OpenRouter"
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedModel.isEmpty ? "默认配置" : trimmedModel
    }

    static func presetOpenAI() -> AIModelProfile {
        AIModelProfile(
            name: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o-mini",
            apiKey: ""
        )
    }

    static func presetDeepSeek() -> AIModelProfile {
        AIModelProfile(
            name: "DeepSeek",
            baseURL: "https://api.deepseek.com/v1",
            model: "deepseek-chat",
            apiKey: ""
        )
    }

    static func presetOllama() -> AIModelProfile {
        AIModelProfile(
            name: "Ollama",
            baseURL: "http://localhost:11434/v1",
            model: "qwen2.5-coder:7b",
            apiKey: ""
        )
    }
}

struct AIConfig: Equatable, Sendable {
    static let defaultBaseURL = "https://api.openai.com/v1"
    static let defaultModel = "gpt-4o-mini"

    private enum Keys {
        static let baseURL = "vibegit.ai.baseURL"
        static let model = "vibegit.ai.model"
        static let apiKey = "vibegit.ai.apiKey"
        static let profiles = "vibegit.ai.profiles"
        static let activeProfileID = "vibegit.ai.activeProfileID"
        static let language = "vibegit.ai.language"
        static let useConventionalCommits = "vibegit.ai.useConventionalCommits"
        static let customPrompt = "vibegit.ai.customPrompt"
        static let promptOverrides = "vibegit.ai.promptOverrides"
        static let githubToken = "vibegit.ai.githubToken"
        static let gitlabToken = "vibegit.ai.gitlabToken"
        static let gitlabHost = "vibegit.ai.gitlabHost"
    }

    var profiles: [AIModelProfile]
    var activeProfileID: UUID
    var language: CommitMessageLanguage
    var useConventionalCommits: Bool
    var customPrompt: String
    var promptOverrides: [AIPromptOperation: String]
    var githubToken: String
    var gitlabToken: String
    var gitlabHost: String

    var activeProfile: AIModelProfile {
        if let matched = profiles.first(where: { $0.id == activeProfileID }) {
            return matched
        }
        if let first = profiles.first {
            return first
        }
        return AIModelProfile(name: "OpenAI")
    }

    var baseURL: String {
        get { activeProfile.baseURL }
        set { updateActiveProfile { $0.baseURL = newValue } }
    }

    var model: String {
        get { activeProfile.model }
        set { updateActiveProfile { $0.model = newValue } }
    }

    var apiKey: String {
        get { activeProfile.apiKey }
        set { updateActiveProfile { $0.apiKey = newValue } }
    }

    private mutating func updateActiveProfile(_ mutate: (inout AIModelProfile) -> Void) {
        if let index = profiles.firstIndex(where: { $0.id == activeProfileID }) {
            mutate(&profiles[index])
        } else if !profiles.isEmpty {
            activeProfileID = profiles[0].id
            mutate(&profiles[0])
        } else {
            var created = AIModelProfile(name: "默认配置")
            mutate(&created)
            profiles = [created]
            activeProfileID = created.id
        }
    }

    init(
        profiles: [AIModelProfile],
        activeProfileID: UUID? = nil,
        language: CommitMessageLanguage = .zh,
        useConventionalCommits: Bool = true,
        customPrompt: String = "",
        promptOverrides: [AIPromptOperation: String] = [:],
        githubToken: String = "",
        gitlabToken: String = "",
        gitlabHost: String = "https://gitlab.com"
    ) {
        let normalizedProfiles = profiles.isEmpty ? [AIModelProfile.presetOpenAI()] : profiles
        let resolvedActiveID: UUID
        if let activeProfileID, normalizedProfiles.contains(where: { $0.id == activeProfileID }) {
            resolvedActiveID = activeProfileID
        } else {
            resolvedActiveID = normalizedProfiles[0].id
        }
        self.profiles = normalizedProfiles
        self.activeProfileID = resolvedActiveID
        self.language = language
        self.useConventionalCommits = useConventionalCommits
        self.customPrompt = customPrompt
        self.promptOverrides = promptOverrides
        self.githubToken = githubToken
        self.gitlabToken = gitlabToken
        self.gitlabHost = gitlabHost
    }

    init(
        baseURL: String = AIConfig.defaultBaseURL,
        model: String = AIConfig.defaultModel,
        apiKey: String = "",
        language: CommitMessageLanguage = .zh,
        useConventionalCommits: Bool = true,
        customPrompt: String = "",
        promptOverrides: [AIPromptOperation: String] = [:],
        githubToken: String = "",
        gitlabToken: String = "",
        gitlabHost: String = "https://gitlab.com"
    ) {
        let profile = AIModelProfile(
            name: AIModelProfile.inferredName(baseURL: baseURL, model: model),
            baseURL: baseURL,
            model: model,
            apiKey: apiKey
        )
        self.init(
            profiles: [profile],
            activeProfileID: profile.id,
            language: language,
            useConventionalCommits: useConventionalCommits,
            customPrompt: customPrompt,
            promptOverrides: promptOverrides,
            githubToken: githubToken,
            gitlabToken: gitlabToken,
            gitlabHost: gitlabHost
        )
    }

    func isPromptCustomized(for operation: AIPromptOperation) -> Bool {
        guard let raw = promptOverrides[operation] else { return false }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func effectivePrompt(for operation: AIPromptOperation) -> String {
        if let raw = promptOverrides[operation] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return operation.defaultPrompt(language: language, useConventionalCommits: useConventionalCommits)
    }

    var effectiveGitHubToken: String {
        let trimmed = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let env = ProcessInfo.processInfo.environment
        return (env["GH_TOKEN"] ?? env["GITHUB_TOKEN"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var effectiveGitLabToken: String {
        let trimmed = gitlabToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let env = ProcessInfo.processInfo.environment
        return (env["GITLAB_TOKEN"] ?? env["GLAB_TOKEN"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var effectiveAPIKey: String {
        activeProfile.effectiveAPIKey
    }

    var isReadyForRequest: Bool {
        activeProfile.isReadyForRequest
    }

    static func load(from defaults: UserDefaults = .standard) -> AIConfig {
        var loadedProfiles: [AIModelProfile] = []
        if let data = defaults.data(forKey: Keys.profiles),
           let decoded = try? JSONDecoder().decode([AIModelProfile].self, from: data),
           !decoded.isEmpty {
            loadedProfiles = decoded
        }

        let resolvedActiveID: UUID?
        if loadedProfiles.isEmpty {
            let baseURL = defaults.string(forKey: Keys.baseURL) ?? defaultBaseURL
            let model = defaults.string(forKey: Keys.model) ?? defaultModel
            let apiKey = defaults.string(forKey: Keys.apiKey) ?? ""
            let migrated = AIModelProfile(
                name: AIModelProfile.inferredName(baseURL: baseURL, model: model),
                baseURL: baseURL,
                model: model,
                apiKey: apiKey
            )
            loadedProfiles = [migrated]
            resolvedActiveID = migrated.id
        } else if let rawID = defaults.string(forKey: Keys.activeProfileID),
                  let parsedID = UUID(uuidString: rawID),
                  loadedProfiles.contains(where: { $0.id == parsedID }) {
            resolvedActiveID = parsedID
        } else {
            resolvedActiveID = loadedProfiles.first?.id
        }

        let languageRaw = defaults.string(forKey: Keys.language) ?? CommitMessageLanguage.zh.rawValue
        let language = CommitMessageLanguage(rawValue: languageRaw) ?? .zh
        let useConventionalCommits: Bool
        if defaults.object(forKey: Keys.useConventionalCommits) != nil {
            useConventionalCommits = defaults.bool(forKey: Keys.useConventionalCommits)
        } else {
            useConventionalCommits = true
        }
        let customPrompt = defaults.string(forKey: Keys.customPrompt) ?? ""
        var promptOverrides: [AIPromptOperation: String] = [:]
        if let rawDict = defaults.dictionary(forKey: Keys.promptOverrides) as? [String: String] {
            for (rawKey, value) in rawDict {
                if let op = AIPromptOperation(rawValue: rawKey) {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        promptOverrides[op] = trimmed
                    }
                }
            }
        }
        // Backward-compatibility migration from legacy customPrompt
        let trimmedLegacy = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if promptOverrides[.commitMessage] == nil && !trimmedLegacy.isEmpty {
            let base = AIPromptOperation.commitMessage.defaultPrompt(
                language: language,
                useConventionalCommits: useConventionalCommits
            )
            promptOverrides[.commitMessage] = "\(base)\nAdditional instructions: \(trimmedLegacy)"
        }

        let githubToken = defaults.string(forKey: Keys.githubToken) ?? ""
        let gitlabToken = defaults.string(forKey: Keys.gitlabToken) ?? ""
        let gitlabHost = defaults.string(forKey: Keys.gitlabHost) ?? "https://gitlab.com"
        return AIConfig(
            profiles: loadedProfiles,
            activeProfileID: resolvedActiveID,
            language: language,
            useConventionalCommits: useConventionalCommits,
            customPrompt: customPrompt,
            promptOverrides: promptOverrides,
            githubToken: githubToken,
            gitlabToken: gitlabToken,
            gitlabHost: gitlabHost
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        let normalizedProfiles = (profiles.isEmpty ? [AIModelProfile.presetOpenAI()] : profiles)
            .map { $0.trimmed() }
        let resolvedActive = normalizedProfiles.first(where: { $0.id == activeProfileID }) ?? normalizedProfiles[0]

        if let encoded = try? JSONEncoder().encode(normalizedProfiles) {
            defaults.set(encoded, forKey: Keys.profiles)
        }
        defaults.set(resolvedActive.id.uuidString, forKey: Keys.activeProfileID)

        // Keep legacy single-profile keys synced with active profile for backward compatibility
        defaults.set(resolvedActive.baseURL, forKey: Keys.baseURL)
        defaults.set(resolvedActive.model, forKey: Keys.model)
        defaults.set(resolvedActive.apiKey, forKey: Keys.apiKey)
        defaults.set(language.rawValue, forKey: Keys.language)
        defaults.set(useConventionalCommits, forKey: Keys.useConventionalCommits)

        var encodedOverrides: [String: String] = [:]
        for (op, value) in promptOverrides {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                encodedOverrides[op.rawValue] = trimmed
            }
        }
        defaults.set(encodedOverrides, forKey: Keys.promptOverrides)

        if encodedOverrides[AIPromptOperation.commitMessage.rawValue] != nil {
            defaults.set("", forKey: Keys.customPrompt)
        } else {
            defaults.set(customPrompt.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.customPrompt)
        }

        defaults.set(githubToken.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.githubToken)
        defaults.set(gitlabToken.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.gitlabToken)
        let host = gitlabHost.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(host.isEmpty ? "https://gitlab.com" : host, forKey: Keys.gitlabHost)
    }
}

enum CommitMessageError: LocalizedError, Sendable {
    case missingConfiguration(String)
    case emptyDiff
    case invalidURL(String)
    case httpError(statusCode: Int, message: String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case let .missingConfiguration(msg):
            return msg
        case .emptyDiff:
            return "没有可用于生成提交信息的变更内容"
        case let .invalidURL(raw):
            return "无效的 AI 接口地址: \(raw)"
        case let .httpError(statusCode, message):
            return "AI 接口错误 (\(statusCode)): \(message)"
        case let .invalidResponse(msg):
            return msg
        }
    }
}

struct CommitMessageGenerator: Sendable {
    private struct ChatCompletionRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }

        let model: String
        let messages: [Message]
        let temperature: Double
    }

    private struct ChatCompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }

            let message: Message?
        }

        let choices: [Choice]?
    }

    private struct APIErrorEnvelope: Decodable {
        struct APIErrorDetail: Decodable {
            let message: String?
        }

        let error: APIErrorDetail?
    }

    static func buildChatCompletionsURL(from baseURL: String) throws -> URL {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else {
            throw CommitMessageError.invalidURL(baseURL)
        }
        let endpointString = trimmed.hasSuffix("/chat/completions")
            ? trimmed
            : "\(trimmed)/chat/completions"
        guard let url = URL(string: endpointString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            throw CommitMessageError.invalidURL(baseURL)
        }
        return url
    }

    static func isLocalEndpoint(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local")
    }

    static func buildPrompt(
        diffContext: String,
        language: CommitMessageLanguage,
        useConventionalCommits: Bool,
        customPrompt: String,
        amendMessage: String?,
        systemPromptOverride: String? = nil
    ) -> (system: String, user: String) {
        var systemPrompt: String
        if let override = systemPromptOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            systemPrompt = override
        } else {
            var base = AIPromptOperation.commitMessage.defaultPrompt(
                language: language,
                useConventionalCommits: useConventionalCommits
            )
            let trimmedCustom = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedCustom.isEmpty {
                base += "\nAdditional instructions: \(trimmedCustom)"
            }
            systemPrompt = base
        }

        if let builtInFormat = AIPromptOperation.commitMessage.builtInFormatPrompt {
            systemPrompt += "\n\(builtInFormat)"
        }

        var userParts: [String] = []
        if let amendMessage, !amendMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            userParts.append("Previous commit message being amended:\n\(amendMessage.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        userParts.append("Git changes:\n\(diffContext)")

        return (systemPrompt, userParts.joined(separator: "\n\n"))
    }

    static func buildErrorAnalysisPrompt(
        title: String,
        detail: String,
        language: CommitMessageLanguage,
        systemPromptOverride: String? = nil
    ) -> (system: String, user: String) {
        let systemPrompt: String
        if let override = systemPromptOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            systemPrompt = override
        } else {
            systemPrompt = AIPromptOperation.errorAnalysis.defaultPrompt(
                language: language,
                useConventionalCommits: false
            )
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxDetailLength = 8000
        let boundedDetail: String
        if trimmedDetail.count > maxDetailLength {
            boundedDetail = String(trimmedDetail.prefix(maxDetailLength)) + "\n... (truncated)"
        } else {
            boundedDetail = trimmedDetail
        }

        var userParts: [String] = []
        if !trimmedTitle.isEmpty {
            userParts.append("Error title: \(trimmedTitle)")
        }
        if !boundedDetail.isEmpty {
            userParts.append("Error details:\n\(boundedDetail)")
        }

        return (systemPrompt, userParts.joined(separator: "\n\n"))
    }

    static func sanitizeGeneratedMessage(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            var lines = text.components(separatedBy: .newlines)
            if lines.first?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true {
                lines.removeFirst()
            }
            if lines.last?.trimmingCharacters(in: .whitespaces) == "```" {
                lines.removeLast()
            }
            text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if (text.hasPrefix("\"") && text.hasSuffix("\"") && text.count >= 2) ||
           (text.hasPrefix("'") && text.hasSuffix("'") && text.count >= 2) {
            text.removeFirst()
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    static func parseChatCompletionResponse(_ data: Data, sanitize: Bool = true) throws -> String {
        let decoded: ChatCompletionResponse
        do {
            decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        } catch {
            throw CommitMessageError.invalidResponse("无法解析 AI 响应: \(error.localizedDescription)")
        }
        guard let rawContent = decoded.choices?.first?.message?.content else {
            throw CommitMessageError.invalidResponse("AI 响应中缺少生成内容")
        }
        if sanitize {
            let cleaned = sanitizeGeneratedMessage(rawContent)
            guard !cleaned.isEmpty else {
                throw CommitMessageError.invalidResponse("AI 返回了空的提交信息")
            }
            return cleaned
        }
        let trimmed = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CommitMessageError.invalidResponse("AI 返回了空内容")
        }
        return trimmed
    }

    func generate(
        diffContext: String,
        config: AIConfig,
        amendMessage: String? = nil,
        session: URLSession = .shared
    ) async throws -> String {
        let trimmedDiff = diffContext.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDiff.isEmpty else {
            throw CommitMessageError.emptyDiff
        }

        let prompt = Self.buildPrompt(
            diffContext: trimmedDiff,
            language: config.language,
            useConventionalCommits: config.useConventionalCommits,
            customPrompt: config.customPrompt,
            amendMessage: amendMessage,
            systemPromptOverride: config.promptOverrides[.commitMessage]
        )

        return try await requestChatCompletion(
            systemPrompt: prompt.system,
            userPrompt: prompt.user,
            config: config,
            sanitize: true,
            session: session
        )
    }

    func analyzeError(
        title: String,
        detail: String,
        config: AIConfig,
        session: URLSession = .shared
    ) async throws -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty || !trimmedDetail.isEmpty else {
            throw CommitMessageError.invalidResponse("没有可用于分析的错误详情")
        }

        let prompt = Self.buildErrorAnalysisPrompt(
            title: trimmedTitle,
            detail: trimmedDetail,
            language: config.language,
            systemPromptOverride: config.promptOverrides[.errorAnalysis]
        )

        return try await requestChatCompletion(
            systemPrompt: prompt.system,
            userPrompt: prompt.user,
            config: config,
            sanitize: false,
            session: session
        )
    }

    private func requestChatCompletion(
        systemPrompt: String,
        userPrompt: String,
        config: AIConfig,
        sanitize: Bool,
        session: URLSession
    ) async throws -> String {
        let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw CommitMessageError.missingConfiguration("请先配置 AI 模型名称")
        }

        let url = try Self.buildChatCompletionsURL(from: config.baseURL)
        let apiKey = config.effectiveAPIKey
        if apiKey.isEmpty && !Self.isLocalEndpoint(url) {
            throw CommitMessageError.missingConfiguration("请先配置 API Key")
        }

        let payload = ChatCompletionRequest(
            model: trimmedModel,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: userPrompt)
            ],
            temperature: 0.2
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw CommitMessageError.invalidResponse("无效的 HTTP 响应")
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            let errorMessage: String
            if let apiError = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data),
               let msg = apiError.error?.message,
               !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errorMessage = msg
            } else {
                let raw = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                errorMessage = raw.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode) : String(raw.prefix(240))
            }
            throw CommitMessageError.httpError(statusCode: httpResponse.statusCode, message: errorMessage)
        }

        return try Self.parseChatCompletionResponse(data, sanitize: sanitize)
    }
}
