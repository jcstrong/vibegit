import SwiftUI
import AppKit

struct MainView: View {
    @Environment(AppState.self) private var appState
    @State private var isDropTargeted = false
    @State private var doubleShiftTracker = DoubleShiftTracker()
    @State private var doubleShiftMonitor: Any?

    var body: some View {
        @Bindable var state = appState

        ZStack {
            VStack(spacing: 0) {
                TopBarView()
                Divider()

                HStack(spacing: 0) {
                    ActivityBarView()
                    Divider()

                    if let activeTab = appState.activeSidebarTab {
                        leftSidebarView(for: activeTab)
                            .frame(width: appState.leftSidebarWidth)

                        VerticalSidebarSplitter(
                            width: $state.leftSidebarWidth,
                            onCommit: { appState.persistLayoutMetrics() }
                        )
                    }

                    rightMainWorkspace
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea(.container, edges: .top)

            if appState.showCommandPalette {
                CommandPaletteView()
                    .environment(appState)
                    .zIndex(100)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.accentColor, lineWidth: isDropTargeted ? 2.5 : 0)
                .padding(2)
                .allowsHitTesting(false)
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
        .sheet(isPresented: $state.showAISettingsSheet) {
            AISettingsView()
        }
        .sheet(isPresented: $state.showRunConfigEditorSheet) {
            RunConfigurationEditorSheet()
                .environment(appState)
        }
        .sheet(isPresented: $state.showCherryPickSheet) {
            CherryPickSheet(isPresented: $state.showCherryPickSheet)
                .environment(appState)
        }
        .alert("当前文件有未保存的修改", isPresented: $state.showUnsavedChangesAlert) {
            Button("保存并继续") {
                Task { await appState.confirmSaveAndProceed() }
            }
            Button("放弃修改", role: .destructive) {
                Task { await appState.confirmDiscardAndProceed() }
            }
            Button("取消", role: .cancel) {
                appState.cancelPendingNavigation()
            }
        } message: {
            Text("切换前是否保存右侧编辑器中对「\(appState.diffTarget?.filePath ?? "")」的修改？")
        }
        .alert(
            "无法打开文件",
            isPresented: Binding(
                get: { appState.missingFileAlertMessage != nil },
                set: { if !$0 { appState.missingFileAlertMessage = nil } }
            )
        ) {
            Button("知道了", role: .cancel) {
                appState.missingFileAlertMessage = nil
            }
        } message: {
            Text(appState.missingFileAlertMessage ?? "")
        }
        .alert(
            "确认回滚更改？",
            isPresented: Binding(
                get: { appState.pendingDiscardFile != nil },
                set: { if !$0 { appState.cancelDiscardFile() } }
            ),
            presenting: appState.pendingDiscardFile
        ) { file in
            Button("确认回滚", role: .destructive) {
                Task { await appState.confirmDiscardFile(file) }
            }
            Button("取消", role: .cancel) {
                appState.cancelDiscardFile()
            }
        } message: { file in
            if file.status == .untracked || file.status == .added {
                Text("文件「\(file.path)」将被移至废纸篓，确定继续吗？")
            } else {
                Text("文件「\(file.path)」将丢弃所有未提交修改并恢复到 HEAD，此操作不可撤销。")
            }
        }
        .alert(
            "撤销最近一次提交？",
            isPresented: Binding(
                get: { appState.pendingUndoLastCommit != nil },
                set: { if !$0 { appState.cancelUndoLastCommit() } }
            ),
            presenting: appState.pendingUndoLastCommit
        ) { commit in
            Button("撤销提交", role: .destructive) {
                Task { await appState.confirmUndoLastCommit(commit) }
            }
            Button("取消", role: .cancel) {
                appState.cancelUndoLastCommit()
            }
        } message: { commit in
            Text("将执行 git reset --soft HEAD~1 撤销「\(commit.subject)」（\(commit.shortHash)），所有改动将保留在工作区，原提交信息会自动回填。")
        }
        .alert(
            "确认 Cherry-Pick？",
            isPresented: Binding(
                get: { appState.pendingCherryPick != nil },
                set: { if !$0 { appState.cancelCherryPick() } }
            ),
            presenting: appState.pendingCherryPick
        ) { request in
            Button(request.noCommit ? "应用更改" : "确认 Cherry-Pick") {
                Task { await appState.confirmCherryPick(request) }
            }
            Button("取消", role: .cancel) {
                appState.cancelCherryPick()
            }
        } message: { request in
            let targetBranch = appState.activeRepo?.branch ?? "当前分支"
            let modeNote = request.noCommit
                ? "将仅应用更改到工作区/暂存区（--no-commit），不会自动生成提交。"
                : "将在当前分支「\(targetBranch)」上创建一个新的提交。"
            let mergeNote = request.isMergeCommit ? "\n该提交为 Merge Commit，将自动使用 -m 1。" : ""
            Text("将把「\(request.subject)」（\(request.shortHash)）应用到「\(targetBranch)」。\(modeNote)\(mergeNote)")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appState.handleAppDidBecomeActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            appState.handleAppDidResignActive()
        }
        .onAppear {
            installDoubleShiftMonitor()
        }
        .onDisappear {
            removeDoubleShiftMonitor()
        }
    }

    @ViewBuilder
    private func leftSidebarView(for tab: PrimarySidebarTab) -> some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            Group {
                switch tab {
                case .files:
                    ProjectFileExplorerView()
                        .environment(appState)
                case .search:
                    ProjectSearchView()
                        .environment(appState)
                case .git:
                    CommitPanelView()
                        .environment(appState)
                case .ai:
                    AIAssistantDrawerView()
                        .environment(appState)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if appState.isLeftBottomSlotVisible {
                SynchronizedHorizontalSplitter(
                    height: $state.bottomRowHeight,
                    onCommit: { appState.persistLayoutMetrics() }
                )

                Group {
                    if appState.showRunPanel {
                        RunSidebarPanelView()
                            .environment(appState)
                    } else {
                        GitLogListPaneView()
                            .environment(appState)
                    }
                }
                .frame(height: appState.bottomRowHeight)
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var rightMainWorkspace: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            ZStack {
                DiffWorkspaceView()
                    .environment(appState)
                    .opacity(appState.showTerminalOverlay ? 0 : 1)
                    .allowsHitTesting(!appState.showTerminalOverlay)

                if appState.showTerminalOverlay {
                    TerminalPanelView(pane: .overlay, title: "终端") {
                        appState.closeTerminalOverlay()
                    }
                    .environment(appState)
                    .background(XcodeTheme.editorBackgroundColor)
                    .zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if appState.isRightBottomSlotVisible {
                SynchronizedHorizontalSplitter(
                    height: $state.bottomRowHeight,
                    onCommit: { appState.persistLayoutMetrics() }
                )

                Group {
                    if appState.isRunTerminalVisible {
                        TerminalPanelView(pane: .runBottom, title: "运行终端") {
                            appState.closeRunTerminalPane()
                        }
                        .environment(appState)
                    } else {
                        CommitDetailSplitPaneView()
                            .environment(appState)
                    }
                }
                .frame(height: appState.bottomRowHeight)
            }
        }
    }

    private func installDoubleShiftMonitor() {
        removeDoubleShiftMonitor()
        doubleShiftMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            let eventType = event.type
            let flags = event.modifierFlags
            let timestamp = event.timestamp
            MainActor.assumeIsolated {
                guard appState.shortcutManager.doubleShiftEnabled,
                      !appState.shortcutManager.isRecordingShortcut,
                      !appState.showAISettingsSheet,
                      !appState.showRunConfigEditorSheet,
                      !appState.showErrorDetailSheet else {
                    doubleShiftTracker.handleKeyDown()
                    return
                }

                if eventType == .keyDown {
                    doubleShiftTracker.handleKeyDown()
                    return
                }

                if eventType == .flagsChanged {
                    let shiftPressed = flags.contains(.shift)
                    let otherPressed = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
                    if doubleShiftTracker.handleFlagsChanged(
                        shiftPressed: shiftPressed,
                        otherModifiersPressed: otherPressed,
                        timestamp: timestamp
                    ) {
                        appState.toggleCommandPalette()
                    }
                }
            }
            return event
        }
    }

    private func removeDoubleShiftMonitor() {
        if let monitor = doubleShiftMonitor {
            NSEvent.removeMonitor(monitor)
            doubleShiftMonitor = nil
        }
    }
}

private struct VerticalSidebarSplitter: View {
    @Binding var width: CGFloat
    let onCommit: () -> Void
    @State private var dragStartWidth: CGFloat?

    var body: some View {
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
                                let base = dragStartWidth ?? width
                                if dragStartWidth == nil {
                                    dragStartWidth = base
                                }
                                width = min(max(base + value.translation.width, 240), 480)
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                                onCommit()
                            }
                    )
            )
    }
}

private struct SynchronizedHorizontalSplitter: View {
    @Binding var height: CGFloat
    let onCommit: () -> Void
    @State private var dragStartHeight: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1)
            .overlay(
                Color.clear
                    .frame(height: 7)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            NSCursor.resizeUpDown.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let base = dragStartHeight ?? height
                                if dragStartHeight == nil {
                                    dragStartHeight = base
                                }
                                height = min(max(base - value.translation.height, 150), 460)
                            }
                            .onEnded { _ in
                                dragStartHeight = nil
                                onCommit()
                            }
                    )
            )
    }
}

private struct CherryPickSheet: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool

    @State private var commitInput: String = ""
    @State private var noCommit: Bool = false

    private var trimmedInput: String {
        commitInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Cherry-Pick 提交", systemImage: "arrow.triangle.branch")
                    .font(.headline)
                Spacer()
                if let branch = appState.activeRepo?.branch {
                    Text("目标分支：\(branch)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("提交 Hash 或引用（例如 commit SHA、分支名~1）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("输入 commit hash 或引用...", text: $commitInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit {
                        submit()
                    }
            }

            Toggle("仅应用更改，不自动提交 (--no-commit)", isOn: $noCommit)
                .font(.caption)

            HStack {
                Spacer()
                Button("取消") {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)

                Button(noCommit ? "应用更改" : "执行 Cherry-Pick") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedInput.isEmpty || appState.isCherryPicking)
            }
        }
        .padding(16)
        .frame(width: 420)
    }

    private func submit() {
        let target = trimmedInput
        guard !target.isEmpty, !appState.isCherryPicking else { return }
        isPresented = false
        Task {
            _ = await appState.performCherryPick(commitHash: target, noCommit: noCommit)
        }
    }
}
