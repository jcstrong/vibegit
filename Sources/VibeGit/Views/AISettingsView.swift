import SwiftUI

struct AISettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: AppSettingsTab = .general

    // AI Model & Prompt states
    @State private var baseURL: String = AIConfig.defaultBaseURL
    @State private var model: String = AIConfig.defaultModel
    @State private var apiKey: String = ""
    @State private var showAPIKey: Bool = false
    @State private var language: CommitMessageLanguage = .zh
    @State private var useConventionalCommits: Bool = true
    @State private var promptOverrides: [AIPromptOperation: String] = [:]
    @State private var selectedPromptOperation: AIPromptOperation = .commitMessage

    // Remote Hosting states
    @State private var githubToken: String = ""
    @State private var showGitHubToken: Bool = false
    @State private var gitlabToken: String = ""
    @State private var showGitLabToken: Bool = false
    @State private var gitlabHost: String = "https://gitlab.com"
    @State private var isRefreshingCLI: Bool = false

    // General & Editor states
    @State private var selectedEditorID: String = ExternalEditor.systemDefault.id
    @State private var doubleClickExternal: Bool = false
    @State private var editorFontSize: Double = Double(XcodeTheme.defaultCodeFontSize)
    @State private var showPerfMetrics: Bool = true

    private var customizedPromptCount: Int {
        AIPromptOperation.allCases.filter { isCustomized($0) }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebarView
                Divider()
                detailAreaView
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(width: 760, height: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            loadInitialState()
        }
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
                Text("VibeGit 设置")
                    .font(.headline)
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 8)

            ForEach(AppSettingsTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 12.5))
                            .frame(width: 16)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                        Text(tab.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .primary : .secondary)

                        Spacer()

                        if tab == .prompts && customizedPromptCount > 0 {
                            Text("\(customizedPromptCount)")
                                .font(XcodeTheme.monoBadgeBold)
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.16))
                                .clipShape(Capsule())
                        } else if tab == .keymap && appState.shortcutManager.customizedCount > 0 {
                            Text("\(appState.shortcutManager.customizedCount)")
                                .font(XcodeTheme.monoBadgeBold)
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.16))
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
            }

            Spacer()
        }
        .frame(width: 172)
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
    }

    // MARK: - Detail Content

    @ViewBuilder
    private var detailAreaView: some View {
        switch selectedTab {
        case .general:
            generalTabView
        case .keymap:
            KeymapSettingsView()
                .environment(appState)
        case .aiModel:
            aiModelTabView
        case .prompts:
            promptsTabView
        case .remoteHosting:
            remoteHostingTabView
        }
    }

    private var generalTabView: some View {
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

                Text(
                    "快捷键：\(appState.shortcutManager.displayString(for: .increaseFontSize)) 放大、" +
                    "\(appState.shortcutManager.displayString(for: .decreaseFontSize)) 缩小、" +
                    "\(appState.shortcutManager.displayString(for: .resetFontSize)) 重置（支持自动跟随系统暗/亮色 Xcode 主题）"
                )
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
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var aiModelTabView: some View {
        Form {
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
            } header: {
                HStack {
                    Text("模型与接口配置")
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

            Section("生成偏好") {
                Picker("默认输出语言", selection: $language) {
                    ForEach(CommitMessageLanguage.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("提交信息遵循 Conventional Commits 规范 (feat/fix/...)", isOn: $useConventionalCommits)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var promptsTabView: some View {
        let op = selectedPromptOperation
        let customized = isCustomized(op)
        let currentText = promptTextBinding(for: op)

        return VStack(alignment: .leading, spacing: 12) {
            // Top horizontal operation selector pills
            HStack(spacing: 8) {
                ForEach(AIPromptOperation.allCases) { item in
                    let isSelected = selectedPromptOperation == item
                    let itemCustomized = isCustomized(item)
                    Button {
                        selectedPromptOperation = item
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: item.systemImage)
                                .font(.system(size: 11))
                            Text(item.title)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            if itemCustomized {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isSelected ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.2), lineWidth: 1)
                        )
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            Divider()

            // Operation header with status badge, char count, and restore button
            HStack(spacing: 8) {
                Label(op.title, systemImage: op.systemImage)
                    .font(.system(size: 13.5, weight: .semibold))

                Text(customized ? "已自定义" : "默认")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(customized ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((customized ? Color.accentColor : Color.secondary).opacity(0.14))
                    .clipShape(Capsule())

                Spacer()

                Text("\(currentText.wrappedValue.count) 字符")
                    .font(XcodeTheme.monoBadge)
                    .foregroundStyle(.secondary)

                Button("恢复默认") {
                    promptOverrides.removeValue(forKey: op)
                }
                .controlSize(.small)
                .disabled(!customized)
            }

            Text(op.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let note = op.runtimeNote {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            // Full-height editable prompt editor
            TextEditor(text: currentText)
                .font(.system(size: 12, design: .monospaced))
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(XcodeTheme.editorBackgroundColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
                )
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var remoteHostingTabView: some View {
        Form {
            Section {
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

                    Spacer()

                    Button {
                        isRefreshingCLI = true
                        Task {
                            await appState.refreshHostingCapabilities()
                            isRefreshingCLI = false
                        }
                    } label: {
                        if isRefreshingCLI {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Text("重新检测")
                        }
                    }
                    .controlSize(.small)
                    .disabled(isRefreshingCLI)
                }
            } header: {
                Text("本机 CLI 认证状态")
            }

            Section("Personal Access Token (CLI 不可用时的 API 备用通道)") {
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if customizedPromptCount > 0 {
                Text("已自定义 \(customizedPromptCount) 项提示词")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("保存") {
                saveAndDismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    // MARK: - Helpers

    private func defaultPrompt(for op: AIPromptOperation) -> String {
        op.defaultPrompt(language: language, useConventionalCommits: useConventionalCommits)
    }

    private func isCustomized(_ op: AIPromptOperation) -> Bool {
        guard let raw = promptOverrides[op] else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != defaultPrompt(for: op)
    }

    private func promptTextBinding(for op: AIPromptOperation) -> Binding<String> {
        Binding(
            get: {
                if let custom = promptOverrides[op],
                   !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return custom
                }
                return defaultPrompt(for: op)
            },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed == defaultPrompt(for: op) {
                    promptOverrides.removeValue(forKey: op)
                } else {
                    promptOverrides[op] = newValue
                }
            }
        )
    }

    private func loadInitialState() {
        selectedTab = appState.settingsInitialTab
        let current = appState.aiConfig
        baseURL = current.baseURL
        model = current.model
        apiKey = current.apiKey
        language = current.language
        useConventionalCommits = current.useConventionalCommits
        promptOverrides = current.promptOverrides
        githubToken = current.githubToken
        gitlabToken = current.gitlabToken
        gitlabHost = current.gitlabHost

        selectedEditorID = appState.defaultExternalEditorID
        doubleClickExternal = appState.doubleClickOpensExternal
        editorFontSize = Double(appState.editorFontSize)
        showPerfMetrics = appState.showPerfMetrics
    }

    private func saveAndDismiss() {
        let updated = AIConfig(
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            language: language,
            useConventionalCommits: useConventionalCommits,
            customPrompt: "",
            promptOverrides: promptOverrides,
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
}
