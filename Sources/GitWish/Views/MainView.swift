import SwiftUI
import AppKit

struct MainView: View {
    @Environment(AppState.self) private var appState
    @Environment(AppCoordinator.self) private var coordinator: AppCoordinator?
    @State private var isDropTargeted = false
    @State private var doubleShiftTracker = DoubleShiftTracker()
    @State private var doubleShiftMonitor: Any?
    @State private var toastDismissTask: Task<Void, Never>?

    var body: some View {
        @Bindable var state = appState

        ZStack {
            XcodeTheme.canvasBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                TopBarView()

                HStack(spacing: 0) {
                    ActivityBarView()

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
                .padding(.trailing, XcodeTheme.islandGap)
                .padding(.bottom, XcodeTheme.islandGap)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea(.container, edges: .top)

            // Floating status / batch session commit HUD (elevated glass card)
            if appState.batchCommitProgress != nil || (appState.statusBanner?.isEmpty == false) {
                VStack {
                    Spacer()
                    if let progress = appState.batchCommitProgress {
                        BatchSessionCommitFloatingHUD(
                            progress: progress,
                            onCancel: {
                                appState.cancelSequentialCommitBySessions()
                            }
                        )
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                        .transition(
                            .move(edge: .bottom)
                                .combined(with: .scale(scale: 0.94))
                                .combined(with: .opacity)
                        )
                    } else if let banner = appState.statusBanner, !banner.isEmpty {
                        StatusToastView(
                            message: banner,
                            actionTitle: appState.pendingTriggeredRunConfig != nil ? "立即运行" : nil,
                            onAction: {
                                if let cfg = appState.pendingTriggeredRunConfig {
                                    appState.pendingTriggeredRunConfig = nil
                                    appState.statusBanner = nil
                                    appState.runConfiguration(cfg)
                                }
                            },
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    appState.pendingTriggeredRunConfig = nil
                                    appState.statusBanner = nil
                                }
                            }
                        )
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                        .transition(
                            .move(edge: .bottom)
                                .combined(with: .scale(scale: 0.94))
                                .combined(with: .opacity)
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .zIndex(90)
            }

            if appState.showCommandPalette {
                CommandPaletteView()
                    .environment(appState)
                    .zIndex(100)
            }
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.84), value: appState.batchCommitProgress)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: appState.statusBanner)
        .onChange(of: appState.statusBanner) { _, newValue in
            scheduleToastAutoDismiss(for: newValue)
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
        .sheet(isPresented: $state.showSettingsSheet) {
            AppSettingsView()
        }
        .sheet(isPresented: $state.showSSHConnectSheet) {
            SSHRepoConnectSheet()
                .environment(appState)
        }
        .sheet(isPresented: $state.showRunConfigEditorSheet) {
            RunConfigurationEditorSheet()
                .environment(appState)
        }
        .sheet(item: $state.pendingRunConfigProposal) { proposal in
            RunConfigProposalSheet(proposal: proposal)
                .environment(appState)
        }
        .sheet(isPresented: $state.showCherryPickSheet) {
            CherryPickSheet(isPresented: $state.showCherryPickSheet)
                .environment(appState)
        }
        .sheet(item: $state.pendingWorktreeCreateRequest) { request in
            WorktreeCreateSheetView(request: request)
                .environment(appState)
                .environment(coordinator)
        }
        .sheet(item: $state.pendingWorktreeRenameRequest) { request in
            WorktreeRenameSheetView(request: request)
                .environment(appState)
        }
        .sheet(item: $state.pendingWorktreeDeleteRequest) { request in
            WorktreeDeleteConfirmSheetView(request: request)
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
            scheduleToastAutoDismiss(for: appState.statusBanner)
        }
        .onDisappear {
            removeDoubleShiftMonitor()
            toastDismissTask?.cancel()
        }
    }

    private func scheduleToastAutoDismiss(for message: String?) {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        guard let message, !message.isEmpty else { return }
        // Keep ongoing progress toasts visible until replaced or cleared.
        if message.contains("正在") || message.hasSuffix("...") {
            return
        }
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            if appState.statusBanner == message {
                withAnimation(.easeOut(duration: 0.2)) {
                    appState.statusBanner = nil
                }
            }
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
                case .agentSessions:
                    AgentSessionSidebarView()
                        .environment(appState)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .islandCard()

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
                .islandCard()
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var rightMainWorkspace: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            DiffWorkspaceView()
                .environment(appState)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .islandCard()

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
                        .islandCard()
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
            let eventWindow = event.window
            MainActor.assumeIsolated {
                // In multi-window mode, only handle Shift-Shift in the window that owns this event/focus.
                if let hostWindow = appState.hostWindow {
                    let activeWindow = eventWindow ?? (NSApp as NSApplication?)?.keyWindow
                    guard activeWindow === hostWindow else {
                        doubleShiftTracker.handleKeyDown()
                        return
                    }
                }

                guard appState.shortcutManager.doubleShiftEnabled,
                      !appState.shortcutManager.isRecordingShortcut,
                      !appState.showSettingsSheet,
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

struct BatchSessionCommitFloatingHUD: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isCancelHovered = false

    let progress: AppState.BatchSessionCommitProgress
    let onCancel: () -> Void

    private var phaseLabel: String {
        progress.phase == .generatingMessage ? "正在生成提交信息" : "正在提交更改"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let rimGradient = LinearGradient(
            colors: colorScheme == .dark
                ? [Color.white.opacity(0.24), Color.white.opacity(0.08)]
                : [Color.white.opacity(0.95), Color.black.opacity(0.10)],
            startPoint: .top,
            endPoint: .bottom
        )

        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(XcodeTheme.brandAccent.opacity(colorScheme == .dark ? 0.20 : 0.14))
                        .frame(width: 22, height: 22)
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                }

                Text("按 Session 依次提交")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)

                Text("\(progress.currentStep)/\(progress.totalSteps)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(XcodeTheme.brandAccent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(XcodeTheme.brandAccent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                    )

                Spacer(minLength: 8)

                Button(action: onCancel) {
                    Text("取消")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isCancelHovered ? Color.primary : Color.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    isCancelHovered
                                        ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                                        : (colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045))
                                )
                        )
                }
                .buttonStyle(.plain)
                .onHover { isCancelHovered = $0 }
            }

            HStack(spacing: 6) {
                Image(systemName: progress.sessionSource.systemImage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(XcodeTheme.brandAccent.opacity(0.9))

                HStack(spacing: 4) {
                    Text(phaseLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Text("·")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                    Text(progress.sessionTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 6)

                Text("\(progress.fileCount) 个文件")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08))

                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    XcodeTheme.brandAccent.opacity(0.85),
                                    XcodeTheme.brandAccent
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(geo.size.width * progress.fraction, 8))
                        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: progress.fraction)
                }
            }
            .frame(height: 3.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: 390)
        .background {
            ZStack {
                shape.fill(.ultraThickMaterial)
                shape.fill(Color.white.opacity(colorScheme == .dark ? 0.04 : 0.45))
            }
        }
        .clipShape(shape)
        .overlay(
            shape
                .strokeBorder(rimGradient, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.14), radius: 24, x: 0, y: 12)
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.08), radius: 4, x: 0, y: 2)
    }
}

struct StatusToastView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDismissHovered = false

    let message: String
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil
    let onDismiss: () -> Void

    private var isProgress: Bool {
        message.contains("正在") || message.hasSuffix("...")
    }

    private var isNoticeOrWarning: Bool {
        message.contains("未检测到")
            || message.contains("请先")
            || message.contains("没有可")
            || message.contains("已取消")
            || message.contains("无法")
    }

    private var badgeTint: Color {
        if isProgress {
            return XcodeTheme.brandAccent
        }
        if isNoticeOrWarning {
            return .orange
        }
        return XcodeTheme.brandAccent
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let rimGradient = LinearGradient(
            colors: colorScheme == .dark
                ? [Color.white.opacity(0.22), Color.white.opacity(0.07)]
                : [Color.white.opacity(0.95), Color.black.opacity(0.10)],
            startPoint: .top,
            endPoint: .bottom
        )

        HStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(badgeTint.opacity(colorScheme == .dark ? 0.20 : 0.13))
                    .frame(width: 22, height: 22)
                if isProgress {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.72)
                } else if isNoticeOrWarning {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(badgeTint)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(badgeTint)
                }
            }

            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if let actionTitle, let onAction {
                Button(actionTitle, action: onAction)
                    .font(.system(size: 11, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .fixedSize()
            }

            if !isProgress {
                Button(action: onDismiss) {
                    ZStack {
                        Circle()
                            .fill(
                                isDismissHovered
                                    ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                                    : Color.clear
                            )
                            .frame(width: 20, height: 20)
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isDismissHovered ? Color.primary : Color.secondary)
                    }
                }
                .buttonStyle(.plain)
                .onHover { isDismissHovered = $0 }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, isProgress ? 14 : 9)
        .padding(.vertical, 8)
        .frame(maxWidth: 480, alignment: .leading)
        .background {
            ZStack {
                shape.fill(.ultraThickMaterial)
                shape.fill(Color.white.opacity(colorScheme == .dark ? 0.04 : 0.45))
            }
        }
        .clipShape(shape)
        .overlay(
            shape
                .strokeBorder(rimGradient, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.13), radius: 22, x: 0, y: 10)
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.20 : 0.07), radius: 4, x: 0, y: 2)
    }
}

private struct VerticalSidebarSplitter: View {
    @Binding var width: CGFloat
    let onCommit: () -> Void
    @State private var dragStartWidth: CGFloat?
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Color.clear
            if isHovering || dragStartWidth != nil {
                Capsule()
                    .fill(XcodeTheme.brandAccent.opacity(0.45))
                    .frame(width: 2.5, height: 36)
            }
        }
        .frame(width: XcodeTheme.islandGap)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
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
                    width = min(max(base + value.translation.width, 250), 480)
                }
                .onEnded { _ in
                    dragStartWidth = nil
                    onCommit()
                }
        )
    }
}

private struct SynchronizedHorizontalSplitter: View {
    @Binding var height: CGFloat
    let onCommit: () -> Void
    @State private var dragStartHeight: CGFloat?
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Color.clear
            if isHovering || dragStartHeight != nil {
                Capsule()
                    .fill(XcodeTheme.brandAccent.opacity(0.45))
                    .frame(width: 36, height: 2.5)
            }
        }
        .frame(height: XcodeTheme.islandGap)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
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
