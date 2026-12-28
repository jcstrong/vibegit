import SwiftUI

struct AppSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: AppSettingsTab = .general

    // Agent integration states
    @State private var preset: AgentPreset = .none
    @State private var customHeadlessCommand: String = ""
    @State private var customInteractiveCommand: String = ""
    @State private var language: CommitMessageLanguage = .zh
    @State private var useConventionalCommits: Bool = true
    @State private var promptOverrides: [AgentTaskKind: String] = [:]
    @State private var selectedPromptKind: AgentTaskKind = .commitMessage

    // General & Editor states
    @State private var selectedEditorID: String = ExternalEditor.systemDefault.id
    @State private var doubleClickExternal: Bool = false
    @State private var editorFontSize: Double = Double(XcodeTheme.defaultCodeFontSize)
    @State private var showPerfMetrics: Bool = true

    private var customizedPromptCount: Int {
        AgentTaskKind.allCases.filter { isCustomized($0) }.count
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
        .frame(width: 740, height: 520)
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
        case .agent:
            agentTabView
        case .prompts:
            promptsTabView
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

    private var agentTabView: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.shield")
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 1)
                    Text("VibeGit 不保存任何 API Key 或 Token。智能功能通过调用本机已登录的 Agent CLI 完成；未配置时点击按钮会自动复制 Prompt。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            Section("本机 Agent CLI 检测") {
                ForEach([AgentPreset.claudeCode, .codex, .gemini], id: \.self) { item in
                    let availability = appState.agentAvailability[item]
                    let installed = availability?.isInstalled == true
                    HStack(spacing: 8) {
                        Circle()
                            .fill(installed ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                        Text(item.title)
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        if let path = availability?.executablePath {
                            Text(path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("未检测到")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button {
                        Task {
                            await appState.refreshAgentAvailability(autoSelectIfUnset: false)
                        }
                    } label: {
                        if appState.isDetectingAgents {
                            HStack(spacing: 5) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("检测中...")
                            }
                        } else {
                            Label("重新检测", systemImage: "arrow.clockwise")
                        }
                    }
                    .controlSize(.small)
                    .disabled(appState.isDetectingAgents)
                }
            }

            Section("默认 Agent") {
                Picker("调用方式", selection: $preset) {
                    ForEach(AgentPreset.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }

                if let headless = preset.headlessPreview, let interactive = preset.interactivePreview {
                    LabeledContent("无头模式") {
                        Text(headless)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("交互模式") {
                        Text(interactive)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                } else if preset == .custom {
                    TextField("无头模式命令（如 claude -p --output-format text）", text: $customHeadlessCommand)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    Text("默认通过 stdin 传入 Prompt；也可使用 {prompt_file} 占位符。")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)

                    TextField("交互模式命令（如 claude {prompt_quoted}）", text: $customInteractiveCommand)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    Text("支持 {prompt_quoted} 或 {prompt_file} 占位符；留空占位符时默认追加为最后一个参数。")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                }
            }

            Section("提交信息偏好") {
                Picker("语言", selection: $language) {
                    ForEach(CommitMessageLanguage.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                Toggle("使用 Conventional Commits 格式", isOn: $useConventionalCommits)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var promptsTabView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("任务类型", selection: $selectedPromptKind) {
                ForEach(AgentTaskKind.allCases) { kind in
                    Label(kind.title, systemImage: kind.systemImage).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(selectedPromptKind.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isCustomized(selectedPromptKind) {
                        Button("恢复默认") {
                            promptOverrides.removeValue(forKey: selectedPromptKind)
                        }
                        .controlSize(.small)
                    }
                }

                TextEditor(text: promptTextBinding(for: selectedPromptKind))
                    .font(.system(size: 12, design: .monospaced))
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if selectedPromptKind == .commitMessage {
                    Text("注：运行时会自动附带“仅输出纯提交信息文本”的输出格式约束。")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                } else if selectedPromptKind == .conflictResolution {
                    Text("注：运行时会自动附带冲突文件列表与“不要自动 commit / continue”的安全规则。")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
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
    }

    // MARK: - Helpers

    private func defaultPrompt(for kind: AgentTaskKind) -> String {
        kind.defaultPrompt(language: language, useConventionalCommits: useConventionalCommits)
    }

    private func isCustomized(_ kind: AgentTaskKind) -> Bool {
        guard let raw = promptOverrides[kind] else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != defaultPrompt(for: kind)
    }

    private func promptTextBinding(for kind: AgentTaskKind) -> Binding<String> {
        Binding(
            get: {
                if let custom = promptOverrides[kind],
                   !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return custom
                }
                return defaultPrompt(for: kind)
            },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed == defaultPrompt(for: kind) {
                    promptOverrides.removeValue(forKey: kind)
                } else {
                    promptOverrides[kind] = newValue
                }
            }
        )
    }

    private func loadInitialState() {
        selectedTab = appState.settingsInitialTab
        let current = appState.agentConfig
        preset = current.preset
        customHeadlessCommand = current.customHeadlessCommand
        customInteractiveCommand = current.customInteractiveCommand
        language = current.language
        useConventionalCommits = current.useConventionalCommits
        promptOverrides = current.promptOverrides

        selectedEditorID = appState.defaultExternalEditorID
        doubleClickExternal = appState.doubleClickOpensExternal
        editorFontSize = Double(appState.editorFontSize)
        showPerfMetrics = appState.showPerfMetrics
    }

    private func saveAndDismiss() {
        let updated = AgentConfig(
            preset: preset,
            customHeadlessCommand: customHeadlessCommand,
            customInteractiveCommand: customInteractiveCommand,
            language: language,
            useConventionalCommits: useConventionalCommits,
            promptOverrides: promptOverrides
        )
        appState.saveAgentConfig(updated)
        appState.saveExternalEditorSettings(
            editorID: selectedEditorID,
            doubleClickExternal: doubleClickExternal
        )
        appState.setEditorFontSize(CGFloat(editorFontSize))
        appState.setShowPerfMetrics(showPerfMetrics)
        dismiss()
    }
}
