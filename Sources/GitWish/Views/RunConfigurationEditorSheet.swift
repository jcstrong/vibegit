import SwiftUI
import AppKit

struct RunConfigurationEditorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var configurations: [RunConfiguration] = []
    @State private var selectedID: UUID?
    @State private var expandedStepIDs: Set<UUID> = []
    @State private var showLifecycleSection: Bool = false
    @State private var showTriggersSection: Bool = false

    private var selectedIndex: Int? {
        guard let selectedID else { return nil }
        return configurations.firstIndex(where: { $0.id == selectedID })
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Label("运行配置 (Run Configurations)", systemImage: "play.square")
                    .font(.headline)
                if let repo = appState.activeRepo {
                    Text(repo.name)
                        .font(XcodeTheme.monoBadge)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    dismiss()
                    appState.discoverRunConfigurationsWithAgent()
                } label: {
                    Label("用 Agent 生成", systemImage: "sparkles")
                        .font(XcodeTheme.toolbarControl)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("在终端中调用 Agent 扫描项目并推荐运行配置")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // Split Master-Detail Area
            HStack(spacing: 0) {
                leftListPane
                    .frame(width: 230)

                Divider()

                rightDetailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Bottom Actions
            HStack {
                if let repo = appState.activeRepo, !repo.isRemote {
                    Text("保存至 .gitwish/run-configs.json")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("保存") {
                    saveChanges()
                    dismiss()
                }
                .buttonStyle(.bordered)

                Button("保存并运行") {
                    saveChanges()
                    let target = configurations.first(where: { $0.id == selectedID }) ?? configurations.first
                    dismiss()
                    if let target {
                        appState.runConfiguration(target)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canRunSelected)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 780, height: 560)
        .onAppear {
            loadFromAppState()
        }
        .onChange(of: selectedID) { _, _ in
            syncSectionExpansion()
        }
    }

    private var canRunSelected: Bool {
        guard let idx = selectedIndex else { return false }
        return configurations[idx].hasExecutableSteps
    }

    // MARK: - Left List Pane

    private var leftListPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    addNewConfiguration()
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .help("新建运行配置")

                Button {
                    deleteSelectedConfiguration()
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .disabled(selectedIndex == nil)
                .help("删除选中配置")

                Button {
                    duplicateSelectedConfiguration()
                } label: {
                    Image(systemName: "doc.on.doc")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .disabled(selectedIndex == nil)
                .help("复制选中配置")

                Spacer()

                Button {
                    redetectConfigurations()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .help("重新扫描项目常用命令")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if configurations.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text("暂无配置")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.tertiary)
                    Button("新建配置") {
                        addNewConfiguration()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(configurations) { config in
                            let isSelected = config.id == selectedID
                            let isRunning = appState.isRunConfigurationRunning(config.id)
                            HStack(spacing: 6) {
                                if isRunning {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 6, height: 6)
                                } else {
                                    Image(systemName: config.mode == .service ? "server.rack" : "play.square")
                                        .font(.system(size: 11))
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                }

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(config.displayName)
                                        .font(XcodeTheme.sidebarPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if let port = config.targetPort {
                                        Text(":\(port)")
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                }

                                Spacer(minLength: 2)

                                Text(sourceLabel(for: config.source))
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedID = config.id
                            }
                        }
                    }
                    .padding(6)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: - Right Detail Pane

    @ViewBuilder
    private var rightDetailPane: some View {
        if let idx = selectedIndex {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    basicInfoSection(idx: idx)
                    Divider()
                    stepsSection(idx: idx)
                    Divider()
                    lifecycleSection(idx: idx)
                    Divider()
                    envVarsSection(idx: idx)
                    Divider()
                    triggersSection(idx: idx)
                }
                .padding(16)
            }
        } else {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "play.square")
                    .font(.largeTitle)
                    .foregroundStyle(.tertiary)
                Text("选择左侧配置或点击「+」新建运行配置")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func basicInfoSection(idx: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("名称")
                        .font(XcodeTheme.panelHeader)
                    TextField("例如：启动开发服务", text: $configurations[idx].name)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("任务模式")
                        .font(XcodeTheme.panelHeader)
                    Picker("", selection: $configurations[idx].mode) {
                        ForEach(RunTaskMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("说明（可选）")
                    .font(XcodeTheme.panelHeader)
                TextField("简短描述该运行流程的用途", text: $configurations[idx].description)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("默认工作目录")
                    .font(XcodeTheme.panelHeader)
                HStack(spacing: 6) {
                    TextField(".（支持 ${WORKSPACE_ROOT}、${BRANCH}）", text: $configurations[idx].workingDirectory)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))

                    Button("选择...") {
                        chooseWorkingDirectory(for: idx)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func stepsSection(idx: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("执行步骤 (\(configurations[idx].steps.count))")
                    .font(XcodeTheme.panelHeader)
                Spacer()
                Button {
                    let step = RunStep(name: "步骤 \(configurations[idx].steps.count + 1)", command: "")
                    configurations[idx].steps.append(step)
                    expandedStepIDs.insert(step.id)
                } label: {
                    Label("添加步骤", systemImage: "plus")
                        .font(XcodeTheme.sidebarSecondary)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            if configurations[idx].steps.isEmpty {
                Text("请至少添加一个执行步骤")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(configurations[idx].steps.enumerated()), id: \.element.id) { stepIdx, step in
                        stepCard(configIndex: idx, stepIndex: stepIdx, stepID: step.id)
                    }
                }
            }

            Text("支持变量插值：${WORKSPACE_ROOT}、${REPO_NAME}、${BRANCH}、${PORT}（默认读取目标端口）。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func stepCard(configIndex idx: Int, stepIndex stepIdx: Int, stepID: UUID) -> some View {
        let isExpanded = expandedStepIDs.contains(stepID)
        let stepCount = configurations[idx].steps.count

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("\(stepIdx + 1)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(Color.secondary.opacity(0.14))
                    .clipShape(Circle())

                TextField("步骤名称", text: $configurations[idx].steps[stepIdx].name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)

                TextField("例如：npm run build 或 swift run", text: $configurations[idx].steps[stepIdx].command)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))

                Button {
                    if isExpanded {
                        expandedStepIDs.remove(stepID)
                    } else {
                        expandedStepIDs.insert(stepID)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .help("展开/收起高级选项")

                Button {
                    moveStep(configIndex: idx, from: stepIdx, delta: -1)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .disabled(stepIdx == 0)
                .help("上移")

                Button {
                    moveStep(configIndex: idx, from: stepIdx, delta: 1)
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .disabled(stepIdx >= stepCount - 1)
                .help("下移")

                Button {
                    configurations[idx].steps.remove(at: stepIdx)
                    expandedStepIDs.remove(stepID)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .disabled(stepCount <= 1)
                .help("删除步骤")
            }

            if isExpanded {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("步骤工作目录")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        TextField("留空继承默认目录", text: $configurations[idx].steps[stepIdx].workingDirectory)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("失败策略")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Picker("", selection: $configurations[idx].steps[stepIdx].onFailure) {
                            ForEach(RunStepFailurePolicy.allCases, id: \.self) { policy in
                                Text(policy.displayName).tag(policy)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 120)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("超时（秒）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        TextField("不限", value: $configurations[idx].steps[stepIdx].timeoutSeconds, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(width: 72)
                    }
                }
                .padding(.leading, 24)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    private func lifecycleSection(idx: Int) -> some View {
        DisclosureGroup("端口与进程生命周期", isExpanded: $showLifecycleSection) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("目标端口")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("如 3000", value: lifecyclePortBinding(idx: idx), format: .number)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 100)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("进程 / 应用名")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("如 GitWish.app", text: lifecycleProcessNameBinding(idx: idx))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("重启策略")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("", selection: lifecycleRestartPolicyBinding(idx: idx)) {
                            ForEach(RunRestartPolicy.allCases, id: \.self) { policy in
                                Text(policy.displayName).tag(policy)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 165)
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("健康检查 URL（可选）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("http://127.0.0.1:${PORT}/health", text: postStartHealthURLBinding(idx: idx))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("就绪后打开 URL（可选）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("http://127.0.0.1:${PORT}", text: postStartOpenURLBinding(idx: idx))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                    }
                }

                Toggle("一次性流程完成后发送 macOS 通知", isOn: postStartNotifyBinding(idx: idx))
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            .padding(.top, 6)
        }
        .font(XcodeTheme.panelHeader)
    }

    private func envVarsSection(idx: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("全局环境变量")
                    .font(XcodeTheme.panelHeader)
                Spacer()
                Button {
                    configurations[idx].environmentVariables.append(RunEnvVar())
                } label: {
                    Label("添加变量", systemImage: "plus")
                        .font(XcodeTheme.sidebarSecondary)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            if configurations[idx].environmentVariables.isEmpty {
                Text("暂无自定义环境变量")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 2)
            } else {
                VStack(spacing: 6) {
                    ForEach($configurations[idx].environmentVariables) { $envVar in
                        HStack(spacing: 6) {
                            Toggle("", isOn: $envVar.isEnabled)
                                .labelsHidden()
                                .toggleStyle(.checkbox)

                            TextField("KEY", text: $envVar.key)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(width: 140)

                            Text("=")
                                .foregroundStyle(.secondary)

                            TextField("VALUE", text: $envVar.value)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))

                            Button {
                                configurations[idx].environmentVariables.removeAll { $0.id == envVar.id }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
    }

    private func triggersSection(idx: Int) -> some View {
        DisclosureGroup("触发器（预留）", isExpanded: $showTriggersSection) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("监听路径（逗号分隔，例如 Sources/, web/src/）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Sources/, package.json", text: triggerWatchPathsBinding(idx: idx))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                }

                HStack(spacing: 16) {
                    Picker("变更动作", selection: triggerWatchActionBinding(idx: idx)) {
                        ForEach(RunWatchAction.allCases, id: \.self) { action in
                            Text(action.displayName).tag(action)
                        }
                    }
                    .frame(width: 200)

                    Toggle("Git Commit 后触发", isOn: triggerOnCommitBinding(idx: idx))
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    Toggle("切换分支后触发", isOn: triggerOnBranchSwitchBinding(idx: idx))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
            .padding(.top, 6)
        }
        .font(XcodeTheme.panelHeader)
    }

    // MARK: - Bindings Helpers

    private func ensureLifecycle(idx: Int) -> RunLifecycleConfig {
        configurations[idx].lifecycle ?? RunLifecycleConfig()
    }

    private func lifecyclePortBinding(idx: Int) -> Binding<Int?> {
        Binding(
            get: { configurations[idx].lifecycle?.port },
            set: { newValue in
                var lc = ensureLifecycle(idx: idx)
                lc.port = (newValue ?? 0) > 0 ? newValue : nil
                configurations[idx].lifecycle = normalizeLifecycle(lc)
            }
        )
    }

    private func lifecycleProcessNameBinding(idx: Int) -> Binding<String> {
        Binding(
            get: { configurations[idx].lifecycle?.processName ?? "" },
            set: { newValue in
                var lc = ensureLifecycle(idx: idx)
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                lc.processName = trimmed.isEmpty ? nil : newValue
                configurations[idx].lifecycle = normalizeLifecycle(lc)
            }
        )
    }

    private func lifecycleRestartPolicyBinding(idx: Int) -> Binding<RunRestartPolicy> {
        Binding(
            get: { configurations[idx].lifecycle?.restartPolicy ?? .gracefulPortKill },
            set: { newValue in
                var lc = ensureLifecycle(idx: idx)
                lc.restartPolicy = newValue
                configurations[idx].lifecycle = normalizeLifecycle(lc)
            }
        )
    }

    private func postStartHealthURLBinding(idx: Int) -> Binding<String> {
        Binding(
            get: { configurations[idx].lifecycle?.postStart?.healthCheckURL ?? "" },
            set: { newValue in
                var lc = ensureLifecycle(idx: idx)
                var ps = lc.postStart ?? RunPostStartAction()
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                ps.healthCheckURL = trimmed.isEmpty ? nil : newValue
                lc.postStart = normalizePostStart(ps)
                configurations[idx].lifecycle = normalizeLifecycle(lc)
            }
        )
    }

    private func postStartOpenURLBinding(idx: Int) -> Binding<String> {
        Binding(
            get: { configurations[idx].lifecycle?.postStart?.openURLOnReady ?? "" },
            set: { newValue in
                var lc = ensureLifecycle(idx: idx)
                var ps = lc.postStart ?? RunPostStartAction()
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                ps.openURLOnReady = trimmed.isEmpty ? nil : newValue
                lc.postStart = normalizePostStart(ps)
                configurations[idx].lifecycle = normalizeLifecycle(lc)
            }
        )
    }

    private func postStartNotifyBinding(idx: Int) -> Binding<Bool> {
        Binding(
            get: { configurations[idx].lifecycle?.postStart?.notifyOnComplete ?? false },
            set: { newValue in
                var lc = ensureLifecycle(idx: idx)
                var ps = lc.postStart ?? RunPostStartAction()
                ps.notifyOnComplete = newValue
                lc.postStart = normalizePostStart(ps)
                configurations[idx].lifecycle = normalizeLifecycle(lc)
            }
        )
    }

    private func normalizePostStart(_ ps: RunPostStartAction) -> RunPostStartAction? {
        if ps.healthCheckURL == nil && ps.openURLOnReady == nil && !ps.notifyOnComplete {
            return nil
        }
        return ps
    }

    private func normalizeLifecycle(_ lc: RunLifecycleConfig) -> RunLifecycleConfig? {
        if lc.port == nil && lc.processName == nil && lc.postStart == nil && lc.restartPolicy == .gracefulPortKill {
            return nil
        }
        return lc
    }

    private func ensureTriggers(idx: Int) -> RunTriggerConfig {
        configurations[idx].triggers ?? RunTriggerConfig()
    }

    private func triggerWatchPathsBinding(idx: Int) -> Binding<String> {
        Binding(
            get: { configurations[idx].triggers?.watchPaths.joined(separator: ", ") ?? "" },
            set: { newValue in
                var tr = ensureTriggers(idx: idx)
                tr.watchPaths = newValue
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                configurations[idx].triggers = normalizeTriggers(tr)
            }
        )
    }

    private func triggerWatchActionBinding(idx: Int) -> Binding<RunWatchAction> {
        Binding(
            get: { configurations[idx].triggers?.watchAction ?? .prompt },
            set: { newValue in
                var tr = ensureTriggers(idx: idx)
                tr.watchAction = newValue
                configurations[idx].triggers = normalizeTriggers(tr)
            }
        )
    }

    private func triggerOnCommitBinding(idx: Int) -> Binding<Bool> {
        Binding(
            get: { configurations[idx].triggers?.onGitCommit ?? false },
            set: { newValue in
                var tr = ensureTriggers(idx: idx)
                tr.onGitCommit = newValue
                configurations[idx].triggers = normalizeTriggers(tr)
            }
        )
    }

    private func triggerOnBranchSwitchBinding(idx: Int) -> Binding<Bool> {
        Binding(
            get: { configurations[idx].triggers?.onBranchSwitch ?? false },
            set: { newValue in
                var tr = ensureTriggers(idx: idx)
                tr.onBranchSwitch = newValue
                configurations[idx].triggers = normalizeTriggers(tr)
            }
        )
    }

    private func normalizeTriggers(_ tr: RunTriggerConfig) -> RunTriggerConfig? {
        if tr.watchPaths.isEmpty && !tr.onGitCommit && !tr.onBranchSwitch {
            return nil
        }
        return tr
    }

    // MARK: - Actions

    private func loadFromAppState() {
        configurations = appState.activeRunConfigurations.map { cfg in
            var copy = cfg
            if copy.steps.isEmpty {
                copy.steps = [RunStep(name: copy.name.isEmpty ? "步骤 1" : copy.name, command: "")]
            }
            return copy
        }
        selectedID = appState.selectedRunConfiguration?.id ?? configurations.first?.id
        syncSectionExpansion()
    }

    private func syncSectionExpansion() {
        guard let idx = selectedIndex else { return }
        let cfg = configurations[idx]
        showLifecycleSection = (cfg.lifecycle != nil || cfg.mode == .service)
        showTriggersSection = (cfg.triggers != nil)
    }

    private func saveChanges() {
        guard let repoPath = appState.activeRepo?.path else { return }
        let cleaned = configurations.compactMap { item -> RunConfiguration? in
            let validSteps = item.steps.compactMap { step -> RunStep? in
                let cmd = step.command.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cmd.isEmpty else { return nil }
                var s = step
                s.command = cmd
                s.name = step.name.trimmingCharacters(in: .whitespacesAndNewlines)
                s.workingDirectory = step.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
                if let t = s.timeoutSeconds, t <= 0 {
                    s.timeoutSeconds = nil
                }
                return s
            }
            guard !validSteps.isEmpty else { return nil }
            var copy = item
            copy.steps = validSteps
            copy.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.description = item.description.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.workingDirectory = item.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            return copy
        }
        appState.saveRunConfigurations(cleaned, selectedID: selectedID, for: repoPath)
    }

    private func addNewConfiguration() {
        let item = RunConfiguration(
            name: "新运行配置",
            mode: .oneshot,
            steps: [RunStep(name: "步骤 1", command: "")],
            workingDirectory: "",
            environmentVariables: [],
            source: .manual
        )
        configurations.append(item)
        selectedID = item.id
    }

    private func deleteSelectedConfiguration() {
        guard let idx = selectedIndex else { return }
        configurations.remove(at: idx)
        if configurations.isEmpty {
            selectedID = nil
        } else {
            selectedID = configurations[min(idx, configurations.count - 1)].id
        }
    }

    private func duplicateSelectedConfiguration() {
        guard let idx = selectedIndex else { return }
        let source = configurations[idx]
        let copy = RunConfiguration(
            name: "\(source.displayName) 副本",
            description: source.description,
            mode: source.mode,
            steps: source.steps.map {
                RunStep(
                    name: $0.name,
                    command: $0.command,
                    workingDirectory: $0.workingDirectory,
                    environmentVariables: $0.environmentVariables.map {
                        RunEnvVar(key: $0.key, value: $0.value, isEnabled: $0.isEnabled)
                    },
                    onFailure: $0.onFailure,
                    timeoutSeconds: $0.timeoutSeconds
                )
            },
            workingDirectory: source.workingDirectory,
            environmentVariables: source.environmentVariables.map {
                RunEnvVar(key: $0.key, value: $0.value, isEnabled: $0.isEnabled)
            },
            lifecycle: source.lifecycle,
            triggers: source.triggers,
            source: .manual
        )
        configurations.insert(copy, at: idx + 1)
        selectedID = copy.id
    }

    private func moveStep(configIndex idx: Int, from: Int, delta: Int) {
        let target = from + delta
        guard target >= 0, target < configurations[idx].steps.count else { return }
        let item = configurations[idx].steps.remove(at: from)
        configurations[idx].steps.insert(item, at: target)
    }

    private func redetectConfigurations() {
        guard let repoPath = appState.activeRepo?.path else { return }
        let detected = ProjectCommandDetector.detect(in: repoPath)
        configurations = ProjectCommandDetector.mergeDetected(detected, into: configurations)
        if selectedIndex == nil {
            selectedID = configurations.first?.id
        }
    }

    private func chooseWorkingDirectory(for index: Int) {
        guard let repoPath = appState.activeRepo?.path else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: configurations[index].resolvedWorkingDirectory(repoPath: repoPath))
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let chosen = (url.path as NSString).standardizingPath
        let standardizedRepo = (repoPath as NSString).standardizingPath
        if chosen == standardizedRepo {
            configurations[index].workingDirectory = ""
        } else if chosen.hasPrefix(standardizedRepo + "/") {
            let relative = String(chosen.dropFirst(standardizedRepo.count + 1))
            configurations[index].workingDirectory = relative
        } else {
            configurations[index].workingDirectory = chosen
        }
    }

    private func sourceLabel(for source: RunConfigurationSource) -> String {
        switch source {
        case .detected: return "自动"
        case .manual: return "手动"
        case .agent: return "Agent"
        }
    }
}
