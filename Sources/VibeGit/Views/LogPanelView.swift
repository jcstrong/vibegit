import SwiftUI
import AppKit

/// b1: Left-bottom Git panel (header with inline Fetch/Pull/Push, search/legend subbar, commit list).
struct GitLogListPaneView: View {
    @Environment(AppState.self) private var appState
    @FocusState private var isLogSearchFocused: Bool

    private var isUnfilteredLog: Bool {
        !appState.isFullHistorySearchActive &&
        appState.logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var logBranchScopeTitle: String {
        switch appState.logBranchScope {
        case .currentBranch:
            return "当前分支"
        case .allBranches:
            return "所有分支"
        case .branch(let name):
            return name
        }
    }

    private var localBranches: [BranchInfo] {
        appState.branches.filter { !$0.isRemote }
    }

    private var remoteBranches: [BranchInfo] {
        appState.branches.filter(\.isRemote)
    }

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            // Row 1: "Git" + branch scope + inline Fetch / Pull / Push
            HStack(spacing: 4) {
                Text("Git")
                    .font(XcodeTheme.panelHeader)

                if let repo = appState.activeRepo, repo.isGitRepo {
                    Menu {
                        Button {
                            Task { await appState.setLogBranchScope(.currentBranch) }
                        } label: {
                            if appState.logBranchScope == .currentBranch {
                                Label("当前分支", systemImage: "checkmark")
                            } else {
                                Text("当前分支")
                            }
                        }

                        Button {
                            Task { await appState.setLogBranchScope(.allBranches) }
                        } label: {
                            if appState.logBranchScope == .allBranches {
                                Label("所有分支 (--all)", systemImage: "checkmark")
                            } else {
                                Text("所有分支 (--all)")
                            }
                        }

                        if !localBranches.isEmpty {
                            Divider()
                            Section("本地分支") {
                                ForEach(localBranches) { branch in
                                    Button {
                                        Task { await appState.setLogBranchScope(.branch(branch.name)) }
                                    } label: {
                                        if appState.logBranchScope == .branch(branch.name) {
                                            Label(branch.name, systemImage: "checkmark")
                                        } else {
                                            Text(branch.name)
                                        }
                                    }
                                }
                            }
                        }

                        if !remoteBranches.isEmpty {
                            Divider()
                            Section("远程分支") {
                                ForEach(remoteBranches) { branch in
                                    Button {
                                        Task { await appState.setLogBranchScope(.branch(branch.name)) }
                                    } label: {
                                        if appState.logBranchScope == .branch(branch.name) {
                                            Label(branch.name, systemImage: "checkmark")
                                        } else {
                                            Text(branch.name)
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(logBranchScopeTitle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .font(.system(size: 10.5))
                    }
                    .controlSize(.mini)
                    .menuStyle(.borderedButton)
                    .frame(maxWidth: 92)
                    .help("切换查看当前分支、所有分支或指定分支的提交历史")
                    .onAppear {
                        if appState.branches.isEmpty {
                            Task { await appState.loadBranches() }
                        }
                    }

                    Spacer(minLength: 2)

                    HStack(spacing: 3) {
                        Button {
                            Task { await appState.fetchActiveRepo() }
                        } label: {
                            Text("↻ Fetch")
                                .font(.system(size: 10.5))
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                        .disabled(appState.isRemoteOperating)
                        .help(appState.shortcutManager.tooltip("git fetch --all --prune", for: .fetch))

                        Button {
                            Task { await appState.pullActiveRepo() }
                        } label: {
                            Text(repo.aheadBehind.behind > 0 ? "↓ Pull(\(repo.aheadBehind.behind))" : "↓ Pull")
                                .font(.system(size: 10.5))
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                        .disabled(appState.isRemoteOperating)
                        .help(appState.shortcutManager.tooltip("git pull", for: .pull))

                        Button {
                            Task { await appState.pushActiveRepo() }
                        } label: {
                            Text(repo.aheadBehind.ahead > 0 ? "↑ Push(\(repo.aheadBehind.ahead))" : "↑ Push")
                                .font(.system(size: 10.5))
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                        .disabled(appState.isRemoteOperating)
                        .help(appState.shortcutManager.tooltip("git push", for: .push))
                    }
                } else {
                    Spacer()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // Row 2: Search + Cherry-Pick + Legend + Count
            HStack(spacing: 5) {
                TextField("筛选提交 / 哈希 / 作者...", text: $state.logSearchText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.mini)
                    .focused($isLogSearchFocused)
                    .onSubmit {
                        Task { await appState.searchFullHistory() }
                    }
                    .onChange(of: appState.logSearchFocusToken) { _, _ in
                        isLogSearchFocused = true
                    }

                if !appState.logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("全量") {
                        Task { await appState.searchFullHistory() }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    .help("使用 git log --grep 在完整历史中按需搜索")
                }

                if appState.isFullHistorySearchActive {
                    Button {
                        Task { await appState.clearFullHistorySearch() }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.borderless)
                    .help("清除全量历史搜索")
                }

                if appState.activeRepo?.isGitRepo == true {
                    Button {
                        appState.showCherryPickSheet = true
                    } label: {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.borderless)
                    .disabled(appState.isCherryPicking)
                    .help("输入提交 Hash 或引用并将其 Cherry-Pick 到当前分支")
                }

                if !appState.commits.isEmpty {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(XcodeTheme.logUnpushedLegendColor)
                            .frame(width: 8, height: 8)
                            .help("未 Push 提交")
                        RoundedRectangle(cornerRadius: 2)
                            .fill(XcodeTheme.logPushedLegendColor)
                            .frame(width: 8, height: 8)
                            .help("已 Push 提交")
                    }
                }

                Text("\(appState.filteredCommits.count)")
                    .font(XcodeTheme.monoBadge)
                    .foregroundStyle(.secondary)
                    .help("已显示提交条数")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

            Divider()

            // Commit List
            VStack(spacing: 0) {
                CommitLogTableView(
                    commits: appState.filteredCommits,
                    unpushedCommitHashes: appState.unpushedCommitHashes,
                    selectedCommitID: appState.selectedCommitID,
                    selectionSyncToken: appState.selectionSyncToken,
                    canUndoHeadCommit: isUnfilteredLog && appState.logBranchScope == .currentBranch,
                    onSelectCommit: { hash in
                        appState.handleCommitClick(hash: hash)
                    },
                    onUndoHeadCommit: { commit in
                        appState.requestUndoLastCommit(commit)
                    },
                    onCherryPickCommit: { commit, noCommit in
                        appState.requestCherryPick(commit, noCommit: noCommit)
                    },
                    onNearBottom: {
                        Task { await appState.loadMoreCommits() }
                    }
                )

                if appState.isLoadingMoreCommits || appState.hasMoreCommits {
                    Divider()
                    HStack(spacing: 6) {
                        if appState.isLoadingMoreCommits {
                            ProgressView()
                                .controlSize(.mini)
                            Text("正在加载更多提交...")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("已加载 \(appState.commits.count) 条提交")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("加载更多") {
                                Task { await appState.loadMoreCommits() }
                            }
                            .buttonStyle(.borderless)
                            .font(XcodeTheme.sidebarSecondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(nsColor: .controlBackgroundColor))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// b2 + b3: Right-bottom Commit Changed Files + Commit Detail split pane.
struct CommitDetailSplitPaneView: View {
    @Environment(AppState.self) private var appState
    @State private var commitFilesViewMode: FileListViewMode = .tree
    @State private var dragStartFraction: CGFloat?

    private var selectedCommitFilePath: String? {
        if case let .commitFile(_, file) = appState.diffTarget {
            return file.path
        }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(400, geo.size.width)
            let b2Width = min(max(180, floor(totalWidth * appState.b2WidthFraction)), totalWidth - 220)

            HStack(spacing: 0) {
                // b2: Changed Files Tree
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("变更文件 (\(appState.commitFiles.count))")
                            .font(XcodeTheme.panelHeader)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $commitFilesViewMode) {
                            ForEach(FileListViewMode.allCases, id: \.self) { mode in
                                Image(systemName: mode.systemImage)
                                    .help(mode.helpText)
                                    .tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.mini)
                        .frame(width: 52)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(nsColor: .controlBackgroundColor))

                    Divider()

                    if appState.commitFiles.isEmpty {
                        VStack {
                            Spacer()
                            Text(appState.selectedCommitID == nil ? "未选择提交" : "该提交无文件变更")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .textBackgroundColor))
                    } else {
                        ChangeFileTreeView(
                            files: appState.commitFiles,
                            viewMode: commitFilesViewMode,
                            isWorkingTree: false,
                            selectedFilePath: selectedCommitFilePath,
                            installedEditors: appState.installedEditors,
                            defaultEditorName: appState.defaultExternalEditor.name,
                            onSelectFile: { file in
                                if let hash = appState.selectedCommitID {
                                    appState.requestNavigationWithUnsavedGuard {
                                        await appState.openCommitDiff(commitHash: hash, file: file)
                                    }
                                }
                            },
                            onDoubleClickFile: { file in
                                appState.openWorkingCopyFromHistory(file: file)
                            },
                            onOpenInBuiltInEditor: { file in
                                appState.openWorkingCopyFromHistory(file: file)
                            },
                            onOpenInExternalEditor: { file, editor in
                                appState.openInExternalEditor(relativePath: file.path, editor: editor)
                            },
                            onRevealInFinder: { file in
                                appState.revealInFinder(relativePath: file.path)
                            },
                            onOpenWorkingCopy: { file in
                                appState.openWorkingCopyFromHistory(file: file)
                            }
                        )
                    }
                }
                .frame(width: b2Width)

                // Draggable vertical splitter between b2 and b3
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
                    .overlay(
                        Color.clear
                            .frame(width: 7)
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                if hovering {
                                    NSCursor.resizeLeftRight.push()
                                } else {
                                    NSCursor.pop()
                                }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { value in
                                        let base = dragStartFraction ?? appState.b2WidthFraction
                                        if dragStartFraction == nil {
                                            dragStartFraction = base
                                        }
                                        let next = base + value.translation.width / totalWidth
                                        appState.b2WidthFraction = min(max(next, 0.22), 0.70)
                                    }
                                    .onEnded { _ in
                                        dragStartFraction = nil
                                        appState.persistLayoutMetrics()
                                    }
                            )
                    )

                // b3: Full Multiline Commit Detail
                CommitDetailView(
                    detail: appState.selectedCommitDetail,
                    isLoading: appState.isLoadingCommitDetail,
                    onCherryPick: { detail, noCommit in
                        appState.requestCherryPick(detail: detail, noCommit: noCommit)
                    },
                    onClose: {
                        appState.closeCommitDetailPane()
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
