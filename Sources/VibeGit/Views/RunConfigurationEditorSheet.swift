import SwiftUI
import AppKit

struct RunConfigurationEditorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var configurations: [RunConfiguration] = []
    @State private var selectedID: UUID?

    private var selectedIndex: Int? {
        guard let selectedID else { return nil }
        return configurations.firstIndex(where: { $0.id == selectedID })
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Label("运行配置 (Run Configurations)", systemImage: "play.square")
                    .font(.headline)
                Spacer()
                if let repo = appState.activeRepo {
                    Text(repo.name)
                        .font(XcodeTheme.monoBadge)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // Split Master-Detail Area
            HStack(spacing: 0) {
                leftListPane
                    .frame(width: 220)

                Divider()

                rightDetailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Bottom Actions
            HStack {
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
        .frame(width: 700, height: 460)
        .onAppear {
            loadFromAppState()
        }
    }

    private var canRunSelected: Bool {
        guard let idx = selectedIndex else { return false }
        return !configurations[idx].command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                                    Image(systemName: "play.square")
                                        .font(.system(size: 11))
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                }

                                Text(config.displayName)
                                    .font(XcodeTheme.sidebarPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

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
                    VStack(alignment: .leading, spacing: 5) {
                        Text("名称")
                            .font(XcodeTheme.panelHeader)
                        TextField("例如：启动开发服务", text: $configurations[idx].name)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("运行命令")
                            .font(XcodeTheme.panelHeader)
                        TextField("例如：npm run dev 或 swift run", text: $configurations[idx].command)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                        Text("将在登录 Shell 伪终端 (PTY) 中执行，支持管道、环境变量与完整彩色输出。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("工作目录")
                            .font(XcodeTheme.panelHeader)
                        HStack(spacing: 6) {
                            TextField(".（仓库根目录）", text: $configurations[idx].workingDirectory)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))

                            Button("选择...") {
                                chooseWorkingDirectory(for: idx)
                            }
                            .controlSize(.small)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("环境变量")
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
                                .padding(.vertical, 4)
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

    // MARK: - Actions

    private func loadFromAppState() {
        configurations = appState.activeRunConfigurations
        selectedID = appState.selectedRunConfiguration?.id ?? configurations.first?.id
    }

    private func saveChanges() {
        guard let repoPath = appState.activeRepo?.path else { return }
        let cleaned = configurations.compactMap { item -> RunConfiguration? in
            let cmd = item.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { return nil }
            var copy = item
            copy.command = cmd
            copy.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.workingDirectory = item.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            return copy
        }
        appState.saveRunConfigurations(cleaned, selectedID: selectedID, for: repoPath)
    }

    private func addNewConfiguration() {
        let item = RunConfiguration(
            name: "新运行配置",
            command: "",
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
            command: source.command,
            workingDirectory: source.workingDirectory,
            environmentVariables: source.environmentVariables.map {
                RunEnvVar(key: $0.key, value: $0.value, isEnabled: $0.isEnabled)
            },
            source: .manual
        )
        configurations.insert(copy, at: idx + 1)
        selectedID = copy.id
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
        case .ai: return "AI"
        }
    }
}
