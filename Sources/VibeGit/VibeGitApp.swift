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
                .frame(minWidth: 1100, minHeight: 720)
        }
        .defaultSize(width: 1380, height: 860)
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
