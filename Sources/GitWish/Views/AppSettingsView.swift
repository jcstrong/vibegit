import SwiftUI
import AppKit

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
    @State private var taskConfigs: [AgentTaskKind: AgentTaskModelConfig] = [:]
    @State private var hasLoadedInitialState: Bool = false

    // General & Editor states
    @State private var selectedEditorID: String = ExternalEditor.systemDefault.id
    @State private var doubleClickExternal: Bool = false
    @State private var editorFontSize: Double = Double(XcodeTheme.defaultCodeFontSize)
    @State private var showPerfMetrics: Bool = true
    @State private var markdownAllowRemoteImages: Bool = true

    // Agent Sessions states
    @State private var sessionSettings: AgentSessionSettings = AgentSessionSettings()
    @State private var editingCustomSourceID: UUID? = nil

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
        .onChange(of: preset) { oldValue, newValue in
            guard hasLoadedInitialState, oldValue != newValue else { return }
            for kind in AgentTaskKind.allCases {
                var cfg = taskConfig(for: kind)
                cfg.model = ""
                taskConfigs[kind] = cfg
            }
            if newValue.supportsLiveModelDiscovery {
                Task {
                    await appState.refreshAgentModels(for: newValue, force: false)
                }
            }
        }
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
                Text("GitWish 设置")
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

            Section("Markdown 预览与编辑") {
                Toggle("允许加载远程 HTTPS 图片（GitHub 徽章与外链插图）", isOn: $markdownAllowRemoteImages)
                Text("关闭后仅加载仓库内相对路径图片，可防止 README 外链追踪像素。")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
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
                    Text("GitWish 不保存任何 API Key 或 Token。智能功能通过调用本机已登录的 Agent CLI 完成；未配置时点击按钮会自动复制 Prompt。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            Section("本机 Agent CLI 检测") {
                ForEach(AgentPreset.detectableCases, id: \.self) { item in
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

            Section {
                let isLoadingModels = appState.loadingAgentModelsPresets.contains(preset)
                let baseOptions = appState.agentModelsByPreset[preset] ?? preset.staticSuggestedModels

                ForEach(AgentTaskKind.allCases) { kind in
                    let currentModel = taskConfig(for: kind).model.trimmingCharacters(in: .whitespacesAndNewlines)
                    let modelOptions: [AgentModelOption] = {
                        if !currentModel.isEmpty && !baseOptions.contains(where: { $0.id == currentModel }) {
                            return baseOptions + [AgentModelOption(id: currentModel, displayName: currentModel)]
                        }
                        return baseOptions
                    }()

                    HStack(spacing: 8) {
                        Text(kind.settingsTitle)
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 96, alignment: .leading)

                        if preset != .none && preset != .custom {
                            Picker("", selection: modelBinding(for: kind)) {
                                Text(
                                    preset.defaultUtilityModel.isEmpty
                                        ? "跟随 CLI 默认"
                                        : "默认 (\(preset.defaultUtilityModel))"
                                )
                                .tag("")

                                ForEach(modelOptions) { option in
                                    Text(option.pickerLabel).tag(option.id)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                        } else {
                            Text("跟随 CLI 默认")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Picker("", selection: effortBinding(for: kind)) {
                            ForEach(AgentThinkingEffort.allCases) { item in
                                Text(item.displayName).tag(item)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 146)
                    }
                }

                if preset.supportsLiveModelDiscovery {
                    HStack(spacing: 6) {
                        if isLoadingModels {
                            ProgressView()
                                .controlSize(.mini)
                            Text("正在实时获取可用模型列表...")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                        } else if let errorText = appState.agentModelLoadErrors[preset], !errorText.isEmpty {
                            Text(errorText)
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.orange)
                        } else if let loaded = appState.agentModelsByPreset[preset], !loaded.isEmpty {
                            Text("已实时获取 \(loaded.count) 个模型")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("可实时刷新可用模型列表")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            Task {
                                await appState.refreshAgentModels(for: preset, force: true)
                            }
                        } label: {
                            Label("刷新模型", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .disabled(isLoadingModels)
                        .help("实时刷新模型列表")
                    }
                }

                Text("为三类轻量 Git 任务分别配置模型与思考等级。生成提交信息默认使用低思考等级以显著提速。")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
            } header: {
                Text("轻量 Git 任务模型与思考等级")
            }

            Section("提交信息偏好") {
                Picker("语言", selection: $language) {
                    ForEach(CommitMessageLanguage.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                Toggle("使用 Conventional Commits 格式", isOn: $useConventionalCommits)
            }

            Section("命令行工具 (gitwish CLI)") {
                let status = appState.cliInstallStatus
                HStack(spacing: 8) {
                    Circle()
                        .fill(status?.isInstalled == true ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                    Text(status?.isInstalled == true ? "已安装" : "未安装")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Text((status?.installURL ?? CLIInstaller.defaultInstallURL).path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if let status, status.isInstalled, !status.isInstallDirInShellPATH {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("~/.local/bin 尚未加入登录 shell 的 PATH，请将以下配置添加到 ~/.zshrc：")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Text(status.pathExportLine)
                                .font(.system(size: 11.5, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(nsColor: .textBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            Button("复制") {
                                appState.copyCLIPathExportLine()
                            }
                            .controlSize(.small)
                        }
                    }
                }

                if let msg = appState.cliInstallMessage {
                    Text(msg)
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await appState.installCLITool() }
                    } label: {
                        if appState.isInstallingCLI {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("安装中...")
                            }
                        } else {
                            Label(
                                status?.isInstalled == true ? "重新安装到 ~/.local/bin" : "安装命令行工具",
                                systemImage: "terminal"
                            )
                        }
                    }
                    .controlSize(.small)
                    .disabled(appState.isInstallingCLI || status?.bundledBinaryURL == nil)

                    Button {
                        appState.copyAgentGuideToPasteboard()
                    } label: {
                        Label("复制 Agent 使用指南", systemImage: "doc.on.doc")
                    }
                    .controlSize(.small)
                }
            }

            Section("Agent 会话") {
                Text("以下配置仅用于终端浮层「Agent 会话」侧栏的只读历史扫描；路径与可执行文件留空时自动探测。")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)

                ForEach(AgentSessionSource.builtInCases) { source in
                    builtInSessionSourceRow(for: source)
                }
            }

            Section("自定义会话来源") {
                if sessionSettings.customSources.isEmpty {
                    Text("暂无自定义来源。可接入任意能输出 JSON 数组 [{id,title,directory,updatedAt,messageCount?}] 的 CLI 工具。")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach($sessionSettings.customSources) { $custom in
                        customSessionSourceRow($custom)
                    }
                }

                Button {
                    let newSource = CustomAgentSessionSourceConfig(
                        name: "",
                        isEnabled: true,
                        listCommand: "",
                        resumeCommandTemplate: "",
                        newCommand: ""
                    )
                    sessionSettings.customSources.append(newSource)
                    editingCustomSourceID = newSource.id
                } label: {
                    Label("添加自定义来源", systemImage: "plus")
                }
                .controlSize(.small)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func builtInSessionSourceRow(for source: AgentSessionSource) -> some View {
        let binding = Binding<BuiltInAgentSessionSourceConfig>(
            get: { sessionSettings.config(for: source) },
            set: { sessionSettings.setConfig($0, for: source) }
        )

        return VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: binding.isEnabled) {
                HStack(spacing: 6) {
                    Image(systemName: source.systemImage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                    Text(source.displayName)
                        .font(.system(size: 12.5, weight: .medium))
                }
            }

            if binding.wrappedValue.isEnabled {
                HStack(spacing: 8) {
                    Text("可执行文件")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                        .frame(width: 66, alignment: .trailing)
                    TextField("默认自动探测（\(source.defaultExecutableName ?? "")）", text: binding.executableOverride)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                }

                HStack(spacing: 8) {
                    Text("数据路径")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                        .frame(width: 66, alignment: .trailing)
                    TextField("默认路径（留空自动探测）", text: binding.dataDirectoryOverride)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    Button("选择…") {
                        chooseDataPath(for: source)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func customSessionSourceRow(_ custom: Binding<CustomAgentSessionSourceConfig>) -> some View {
        let id = custom.wrappedValue.id
        let isExpanded = editingCustomSourceID == id

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: custom.isEnabled)
                    .labelsHidden()
                Text(custom.wrappedValue.effectiveName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Button(isExpanded ? "收起" : "编辑") {
                    editingCustomSourceID = isExpanded ? nil : id
                }
                .controlSize(.small)
                Button(role: .destructive) {
                    sessionSettings.customSources.removeAll { $0.id == id }
                    if editingCustomSourceID == id {
                        editingCustomSourceID = nil
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help("删除此自定义来源")
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("名称") {
                        TextField("如 DSH", text: custom.name)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                    }
                    LabeledContent("List 命令") {
                        TextField("如 dsh sessions --cwd {cwd} --json", text: custom.listCommand)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                    }
                    LabeledContent("Resume 模板") {
                        TextField("如 dsh resume {id}", text: custom.resumeCommandTemplate)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                    }
                    LabeledContent("New 命令") {
                        TextField("如 dsh", text: custom.newCommand)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                    }
                    Text("占位符：{cwd} 会自动替换为单引号转义后的目录，{id} 会替换为转义后的会话 ID。")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 22)
            }
        }
        .padding(.vertical, 3)
    }

    private func chooseDataPath(for source: AgentSessionSource) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = (source == .antigravityCLI || source == .opencode)
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            var config = sessionSettings.config(for: source)
            config.dataDirectoryOverride = url.path
            sessionSettings.setConfig(config, for: source)
        }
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

    private func taskConfig(for kind: AgentTaskKind) -> AgentTaskModelConfig {
        taskConfigs[kind] ?? AgentTaskModelConfig(model: "", effort: kind.defaultEffortForTask)
    }

    private func modelBinding(for kind: AgentTaskKind) -> Binding<String> {
        Binding(
            get: { taskConfig(for: kind).model },
            set: { newValue in
                var cfg = taskConfig(for: kind)
                cfg.model = newValue
                taskConfigs[kind] = cfg
            }
        )
    }

    private func effortBinding(for kind: AgentTaskKind) -> Binding<AgentThinkingEffort> {
        Binding(
            get: { taskConfig(for: kind).effort },
            set: { newValue in
                var cfg = taskConfig(for: kind)
                cfg.effort = newValue
                taskConfigs[kind] = cfg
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
        taskConfigs = current.taskConfigs

        selectedEditorID = appState.defaultExternalEditorID
        doubleClickExternal = appState.doubleClickOpensExternal
        editorFontSize = Double(appState.editorFontSize)
        showPerfMetrics = appState.showPerfMetrics
        markdownAllowRemoteImages = appState.markdownAllowRemoteImages
        sessionSettings = appState.agentSessionSettings
        hasLoadedInitialState = true

        if preset.supportsLiveModelDiscovery {
            Task {
                await appState.refreshAgentModels(for: preset, force: false)
            }
        }
    }

    private func saveAndDismiss() {
        let updated = AgentConfig(
            preset: preset,
            customHeadlessCommand: customHeadlessCommand,
            customInteractiveCommand: customInteractiveCommand,
            language: language,
            useConventionalCommits: useConventionalCommits,
            promptOverrides: promptOverrides,
            taskConfigs: taskConfigs
        )
        appState.saveAgentConfig(updated)
        appState.saveAgentSessionSettings(sessionSettings)
        appState.saveExternalEditorSettings(
            editorID: selectedEditorID,
            doubleClickExternal: doubleClickExternal
        )
        appState.setEditorFontSize(CGFloat(editorFontSize))
        appState.setShowPerfMetrics(showPerfMetrics)
        appState.setMarkdownAllowRemoteImages(markdownAllowRemoteImages)
        dismiss()
    }
}
