import SwiftUI

struct DiffWorkspaceView: View {
    @Environment(AppState.self) private var appState
    @Environment(AppCoordinator.self) private var coordinator: AppCoordinator?
    @State private var currentHunkIndex: Int = 0
    @State private var scrollToken: Int = 0
    @State private var scrollTarget: SideBySideDiffScrollTarget?
    @State private var tabFrames: [UUID: CGRect] = [:]
    @State private var draggingTabID: UUID?

    private var overlayTerminalTabs: [TerminalTab] {
        appState.terminalManager.tabs(for: appState.activeTerminalRepoKey, pane: .overlay)
    }

    private var selectedOverlayTerminalTab: TerminalTab? {
        appState.terminalManager.selectedTab(for: appState.activeTerminalRepoKey, pane: .overlay)
    }

    private var isActiveTerminalTab: Bool {
        appState.showTerminalOverlay && selectedOverlayTerminalTab != nil
    }

    private var isActiveSourceTab: Bool {
        !isActiveTerminalTab && appState.activeWorkspaceTab?.kind == .sourceFile
    }

    private var isActiveMarkdownDocument: Bool {
        guard let path = appState.diffTarget?.filePath else { return false }
        return FileTypeIcon.descriptor(for: path).language == .markdown
    }

    private var isShowingRenderedMarkdown: Bool {
        isActiveMarkdownDocument && appState.diffDisplayMode == .rendered
    }

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            if !appState.workspaceTabs.isEmpty || !overlayTerminalTabs.isEmpty {
                workspaceTabBar
                IslandDivider()
            }

            if !isActiveSourceTab && !isActiveTerminalTab {
                // Toolbar
                HStack(spacing: 8) {
                if let target = appState.diffTarget {
                    let descriptor = FileTypeIcon.descriptor(for: target.filePath)
                    FileIconView(path: target.filePath)

                    Text(target.filePath)
                        .font(XcodeTheme.monoBadgeBold)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .layoutPriority(0)
                        .help(target.filePath)

                    if appState.hasUnsavedDiffEdits {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 6, height: 6)
                            Text("未保存")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.red)
                        }
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.red.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    if descriptor.language != .plain {
                        Text(descriptor.language.displayName)
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    if let encoding = appState.diffResult?.detectedEncodingName {
                        Text(encoding)
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.orange)
                            .fixedSize()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    if let result = appState.diffResult, result.guardReason == nil {
                        let stats = diffStats(for: result)
                        if stats.added > 0 || stats.deleted > 0 {
                            HStack(spacing: 4) {
                                if stats.added > 0 {
                                    Text("+\(stats.added)")
                                        .font(XcodeTheme.monoBadgeBold)
                                        .foregroundStyle(.green)
                                }
                                if stats.deleted > 0 {
                                    Text("-\(stats.deleted)")
                                        .font(XcodeTheme.monoBadgeBold)
                                        .foregroundStyle(.red)
                                }
                            }
                            .fixedSize()
                        }
                    }
                } else {
                    Text("Diff 与源码编辑视图")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let target = appState.diffTarget {
                    // Display Mode Picker: restrict side-by-side/unified to active diff contexts
                    let modes = appState.availableDiffDisplayModes
                    if modes.count > 1 {
                        Picker("", selection: Binding(
                            get: { appState.diffDisplayMode },
                            set: { appState.setUserDiffDisplayMode($0) }
                        )) {
                            ForEach(modes) { mode in
                                Label(mode.title, systemImage: mode.systemImage)
                                    .tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: modes.count >= 4 ? 228 : (modes.count == 3 ? 176 : 116))
                        .fixedSize()
                        .help(appState.shortcutManager.tooltip("切换显示模式", for: .cycleDiffMode))
                    }

                    // In-file Find, External Editor & Finder buttons
                    if isShowingRenderedMarkdown && !appState.markdownHeadings.isEmpty {
                        markdownTOCMenu
                    }

                    IslandIconButton(
                        systemImage: "magnifyingglass",
                        helpText: appState.shortcutManager.tooltip("文件内搜索", for: .findInFile)
                    ) {
                        appState.openInFileFind()
                    }

                    IslandIconButton(
                        systemImage: "arrow.up.forward.app",
                        helpText: appState.shortcutManager.tooltip("在外部编辑器打开 (\(appState.defaultExternalEditor.name))", for: .openExternalEditor)
                    ) {
                        appState.openInExternalEditor(relativePath: target.filePath)
                    }

                    IslandIconButton(
                        systemImage: "folder",
                        helpText: appState.shortcutManager.tooltip("在 Finder 中显示", for: .revealInFinder)
                    ) {
                        appState.revealInFinder(relativePath: target.filePath)
                    }
                }

                if let result = appState.diffResult, result.guardReason == nil, !result.hunks.isEmpty {
                    HStack(spacing: 2) {
                        IslandIconButton(
                            systemImage: "chevron.up",
                            helpText: appState.shortcutManager.tooltip("上一个差异块", for: .prevHunk)
                        ) {
                            jumpToHunk(offset: -1, in: result.hunks)
                        }

                        Text("\(min(currentHunkIndex + 1, result.hunks.count))/\(result.hunks.count)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 26)

                        IslandIconButton(
                            systemImage: "chevron.down",
                            helpText: appState.shortcutManager.tooltip("下一个差异块", for: .nextHunk)
                        ) {
                            jumpToHunk(offset: 1, in: result.hunks)
                        }
                    }
                }

                if let result = appState.diffResult, result.guardReason == nil, !result.hunks.isEmpty,
                   case .workingFile = appState.diffTarget {
                    Menu("回滚块 (\(result.hunks.count))") {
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
                    .help(appState.shortcutManager.tooltip("保存右侧修改", for: .saveDiff))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(XcodeTheme.islandHeaderSurface)

            IslandDivider()
            }

            // Main Content
            if isActiveTerminalTab, let terminalTab = selectedOverlayTerminalTab {
                TerminalHostRepresentable(
                    terminalView: terminalTab.terminalView,
                    focusRequestToken: appState.terminalManager.focusRequestToken,
                    editorFontSize: appState.editorFontSize,
                    terminalManager: appState.terminalManager
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(XcodeTheme.editorBackgroundColor)
            } else if let repo = appState.activeRepo, !repo.isGitRepo {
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
                if let guardReason = result.guardReason {
                    guardCard(reason: guardReason, filePath: target.filePath, sizeBytes: result.fileSizeBytes)
                } else {
                    VStack(spacing: 0) {
                        if result.isTruncatedPreview {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text("当前为截断只读预览模式（仅加载前 200 KB），已禁用保存以保护原文件。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("在外部编辑器打开") {
                                    appState.openInExternalEditor(relativePath: target.filePath)
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.12))
                            Divider()
                        } else if let encoding = result.detectedEncodingName, target.isEditable {
                            HStack(spacing: 8) {
                                Image(systemName: "info.circle.fill")
                                    .foregroundStyle(.orange)
                                Text("非 UTF-8 文件（\(encoding)）已设为只读以防编码损坏，请使用外部编辑器编辑。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("在外部编辑器打开") {
                                    appState.openInExternalEditor(relativePath: target.filePath)
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.12))
                            Divider()
                        }

                        if appState.externalDiskConflictPath == target.filePath || appState.isViewingExternalConflictDiff {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text("外部进程修改了 \(target.filePath)，请选择如何处理本地修改。")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Button("重新加载") {
                                    Task { await appState.reloadCurrentFileFromDisk() }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                if appState.isViewingExternalConflictDiff {
                                    Button("退出对比") {
                                        appState.exitExternalConflictSideBySide()
                                    }
                                    .controlSize(.small)
                                } else {
                                    Button("双排对比") {
                                        Task { await appState.openExternalConflictSideBySide() }
                                    }
                                    .controlSize(.small)
                                }
                                Button("保留本地") {
                                    appState.keepLocalChangesForExternalConflict()
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.14))
                            Divider()
                        }

                        ZStack(alignment: .topTrailing) {
                            if let conflictResult = appState.externalConflictDiffResult {
                                SideBySideDiffView(
                                    diffResult: conflictResult,
                                    filePath: target.filePath,
                                    isEditable: target.isEditable,
                                    displayMode: .sideBySide,
                                    fontSize: appState.editorFontSize,
                                    clearToken: appState.diffClearToken,
                                    rightContentOverride: appState.editedRightContent,
                                    leftHeaderOverride: "磁盘最新 (外部修改)",
                                    rightHeaderOverride: "本地未保存版本",
                                    scrollTarget: scrollTarget,
                                    findHighlights: appState.inFileFindState.highlightPayload(),
                                    onCaretChanged: { offset in
                                        appState.inFileFindState.lastEditorCaretOffset = offset
                                    },
                                    onRightEditorBlur: nil,
                                    onRevertHunk: nil
                                ) { updatedText in
                                    appState.updateEditedRightContent(updatedText)
                                    if appState.inFileFindState.isPresented {
                                        appState.refreshInFileFind(preserveCurrentLocation: true, scrollToActive: false)
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else if isShowingRenderedMarkdown {
                                MarkdownWorkspacePaneView(
                                    filePath: target.filePath,
                                    isEditable: target.isEditable
                                )
                                .environment(appState)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                SideBySideDiffView(
                                    diffResult: result,
                                    filePath: target.filePath,
                                    isEditable: target.isEditable,
                                    displayMode: appState.diffDisplayMode,
                                    fontSize: appState.editorFontSize,
                                    clearToken: appState.diffClearToken,
                                    rightContentOverride: appState.hasUnsavedDiffEdits ? appState.editedRightContent : nil,
                                    scrollTarget: scrollTarget,
                                    findHighlights: appState.inFileFindState.highlightPayload(),
                                    onCaretChanged: { offset in
                                        appState.inFileFindState.lastEditorCaretOffset = offset
                                    },
                                    onRightEditorBlur: {
                                        appState.autoSaveMarkdownOnBlurIfNeeded()
                                    },
                                    onRevertHunk: target.isEditable ? { hunk in
                                        Task { await appState.revertHunk(hunk) }
                                    } : nil
                                ) { updatedText in
                                    appState.updateEditedRightContent(updatedText)
                                    if appState.inFileFindState.isPresented {
                                        appState.refreshInFileFind(preserveCurrentLocation: true, scrollToActive: false)
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }

                            if appState.inFileFindState.isPresented {
                                InFileFindBarView()
                                    .environment(appState)
                                    .padding(.top, 8)
                                    .padding(.trailing, 14)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                                    .zIndex(20)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    Text("双击工作区文件可直接以标签页打开源码编辑，单击 Diff 自动跳转到差异位置")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if scrollTarget == nil,
               appState.diffAutoJumpToken > 0,
               appState.diffDisplayMode != .sourceOnly {
                scrollToken += 1
                scrollTarget = SideBySideDiffScrollTarget(
                    line: appState.diffAutoJumpRightLine,
                    leftLine: appState.diffAutoJumpLeftLine,
                    token: scrollToken
                )
            }
        }
        .onChange(of: appState.diffTarget) { _, _ in
            currentHunkIndex = 0
            if appState.inFileFindState.isPresented {
                appState.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: true)
            }
        }
        .onChange(of: appState.diffResult) { _, _ in
            if appState.inFileFindState.isPresented {
                appState.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: true)
            }
        }
        .onChange(of: appState.diffDisplayMode) { _, _ in
            if appState.inFileFindState.isPresented {
                appState.refreshInFileFind(preserveCurrentLocation: true, scrollToActive: true)
            }
        }
        .onChange(of: appState.diffAutoJumpToken) { _, _ in
            currentHunkIndex = 0
            scrollToken += 1
            scrollTarget = SideBySideDiffScrollTarget(
                line: appState.diffAutoJumpRightLine,
                leftLine: appState.diffAutoJumpLeftLine,
                token: scrollToken
            )
        }
        .onChange(of: appState.hunkJumpToken) { _, _ in
            if let hunks = appState.diffResult?.hunks, !hunks.isEmpty {
                jumpToHunk(offset: appState.hunkJumpOffset, in: hunks)
            }
        }
        .onChange(of: appState.lineJumpToken) { _, _ in
            scrollToken += 1
            scrollTarget = SideBySideDiffScrollTarget(
                line: appState.lineJumpLine,
                endLine: appState.lineJumpEndLine,
                column: appState.lineJumpColumn,
                matchLength: appState.lineJumpLength,
                token: scrollToken
            )
        }
    }

    @ViewBuilder
    private var workspaceTabBar: some View {
        let fileNameCounts = Dictionary(grouping: appState.workspaceTabs, by: \.fileName)
            .mapValues(\.count)
        let terminalTabs = overlayTerminalTabs
        let activeTerminalID = selectedOverlayTerminalTab?.id

        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(appState.workspaceTabs) { tab in
                            let showDisambiguator = (fileNameCounts[tab.fileName] ?? 0) > 1
                            let showsDiffBadge = appState.isDiffContext(target: tab.target, tabKind: tab.kind)
                            let canDetach = !(appState.isDetachedEditorWindow && appState.workspaceTabs.count <= 1)
                            let canDockToMain = coordinator?.canDockToMainWindow(for: appState) ?? false
                            WorkspaceTabPill(
                                tab: tab,
                                isSelected: !appState.showTerminalOverlay && tab.id == appState.activeWorkspaceTabID,
                                showParentFolder: showDisambiguator,
                                showsDiffBadge: showsDiffBadge,
                                isBeingDragged: draggingTabID == tab.id,
                                canDetach: canDetach,
                                canDockToMain: canDockToMain,
                                onSelect: {
                                    appState.selectWorkspaceTab(id: tab.id)
                                },
                                onDoubleClick: {
                                    if tab.kind == .diffPreview {
                                        appState.promotePreviewTabToSource(id: tab.id)
                                    }
                                },
                                onClose: {
                                    appState.closeWorkspaceTab(id: tab.id)
                                },
                                onCloseOthers: {
                                    appState.closeOtherWorkspaceTabs(keeping: tab.id)
                                },
                                onCloseAll: {
                                    appState.closeAllWorkspaceTabs()
                                },
                                onOpenExternal: {
                                    appState.openInExternalEditor(relativePath: tab.target.filePath)
                                },
                                onRevealInFinder: {
                                    appState.revealInFinder(relativePath: tab.target.filePath)
                                },
                                onDetachToWindow: {
                                    coordinator?.detachTab(tab.id, from: appState)
                                },
                                onDockToMainWindow: {
                                    coordinator?.dockTabToMainWindow(tab.id, from: appState)
                                },
                                onDragChanged: { _ in
                                    handleTabDragChanged(tab: tab, showsDiffBadge: showsDiffBadge)
                                },
                                onDragEnded: { value in
                                    handleTabDragEnded(tab: tab, value: value)
                                }
                            )
                            .background(
                                GeometryReader { proxy in
                                    Color.clear.preference(
                                        key: WorkspaceTabFramesPreferenceKey.self,
                                        value: [tab.id: proxy.frame(in: .named("workspaceTabBar"))]
                                    )
                                }
                            )
                            .id(tab.id)
                        }

                        if !appState.workspaceTabs.isEmpty && !terminalTabs.isEmpty {
                            Divider()
                                .frame(height: 14)
                                .padding(.horizontal, 2)
                        }

                        ForEach(terminalTabs) { tab in
                            WorkspaceTerminalTabPill(
                                tab: tab,
                                isSelected: appState.showTerminalOverlay && tab.id == activeTerminalID,
                                onSelect: {
                                    appState.selectTerminalTab(id: tab.id, pane: .overlay)
                                },
                                onClose: {
                                    appState.closeTerminalTab(id: tab.id, pane: .overlay)
                                },
                                onNewTab: {
                                    appState.createNewTerminalTab(in: .overlay)
                                },
                                onCloseOthers: {
                                    appState.closeOtherTerminalTabs(keeping: tab.id, pane: .overlay)
                                },
                                onCloseAll: {
                                    appState.closeAllTerminalTabs(pane: .overlay)
                                }
                            )
                            .id(tab.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .coordinateSpace(name: "workspaceTabBar")
                    .onPreferenceChange(WorkspaceTabFramesPreferenceKey.self) { frames in
                        tabFrames = frames
                    }
                }
                .onChange(of: appState.activeWorkspaceTabID) { _, newID in
                    if !appState.showTerminalOverlay, let newID {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
                .onChange(of: activeTerminalID) { _, newID in
                    if appState.showTerminalOverlay, let newID {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
                .onChange(of: appState.showTerminalOverlay) { _, showingTerminal in
                    let targetID = showingTerminal ? activeTerminalID : appState.activeWorkspaceTabID
                    if let targetID {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(targetID, anchor: .center)
                        }
                    }
                }
            }

            if isActiveTerminalTab {
                HStack(spacing: 6) {
                    Text(appState.activeRepo?.name ?? "~")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    IslandIconButton(
                        systemImage: "plus",
                        helpText: appState.shortcutManager.tooltip("新建终端标签页", for: .newTerminalTab)
                    ) {
                        appState.createNewTerminalTab(in: .overlay)
                    }
                }
                .padding(.trailing, 8)
            } else if isActiveSourceTab || !terminalTabs.isEmpty {
                HStack(spacing: 6) {
                    if isActiveSourceTab {
                        if isActiveMarkdownDocument {
                            let mdModes = DiffDisplayMode.availableModes(
                                for: appState.diffTarget?.filePath ?? "README.md",
                                supportsDiff: false
                            )
                            Picker("", selection: Binding(
                                get: { appState.diffDisplayMode == .rendered ? .rendered : .sourceOnly },
                                set: { appState.setUserDiffDisplayMode($0) }
                            )) {
                                ForEach(mdModes) { mode in
                                    Label(mode.title, systemImage: mode.systemImage)
                                        .tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 116)
                            .fixedSize()
                            .help("切换 Markdown 预览 / 源码模式")

                            if isShowingRenderedMarkdown && !appState.markdownHeadings.isEmpty {
                                markdownTOCMenu
                            }
                        }

                        if appState.canOpenInFileFind {
                            IslandIconButton(
                                systemImage: "magnifyingglass",
                                helpText: appState.shortcutManager.tooltip("文件内搜索", for: .findInFile)
                            ) {
                                appState.openInFileFind()
                            }
                        }

                        if appState.hasUnsavedDiffEdits {
                            Button("保存") {
                                Task { await appState.saveEditedRightContent() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .help(appState.shortcutManager.tooltip("保存修改", for: .saveDiff))
                        }
                    }

                    if !terminalTabs.isEmpty {
                        IslandIconButton(
                            systemImage: "plus",
                            helpText: appState.shortcutManager.tooltip("新建终端标签页", for: .newTerminalTab)
                        ) {
                            appState.createNewTerminalTab(in: .overlay)
                        }
                    }

                    if appState.isDetachedEditorWindow,
                       (coordinator?.canDockToMainWindow(for: appState) ?? false),
                       let activeID = appState.activeWorkspaceTabID {
                        IslandIconButton(
                            systemImage: "arrow.down.right.and.arrow.up.left",
                            helpText: "移回主窗口"
                        ) {
                            coordinator?.dockTabToMainWindow(activeID, from: appState)
                        }
                    }
                }
                .padding(.trailing, 8)
            } else if appState.isDetachedEditorWindow,
                      (coordinator?.canDockToMainWindow(for: appState) ?? false),
                      let activeID = appState.activeWorkspaceTabID {
                HStack(spacing: 6) {
                    IslandIconButton(
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        helpText: "移回主窗口"
                    ) {
                        coordinator?.dockTabToMainWindow(activeID, from: appState)
                    }
                }
                .padding(.trailing, 8)
            }
        }
        .background(XcodeTheme.islandHeaderSurface)
        .background(TabBarAnchorView(appState: appState))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(
                    coordinator?.tabDropTargetWindowID == appState.windowID
                        ? XcodeTheme.brandAccent
                        : Color.clear,
                    lineWidth: 2
                )
                .allowsHitTesting(false)
        )
    }

    private func handleTabDragChanged(tab: WorkspaceTab, showsDiffBadge: Bool) {
        let screenPoint = NSEvent.mouseLocation
        if draggingTabID != tab.id {
            draggingTabID = tab.id
            WorkspaceTabDragController.shared.beginDrag(
                tab: tab,
                showsDiffBadge: showsDiffBadge,
                at: screenPoint
            )
        }

        let intent = resolveTabDragIntent(for: tab, at: screenPoint)
        WorkspaceTabDragController.shared.updateDrag(at: screenPoint, intent: intent)
    }

    private func handleTabDragEnded(tab: WorkspaceTab, value: DragGesture.Value) {
        let screenPoint = NSEvent.mouseLocation
        let dropTarget = coordinator?.findTabDropTarget(at: screenPoint, excluding: appState)
        let shouldDetach = shouldDetachTab(at: screenPoint)

        WorkspaceTabDragController.shared.endDrag()
        draggingTabID = nil
        coordinator?.tabDropTargetWindowID = nil

        if let dropTarget {
            coordinator?.transferTab(tab.id, from: appState, to: dropTarget)
            return
        }

        if shouldDetach {
            coordinator?.detachTab(tab.id, from: appState, at: screenPoint)
            return
        }

        let sortedIDs = appState.workspaceTabs.map(\.id)
        var targetIndex = 0
        for candidateID in sortedIDs {
            if candidateID == tab.id { continue }
            if let frame = tabFrames[candidateID], value.location.x > frame.midX {
                targetIndex += 1
            }
        }
        appState.moveWorkspaceTab(id: tab.id, toIndex: targetIndex)
    }

    private func resolveTabDragIntent(for tab: WorkspaceTab, at screenPoint: NSPoint) -> TabDragIntent {
        if let target = coordinator?.findTabDropTarget(at: screenPoint, excluding: appState) {
            coordinator?.tabDropTargetWindowID = target.windowID
            let title = target.isDetachedEditorWindow
                ? (target.activeWorkspaceTab?.fileName ?? "编辑器窗口")
                : (target.activeRepo?.name ?? "主窗口")
            return .mergeIntoWindow(title: title)
        }

        coordinator?.tabDropTargetWindowID = nil
        if shouldDetachTab(at: screenPoint) {
            return .detach
        }
        return .reorder
    }

    private func shouldDetachTab(at screenPoint: NSPoint) -> Bool {
        if appState.isDetachedEditorWindow && appState.workspaceTabs.count <= 1 {
            return false
        }
        let windowFrame = appState.hostWindow?.frame
        let isOutsideWindow = windowFrame.map { !$0.contains(screenPoint) } ?? false
        let verticalDistance: CGFloat
        if let tabBarRect = WorkspaceTabDragController.tabBarScreenRect(for: appState) {
            if screenPoint.y < tabBarRect.minY {
                verticalDistance = tabBarRect.minY - screenPoint.y
            } else if screenPoint.y > tabBarRect.maxY {
                verticalDistance = screenPoint.y - tabBarRect.maxY
            } else {
                verticalDistance = 0
            }
        } else {
            verticalDistance = 0
        }
        return isOutsideWindow || verticalDistance > 36
    }

    @ViewBuilder
    private var markdownTOCMenu: some View {
        Menu {
            ForEach(appState.markdownHeadings) { heading in
                Button {
                    appState.scrollMarkdownToHeading(heading)
                } label: {
                    let indent = String(repeating: "  ", count: max(0, heading.level - 1))
                    Text("\(indent)\(heading.text)")
                }
            }
        } label: {
            Label("大纲", systemImage: "list.bullet.indent")
                .font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("文档大纲跳转")
    }

    @ViewBuilder
    private func guardCard(reason: DiffGuardReason, filePath: String, sizeBytes: Int) -> some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: reason == .binary ? "doc.zipper" : "exclamationmark.shield.fill")
                .font(.system(size: 38))
                .foregroundStyle(.orange)

            Text(reason.title)
                .font(.headline)

            Text(filePath)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Text(reason.detailDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if sizeBytes > 0 {
                Text("文件大小：\(ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file))")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 10) {
                Button {
                    appState.openInExternalEditor(relativePath: filePath)
                } label: {
                    Label("用 \(appState.defaultExternalEditor.name) 打开", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    appState.revealInFinder(relativePath: filePath)
                } label: {
                    Label("在 Finder 中显示", systemImage: "folder")
                }
                .buttonStyle(.bordered)

                if reason.canForcePreview {
                    Button {
                        Task { await appState.forcePreviewCurrentDiff() }
                    } label: {
                        Label("强制只读加载（截断前 200KB）", systemImage: "eye")
                    }
                    .buttonStyle(.bordered)
                }
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        let hunk = hunks[nextIndex]
        let rightLine = max(1, hunk.lines.first(where: { $0.kind == .added })?.newLineNumber ?? hunk.newStart)
        let leftLine = max(1, hunk.lines.first(where: { $0.kind == .deleted })?.oldLineNumber ?? hunk.oldStart)
        scrollTarget = SideBySideDiffScrollTarget(line: rightLine, leftLine: leftLine, token: scrollToken)
    }
}

private struct WorkspaceTabFramesPreferenceKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct WorkspaceTabPill: View {
    let tab: WorkspaceTab
    let isSelected: Bool
    let showParentFolder: Bool
    let showsDiffBadge: Bool
    let isBeingDragged: Bool
    let canDetach: Bool
    let canDockToMain: Bool
    let onSelect: () -> Void
    let onDoubleClick: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    let onCloseAll: () -> Void
    let onOpenExternal: () -> Void
    let onRevealInFinder: () -> Void
    let onDetachToWindow: () -> Void
    let onDockToMainWindow: () -> Void
    let onDragChanged: (DragGesture.Value) -> Void
    let onDragEnded: (DragGesture.Value) -> Void

    @State private var isHovering = false
    @State private var lastTapTimestamp: TimeInterval = 0

    private var parentFolderName: String? {
        let dir = (tab.target.filePath as NSString).deletingLastPathComponent
        guard !dir.isEmpty, dir != "." else { return nil }
        return (dir as NSString).lastPathComponent
    }

    private var diffBadgeLabel: String? {
        guard tab.kind == .diffPreview && showsDiffBadge else { return nil }
        switch tab.target {
        case .workingFile:
            return "Diff"
        case let .commitFile(commitHash, _):
            return "Diff · \(String(commitHash.prefix(7)))"
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 4) {
                FileIconView(path: tab.target.filePath)

                if let badge = diffBadgeLabel {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isSelected ? XcodeTheme.brandAccent : .secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(isSelected ? XcodeTheme.brandAccent.opacity(0.14) : Color.secondary.opacity(0.12))
                        )
                        .fixedSize()
                }

                Group {
                    if tab.kind == .diffPreview {
                        Text(tab.fileName)
                            .italic()
                    } else {
                        Text(tab.fileName)
                    }
                }
                .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)

                if showParentFolder, let parentFolderName {
                    Text(parentFolderName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                if tab.hasUnsavedEdits {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                let now = ProcessInfo.processInfo.systemUptime
                let threshold = min(max(NSEvent.doubleClickInterval, 0.2), 0.45)
                if (now - lastTapTimestamp) <= threshold {
                    lastTapTimestamp = 0
                    onDoubleClick()
                } else {
                    lastTapTimestamp = now
                    onSelect()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .named("workspaceTabBar"))
                    .onChanged(onDragChanged)
                    .onEnded(onDragEnded)
            )

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isHovering || isSelected ? .secondary : .tertiary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovering || isSelected ? 1 : 0.45)
            .help("关闭标签页")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                .fill(
                    isSelected
                        ? XcodeTheme.selectionFill
                        : (isHovering ? XcodeTheme.rowHoverFill : XcodeTheme.islandSurface.opacity(0.7))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                .strokeBorder(
                    isSelected ? XcodeTheme.selectionBorder : XcodeTheme.controlBorder.opacity(0.6),
                    lineWidth: 1
                )
        )
        .onHover { hovering in
            isHovering = hovering
        }
        .opacity(isBeingDragged ? 0.35 : 1.0)
        .help(tab.target.filePath)
        .contextMenu {
            if tab.kind == .diffPreview, case let .workingFile(file) = tab.target, file.status != .deleted {
                Button("固定为源码标签页") {
                    onDoubleClick()
                }
                Divider()
            }
            if canDetach {
                Button("移到独立窗口", action: onDetachToWindow)
            }
            if canDockToMain {
                Button("移回主窗口", action: onDockToMainWindow)
            }
            if canDetach || canDockToMain {
                Divider()
            }
            Button("关闭标签页", action: onClose)
            Button("关闭其他标签页", action: onCloseOthers)
            Button("关闭全部标签页", action: onCloseAll)
            Divider()
            Button("在外部编辑器打开", action: onOpenExternal)
            Button("在 Finder 中显示", action: onRevealInFinder)
        }
    }
}

private struct WorkspaceTerminalTabPill: View {
    let tab: TerminalTab
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    let onNewTab: () -> Void
    let onCloseOthers: () -> Void
    let onCloseAll: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onSelect) {
                HStack(spacing: 4) {
                    if tab.isAgentSessionTab {
                        if tab.isRunning {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6.5, height: 6.5)
                        } else {
                            Image(systemName: "stop.circle")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Image(systemName: "terminal")
                            .font(.system(size: 10.5))
                            .foregroundStyle(isSelected ? XcodeTheme.brandAccent : .secondary)
                    }

                    Text(tab.title)
                        .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 160, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isHovering || isSelected ? .secondary : .tertiary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovering || isSelected ? 1 : 0.45)
            .help("关闭终端标签页")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                .fill(
                    isSelected
                        ? XcodeTheme.selectionFill
                        : (isHovering ? XcodeTheme.rowHoverFill : XcodeTheme.islandSurface.opacity(0.7))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                .strokeBorder(
                    isSelected ? XcodeTheme.selectionBorder : XcodeTheme.controlBorder.opacity(0.6),
                    lineWidth: 1
                )
        )
        .onHover { hovering in
            isHovering = hovering
        }
        .help(tab.title)
        .contextMenu {
            Button("新建终端标签页", action: onNewTab)
            Divider()
            Button("关闭标签页", action: onClose)
            Button("关闭其他终端标签页", action: onCloseOthers)
            Button("关闭全部终端标签页", action: onCloseAll)
        }
    }
}
