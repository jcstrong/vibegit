import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

@main
struct VibeGitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("VibeGit") {
            MainView()
                .environment(appState)
                .frame(minWidth: 1060, minHeight: 680)
        }
        .defaultSize(width: 1440, height: 880)
        .commands {
            CommandGroup(after: .newItem) {
                Button("添加 Git 仓库...") {
                    appState.openRepoPicker()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("保存当前编辑器修改") {
                    Task { await appState.saveEditedRightContent() }
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!appState.hasUnsavedDiffEdits)

                Button("刷新当前仓库") {
                    Task { await appState.refreshActiveRepo(forceReloadLog: true) }
                }
                .keyboardShortcut("r", modifiers: .command)
            }

            CommandMenu("视图") {
                Button("快速切换仓库") {
                    appState.toggleRepoSwitcherPopover()
                }
                .keyboardShortcut("\\", modifiers: .command)

                Button("切换底部 Git 日志") {
                    appState.toggleLogPanel()
                }
                .keyboardShortcut("j", modifiers: .command)

                Divider()

                Button("放大代码字号") {
                    appState.increaseEditorFontSize()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("缩小代码字号") {
                    appState.decreaseEditorFontSize()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("重置代码字号") {
                    appState.resetEditorFontSize()
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                Button("重置默认窗口布局") {
                    appState.resetDefaultLayout()
                }
            }

            CommandMenu("仓库切换") {
                ForEach(0..<9, id: \.self) { index in
                    Button("切换到第 \(index + 1) 个仓库") {
                        appState.requestNavigationWithUnsavedGuard {
                            await appState.selectRepo(index: index)
                        }
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
            }
        }
    }
}
