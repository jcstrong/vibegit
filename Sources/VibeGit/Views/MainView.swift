import SwiftUI
import AppKit

struct MainView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            TopProbeBar()
            Divider()

            HSplitView {
                RepoSidebarView()
                    .frame(minWidth: 190, idealWidth: 220, maxWidth: 300)

                VSplitView {
                    CommitPanelView()
                        .frame(minHeight: 230, idealHeight: 300)

                    LogPanelView()
                        .frame(minHeight: 220, idealHeight: 340)
                }
                .frame(minWidth: 420, idealWidth: 520)

                DiffWorkspaceView()
                    .frame(minWidth: 420, idealWidth: 580)
            }
        }
        .sheet(isPresented: $state.showAISettingsSheet) {
            AISettingsView()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appState.refreshActiveRepoOnActivate()
        }
    }
}

// MARK: - Top Performance Probe Bar

private struct TopProbeBar: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(spacing: 12) {
            if let repo = appState.activeRepo {
                Label(repo.name, systemImage: "folder.fill")
                    .font(.headline)
                HStack(spacing: 4) {
                    Image(systemName: repo.isGitRepo ? "arrow.triangle.branch" : "exclamationmark.triangle")
                        .font(.caption)
                    Text(repo.branch)
                        .font(.system(.subheadline, design: .monospaced))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background((repo.isGitRepo ? Color.accentColor : Color.orange).opacity(0.14))
                .foregroundStyle(repo.isGitRepo ? Color.primary : Color.orange)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                Text("未选择 Git 仓库")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            if let banner = appState.statusBanner {
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            if let error = appState.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }

            Spacer()

            // Day 1 Probe Metrics
            HStack(spacing: 10) {
                MetricBadge(
                    label: "内存",
                    value: String(format: "%.1f MB", appState.perfMetrics.memoryMB),
                    color: appState.perfMetrics.memoryMB < 100 ? .green : .orange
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

            Button {
                appState.openRepoPicker()
            } label: {
                Label("添加仓库", systemImage: "plus")
            }

            Button {
                Task { await appState.refreshActiveRepo() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("刷新当前仓库 (⌘R)")
            .disabled(appState.isLoading)

            Button {
                appState.showAISettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
            }
            .help("AI 提交信息设置")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct MetricBadge: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: - Left Multi-Repo & Worktree Sidebar

private struct RepoSidebarView: View {
    @Environment(AppState.self) private var appState
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("仓库 & Worktrees")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("⌘1-9")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            List(selection: Binding(
                get: { appState.activeRepoID },
                set: { newID in
                    if let newID {
                        Task { await appState.selectRepo(id: newID) }
                    }
                }
            )) {
                ForEach(Array(appState.repos.enumerated()), id: \.element.id) { index, repo in
                    HStack(spacing: 6) {
                        Image(systemName: !repo.isGitRepo ? "folder.badge.questionmark" : (repo.isWorktree ? "arrow.branch" : "folder"))
                            .foregroundStyle(!repo.isGitRepo ? Color.secondary : (repo.isWorktree ? Color.orange : Color.accentColor))
                            .font(.caption)
                            .padding(.leading, repo.isWorktree ? 12 : 0)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(repo.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(repo.branch)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(repo.isGitRepo ? Color.secondary : Color.orange)
                                .lineLimit(1)
                        }

                        Spacer()

                        if repo.dirtyCount > 0 {
                            Text("\(repo.dirtyCount)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.18))
                                .clipShape(Capsule())
                        }
                    }
                    .tag(repo.id)
                    .contextMenu {
                        if !repo.isWorktree {
                            Button("移除仓库") {
                                Task { await appState.removeRepo(id: repo.id) }
                            }
                        }
                        Button("在 Finder 中显示") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: repo.path)
                        }
                    }
                    .help("\(repo.path)\n快捷键: ⌘\(index + 1)")
                }
            }
            .listStyle(.sidebar)

            Divider()
            Text("支持 ⌘/⇧ 多选或拖入多个文件夹")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.accentColor, lineWidth: isDropTargeted ? 2 : 0)
                .padding(2)
        )
        .dropDestination(for: URL.self) { items, _ in
            let dirs = items.filter { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
            guard !dirs.isEmpty else { return false }
            Task {
                await appState.addRepos(urls: dirs)
            }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }
}

// MARK: - Top-Middle IDEA-Style Commit Panel

private struct CommitPanelView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            HStack {
                Text("提交 (\(appState.workingChanges.count) 个更改)")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("全选") { appState.setAllChecked(true) }
                    .buttonStyle(.borderless)
                    .font(.caption)
                Button("全不选") { appState.setAllChecked(false) }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if appState.activeRepo?.isGitRepo == false {
                VStack(spacing: 6) {
                    Spacer()
                    Text("当前文件夹未初始化 Git 仓库")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("可在右侧点击 git init 进行初始化")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if appState.workingChanges.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text("工作区干净，暂无未提交更改")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List(appState.workingChanges) { file in
                    HStack(spacing: 8) {
                        Toggle("", isOn: Binding(
                            get: { file.isChecked },
                            set: { _ in appState.toggleFileCheck(path: file.path) }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()

                        Text(file.status.label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(statusColor(file.status))
                            .frame(width: 14)

                        FileIconView(path: file.path)

                        Text(file.path)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer()

                        Button {
                            Task { await appState.revertFile(file) }
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .help("回滚此文件")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Task { await appState.openWorkingDiff(for: file) }
                    }
                }
                .listStyle(.plain)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                let checkedCount = appState.workingChanges.filter(\.isChecked).count
                HStack(spacing: 8) {
                    Toggle("修正 (Amend)", isOn: $state.isAmend)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    Button {
                        appState.generateCommitMessage()
                    } label: {
                        if appState.isGeneratingCommitMessage {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("取消")
                            }
                        } else {
                            Label("AI 生成", systemImage: "sparkles")
                        }
                    }
                    .font(.caption)
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help(appState.isGeneratingCommitMessage ? "点击取消生成" : "根据已勾选的变更生成 Git 提交信息")
                    .disabled(
                        !appState.isGeneratingCommitMessage &&
                        (appState.activeRepo == nil || (!appState.isAmend && checkedCount == 0))
                    )

                    Spacer()
                    Text("已勾选 \(checkedCount) 个文件")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                TextEditor(text: $state.commitMessage)
                    .font(.system(size: 12))
                    .frame(height: 58)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )

                HStack {
                    Button("提交 (Commit)") {
                        Task { await appState.performCommit() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        appState.activeRepo == nil ||
                        appState.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        (!appState.isAmend && appState.workingChanges.filter(\.isChecked).isEmpty)
                    )
                    Spacer()
                }
            }
            .padding(8)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }

    private func statusColor(_ status: FileChangeStatus) -> Color {
        switch status {
        case .modified: return .blue
        case .added, .untracked: return .green
        case .deleted: return .red
        case .renamed, .copied: return .orange
        case .unmerged: return .purple
        }
    }
}

// MARK: - Bottom-Middle Git Log + Commit Files

private struct LogPanelView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Git 日志")
                    .font(.caption.weight(.semibold))
                TextField("搜索提交信息 / 哈希 / 作者...", text: $state.logSearchText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            HSplitView {
                CommitLogTableView(
                    commits: appState.filteredCommits,
                    selectedCommitID: $state.selectedCommitID
                ) { hash in
                    Task { await appState.selectCommit(hash: hash) }
                }
                .frame(minWidth: 260)

                VStack(alignment: .leading, spacing: 0) {
                    Text("提交文件 (\(appState.commitFiles.count))")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                    Divider()
                    List(appState.commitFiles) { file in
                        HStack(spacing: 6) {
                            Text(file.status.label)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.secondary)
                            FileIconView(path: file.path)
                            Text(file.path)
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let hash = appState.selectedCommitID {
                                Task { await appState.openCommitDiff(commitHash: hash, file: file) }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
                .frame(minWidth: 150, idealWidth: 190, maxWidth: 280)
            }
        }
    }
}

// MARK: - Right Side-by-Side Editable Diff Workspace

private struct DiffWorkspaceView: View {
    @Environment(AppState.self) private var appState
    @State private var currentHunkIndex: Int = 0
    @State private var scrollToken: Int = 0
    @State private var scrollTarget: SideBySideDiffScrollTarget?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let target = appState.diffTarget {
                    let descriptor = FileTypeIcon.descriptor(for: target.filePath)
                    FileIconView(path: target.filePath)

                    Text(target.filePath)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if descriptor.language != .plain {
                        Text(descriptor.language.displayName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    Text(target.isEditable ? "右侧可编辑工作区" : "历史只读对比")
                        .font(.caption2)
                        .foregroundStyle(target.isEditable ? .green : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4))

                    if let result = appState.diffResult {
                        let stats = diffStats(for: result)
                        if stats.added > 0 || stats.deleted > 0 {
                            HStack(spacing: 4) {
                                if stats.added > 0 {
                                    Text("+\(stats.added)")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.green)
                                }
                                if stats.deleted > 0 {
                                    Text("-\(stats.deleted)")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    }
                } else {
                    Text("Diff 对比视图")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let result = appState.diffResult, !result.hunks.isEmpty {
                    HStack(spacing: 2) {
                        Button {
                            jumpToHunk(offset: -1, in: result.hunks)
                        } label: {
                            Image(systemName: "chevron.up")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help("上一个差异块")

                        Text("\(min(currentHunkIndex + 1, result.hunks.count))/\(result.hunks.count)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 26)

                        Button {
                            jumpToHunk(offset: 1, in: result.hunks)
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help("下一个差异块")
                    }
                }

                if let result = appState.diffResult, !result.hunks.isEmpty,
                   case .workingFile = appState.diffTarget {
                    Menu("回滚代码块 (\(result.hunks.count))") {
                        ForEach(result.hunks) { hunk in
                            Button("回滚 \(hunk.summary)") {
                                Task { await appState.revertHunk(hunk) }
                            }
                        }
                    }
                    .controlSize(.small)
                }

                if appState.hasUnsavedDiffEdits {
                    Button("保存修改") {
                        Task { await appState.saveEditedRightContent() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut("s", modifiers: .command)
                    .help("保存右侧修改 (⌘S)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if let repo = appState.activeRepo, !repo.isGitRepo {
                VStack(spacing: 14) {
                    Spacer()
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                    Text(repo.name)
                        .font(.title3.weight(.semibold))
                    Text(repo.path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("该文件夹尚未初始化为 Git 仓库")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await appState.initializeGitRepo(for: repo.id) }
                    } label: {
                        Label("git init 初始化仓库", systemImage: "terminal")
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let result = appState.diffResult, let target = appState.diffTarget {
                SideBySideDiffView(
                    diffResult: result,
                    filePath: target.filePath,
                    isEditable: target.isEditable,
                    scrollTarget: scrollTarget
                ) { updatedText in
                    appState.updateEditedRightContent(updatedText)
                }
                .onChange(of: appState.diffTarget) { _, _ in
                    currentHunkIndex = 0
                    scrollTarget = nil
                }
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                    Text("点击左侧变更文件或底部提交文件查看并排 Diff")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func diffStats(for result: DiffSideResult) -> (added: Int, deleted: Int) {
        if result.hunks.isEmpty {
            return (result.rightHighlights.count, result.leftHighlights.count)
        }
        var added = 0
        var deleted = 0
        for hunk in result.hunks {
            for line in hunk.lines {
                switch line.kind {
                case .added: added += 1
                case .deleted: deleted += 1
                case .context: break
                }
            }
        }
        return (added, deleted)
    }

    private func jumpToHunk(offset: Int, in hunks: [DiffHunk]) {
        guard !hunks.isEmpty else { return }
        let nextIndex = (currentHunkIndex + offset + hunks.count) % hunks.count
        currentHunkIndex = nextIndex
        scrollToken += 1
        let targetLine = max(1, hunks[nextIndex].newStart)
        scrollTarget = SideBySideDiffScrollTarget(line: targetLine, token: scrollToken)
    }
}
