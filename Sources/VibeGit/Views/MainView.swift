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

                outerWorkspaceWithAIDrawer
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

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
            )
        ) {
            Button("确认回滚", role: .destructive) {
                Task { await appState.confirmDiscardFile() }
            }
            Button("取消", role: .cancel) {
                appState.cancelDiscardFile()
            }
        } message: {
            if let file = appState.pendingDiscardFile {
                if file.status == .untracked || file.status == .added {
                    Text("文件「\(file.path)」将被移至废纸篓，确定继续吗？")
                } else {
                    Text("文件「\(file.path)」将丢弃所有未提交修改并恢复到 HEAD，此操作不可撤销。")
                }
            }
        }
        .alert(
            "撤销最近一次提交？",
            isPresented: Binding(
                get: { appState.pendingUndoLastCommit != nil },
                set: { if !$0 { appState.cancelUndoLastCommit() } }
            )
        ) {
            Button("撤销提交", role: .destructive) {
                Task { await appState.confirmUndoLastCommit() }
            }
            Button("取消", role: .cancel) {
                appState.cancelUndoLastCommit()
            }
        } message: {
            if let commit = appState.pendingUndoLastCommit {
                Text("将执行 git reset --soft HEAD~1 撤销「\(commit.subject)」（\(commit.shortHash)），所有改动将保留在工作区，原提交信息会自动回填。")
            }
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

    @ViewBuilder
    private var outerWorkspaceWithAIDrawer: some View {
        if appState.showAIDrawer {
            PersistentSplitView(
                axis: .horizontal,
                autosaveName: "main.aiDrawer",
                resetToken: appState.layoutResetToken,
                firstSpec: SplitPaneSpec(
                    minSize: 620,
                    defaultSizing: .flexible,
                    holdingPriority: .defaultLow
                ),
                secondSpec: SplitPaneSpec(
                    minSize: 280,
                    maxSize: 520,
                    defaultSizing: .fixed(335),
                    holdingPriority: .defaultHigh
                )
            ) {
                mainWorkspaceArea
            } second: {
                AIAssistantDrawerView()
                    .environment(appState)
            }
        } else {
            mainWorkspaceArea
        }
    }

    @ViewBuilder
    private var mainWorkspaceArea: some View {
        if appState.showBottomPanel {
            PersistentSplitView(
                axis: .vertical,
                autosaveName: "main.vertical",
                resetToken: appState.layoutResetToken,
                firstSpec: SplitPaneSpec(
                    minSize: 300,
                    defaultSizing: .flexible,
                    holdingPriority: .defaultLow
                ),
                secondSpec: SplitPaneSpec(
                    minSize: 160,
                    defaultSizing: .fraction(0.32),
                    holdingPriority: .defaultHigh
                )
            ) {
                topWorkspaceArea
            } second: {
                switch appState.activeBottomPanel {
                case .gitLog:
                    LogPanelView()
                        .environment(appState)
                case .terminal:
                    TerminalPanelView()
                        .environment(appState)
                }
            }
        } else {
            topWorkspaceArea
        }
    }

    @ViewBuilder
    private var topWorkspaceArea: some View {
        PersistentSplitView(
            axis: .horizontal,
            autosaveName: "top.commitDiff",
            resetToken: appState.layoutResetToken,
            firstSpec: SplitPaneSpec(
                minSize: 240,
                maxSize: 420,
                defaultSizing: .fixed(290),
                holdingPriority: .defaultHigh
            ),
            secondSpec: SplitPaneSpec(
                minSize: 380,
                defaultSizing: .flexible,
                holdingPriority: .defaultLow
            )
        ) {
            CommitPanelView()
                .environment(appState)
        } second: {
            DiffWorkspaceView()
                .environment(appState)
        }
    }
}
