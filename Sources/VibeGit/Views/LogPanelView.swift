import SwiftUI
import AppKit

/// b1: Left-bottom Git panel (header with inline Search/Pull/Push/Fetch, collapsible search bar, commit list).
struct GitLogListPaneView: View {
    @Environment(AppState.self) private var appState
    @FocusState private var isLogSearchFocused: Bool
    @State private var isSearchExpanded: Bool = false

    private var isUnfilteredLog: Bool {
        !appState.isFullHistorySearchActive &&
        appState.logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var shouldShowSearchBar: Bool {
        isSearchExpanded || !isUnfilteredLog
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
            // Row 1: "Git" + branch scope + Search / Pull / Push / Fetch (far right)
            HStack(spacing: 6) {
                Text("Git")
                    .font(XcodeTheme.panelHeader)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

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
                        HStack(spacing: 3) {
                            Text(logBranchScopeTitle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                .fill(XcodeTheme.controlFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                .strokeBorder(XcodeTheme.controlBorder, lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(maxWidth: 108, alignment: .leading)
                    .instantTooltip("切换查看当前分支、所有分支或指定分支的提交历史")
                    .onAppear {
                        if appState.branches.isEmpty {
                            Task { await appState.loadBranches() }
                        }
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 2) {
                        IslandIconButton(
                            systemImage: "magnifyingglass",
                            isActive: shouldShowSearchBar,
                            helpText: appState.shortcutManager.tooltip("筛选提交", for: .searchLog)
                        ) {
                            toggleSearchBar()
                        }

                        IslandIconButton(
                            systemImage: "arrow.down",
                            badgeCount: repo.aheadBehind.behind,
                            helpText: appState.shortcutManager.tooltip("Pull (git pull)", for: .pull)
                        ) {
                            Task { await appState.pullActiveRepo() }
                        }
                        .disabled(appState.isRemoteOperating)

                        IslandIconButton(
                            systemImage: "arrow.up",
                            badgeCount: repo.aheadBehind.ahead,
                            helpText: appState.shortcutManager.tooltip("Push (git push)", for: .push)
                        ) {
                            Task { await appState.pushActiveRepo() }
                        }
                        .disabled(appState.isRemoteOperating)

                        IslandIconButton(
                            systemImage: "arrow.triangle.2.circlepath",
                            helpText: appState.shortcutManager.tooltip("Fetch (git fetch --all --prune)", for: .fetch)
                        ) {
                            Task { await appState.fetchActiveRepo() }
                        }
                        .disabled(appState.isRemoteOperating)
                    }
                } else {
                    Spacer()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(XcodeTheme.islandHeaderSurface)

            IslandDivider()

            // Collapsible Search Bar (expanded on demand via the search icon or shortcut)
            if shouldShowSearchBar {
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)

                        TextField("筛选提交 / 哈希 / 作者...", text: $state.logSearchText)
                            .textFieldStyle(.plain)
                            .font(XcodeTheme.toolbarControl)
                            .focused($isLogSearchFocused)
                            .onSubmit {
                                Task { await appState.searchFullHistory() }
                            }

                        if !appState.logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("全量") {
                                Task { await appState.searchFullHistory() }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(XcodeTheme.brandAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(XcodeTheme.selectionFill)
                            )
                            .fixedSize()
                            .instantTooltip("使用 git log --grep 在完整历史中按需搜索")
                        }

                        Button {
                            closeAndClearSearch()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .instantTooltip("关闭并清除筛选")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .fill(XcodeTheme.islandSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .strokeBorder(
                                isLogSearchFocused ? XcodeTheme.brandAccent.opacity(0.8) : XcodeTheme.controlBorder,
                                lineWidth: isLogSearchFocused ? 1.25 : 1
                            )
                    )

                    Text("\(appState.filteredCommits.count)")
                        .font(XcodeTheme.monoBadge)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .instantTooltip("匹配的提交条数")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(XcodeTheme.islandHeaderSurface.opacity(0.65))
                .transition(.move(edge: .top).combined(with: .opacity))

                IslandDivider()
            }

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
                    IslandDivider()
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
                            .foregroundStyle(XcodeTheme.brandAccent)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(XcodeTheme.islandHeaderSurface)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.16), value: shouldShowSearchBar)
        .onChange(of: appState.logSearchFocusToken) { _, _ in
            isSearchExpanded = true
            DispatchQueue.main.async {
                isLogSearchFocused = true
            }
        }
    }

    private func toggleSearchBar() {
        if shouldShowSearchBar {
            closeAndClearSearch()
        } else {
            isSearchExpanded = true
            DispatchQueue.main.async {
                isLogSearchFocused = true
            }
        }
    }

    private func closeAndClearSearch() {
        isLogSearchFocused = false
        isSearchExpanded = false
        if appState.isFullHistorySearchActive {
            Task { await appState.clearFullHistorySearch() }
        } else {
            appState.logSearchText = ""
        }
    }
}

/// b2 + b3: Right-bottom Commit Changed Files + Commit Detail split pane (two floating islands).
struct CommitDetailSplitPaneView: View {
    @Environment(AppState.self) private var appState
    @State private var commitFilesViewMode: FileListViewMode = .tree
    @State private var dragStartFraction: CGFloat?
    @State private var isHoveringSplitter = false

    private var selectedCommitFilePath: String? {
        if case let .commitFile(_, file) = appState.diffTarget {
            return file.path
        }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(460, geo.size.width)
            let b2Width = min(max(180, floor(totalWidth * appState.b2WidthFraction)), totalWidth - 260)

            HStack(spacing: 0) {
                // b2: Changed Files Tree Island
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text("变更文件 (\(appState.commitFiles.count))")
                            .font(XcodeTheme.panelHeader)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer()
                        HStack(spacing: 2) {
                            ForEach(FileListViewMode.allCases, id: \.self) { mode in
                                IslandIconButton(
                                    systemImage: mode.systemImage,
                                    isActive: commitFilesViewMode == mode,
                                    helpText: mode.helpText
                                ) {
                                    commitFilesViewMode = mode
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(XcodeTheme.islandHeaderSurface)

                    IslandDivider()

                    if appState.commitFiles.isEmpty {
                        VStack(spacing: 8) {
                            Spacer()
                            Image(systemName: "doc.plaintext")
                                .font(.system(size: 18, weight: .light))
                                .foregroundStyle(.tertiary)
                            Text(appState.selectedCommitID == nil ? "未选择提交" : "该提交无文件变更")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(XcodeTheme.islandSurface)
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
                .islandCard()

                // Draggable transparent gap splitter between b2 and b3
                ZStack {
                    Color.clear
                    if isHoveringSplitter || dragStartFraction != nil {
                        Capsule()
                            .fill(XcodeTheme.brandAccent.opacity(0.45))
                            .frame(width: 2.5, height: 36)
                    }
                }
                .frame(width: XcodeTheme.islandGap)
                .contentShape(Rectangle())
                .onHover { hovering in
                    isHoveringSplitter = hovering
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
                            appState.b2WidthFraction = min(max(next, 0.22), 0.65)
                        }
                        .onEnded { _ in
                            dragStartFraction = nil
                            appState.persistLayoutMetrics()
                        }
                )

                // b3: Full Multiline Commit Detail Island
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
                .islandCard()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
