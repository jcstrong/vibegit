import SwiftUI

struct LogPanelView: View {
    @Environment(AppState.self) private var appState
    @State private var commitFilesViewMode: FileListViewMode = .tree
    @FocusState private var isLogSearchFocused: Bool

    private var selectedCommitFilePath: String? {
        if case let .commitFile(_, file) = appState.diffTarget {
            return file.path
        }
        return nil
    }

    private var isUnfilteredLog: Bool {
        !appState.isFullHistorySearchActive &&
        appState.logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Git 日志")
                    .font(XcodeTheme.panelHeader)

                TextField("筛选提交信息 / 哈希 / 作者...", text: $state.logSearchText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(maxWidth: 320)
                    .focused($isLogSearchFocused)
                    .onSubmit {
                        Task { await appState.searchFullHistory() }
                    }
                    .onChange(of: appState.logSearchFocusToken) { _, _ in
                        isLogSearchFocused = true
                    }

                if !appState.logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("搜全量历史") {
                        Task { await appState.searchFullHistory() }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help("使用 git log --grep 在完整历史中按需搜索")
                }

                if appState.isFullHistorySearchActive {
                    Button {
                        Task { await appState.clearFullHistorySearch() }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("清除全量历史搜索")
                }

                Spacer()

                if !appState.commits.isEmpty {
                    HStack(spacing: 10) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(XcodeTheme.logUnpushedLegendColor)
                                .frame(width: 10, height: 10)
                            Text(appState.unpushedCommitHashes.isEmpty ? "未 Push" : "未 Push (\(appState.unpushedCommitHashes.count))")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(XcodeTheme.logPushedLegendColor)
                                .frame(width: 10, height: 10)
                            Text("已 Push")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.trailing, 4)
                }

                Text("\(appState.filteredCommits.count) 条提交")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // Full-width 3-column horizontal split: Commit Table (50%) | Changed Files (23%) | Commit Detail (27%)
            PersistentThreeSplitView(
                axis: .horizontal,
                autosaveName: "log.threeColumns",
                resetToken: appState.layoutResetToken,
                firstSpec: SplitPaneSpec(
                    minSize: 260,
                    defaultSizing: .fraction(0.50),
                    holdingPriority: .defaultLow
                ),
                secondSpec: SplitPaneSpec(
                    minSize: 170,
                    defaultSizing: .fraction(0.23),
                    holdingPriority: .defaultHigh
                ),
                thirdSpec: SplitPaneSpec(
                    minSize: 180,
                    defaultSizing: .flexible,
                    holdingPriority: .defaultHigh
                )
            ) {
                // Left (50%): Paginated Commit Table
                VStack(spacing: 0) {
                    CommitLogTableView(
                        commits: appState.filteredCommits,
                        unpushedCommitHashes: appState.unpushedCommitHashes,
                        selectedCommitID: appState.selectedCommitID,
                        selectionSyncToken: appState.selectionSyncToken,
                        canUndoHeadCommit: isUnfilteredLog,
                        onSelectCommit: { hash in
                            appState.requestNavigationWithUnsavedGuard {
                                await appState.selectCommit(hash: hash)
                            }
                        },
                        onUndoHeadCommit: { commit in
                            appState.requestUndoLastCommit(commit)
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
            } second: {
                // Middle (23%): Changed Files Tree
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
            } third: {
                // Right (27%): Full Multiline Commit Detail
                CommitDetailView(
                    detail: appState.selectedCommitDetail,
                    isLoading: appState.isLoadingCommitDetail
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
