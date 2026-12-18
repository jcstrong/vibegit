import SwiftUI

struct AISettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL: String = AIConfig.defaultBaseURL
    @State private var model: String = AIConfig.defaultModel
    @State private var apiKey: String = ""
    @State private var showAPIKey: Bool = false
    @State private var language: CommitMessageLanguage = .zh
    @State private var useConventionalCommits: Bool = true
    @State private var customPrompt: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("AI 提交信息设置", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                HStack(spacing: 6) {
                    Button("OpenAI") {
                        baseURL = "https://api.openai.com/v1"
                        model = "gpt-4o-mini"
                    }
                    .controlSize(.small)
                    Button("DeepSeek") {
                        baseURL = "https://api.deepseek.com/v1"
                        model = "deepseek-chat"
                    }
                    .controlSize(.small)
                    Button("Ollama") {
                        baseURL = "http://localhost:11434/v1"
                        model = "qwen2.5-coder:7b"
                    }
                    .controlSize(.small)
                }
            }

            Form {
                TextField("Base URL", text: $baseURL, prompt: Text("https://api.openai.com/v1"))
                    .textFieldStyle(.roundedBorder)

                TextField("Model", text: $model, prompt: Text("gpt-4o-mini"))
                    .textFieldStyle(.roundedBorder)

                HStack {
                    if showAPIKey {
                        TextField("API Key", text: $apiKey, prompt: Text("sk-..."))
                            .textFieldStyle(.roundedBorder)
                    } else {
                        SecureField("API Key", text: $apiKey, prompt: Text("sk-..."))
                            .textFieldStyle(.roundedBorder)
                    }
                    Button {
                        showAPIKey.toggle()
                    } label: {
                        Image(systemName: showAPIKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(showAPIKey ? "隐藏 API Key" : "显示 API Key")
                }

                Text("本地 Ollama 接口可留空 API Key；未填写时也会自动回退读取环境变量 OPENAI_API_KEY。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Picker("生成语言", selection: $language) {
                    ForEach(CommitMessageLanguage.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("遵循 Conventional Commits 规范 (feat/fix/...)", isOn: $useConventionalCommits)

                TextField("附加提示词（可选）", text: $customPrompt, prompt: Text("例如：控制在 50 字以内"))
                    .textFieldStyle(.roundedBorder)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("保存") {
                    let updated = AIConfig(
                        baseURL: baseURL,
                        model: model,
                        apiKey: apiKey,
                        language: language,
                        useConventionalCommits: useConventionalCommits,
                        customPrompt: customPrompt
                    )
                    appState.saveAIConfig(updated)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 480)
        .onAppear {
            let current = appState.aiConfig
            baseURL = current.baseURL
            model = current.model
            apiKey = current.apiKey
            language = current.language
            useConventionalCommits = current.useConventionalCommits
            customPrompt = current.customPrompt
        }
    }
}
