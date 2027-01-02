import SwiftUI
import AppKit

struct TopBarView: View {
    private static let barHeight: CGFloat = 38

    @Environment(AppState.self) private var appState
    @Environment(AppCoordinator.self) private var coordinator: AppCoordinator?
    @State private var isHoveringRepoButton = false
    @State private var isHoveringBranchButton = false
    @State private var isFullScreen = false

    var body: some View {
        @Bindable var state = appState

        HStack(spacing: 8) {
            // Interactive Repository / Worktree Switcher Button
            Button {
                appState.toggleRepoSwitcherPopover()
            } label: {
                HStack(spacing: 6) {
                    if let repo = appState.activeRepo {
                        Image(systemName: repo.isRemote ? "network" : (!repo.isGitRepo ? "folder.badge.questionmark" : (repo.isWorktree ? "arrow.branch" : "folder.fill")))
                            .font(.system(size: 12))
                            .foregroundStyle(repo.isRemote ? Color.teal : (!repo.isGitRepo ? Color.orange : (repo.isWorktree ? Color.orange : XcodeTheme.brandAccent)))

                        if let sshHost = repo.sshHost {
                            Text("SSH · \(sshHost.host)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.teal)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.teal.opacity(0.14))
                                .clipShape(Capsule())
                                .lineLimit(1)
                        }

                        if let groupName = repo.workspaceGroupName {
                            Text(groupName)
                                .font(XcodeTheme.toolbarTitle)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("/")
                                .font(XcodeTheme.toolbarTitle)
                                .foregroundStyle(.tertiary)
                        }

                        Text(repo.name)
                            .font(XcodeTheme.toolbarTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if repo.dirtyCount > 0 {
                            Text("\(repo.dirtyCount)")
                                .font(XcodeTheme.monoBadgeBold)
                                .foregroundStyle(XcodeTheme.brandAccent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(XcodeTheme.selectionFill)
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
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                        .fill(isHoveringRepoButton || appState.showRepoSwitcherPopover
                              ? XcodeTheme.controlHoverFill
                              : XcodeTheme.islandSurface.opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                        .strokeBorder(
                            appState.showRepoSwitcherPopover ? XcodeTheme.selectionBorder : XcodeTheme.controlBorder,
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHoveringRepoButton = hovering
            }
            .help(
                appState.activeRepo.map {
                    appState.shortcutManager.tooltip("\($0.displayPath)\n点击切换仓库", for: .switchRepo)
                } ?? appState.shortcutManager.tooltip("点击选择或添加仓库", for: .switchRepo)
            )
            .ideaDropdownPopover(isPresented: $state.showRepoSwitcherPopover) {
                RepoSwitcherPopoverView(isPresented: $state.showRepoSwitcherPopover)
                    .environment(appState)
                    .environment(coordinator)
            }

            if let repo = appState.activeRepo {
                // Interactive Branch Selector Badge
                Button {
                    if repo.isGitRepo {
                        appState.showBranchPopover.toggle()
                        Task { await appState.loadBranches() }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: repo.isGitRepo ? "arrow.triangle.branch" : "exclamationmark.triangle")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(repo.isGitRepo ? XcodeTheme.brandAccent : Color.orange)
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
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .fill(
                                !repo.isGitRepo
                                    ? Color.orange.opacity(0.12)
                                    : (isHoveringBranchButton || appState.showBranchPopover
                                       ? XcodeTheme.controlHoverFill
                                       : XcodeTheme.islandSurface.opacity(0.75))
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .strokeBorder(
                                !repo.isGitRepo
                                    ? Color.orange.opacity(0.30)
                                    : (appState.showBranchPopover ? XcodeTheme.selectionBorder : XcodeTheme.controlBorder),
                                lineWidth: 1
                            )
                    )
                    .foregroundStyle(repo.isGitRepo ? Color.primary : Color.orange)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isHoveringBranchButton = hovering
                }
                .help(repo.isGitRepo ? appState.shortcutManager.tooltip("点击切换或新建分支", for: .branches) : "尚未初始化 Git")
                .ideaDropdownPopover(isPresented: $state.showBranchPopover) {
                    BranchPopoverView(isPresented: $state.showBranchPopover)
                        .environment(appState)
                }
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

                    AgentActionButton(
                        title: appState.hasMergeConflicts ? "交给 Agent 解决" : "交给 Agent 修复",
                        systemImage: appState.hasMergeConflicts
                            ? AgentTaskKind.conflictResolution.systemImage
                            : "sparkles",
                        isRunning: false,
                        style: .errorAction,
                        helpText: appState.hasMergeConflicts
                            ? "在终端中调用 Agent 解决当前冲突（仅应用更改，不自动提交）"
                            : "在终端中调用 Agent 诊断并修复该报错",
                        onCopyPrompt: {
                            if appState.hasMergeConflicts {
                                appState.copyConflictResolutionPrompt()
                            } else {
                                appState.copyErrorFixPrompt()
                            }
                        },
                        onOpenSettings: { appState.openSettings(tab: .agent) }
                    ) {
                        if appState.hasMergeConflicts {
                            appState.resolveConflictsWithAgent()
                        } else {
                            appState.fixCurrentErrorWithAgent()
                        }
                    }
                }
            }

            WindowDragArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            RunConfigurationBarView()

            // Optional Performance Probe Metrics (subtle muted monochrome strip so it never steals focus)
            if appState.showPerfMetrics {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(appState.perfMetrics.memoryMB < 150 ? Color.secondary.opacity(0.45) : Color.orange)
                            .frame(width: 5, height: 5)
                        Text(String(format: "%.1f MB", appState.perfMetrics.memoryMB))
                    }
                    Text("·")
                        .foregroundStyle(.quaternary)
                    Text(String(format: "Status %.0fms", appState.perfMetrics.statusDurationMs))
                    Text("·")
                        .foregroundStyle(.quaternary)
                    Text(String(format: "Log(%d) %.0fms", appState.perfMetrics.logCount, appState.perfMetrics.logDurationMs))
                }
                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                        .fill(XcodeTheme.controlFill)
                )
                .fixedSize()
                .help("性能诊断指标（可在设置中关闭）")
            }

            CLIActivityBellButton()
        }
        .padding(.leading, isFullScreen ? 12 : 78)
        .padding(.trailing, 10)
        .frame(height: Self.barHeight)
        .background(
            ZStack {
                XcodeTheme.canvasBackground
                WindowTitlebarConfigurator(barHeight: Self.barHeight) { fullScreen in
                    isFullScreen = fullScreen
                }
            }
        )
        .sheet(isPresented: $state.showErrorDetailSheet) {
            if let info = appState.errorInfo {
                ErrorDetailSheet(info: info) {
                    appState.clearError()
                }
            }
        }
        .sheet(item: $state.selectedCLIActivityRecord) { record in
            CLIActivityDetailSheet(initialRecord: record)
                .environment(appState)
        }
        .sheet(item: $state.selectedGitTaskSession) { item in
            GitTaskSessionDetailSheet(item: item)
                .environment(appState)
        }
    }
}

private struct WindowTitlebarConfigurator: NSViewRepresentable {
    let barHeight: CGFloat
    var onFullScreenChange: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> TitlebarConfiguratorNSView {
        TitlebarConfiguratorNSView(barHeight: barHeight, onFullScreenChange: onFullScreenChange)
    }

    func updateNSView(_ nsView: TitlebarConfiguratorNSView, context: Context) {
        nsView.barHeight = barHeight
        nsView.onFullScreenChange = onFullScreenChange
        nsView.repositionTrafficLights()
    }

    final class TitlebarConfiguratorNSView: NSView {
        var barHeight: CGFloat
        var onFullScreenChange: ((Bool) -> Void)?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        private var isRepositioning = false

        init(barHeight: CGFloat, onFullScreenChange: ((Bool) -> Void)? = nil) {
            self.barHeight = barHeight
            self.onFullScreenChange = onFullScreenChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tearDownObservers()
            guard let window else { return }

            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)

            onFullScreenChange?(window.styleMask.contains(.fullScreen))
            installObservers(for: window)
            repositionTrafficLights()
            DispatchQueue.main.async { [weak self] in
                self?.repositionTrafficLights()
            }
        }

        override func layout() {
            super.layout()
            repositionTrafficLights()
        }

        func repositionTrafficLights() {
            guard !isRepositioning,
                  let window,
                  !window.styleMask.contains(.fullScreen) else { return }

            let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            let buttons = buttonTypes.compactMap { window.standardWindowButton($0) }
            guard !buttons.isEmpty else { return }

            let targetMidYInWindow: CGFloat
            if bounds.height > 0 {
                targetMidYInWindow = convert(NSPoint(x: 0, y: bounds.midY), to: nil).y
            } else {
                targetMidYInWindow = window.frame.height - barHeight / 2
            }

            let scale = window.backingScaleFactor > 0 ? window.backingScaleFactor : 2.0

            isRepositioning = true
            defer { isRepositioning = false }

            for button in buttons {
                guard let superview = button.superview else { continue }
                let targetCenterInSuperview = superview.convert(NSPoint(x: 0, y: targetMidYInWindow), from: nil)
                let rawOriginY = targetCenterInSuperview.y - button.frame.height / 2
                let targetOriginY = (rawOriginY * scale).rounded() / scale
                if abs(button.frame.origin.y - targetOriginY) > 0.25 {
                    button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: targetOriginY))
                }
            }
        }

        private func installObservers(for window: NSWindow) {
            let center = NotificationCenter.default
            let windowNotifications: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didEndLiveResizeNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didChangeScreenNotification,
                NSWindow.didDeminiaturizeNotification
            ]

            for name in windowNotifications {
                let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.repositionTrafficLights()
                    }
                }
                observers.append(token)
            }

            let enterFullScreenToken = center.addObserver(
                forName: NSWindow.willEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onFullScreenChange?(true)
                }
            }
            observers.append(enterFullScreenToken)

            let exitFullScreenToken = center.addObserver(
                forName: NSWindow.willExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onFullScreenChange?(false)
                }
            }
            observers.append(exitFullScreenToken)

            let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            var observedSuperviews: Set<ObjectIdentifier> = []

            for type in buttonTypes {
                guard let button = window.standardWindowButton(type) else { continue }
                button.postsFrameChangedNotifications = true
                let buttonToken = center.addObserver(forName: NSView.frameDidChangeNotification, object: button, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.repositionTrafficLights()
                    }
                }
                observers.append(buttonToken)

                if let superview = button.superview {
                    let id = ObjectIdentifier(superview)
                    if observedSuperviews.insert(id).inserted {
                        superview.postsFrameChangedNotifications = true
                        let superviewToken = center.addObserver(forName: NSView.frameDidChangeNotification, object: superview, queue: .main) { [weak self] _ in
                            MainActor.assumeIsolated {
                                self?.repositionTrafficLights()
                            }
                        }
                        observers.append(superviewToken)
                    }
                }
            }
        }

        private func tearDownObservers() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }
    }
}

private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragAreaNSView {
        DragAreaNSView()
    }

    func updateNSView(_ nsView: DragAreaNSView, context: Context) {}

    final class DragAreaNSView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

private struct BranchPopoverView: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool

    @State private var searchText: String = ""
    @State private var newBranchName: String = ""
    @State private var isCreatingBranch: Bool = false
    @State private var hoveredBranchID: String?
    @FocusState private var isSearchFocused: Bool
    @FocusState private var isNewBranchFocused: Bool

    private var localBranches: [BranchInfo] {
        filterBranches(appState.branches.filter { !$0.isRemote })
    }

    private var remoteBranches: [BranchInfo] {
        filterBranches(appState.branches.filter(\.isRemote))
    }

    private var canCreateBranch: Bool {
        !newBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isCreatingBranch
    }

    private func filterBranches(_ list: [BranchInfo]) -> [BranchInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter { $0.name.lowercased().contains(q) }
    }

    private func listHeight(localCount: Int, remoteCount: Int) -> CGFloat {
        if localCount == 0 && remoteCount == 0 {
            return 84
        }
        var total: CGFloat = 8
        if localCount > 0 {
            total += 22 + CGFloat(localCount) * 28 + CGFloat(max(0, localCount - 1)) * 2
        }
        if remoteCount > 0 {
            total += 26 + CGFloat(remoteCount) * 28 + CGFloat(max(0, remoteCount - 1)) * 2
        }
        return min(280, max(64, total))
    }

    var body: some View {
        let local = localBranches
        let remote = remoteBranches

        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("分支管理")
                    .font(XcodeTheme.panelHeader)
                Spacer()
                if appState.isBranchLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text("\(appState.branches.count) 个分支")
                        .font(XcodeTheme.monoBadge)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(XcodeTheme.controlFill)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(XcodeTheme.islandHeaderSurface)

            IslandDivider()

            VStack(alignment: .leading, spacing: 6) {
                // Search field
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                    TextField("搜索本地 / 远程分支...", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(XcodeTheme.toolbarControl)
                        .focused($isSearchFocused)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(XcodeTheme.controlFill)
                .clipShape(RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                        .strokeBorder(
                            isSearchFocused ? XcodeTheme.brandAccent.opacity(0.55) : XcodeTheme.controlBorder,
                            lineWidth: 1
                        )
                )

                // Create new branch inline
                HStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        TextField("基于当前分支新建分支...", text: $newBranchName)
                            .textFieldStyle(.plain)
                            .font(XcodeTheme.toolbarControl)
                            .focused($isNewBranchFocused)
                            .onSubmit {
                                submitNewBranch()
                            }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(XcodeTheme.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .strokeBorder(
                                isNewBranchFocused ? XcodeTheme.brandAccent.opacity(0.55) : XcodeTheme.controlBorder,
                                lineWidth: 1
                            )
                    )

                    Button {
                        submitNewBranch()
                    } label: {
                        Text("新建")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(canCreateBranch ? Color.white : Color.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(
                                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                    .fill(canCreateBranch ? XcodeTheme.brandAccent : XcodeTheme.controlFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                    .strokeBorder(canCreateBranch ? Color.clear : XcodeTheme.controlBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canCreateBranch)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            IslandDivider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !local.isEmpty {
                        Text("本地分支 (\(local.count))")
                            .font(XcodeTheme.sidebarSecondary.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.top, 4)
                            .padding(.bottom, 2)

                        ForEach(local) { branch in
                            branchRow(branch)
                        }
                    }

                    if !remote.isEmpty {
                        Text("远程分支 (\(remote.count))")
                            .font(XcodeTheme.sidebarSecondary.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.top, 8)
                            .padding(.bottom, 2)

                        ForEach(remote) { branch in
                            branchRow(branch)
                        }
                    }

                    if local.isEmpty && remote.isEmpty {
                        VStack(spacing: 4) {
                            Spacer()
                            Text("无匹配分支")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 68)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .frame(height: listHeight(localCount: local.count, remoteCount: remote.count))
        }
        .frame(width: 320)
        .onAppear {
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
        .onKeyPress(.escape) {
            isPresented = false
            return .handled
        }
    }

    @ViewBuilder
    private func branchRow(_ branch: BranchInfo) -> some View {
        let isHovered = (hoveredBranchID == branch.id)
        let isOtherWorktree = (branch.worktreePath != nil)

        let rowButton = Button {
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
                Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : (isOtherWorktree ? "arrow.branch" : (branch.isRemote ? "cloud" : "arrow.triangle.branch")))
                    .font(.system(size: 11.5))
                    .foregroundStyle(branch.isCurrent ? XcodeTheme.brandAccent : (isOtherWorktree ? Color.orange : Color.secondary))
                    .frame(width: 14)

                Text(branch.name)
                    .font(.system(size: 12, weight: branch.isCurrent ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                if isOtherWorktree {
                    Text("worktree")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.14))
                        .clipShape(Capsule())
                }

                if let upstream = branch.upstream {
                    Text(upstream)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                    .fill(
                        branch.isCurrent
                            ? XcodeTheme.selectionFill
                            : (isHovered ? XcodeTheme.rowHoverFill : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                    .strokeBorder(branch.isCurrent ? XcodeTheme.selectionBorder : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredBranchID = branch.id
            } else if hoveredBranchID == branch.id {
                hoveredBranchID = nil
            }
        }

        if let wtPath = branch.worktreePath {
            rowButton.help("已在 Worktree 中检出：\(wtPath)\n点击直接切换到该 Worktree")
        } else {
            rowButton
        }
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
                AgentActionButton(
                    title: "交给 Agent 修复",
                    systemImage: "sparkles",
                    isRunning: false,
                    style: .errorAction,
                    helpText: "在终端中启动 Agent 协助诊断并修复该报错",
                    onCopyPrompt: { appState.copyErrorFixPrompt() },
                    onOpenSettings: {
                        onDismiss()
                        appState.openSettings(tab: .agent)
                    }
                ) {
                    onDismiss()
                    appState.fixCurrentErrorWithAgent()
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
                        Label("解释报错", systemImage: AgentTaskKind.errorAnalysis.systemImage)
                    }
                }
                .font(XcodeTheme.toolbarControl)
                .controlSize(.small)
                .buttonStyle(.bordered)
                .help(appState.isAnalyzingError ? "点击取消分析" : "先尝试离线规则诊断，未命中则调用 Agent CLI 生成报错解释")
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
                    Label("报错解释", systemImage: AgentTaskKind.errorAnalysis.systemImage)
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
