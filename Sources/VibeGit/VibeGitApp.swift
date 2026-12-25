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

// 入口见 main.swift：需在 App 初始化前迁移旧偏好，故这里不使用 @main。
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
        .windowStyle(.hiddenTitleBar)
        .commands {
            let shortcuts = appState.shortcutManager

            CommandGroup(replacing: .appSettings) {
                shortcutMenuButton(.openSettings, shortcuts: shortcuts)
                shortcutMenuButton(.openKeymap, shortcuts: shortcuts)
            }

            CommandGroup(after: .newItem) {
                shortcutMenuButton(.openRepo, shortcuts: shortcuts)
                shortcutMenuButton(.saveDiff, shortcuts: shortcuts)
                shortcutMenuButton(.refresh, shortcuts: shortcuts)
            }

            CommandGroup(replacing: .saveItem) {
                shortcutMenuButton(.closeActivePanel, shortcuts: shortcuts)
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
                shortcutMenuButton(.toggleAIDrawer, shortcuts: shortcuts)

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
                        appState.requestNavigationWithUnsavedGuard {
                            await appState.selectRepo(index: index)
                        }
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
            }
        }
    }

    @ViewBuilder
    private func shortcutMenuButton(_ action: ShortcutAction, shortcuts: ShortcutManager) -> some View {
        let _ = shortcuts.revision
        Button(action.title) {
            appState.executeShortcutAction(action)
        }
        .optionalKeyboardShortcut(shortcuts.shortcut(for: action))
        .disabled(!appState.canExecute(action))
    }
}
