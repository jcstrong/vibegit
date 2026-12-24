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

struct AIConfig: Equatable, Sendable {
    static let defaultBaseURL = "https://api.openai.com/v1"
    static let defaultModel = "gpt-4o-mini"

    private enum Keys {
        static let baseURL = "vibegit.ai.baseURL"
        static let model = "vibegit.ai.model"
        static let apiKey = "vibegit.ai.apiKey"
        static let language = "vibegit.ai.language"
        static let useConventionalCommits = "vibegit.ai.useConventionalCommits"
        static let customPrompt = "vibegit.ai.customPrompt"
        static let githubToken = "vibegit.ai.githubToken"
        static let gitlabToken = "vibegit.ai.gitlabToken"
        static let gitlabHost = "vibegit.ai.gitlabHost"
    }

    var baseURL: String
    var model: String
    var apiKey: String
    var language: CommitMessageLanguage
    var useConventionalCommits: Bool
    var customPrompt: String
    var githubToken: String
    var gitlabToken: String
    var gitlabHost: String

    init(
        baseURL: String = AIConfig.defaultBaseURL,
        model: String = AIConfig.defaultModel,
        apiKey: String = "",
        language: CommitMessageLanguage = .zh,
        useConventionalCommits: Bool = true,
        customPrompt: String = "",
        githubToken: String = "",
        gitlabToken: String = "",
        gitlabHost: String = "https://gitlab.com"
    ) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.language = language
        self.useConventionalCommits = useConventionalCommits
        self.customPrompt = customPrompt
        self.githubToken = githubToken
        self.gitlabToken = gitlabToken
        self.gitlabHost = gitlabHost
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

    static func load(from defaults: UserDefaults = .standard) -> AIConfig {
        let baseURL = defaults.string(forKey: Keys.baseURL) ?? defaultBaseURL
        let model = defaults.string(forKey: Keys.model) ?? defaultModel
        let apiKey = defaults.string(forKey: Keys.apiKey) ?? ""
        let languageRaw = defaults.string(forKey: Keys.language) ?? CommitMessageLanguage.zh.rawValue
        let language = CommitMessageLanguage(rawValue: languageRaw) ?? .zh
        let useConventionalCommits: Bool
        if defaults.object(forKey: Keys.useConventionalCommits) != nil {
            useConventionalCommits = defaults.bool(forKey: Keys.useConventionalCommits)
        } else {
            useConventionalCommits = true
        }
        let customPrompt = defaults.string(forKey: Keys.customPrompt) ?? ""
        let githubToken = defaults.string(forKey: Keys.githubToken) ?? ""
        let gitlabToken = defaults.string(forKey: Keys.gitlabToken) ?? ""
        let gitlabHost = defaults.string(forKey: Keys.gitlabHost) ?? "https://gitlab.com"
        return AIConfig(
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            language: language,
            useConventionalCommits: useConventionalCommits,
            customPrompt: customPrompt,
            githubToken: githubToken,
            gitlabToken: gitlabToken,
            gitlabHost: gitlabHost
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(baseURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.baseURL)
        defaults.set(model.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.model)
        defaults.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.apiKey)
        defaults.set(language.rawValue, forKey: Keys.language)
        defaults.set(useConventionalCommits, forKey: Keys.useConventionalCommits)
        defaults.set(customPrompt.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.customPrompt)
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
        amendMessage: String?
    ) -> (system: String, user: String) {
        var systemParts: [String] = [
            "You are an expert software engineer writing concise, accurate Git commit messages.",
            "Output ONLY the commit message text. Do not include markdown code fences, backticks, quotes, or any explanation.",
            "Keep the subject line clear and within 72 characters. Add brief bullet points in the body only when there are multiple distinct changes."
        ]

        switch language {
        case .zh:
            systemParts.append("Write the commit message in Simplified Chinese (keep technical identifiers/types in English if appropriate).")
        case .en:
            systemParts.append("Write the commit message in English.")
        }

        if useConventionalCommits {
            systemParts.append("Use Conventional Commits format for the subject line: <type>(<optional-scope>): <description>, where type is one of feat, fix, refactor, docs, chore, test, style, perf.")
        }

        let trimmedCustom = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            systemParts.append("Additional instructions: \(trimmedCustom)")
        }

        var userParts: [String] = []
        if let amendMessage, !amendMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            userParts.append("Previous commit message being amended:\n\(amendMessage.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        userParts.append("Git changes:\n\(diffContext)")

        return (systemParts.joined(separator: "\n"), userParts.joined(separator: "\n\n"))
    }

    static func buildErrorAnalysisPrompt(
        title: String,
        detail: String,
        language: CommitMessageLanguage
    ) -> (system: String, user: String) {
        var systemParts: [String] = [
            "You are an expert software engineer and Git specialist diagnosing a Git operation failure.",
            "Concisely explain the likely root cause of the error and provide concrete, actionable resolution steps or Git commands."
        ]

        switch language {
        case .zh:
            systemParts.append("Respond in Simplified Chinese (keep Git commands, file paths, and technical identifiers in English).")
        case .en:
            systemParts.append("Respond in English.")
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

        return (systemParts.joined(separator: "\n"), userParts.joined(separator: "\n\n"))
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
            amendMessage: amendMessage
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
            language: config.language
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
