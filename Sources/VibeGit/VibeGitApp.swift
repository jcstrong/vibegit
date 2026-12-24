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

@main
struct VibeGitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("VibeGit") {
            MainView()
                .environment(appState)
                .frame(minWidth: 1060, minHeight: 680)
                .onAppear {
                    let state = appState
                    appDelegate.onWillTerminate = {
                        state.terminateAllTerminals()
                    }
                }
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

            CommandMenu("Git") {
                Button("提交 (Commit)") {
                    Task { await appState.performCommit() }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!appState.canCommit)

                Button("提交并推送 (Commit & Push)") {
                    Task { await appState.performCommitAndPush() }
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!appState.canCommit || appState.isRemoteOperating)

                Divider()

                Button("下一个差异块") {
                    appState.triggerHunkJump(offset: 1)
                }
                .keyboardShortcut(.downArrow, modifiers: .option)

                Button("上一个差异块") {
                    appState.triggerHunkJump(offset: -1)
                }
                .keyboardShortcut(.upArrow, modifiers: .option)
            }

            CommandMenu("运行") {
                Button("运行 / 重新运行当前配置") {
                    appState.runSelectedConfiguration()
                }
                .keyboardShortcut("r", modifiers: .control)
                .disabled(appState.activeRepo == nil)

                Button("停止运行") {
                    appState.stopSelectedRunConfiguration()
                }
                .keyboardShortcut("r", modifiers: [.control, .shift])
                .disabled(!appState.hasAnyRunningRunConfigurationInActiveRepo)

                Divider()

                Button("编辑运行配置...") {
                    appState.showRunConfigEditorSheet = true
                }
                .keyboardShortcut("r", modifiers: [.control, .option])
                .disabled(appState.activeRepo == nil)
            }

            CommandMenu("视图") {
                Button("快速切换仓库") {
                    appState.toggleRepoSwitcherPopover()
                }
                .keyboardShortcut("\\", modifiers: .command)

                Button("切换底部 Git 日志") {
                    appState.toggleBottomPanel(.gitLog)
                }
                .keyboardShortcut("j", modifiers: .command)

                Button("切换底部终端") {
                    appState.toggleBottomPanel(.terminal)
                }
                .keyboardShortcut(KeyEquivalent("`"), modifiers: .control)

                Button("切换右侧 AI 助手侧边栏") {
                    appState.toggleAIDrawer()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])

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
