import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }
}

private struct ActiveAppStateFocusedValueKey: FocusedValueKey {
    typealias Value = AppState
}

extension FocusedValues {
    var activeAppState: AppState? {
        get { self[ActiveAppStateFocusedValueKey.self] }
        set { self[ActiveAppStateFocusedValueKey.self] = newValue }
    }
}

// 入口见 main.swift：需在 App 初始化前迁移旧偏好，故这里不使用 @main。
struct VibeGitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var coordinator = AppCoordinator()

    var body: some Scene {
        WindowGroup("VibeGit", id: AppCoordinator.workspaceWindowID) {
            WorkspaceWindowView(coordinator: coordinator, appDelegate: appDelegate)
        }
        .defaultSize(width: 1440, height: 880)
        .windowStyle(.hiddenTitleBar)

        WindowGroup("VibeGit 编辑器", id: AppCoordinator.detachedEditorWindowID) {
            DetachedEditorWindowView(coordinator: coordinator, appDelegate: appDelegate)
        }
        .defaultSize(width: 960, height: 700)
        // 放在最后一个 WindowGroup 上，避免后续 Scene 的默认 File -> Close (⌘W / performClose:) 覆盖自定义命令
        .commands {
            VibeGitCommands(coordinator: coordinator)
        }
    }
}

private struct WorkspaceWindowView: View {
    let coordinator: AppCoordinator
    let appDelegate: AppDelegate

    @Environment(\.openWindow) private var openWindow
    @State private var appState: AppState?

    private var windowTitle: String {
        if let repo = appState?.activeRepo {
            return "\(repo.name) — VibeGit"
        }
        return "VibeGit"
    }

    var body: some View {
        Group {
            if let appState {
                MainView()
                    .environment(appState)
                    .environment(coordinator)
                    .focusedSceneValue(\.activeAppState, appState)
                    .navigationTitle(windowTitle)
                    .background(
                        WindowLifecycleBridge(
                            appState: appState,
                            coordinator: coordinator,
                            windowTitle: windowTitle
                        )
                    )
            } else {
                XcodeTheme.canvasBackground
                    .ignoresSafeArea()
            }
        }
        .frame(minWidth: 1060, minHeight: 680)
        .onAppear {
            coordinator.registerOpenWindowAction {
                openWindow(id: AppCoordinator.workspaceWindowID)
            }
            coordinator.registerOpenDetachedEditorWindowAction {
                openWindow(id: AppCoordinator.detachedEditorWindowID)
            }
            let coord = coordinator
            appDelegate.onWillTerminate = {
                MainActor.assumeIsolated {
                    coord.handleApplicationWillTerminate()
                }
            }
            if appState == nil {
                appState = coordinator.createWindowState()
            }
        }
        .onDisappear {
            if let appState {
                coordinator.handleWindowDidClose(appState)
            }
        }
    }
}

private struct DetachedEditorWindowView: View {
    let coordinator: AppCoordinator
    let appDelegate: AppDelegate

    @Environment(\.openWindow) private var openWindow
    @State private var appState: AppState?
    @State private var initialScreenPoint: NSPoint?
    @State private var toastDismissTask: Task<Void, Never>?

    private var windowTitle: String {
        guard let appState else { return "VibeGit 编辑器" }
        let unsavedPrefix = appState.hasUnsavedDiffEdits ? "● " : ""
        let tabName = appState.activeWorkspaceTab?.fileName ?? appState.diffTarget.map { ($0.filePath as NSString).lastPathComponent } ?? "编辑器"
        let repoName = appState.activeRepo?.name ?? "VibeGit"
        return "\(unsavedPrefix)\(tabName) — \(repoName)"
    }

    var body: some View {
        Group {
            if let appState {
                @Bindable var state = appState

                ZStack {
                    XcodeTheme.canvasBackground
                        .ignoresSafeArea()

                    DiffWorkspaceView()
                        .environment(appState)
                        .environment(coordinator)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if let banner = appState.statusBanner, !banner.isEmpty {
                        VStack {
                            Spacer()
                            StatusToastView(
                                message: banner,
                                actionTitle: nil,
                                onAction: {},
                                onDismiss: {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        appState.statusBanner = nil
                                    }
                                }
                            )
                            .padding(.bottom, 18)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        .allowsHitTesting(true)
                        .zIndex(90)
                    }
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.86), value: appState.statusBanner)
                .onChange(of: appState.statusBanner) { _, newValue in
                    scheduleToastAutoDismiss(for: newValue, on: appState)
                }
                .focusedSceneValue(\.activeAppState, appState)
                .navigationTitle(windowTitle)
                .background(
                    WindowLifecycleBridge(
                        appState: appState,
                        coordinator: coordinator,
                        windowTitle: windowTitle,
                        initialScreenPoint: initialScreenPoint
                    )
                )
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
            } else {
                XcodeTheme.canvasBackground
                    .ignoresSafeArea()
            }
        }
        .frame(minWidth: 560, minHeight: 400)
        .onAppear {
            coordinator.registerOpenWindowAction {
                openWindow(id: AppCoordinator.workspaceWindowID)
            }
            coordinator.registerOpenDetachedEditorWindowAction {
                openWindow(id: AppCoordinator.detachedEditorWindowID)
            }
            let coord = coordinator
            appDelegate.onWillTerminate = {
                MainActor.assumeIsolated {
                    coord.handleApplicationWillTerminate()
                }
            }
            if appState == nil {
                let created = coordinator.createDetachedEditorWindowState()
                appState = created.state
                initialScreenPoint = created.initialScreenPoint
            }
        }
        .onDisappear {
            toastDismissTask?.cancel()
            if let appState {
                coordinator.handleWindowDidClose(appState)
            }
        }
    }

    private func scheduleToastAutoDismiss(for message: String?, on appState: AppState) {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        guard let message, !message.isEmpty else { return }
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
}

private struct WindowLifecycleBridge: NSViewRepresentable {
    let appState: AppState
    let coordinator: AppCoordinator
    let windowTitle: String
    var initialScreenPoint: NSPoint? = nil

    func makeNSView(context: Context) -> WindowLifecycleNSView {
        WindowLifecycleNSView(
            appState: appState,
            coordinator: coordinator,
            windowTitle: windowTitle,
            initialScreenPoint: initialScreenPoint
        )
    }

    func updateNSView(_ nsView: WindowLifecycleNSView, context: Context) {
        nsView.appState = appState
        nsView.coordinator = coordinator
        nsView.windowTitle = windowTitle
        nsView.initialScreenPoint = initialScreenPoint
        nsView.syncWindowTitle()
    }

    final class WindowLifecycleNSView: NSView {
        weak var appState: AppState?
        weak var coordinator: AppCoordinator?
        var windowTitle: String
        var initialScreenPoint: NSPoint?
        private var hasAppliedInitialPosition = false
        private weak var observedWindow: NSWindow?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        init(
            appState: AppState,
            coordinator: AppCoordinator,
            windowTitle: String,
            initialScreenPoint: NSPoint? = nil
        ) {
            self.appState = appState
            self.coordinator = coordinator
            self.windowTitle = windowTitle
            self.initialScreenPoint = initialScreenPoint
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

            observedWindow = window
            appState?.hostWindow = window
            appState?.onCloseWindowRequested = { [weak window] in
                window?.performClose(nil)
            }
            syncWindowTitle()
            if !hasAppliedInitialPosition, let initialScreenPoint {
                WorkspaceTabDragController.positionWindow(window, near: initialScreenPoint)
                hasAppliedInitialPosition = true
            }

            if window.isKeyWindow || window.isMainWindow, let appState {
                coordinator?.markWindowActive(appState)
            }

            let center = NotificationCenter.default
            let focusNames: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didBecomeMainNotification
            ]
            for name in focusNames {
                let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let appState = self.appState else { return }
                        self.coordinator?.markWindowActive(appState)
                        appState.refreshActiveRepoOnActivate()
                    }
                }
                observers.append(token)
            }

            let closeToken = center.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let appState = self.appState else { return }
                    self.coordinator?.handleWindowDidClose(appState)
                }
            }
            observers.append(closeToken)
        }

        func syncWindowTitle() {
            guard let window = observedWindow ?? self.window else { return }
            if window.title != windowTitle {
                window.title = windowTitle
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

private struct VibeGitCommands: Commands {
    let coordinator: AppCoordinator
    @FocusedValue(\.activeAppState) private var focusedAppState
    @Environment(\.openWindow) private var openWindow

    private var targetState: AppState? {
        focusedAppState ?? coordinator.activeAppState
    }

    var body: some Commands {
        let shortcuts = coordinator.shortcutManager

        CommandGroup(replacing: .appSettings) {
            shortcutMenuButton(.openSettings, shortcuts: shortcuts)
            shortcutMenuButton(.openKeymap, shortcuts: shortcuts)
        }

        CommandGroup(replacing: .newItem) {
            let _ = shortcuts.revision
            Button(ShortcutAction.newWindow.title) {
                coordinator.openNewWindow(using: openWindow)
            }
            .optionalKeyboardShortcut(shortcuts.shortcut(for: .newWindow))

            Divider()

            shortcutMenuButton(.openRepo, shortcuts: shortcuts)
            shortcutMenuButton(.saveDiff, shortcuts: shortcuts)
            shortcutMenuButton(.refresh, shortcuts: shortcuts)
        }

        CommandGroup(replacing: .saveItem) {
            shortcutMenuButton(.closeActivePanel, shortcuts: shortcuts)
            shortcutMenuButton(.closeWindow, shortcuts: shortcuts)
        }

        CommandMenu("导航") {
            shortcutMenuButton(.findAction, shortcuts: shortcuts)
            shortcutMenuButton(.switchRepo, shortcuts: shortcuts)
            shortcutMenuButton(.searchFiles, shortcuts: shortcuts)
            shortcutMenuButton(.findInFile, shortcuts: shortcuts)
            shortcutMenuButton(.searchLog, shortcuts: shortcuts)
        }

        CommandMenu("Git") {
            shortcutMenuButton(.focusCommit, shortcuts: shortcuts)
            shortcutMenuButton(.commit, shortcuts: shortcuts)
            shortcutMenuButton(.commitAndPush, shortcuts: shortcuts)
            shortcutMenuButton(.toggleAmend, shortcuts: shortcuts)
            shortcutMenuButton(.generateCommitMessage, shortcuts: shortcuts)

            Divider()

            shortcutMenuButton(.push, shortcuts: shortcuts)
            shortcutMenuButton(.pull, shortcuts: shortcuts)
            shortcutMenuButton(.fetch, shortcuts: shortcuts)
            shortcutMenuButton(.branches, shortcuts: shortcuts)
            shortcutMenuButton(.rollbackFile, shortcuts: shortcuts)

            Divider()

            shortcutMenuButton(.nextHunk, shortcuts: shortcuts)
            shortcutMenuButton(.prevHunk, shortcuts: shortcuts)
            shortcutMenuButton(.nextFile, shortcuts: shortcuts)
            shortcutMenuButton(.prevFile, shortcuts: shortcuts)
            shortcutMenuButton(.cycleDiffMode, shortcuts: shortcuts)
            shortcutMenuButton(.openExternalEditor, shortcuts: shortcuts)
            shortcutMenuButton(.revealInFinder, shortcuts: shortcuts)
            shortcutMenuButton(.copyAbsolutePath, shortcuts: shortcuts)
        }

        CommandMenu("运行") {
            shortcutMenuButton(.runSelected, shortcuts: shortcuts)
            shortcutMenuButton(.stopSelected, shortcuts: shortcuts)

            Divider()

            shortcutMenuButton(.editRunConfigurations, shortcuts: shortcuts)
            shortcutMenuButton(.newTerminalTab, shortcuts: shortcuts)
        }

        CommandMenu("视图") {
            shortcutMenuButton(.toggleGitLog, shortcuts: shortcuts)
            shortcutMenuButton(.toggleTerminal, shortcuts: shortcuts)

            Divider()

            shortcutMenuButton(.increaseFontSize, shortcuts: shortcuts)
            shortcutMenuButton(.decreaseFontSize, shortcuts: shortcuts)
            shortcutMenuButton(.resetFontSize, shortcuts: shortcuts)

            Divider()

            shortcutMenuButton(.resetLayout, shortcuts: shortcuts)
        }

        CommandMenu("仓库切换") {
            ForEach(0..<9, id: \.self) { index in
                Button("切换到第 \(index + 1) 个仓库") {
                    guard let state = targetState else { return }
                    state.requestNavigationWithUnsavedGuard {
                        await state.selectRepo(index: index)
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .disabled(targetState == nil)
            }
        }
    }

    @ViewBuilder
    private func shortcutMenuButton(_ action: ShortcutAction, shortcuts: ShortcutManager) -> some View {
        let _ = shortcuts.revision
        Button(action.title) {
            if action == .newWindow {
                coordinator.openNewWindow(using: openWindow)
            } else {
                targetState?.executeShortcutAction(action)
            }
        }
        .optionalKeyboardShortcut(shortcuts.shortcut(for: action))
        .disabled(action == .newWindow ? false : !(targetState?.canExecute(action) ?? false))
    }
}
