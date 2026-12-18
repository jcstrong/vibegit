import SwiftUI
import AppKit

struct MainView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            TopBarView()
            Divider()

            Group {
                if appState.showRepoSidebar {
                    PersistentSplitView(
                        axis: .horizontal,
                        autosaveName: "main.sidebar",
                        resetToken: appState.layoutResetToken,
                        firstSpec: SplitPaneSpec(
                            minSize: 165,
                            maxSize: 260,
                            defaultSizing: .fixed(185),
                            holdingPriority: .defaultHigh
                        ),
                        secondSpec: SplitPaneSpec(
                            minSize: 600,
                            defaultSizing: .flexible,
                            holdingPriority: .defaultLow
                        )
                    ) {
                        RepoSidebarView()
                            .environment(appState)
                    } second: {
                        mainWorkspaceArea
                    }
                } else {
                    mainWorkspaceArea
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $state.showAISettingsSheet) {
            AISettingsView()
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appState.refreshActiveRepoOnActivate()
        }
    }

    @ViewBuilder
    private var mainWorkspaceArea: some View {
        if appState.showLogPanel {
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
                LogPanelView()
                    .environment(appState)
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
