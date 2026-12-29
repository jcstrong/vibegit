import SwiftUI
import AppKit

struct CommitPanelView: View {
    @Environment(AppState.self) private var appState
    @State private var viewMode: FileListViewMode = .tree
    @State private var showSessionFilterPopover: Bool = false
    @FocusState private var isCommitMessageFocused: Bool

    private var selectedWorkingPath: String? {
        if case let .workingFile(file) = appState.diffTarget {
            return file.path
        }
        return nil
    }

    private var subjectLineLength: Int {
        let firstLine = appState.commitMessage.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return firstLine.count
    }

    private var subjectCounterColor: Color {
        if subjectLineLength > 72 { return .red }
        if subjectLineLength > 50 { return .orange }
        return .secondary
    }

    private var sessionFilterHelpText: String {
        if appState.activeRepo?.isRemote == true {
            return "SSH 远程仓库暂不支持按 Session 筛选"
        }
        let count = appState.sessionFilterMatches.count
        if count >= 2 {
            return "检测到 \(count) 个关联 Session 的未提交改动（点击筛选或依次提交）"
        }
        if count == 1 {
            return "按 Session 筛选文件（当前检测到 1 个关联 Session）"
        }
        return "按 Session 筛选文件"
    }

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("提交 (\(appState.committableWorkingChanges.count))")
                    .font(XcodeTheme.panelHeader)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    ForEach(FileListViewMode.allCases, id: \.self) { mode in
                        IslandIconButton(
                            systemImage: mode.systemImage,
                            isActive: viewMode == mode,
                            helpText: mode.helpText
                        ) {
                            viewMode = mode
                        }
                    }
                }

                IslandIconButton(
                    systemImage: "square.stack.3d.up",
                    badgeCount: appState.hasMultipleUncommittedSessions ? appState.sessionFilterMatches.count : 0,
                    isActive: showSessionFilterPopover || appState.hasMultipleUncommittedSessions,
                    helpText: sessionFilterHelpText
                ) {
                    let willShow = !showSessionFilterPopover
                    if willShow && appState.sessionFilterMatches.isEmpty {
                        appState.isScanningSessionFilter = true
                    }
                    showSessionFilterPopover = willShow
                    if willShow {
                        let showSpinner = appState.sessionFilterMatches.isEmpty
                        Task { await appState.scanSessionsForWorkingChanges(showLoadingIndicator: showSpinner) }
                    }
                }
                .disabled(
                    appState.activeRepo?.isGitRepo != true ||
                    appState.activeRepo?.isRemote == true ||
                    appState.committableWorkingChanges.isEmpty
                )
                .ideaDropdownPopover(isPresented: $showSessionFilterPopover) {
                    SessionFilterPopoverView(isPresented: $showSessionFilterPopover)
                        .environment(appState)
                }

                Button("全选") { appState.setAllChecked(true) }
                    .buttonStyle(.borderless)
                    .font(XcodeTheme.toolbarControl)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Button("全不选") { appState.setAllChecked(false) }
                    .buttonStyle(.borderless)
                    .font(XcodeTheme.toolbarControl)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(XcodeTheme.islandHeaderSurface)

            IslandDivider()

            if appState.hasMergeConflicts {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(appState.unmergedConflictPaths.isEmpty
                             ? "Cherry-Pick 存在冲突"
                             : "存在 \(appState.unmergedConflictPaths.count) 个冲突文件")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                    }

                    HStack(spacing: 6) {
                        AgentActionButton(
                            title: "交给 Agent 解决",
                            systemImage: AgentTaskKind.conflictResolution.systemImage,
                            isRunning: false,
                            style: .errorAction,
                            helpText: "在终端中调用 Agent 协助解决当前冲突（仅应用更改，不自动提交）",
                            onCopyPrompt: { appState.copyConflictResolutionPrompt() },
                            onOpenSettings: { appState.openSettings(tab: .agent) }
                        ) {
                            appState.resolveConflictsWithAgent()
                        }

                        Spacer()

                        if appState.isCherryPickInProgress {
                            Button("继续") {
                                Task { await appState.continueCherryPick() }
                            }
                            .controlSize(.mini)
                            .buttonStyle(.borderedProminent)
                            .disabled(appState.isCherryPicking)
                            .help("解决冲突后暂存并执行 git cherry-pick --continue")

                            Button("中止") {
                                Task { await appState.abortCherryPick() }
                            }
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                            .disabled(appState.isCherryPicking)
                            .help("执行 git cherry-pick --abort 放弃本次 Cherry-Pick")
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.11))

                IslandDivider()
            }

            PersistentSplitView(
                axis: .vertical,
                autosaveName: "commit.treeComposer",
                resetToken: appState.layoutResetToken,
                firstSpec: SplitPaneSpec(
                    minSize: 100,
                    defaultSizing: .flexible,
                    holdingPriority: .defaultLow
                ),
                secondSpec: SplitPaneSpec(
                    minSize: 135,
                    maxSize: 360,
                    defaultSizing: .fixed(160),
                    holdingPriority: .defaultHigh
                )
            ) {
                // Top: Working tree changes (~68% by default, absorbs extra vertical height)
                Group {
                    if appState.activeRepo?.isGitRepo == false {
                        VStack(spacing: 10) {
                            Spacer()
                            ZStack {
                                Circle()
                                    .fill(Color.orange.opacity(0.12))
                                    .frame(width: 40, height: 40)
                                Image(systemName: "folder.badge.questionmark")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(.orange)
                            }
                            Text("尚未初始化 Git 仓库")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Text("可在右侧面板点击 git init 进行初始化")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(XcodeTheme.islandSurface)
                    } else if appState.workingChanges.isEmpty {
                        VStack(spacing: 10) {
                            Spacer()
                            ZStack {
                                Circle()
                                    .fill(XcodeTheme.brandAccent.opacity(0.10))
                                    .frame(width: 42, height: 42)
                                Image(systemName: "checkmark.circle")
                                    .font(.system(size: 19, weight: .medium))
                                    .foregroundStyle(XcodeTheme.brandAccent)
                            }
                            Text("工作区干净")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Text("暂无未提交的更改")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(XcodeTheme.islandSurface)
                    } else {
                        ChangeFileTreeView(
                            files: appState.workingChanges,
                            viewMode: viewMode,
                            isWorkingTree: true,
                            selectedFilePath: selectedWorkingPath,
                            installedEditors: appState.installedEditors,
                            defaultEditorName: appState.defaultExternalEditor.name,
                            excludedPaths: appState.excludedVersionPaths,
                            onSelectFile: { file in
                                appState.requestDiffPreviewNavigationWithUnsavedGuard(targetPath: file.path) {
                                    await appState.openWorkingDiff(for: file)
                                }
                            },
                            onDoubleClickFile: { file in
                                guard file.status != .deleted else { return }
                                if appState.doubleClickOpensExternal {
                                    appState.openInExternalEditor(relativePath: file.path)
                                } else {
                                    let mode: DiffDisplayMode = FileTypeIcon.descriptor(for: file.path).language == .markdown ? .rendered : .sourceOnly
                                    Task {
                                        await appState.openWorkingDiff(
                                            for: file,
                                            preferredMode: mode,
                                            openAsSourceTab: true,
                                            autoScrollToDiff: false
                                        )
                                    }
                                }
                            },
                            onOpenInBuiltInEditor: { file in
                                guard file.status != .deleted else { return }
                                let mode: DiffDisplayMode = FileTypeIcon.descriptor(for: file.path).language == .markdown ? .rendered : .sourceOnly
                                Task {
                                    await appState.openWorkingDiff(
                                        for: file,
                                        preferredMode: mode,
                                        openAsSourceTab: true,
                                        autoScrollToDiff: false
                                    )
                                }
                            },
                            onOpenInExternalEditor: { file, editor in
                                appState.openInExternalEditor(relativePath: file.path, editor: editor)
                            },
                            onRevealInFinder: { file in
                                appState.revealInFinder(relativePath: file.path)
                            },
                            onToggleFileCheck: { path in
                                appState.toggleFileCheck(path: path)
                            },
                            onSetPathsChecked: { paths, checked in
                                appState.setPathsChecked(paths, checked: checked)
                            },
                            onDiscardFile: { file in
                                appState.requestDiscardFile(file)
                            },
                            onMoveFilesToZone: { paths, sourceZone, targetZone in
                                Task {
                                    await appState.moveWorkingFiles(paths, from: sourceZone, to: targetZone)
                                }
                            }
                        )
                    }
                }
            } second: {
                // Bottom: Compact resizable multiline commit composer (~160pt default)
                VStack(alignment: .leading, spacing: 6) {
                    let checkedCount = appState.committableWorkingChanges.filter(\.isChecked).count
                    HStack(spacing: 6) {
                        Toggle("Amend", isOn: Binding(
                            get: { appState.isAmend },
                            set: { appState.setAmend($0) }
                        ))
                        .toggleStyle(.checkbox)
                        .font(XcodeTheme.toolbarControl)
                        .help(appState.shortcutManager.tooltip("修正最近一次提交 (git commit --amend)", for: .toggleAmend))

                        AgentActionButton(
                            title: "生成",
                            systemImage: AgentTaskKind.commitMessage.systemImage,
                            isRunning: appState.isGeneratingCommitMessage,
                            style: .standard,
                            helpText: appState.shortcutManager.tooltip("根据已勾选的变更生成 Git 提交信息", for: .generateCommitMessage),
                            onCopyPrompt: { appState.copyCommitMessagePrompt() },
                            onOpenSettings: { appState.openSettings(tab: .agent) }
                        ) {
                            appState.generateCommitMessage()
                        }
                        .disabled(
                            !appState.isGeneratingCommitMessage &&
                            (appState.activeRepo == nil || (!appState.isAmend && checkedCount == 0))
                        )

                        Spacer()

                        if subjectLineLength > 0 {
                            Text("\(subjectLineLength)字")
                                .font(XcodeTheme.monoBadge)
                                .foregroundStyle(subjectCounterColor)
                                .help("首行摘要字符数（建议 50~72 字符以内）")
                        }

                        Text("已选 \(checkedCount)")
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.secondary)
                    }

                    TextEditor(text: $state.commitMessage)
                        .font(XcodeTheme.commitInputFont(codeFontSize: appState.editorFontSize))
                        .lineSpacing(3)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(XcodeTheme.islandSurface)
                        .clipShape(RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous))
                        .frame(minHeight: 68, maxHeight: .infinity)
                        .overlay(
                            RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                .stroke(XcodeTheme.controlBorder, lineWidth: 1)
                        )
                        .focused($isCommitMessageFocused)
                        .onChange(of: appState.commitMessageFocusToken) { _, _ in
                            isCommitMessageFocused = true
                        }

                    HStack(spacing: 6) {
                        Button("提交") {
                            Task { await appState.performCommit() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(XcodeTheme.brandAccent)
                        .controlSize(.small)
                        .disabled(!appState.canCommit)
                        .help(appState.shortcutManager.tooltip("提交已勾选更改（提交信息为空时自动生成并提交）", for: .commit))

                        Button("提交并推送") {
                            Task { await appState.performCommitAndPush() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!appState.canCommit || appState.isRemoteOperating)
                        .help(appState.shortcutManager.tooltip("提交并推送到远程（提交信息为空时自动生成并提交）", for: .commitAndPush))

                        Spacer()
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(XcodeTheme.islandHeaderSurface)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SessionFilterPopoverView: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool
    @State private var isSequentialCommitHovered: Bool = false
    @State private var isUnattributedHovered: Bool = false

    private var unattributedPaths: Set<String> {
        appState.unattributedWorkingPaths
    }

    private var canSequentialCommit: Bool {
        !appState.sessionFilterMatches.isEmpty &&
        !appState.isCommitting &&
        !appState.isGeneratingCommitMessage &&
        !appState.isBatchCommittingBySession &&
        !appState.hasMergeConflicts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if appState.isScanningSessionFilter && appState.sessionFilterMatches.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.8)
                    Text("正在扫描关联 Session...")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            } else if appState.sessionFilterMatches.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("未检测到关联的 Session")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)

                    if !unattributedPaths.isEmpty {
                        Text("当前 \(unattributedPaths.count) 个未提交文件暂无会话编辑记录（如手动修改、删除或构建产物）")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            appState.applyUnattributedFilesFilter()
                            isPresented = false
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark.square")
                                    .font(.system(size: 11))
                                Text("勾选全部 \(unattributedPaths.count) 个未归属文件")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(XcodeTheme.brandAccent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                                    .fill(isUnattributedHovered ? XcodeTheme.rowHoverFill : XcodeTheme.brandAccent.opacity(0.08))
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { isUnattributedHovered = $0 }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(appState.sessionFilterMatches) { match in
                            SessionFilterRowView(match: match) {
                                appState.applySessionFilter(match)
                                isPresented = false
                            }
                        }

                        if !unattributedPaths.isEmpty {
                            Button {
                                appState.applyUnattributedFilesFilter()
                                isPresented = false
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.questionmark")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 14)

                                    Text("未归属文件")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.secondary)

                                    Text("· \(unattributedPaths.count) 个文件")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .fixedSize()

                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                                        .fill(isUnattributedHovered ? XcodeTheme.rowHoverFill : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { isUnattributedHovered = $0 }
                            .help("勾选当前未匹配到任何 Session 的未提交文件")
                        }
                    }
                }
                .frame(maxHeight: 260)

                IslandDivider()
                    .padding(.vertical, 4)

                Button {
                    isPresented = false
                    Task { await appState.performSequentialCommitBySessions() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(canSequentialCommit ? XcodeTheme.brandAccent : .secondary)
                            .frame(width: 14)

                        Text("按 Session 依次提交")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(canSequentialCommit ? Color.primary : .secondary)

                        Spacer(minLength: 4)

                        Text("\(appState.sessionFilterMatches.count) 次")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                            .fill(isSequentialCommitHovered && canSequentialCommit ? XcodeTheme.rowHoverFill : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSequentialCommit)
                .onHover { isSequentialCommitHovered = $0 }
                .help("按时间顺序依次为每个 Session 自动生成提交信息并提交其对应文件")
            }
        }
        .padding(6)
        .frame(minWidth: 280, maxWidth: 380, alignment: .leading)
    }
}

private struct SessionFilterRowView: View {
    let match: SessionFileMatch
    let onSelect: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 6) {
                Image(systemName: match.session.source.systemImage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)

                Text(match.session.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text("· \(match.matchedCount) 个文件")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                if match.overlappingCount > 0 {
                    Text("含 \(match.overlappingCount) 个重叠")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.12))
                        .clipShape(Capsule())
                        .fixedSize()
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                    .fill(isHovered ? XcodeTheme.rowHoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("\(match.providerDisplayName) · \(match.session.title)\n命中 \(match.matchedCount) 个未提交文件" + (match.overlappingCount > 0 ? "（含 \(match.overlappingCount) 个与其他会话重叠）" : ""))
    }
}
