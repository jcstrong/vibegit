import SwiftUI
import AppKit

struct TopBarView: View {
    @Environment(AppState.self) private var appState
    @State private var isHoveringRepoButton = false

    var body: some View {
        @Bindable var state = appState

        HStack(spacing: 10) {
            // Interactive Repository / Worktree Switcher Button
            Button {
                appState.toggleRepoSwitcherPopover()
            } label: {
                HStack(spacing: 5) {
                    if let repo = appState.activeRepo {
                        Image(systemName: !repo.isGitRepo ? "folder.badge.questionmark" : (repo.isWorktree ? "arrow.branch" : "folder.fill"))
                            .font(.system(size: 12))
                            .foregroundStyle(!repo.isGitRepo ? Color.orange : (repo.isWorktree ? Color.orange : Color.accentColor))

                        Text(repo.name)
                            .font(XcodeTheme.toolbarTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if repo.dirtyCount > 0 {
                            Text("\(repo.dirtyCount)")
                                .font(XcodeTheme.monoBadgeBold)
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.16))
                                .clipShape(Capsule())
                        }
                    } else {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text("选择仓库")
                            .font(XcodeTheme.toolbarTitle)
                            .foregroundStyle(.secondary)
                    }

                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isHoveringRepoButton || appState.showRepoSwitcherPopover
                              ? Color.secondary.opacity(0.16)
                              : Color.secondary.opacity(0.08))
                )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHoveringRepoButton = hovering
            }
            .help(
                appState.activeRepo.map {
                    appState.shortcutManager.tooltip("\($0.path)\n点击切换仓库", for: .switchRepo)
                } ?? appState.shortcutManager.tooltip("点击选择或添加仓库", for: .switchRepo)
            )
            .popover(isPresented: $state.showRepoSwitcherPopover, arrowEdge: .bottom) {
                RepoSwitcherPopoverView(isPresented: $state.showRepoSwitcherPopover)
                    .environment(appState)
            }

            if let repo = appState.activeRepo {
                // Interactive Branch Selector Badge
                Button {
                    if repo.isGitRepo {
                        appState.showBranchPopover.toggle()
                        Task { await appState.loadBranches() }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: repo.isGitRepo ? "arrow.triangle.branch" : "exclamationmark.triangle")
                            .font(XcodeTheme.sidebarSecondary)
                        Text(repo.branch)
                            .font(XcodeTheme.monoBadge)
                            .lineLimit(1)
                        if repo.isGitRepo {
                            if repo.aheadBehind.ahead > 0 || repo.aheadBehind.behind > 0 {
                                HStack(spacing: 3) {
                                    if repo.aheadBehind.ahead > 0 {
                                        Text("↑\(repo.aheadBehind.ahead)")
                                            .foregroundStyle(.green)
                                    }
                                    if repo.aheadBehind.behind > 0 {
                                        Text("↓\(repo.aheadBehind.behind)")
                                            .foregroundStyle(.orange)
                                    }
                                }
                                .font(XcodeTheme.monoBadgeBold)
                            }
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((repo.isGitRepo ? Color.accentColor : Color.orange).opacity(0.14))
                    .foregroundStyle(repo.isGitRepo ? Color.primary : Color.orange)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help(repo.isGitRepo ? appState.shortcutManager.tooltip("点击切换或新建分支", for: .branches) : "尚未初始化 Git")
                .popover(isPresented: $state.showBranchPopover, arrowEdge: .bottom) {
                    BranchPopoverView(isPresented: $state.showBranchPopover)
                        .environment(appState)
                }

                // Compact Fetch / Pull / Push Controls
                if repo.isGitRepo {
                    HStack(spacing: 2) {
                        Button {
                            Task { await appState.fetchActiveRepo() }
                        } label: {
                            Label("Fetch", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .disabled(appState.isRemoteOperating)
                        .help(appState.shortcutManager.tooltip("git fetch --all --prune", for: .fetch))

                        Button {
                            Task { await appState.pullActiveRepo() }
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.down")
                                Text(repo.aheadBehind.behind > 0 ? "Pull (\(repo.aheadBehind.behind))" : "Pull")
                            }
                            .font(.caption)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .disabled(appState.isRemoteOperating)
                        .help(appState.shortcutManager.tooltip("git pull", for: .pull))

                        Button {
                            Task { await appState.pushActiveRepo() }
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.up")
                                Text(repo.aheadBehind.ahead > 0 ? "Push (\(repo.aheadBehind.ahead))" : "Push")
                            }
                            .font(.caption)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .disabled(appState.isRemoteOperating)
                        .help(appState.shortcutManager.tooltip("git push", for: .push))
                    }
                }
            }

            if let banner = appState.statusBanner {
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(.green)
                    .lineLimit(1)
            }

            if let error = appState.errorMessage {
                HStack(spacing: 5) {
                    Button {
                        appState.showErrorDetailSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                            Text(error)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text("详情")
                                .font(.caption2.weight(.semibold))
                                .underline()
                        }
                        .foregroundStyle(.red)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.red.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .help("点击查看完整错误输出 (stderr)")

                    AIGitButton(
                        title: "AI 解决",
                        systemImage: AIPromptOperation.gitAgent.systemImage,
                        isRunning: appState.isAISessionOperating,
                        style: .errorAction,
                        helpText: "点击由 AI 直接修复该报错（若有多种处理路径会弹出单次选项卡片）"
                    ) {
                        appState.resolveCurrentErrorWithAI()
                    }
                }
            }

            Spacer()

            // Optional Performance Probe Metrics
            if appState.showPerfMetrics {
                HStack(spacing: 8) {
                    MetricBadge(
                        label: "内存",
                        value: String(format: "%.1f MB", appState.perfMetrics.memoryMB),
                        color: appState.perfMetrics.memoryMB < 120 ? .green : (appState.perfMetrics.memoryMB < 150 ? .orange : .red)
                    )
                    MetricBadge(
                        label: "Status",
                        value: String(format: "%.0f ms", appState.perfMetrics.statusDurationMs),
                        color: .blue
                    )
                    MetricBadge(
                        label: "Log(\(appState.perfMetrics.logCount))",
                        value: String(format: "%.0f ms", appState.perfMetrics.logDurationMs),
                        color: .purple
                    )
                }
            }

            RunConfigurationBarView()

            Button {
                Task { await appState.refreshActiveRepo(forceReloadLog: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .controlSize(.small)
            .help(appState.shortcutManager.tooltip("刷新当前仓库", for: .refresh))
            .disabled(appState.isLoading)

            Button {
                appState.toggleBottomPanel(.gitLog)
            } label: {
                Image(systemName: "rectangle.bottomthird.inset.filled")
                    .foregroundStyle(appState.isGitLogVisible ? Color.accentColor : Color.secondary)
            }
            .controlSize(.small)
            .help(appState.shortcutManager.tooltip("显示/隐藏 Git 日志底栏", for: .toggleGitLog))

            Button {
                appState.toggleBottomPanel(.terminal)
            } label: {
                Image(systemName: "terminal")
                    .foregroundStyle(appState.isTerminalVisible ? Color.accentColor : Color.secondary)
            }
            .controlSize(.small)
            .help(appState.shortcutManager.tooltip("显示/隐藏终端底栏", for: .toggleTerminal))

            Button {
                appState.toggleAIDrawer()
            } label: {
                HStack(spacing: 3) {
                    if appState.isAISessionOperating {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: AIPromptOperation.gitAgent.systemImage)
                            .foregroundStyle(appState.showAIDrawer ? Color.accentColor : Color.secondary)
                    }
                    if appState.pendingChoiceSessionCount > 0 {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 6, height: 6)
                    }
                }
            }
            .controlSize(.small)
            .help(appState.shortcutManager.tooltip("显示/隐藏右侧 AI 历史与助手侧边栏", for: .toggleAIDrawer))

            Button {
                appState.openSettings(tab: .general)
            } label: {
                Image(systemName: "gearshape")
            }
            .controlSize(.small)
            .help(appState.shortcutManager.tooltip("设置（快捷键、外部编辑器与 AI 配置）", for: .openSettings))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $state.showErrorDetailSheet) {
            if let info = appState.errorInfo {
                ErrorDetailSheet(info: info) {
                    appState.clearError()
                }
            }
        }
    }
}

private struct MetricBadge: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(XcodeTheme.sidebarSecondary)
                .foregroundStyle(.secondary)
            Text(value)
                .font(XcodeTheme.monoBadgeBold)
                .foregroundStyle(color)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(color.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

private struct BranchPopoverView: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool

    @State private var searchText: String = ""
    @State private var newBranchName: String = ""
    @State private var isCreatingBranch: Bool = false

    private var localBranches: [BranchInfo] {
        filterBranches(appState.branches.filter { !$0.isRemote })
    }

    private var remoteBranches: [BranchInfo] {
        filterBranches(appState.branches.filter(\.isRemote))
    }

    private func filterBranches(_ list: [BranchInfo]) -> [BranchInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("分支管理")
                    .font(.headline)
                Spacer()
                if appState.isBranchLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            TextField("搜索本地 / 远程分支...", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)

            // Create new branch inline
            HStack(spacing: 6) {
                TextField("基于当前分支新建分支...", text: $newBranchName)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit {
                        submitNewBranch()
                    }
                Button("新建") {
                    submitNewBranch()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(newBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreatingBranch)
            }

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !localBranches.isEmpty {
                        Text("本地分支 (\(localBranches.count))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                            .padding(.bottom, 2)

                        ForEach(localBranches) { branch in
                            branchRow(branch)
                        }
                    }

                    if !remoteBranches.isEmpty {
                        Text("远程分支 (\(remoteBranches.count))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                            .padding(.bottom, 2)

                        ForEach(remoteBranches) { branch in
                            branchRow(branch)
                        }
                    }

                    if localBranches.isEmpty && remoteBranches.isEmpty {
                        Text("无匹配分支")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(12)
        .frame(width: 310)
    }

    @ViewBuilder
    private func branchRow(_ branch: BranchInfo) -> some View {
        Button {
            guard !branch.isCurrent else {
                isPresented = false
                return
            }
            isPresented = false
            appState.requestNavigationWithUnsavedGuard {
                await appState.switchBranch(branch)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : (branch.isRemote ? "cloud" : "arrow.triangle.branch"))
                    .font(.caption)
                    .foregroundStyle(branch.isCurrent ? Color.accentColor : Color.secondary)
                    .frame(width: 14)

                Text(branch.name)
                    .font(.system(size: 12, weight: branch.isCurrent ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                if let upstream = branch.upstream {
                    Text(upstream)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(branch.isCurrent ? Color.accentColor.opacity(0.12) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func submitNewBranch() {
        let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isPresented = false
        appState.requestNavigationWithUnsavedGuard {
            isCreatingBranch = true
            let ok = await appState.createBranch(name: name)
            isCreatingBranch = false
            if ok {
                newBranchName = ""
            }
        }
    }
}

private struct ErrorDetailSheet: View {
    @Environment(AppState.self) private var appState
    let info: RepoErrorInfo
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(info.title, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                Spacer()
                AIGitButton(
                    title: "AI 直接解决",
                    systemImage: AIPromptOperation.gitAgent.systemImage,
                    isRunning: appState.isAISessionOperating,
                    style: .errorAction,
                    helpText: "直接交由右侧 AI 助手自动修复或给出选项卡片"
                ) {
                    appState.resolveCurrentErrorWithAI()
                }

                Button {
                    appState.analyzeCurrentError()
                } label: {
                    if appState.isAnalyzingError {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("取消")
                        }
                    } else {
                        Label("仅分析原因", systemImage: AIPromptOperation.errorAnalysis.systemImage)
                    }
                }
                .font(XcodeTheme.toolbarControl)
                .controlSize(.small)
                .buttonStyle(.bordered)
                .help(appState.isAnalyzingError ? "点击取消分析" : "仅生成文本原因分析，不执行任何命令")
            }

            ScrollView {
                Text(info.detail)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .frame(minHeight: 160, maxHeight: 340)

            if appState.isAnalyzingError || appState.errorAnalysisResult != nil || appState.errorAnalysisFailure != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Label("AI 分析", systemImage: AIPromptOperation.errorAnalysis.systemImage)
                        .font(XcodeTheme.toolbarControl)
                        .foregroundStyle(.secondary)

                    if appState.isAnalyzingError {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在分析错误详情...")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                    } else if let failure = appState.errorAnalysisFailure {
                        Text(failure)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color(nsColor: .textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.red.opacity(0.25), lineWidth: 1)
                            )
                    } else if let analysis = appState.errorAnalysisResult {
                        ScrollView {
                            Text(analysis)
                                .font(.system(size: 12))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .background(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                        .frame(minHeight: 100, maxHeight: 240)
                    }
                }
            }

            HStack {
                Spacer()
                Button("关闭") {
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 540)
        .onDisappear {
            appState.cancelAnalyzeError()
        }
    }
}
