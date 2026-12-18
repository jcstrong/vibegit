import SwiftUI
import AppKit

struct MainView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            TopBarView()
            Divider()

            HSplitView {
                RepoSidebarView()
                    .frame(minWidth: 185, idealWidth: 215, maxWidth: 290)

                VSplitView {
                    CommitPanelView()
                        .frame(minHeight: 240, idealHeight: 330)

                    LogPanelView()
                        .frame(minHeight: 230, idealHeight: 360)
                }
                .frame(minWidth: 440, idealWidth: 540)

                DiffWorkspaceView()
                    .frame(minWidth: 420, idealWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
            }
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
}
