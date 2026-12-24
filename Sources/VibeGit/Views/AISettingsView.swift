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
    @State private var githubToken: String = ""
    @State private var showGitHubToken: Bool = false
    @State private var gitlabToken: String = ""
    @State private var showGitLabToken: Bool = false
    @State private var gitlabHost: String = "https://gitlab.com"

    @State private var selectedEditorID: String = ExternalEditor.systemDefault.id
    @State private var doubleClickExternal: Bool = false
    @State private var editorFontSize: Double = Double(XcodeTheme.defaultCodeFontSize)
    @State private var showPerfMetrics: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("VibeGit 设置", systemImage: "gearshape")
                    .font(.headline)
                Spacer()
            }

            Form {
                Section("外观与编辑器字体") {
                    HStack {
                        Stepper(
                            value: $editorFontSize,
                            in: Double(XcodeTheme.minCodeFontSize)...Double(XcodeTheme.maxCodeFontSize),
                            step: Double(XcodeTheme.codeFontStep)
                        ) {
                            HStack(spacing: 6) {
                                Text("代码字号 (SF Mono)")
                                Text(String(format: "%.1f pt", editorFontSize))
                                    .font(XcodeTheme.monoBadgeBold)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button("重置默认") {
                            editorFontSize = Double(XcodeTheme.defaultCodeFontSize)
                        }
                        .controlSize(.small)
                    }
                    Text("快捷键：⌘+ 放大、⌘- 缩小、⌘0 重置（支持自动跟随系统暗/亮色 Xcode 主题）")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)

                    Toggle("顶栏显示性能探针（内存 / Status / Log）", isOn: $showPerfMetrics)
                }

                Section("外部编辑器") {
                    Picker("默认外部编辑器", selection: $selectedEditorID) {
                        ForEach(appState.installedEditors) { editor in
                            Text(editor.name).tag(editor.id)
                        }
                    }

                    Toggle("双击工作区文件直接用外部编辑器打开（关闭则切至内置源码编辑）", isOn: $doubleClickExternal)
                }

                Section {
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
                } header: {
                    HStack {
                        Text("AI 功能 API 配置")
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
                }

                Section("远端一键建仓（CLI 优先 + Token 备用）") {
                    HStack(spacing: 12) {
                        let ghReady = appState.hostingCapabilities[.github]?.isAuthenticated == true
                        let glabReady = appState.hostingCapabilities[.gitlab]?.isAuthenticated == true
                        Label(
                            ghReady ? "gh CLI 已登录" : "gh CLI 未登录/未安装",
                            systemImage: ghReady ? "checkmark.circle.fill" : "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(ghReady ? .green : .secondary)

                        Label(
                            glabReady ? "glab CLI 已登录" : "glab CLI 未登录/未安装",
                            systemImage: glabReady ? "checkmark.circle.fill" : "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(glabReady ? .green : .secondary)
                    }

                    HStack {
                        if showGitHubToken {
                            TextField("GitHub Token (可选)", text: $githubToken, prompt: Text("ghp_...（未装 gh CLI 时用于 API 建仓）"))
                                .textFieldStyle(.roundedBorder)
                        } else {
                            SecureField("GitHub Token (可选)", text: $githubToken, prompt: Text("ghp_...（未装 gh CLI 时用于 API 建仓）"))
                                .textFieldStyle(.roundedBorder)
                        }
                        Button {
                            showGitHubToken.toggle()
                        } label: {
                            Image(systemName: showGitHubToken ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                    }

                    HStack {
                        if showGitLabToken {
                            TextField("GitLab Token (可选)", text: $gitlabToken, prompt: Text("glpat-...（未装 glab CLI 时用于 API 建仓）"))
                                .textFieldStyle(.roundedBorder)
                        } else {
                            SecureField("GitLab Token (可选)", text: $gitlabToken, prompt: Text("glpat-...（未装 glab CLI 时用于 API 建仓）"))
                                .textFieldStyle(.roundedBorder)
                        }
                        Button {
                            showGitLabToken.toggle()
                        } label: {
                            Image(systemName: showGitLabToken ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                    }

                    TextField("GitLab Host", text: $gitlabHost, prompt: Text("https://gitlab.com"))
                        .textFieldStyle(.roundedBorder)
                }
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
                        customPrompt: customPrompt,
                        githubToken: githubToken,
                        gitlabToken: gitlabToken,
                        gitlabHost: gitlabHost
                    )
                    appState.saveAIConfig(updated)
                    appState.saveExternalEditorSettings(
                        editorID: selectedEditorID,
                        doubleClickExternal: doubleClickExternal
                    )
                    appState.setEditorFontSize(CGFloat(editorFontSize))
                    appState.setShowPerfMetrics(showPerfMetrics)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 520)
        .onAppear {
            let current = appState.aiConfig
            baseURL = current.baseURL
            model = current.model
            apiKey = current.apiKey
            language = current.language
            useConventionalCommits = current.useConventionalCommits
            customPrompt = current.customPrompt
            githubToken = current.githubToken
            gitlabToken = current.gitlabToken
            gitlabHost = current.gitlabHost

            selectedEditorID = appState.defaultExternalEditorID
            doubleClickExternal = appState.doubleClickOpensExternal
            editorFontSize = Double(appState.editorFontSize)
            showPerfMetrics = appState.showPerfMetrics
        }
    }
}
