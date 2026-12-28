import Foundation
import AppKit
import Observation
import SwiftTerm
import Darwin

enum TerminalPane: String, Sendable {
    case overlay
    case runBottom
}

enum TerminalTabKind: Equatable {
    case shell
    case run(configID: UUID, configName: String)
}

@MainActor
@Observable
final class TerminalTab: Identifiable {
    let id: UUID
    let repoKey: String
    let workingDirectory: String
    let pane: TerminalPane
    let kind: TerminalTabKind
    var title: String
    var isRunning: Bool
    var exitCode: Int32?
    let terminalView: LocalProcessTerminalView

    fileprivate var isClosing = false
    fileprivate var delegateProxy: TerminalTabDelegateProxy?

    var runConfigID: UUID? {
        if case let .run(configID, _) = kind {
            return configID
        }
        return nil
    }

    var isRunTab: Bool {
        if case .run = kind { return true }
        return false
    }

    init(
        id: UUID = UUID(),
        repoKey: String,
        workingDirectory: String,
        pane: TerminalPane = .overlay,
        kind: TerminalTabKind = .shell,
        title: String,
        terminalView: LocalProcessTerminalView
    ) {
        self.id = id
        self.repoKey = repoKey
        self.workingDirectory = workingDirectory
        self.pane = pane
        self.kind = kind
        self.title = title
        self.isRunning = true
        self.exitCode = nil
        self.terminalView = terminalView
    }
}

@MainActor
fileprivate final class TerminalTabDelegateProxy: LocalProcessTerminalViewDelegate {
    weak var tab: TerminalTab?
    weak var manager: TerminalSessionManager?

    init(tab: TerminalTab, manager: TerminalSessionManager) {
        self.tab = tab
        self.manager = manager
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard let tab, !tab.isRunTab else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        tab.title = trimmed
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard let tab, let manager else { return }
        tab.isRunning = false
        tab.exitCode = exitCode
        guard !tab.isClosing else { return }
        manager.handleProcessTerminated(repoKey: tab.repoKey, tabID: tab.id, exitCode: exitCode)
    }
}

@MainActor
@Observable
final class TerminalSessionManager {
    var tabsByRepo: [String: [TerminalTab]] = [:]
    var selectedTabIDByRepo: [String: UUID] = [:]
    var selectedOverlayTabIDByRepo: [String: UUID] = [:]
    var selectedRunBottomTabIDByRepo: [String: UUID] = [:]
    var focusRequestToken: Int = 0

    var onTabProcessExited: ((String, UUID) -> Void)?

    private static let maxScrollbackLines = 5000

    func tabs(for repoKey: String) -> [TerminalTab] {
        tabsByRepo[repoKey] ?? []
    }

    func tabs(for repoKey: String, pane: TerminalPane) -> [TerminalTab] {
        tabs(for: repoKey).filter { $0.pane == pane }
    }

    func selectedTab(for repoKey: String) -> TerminalTab? {
        let repoTabs = tabs(for: repoKey)
        guard !repoTabs.isEmpty else { return nil }
        if let selectedID = selectedTabIDByRepo[repoKey],
           let match = repoTabs.first(where: { $0.id == selectedID }) {
            return match
        }
        return repoTabs.first
    }

    func selectedTab(for repoKey: String, pane: TerminalPane) -> TerminalTab? {
        let paneTabs = tabs(for: repoKey, pane: pane)
        guard !paneTabs.isEmpty else { return nil }
        let selectedMap = pane == .overlay ? selectedOverlayTabIDByRepo : selectedRunBottomTabIDByRepo
        if let selectedID = selectedMap[repoKey],
           let match = paneTabs.first(where: { $0.id == selectedID }) {
            return match
        }
        return paneTabs.first
    }

    func ensureInitialTab(
        for repoKey: String,
        workingDirectory: String,
        sshHost: SSHHostConfig? = nil,
        fontSize: CGFloat,
        pane: TerminalPane = .overlay
    ) {
        guard tabs(for: repoKey, pane: pane).isEmpty else { return }
        createTab(for: repoKey, workingDirectory: workingDirectory, sshHost: sshHost, fontSize: fontSize, pane: pane)
    }

    @discardableResult
    func createTab(
        for repoKey: String,
        workingDirectory: String,
        sshHost: SSHHostConfig? = nil,
        fontSize: CGFloat,
        pane: TerminalPane = .overlay
    ) -> TerminalTab {
        let existingCount = tabs(for: repoKey, pane: pane).count
        let shellPath = resolveLoginShell()
        let shellName = URL(fileURLWithPath: shellPath).lastPathComponent
        let baseTitle: String
        if let sshHost {
            baseTitle = pane == .runBottom ? "SSH 运行 · \(sshHost.host)" : "SSH · \(sshHost.host)"
        } else {
            baseTitle = pane == .runBottom ? "运行终端" : shellName
        }
        let defaultTitle = existingCount == 0 ? baseTitle : "\(baseTitle) (\(existingCount + 1))"

        let effectiveAppearance = (NSApp as NSApplication?)?.effectiveAppearance
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)
        let terminalView = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        terminalView.changeScrollback(Self.maxScrollbackLines)
        applyAppearance(to: terminalView, isDark: isDark, fontSize: fontSize)

        let tab = TerminalTab(
            repoKey: repoKey,
            workingDirectory: workingDirectory,
            pane: pane,
            title: defaultTitle,
            terminalView: terminalView
        )
        let proxy = TerminalTabDelegateProxy(tab: tab, manager: self)
        tab.delegateProxy = proxy
        terminalView.processDelegate = proxy

        var repoTabs = tabsByRepo[repoKey] ?? []
        repoTabs.append(tab)
        tabsByRepo[repoKey] = repoTabs
        selectedTabIDByRepo[repoKey] = tab.id
        if pane == .overlay {
            selectedOverlayTabIDByRepo[repoKey] = tab.id
        } else {
            selectedRunBottomTabIDByRepo[repoKey] = tab.id
        }
        focusRequestToken += 1

        let env = buildEnvironment()
        if let sshHost {
            let remoteCmd = "cd \(SSHTransport.remotePathExpression(workingDirectory)) && exec \"${SHELL:-/bin/zsh}\" -l"
            let sshArgs = SSHTransport.baseSSHArguments(for: sshHost, interactiveTTY: true) + [remoteCmd]
            terminalView.feed(text: "\u{1B}[90m$ ssh \(sshHost.displayLabel) (\(workingDirectory))\u{1B}[0m\r\n")
            terminalView.startProcess(
                executable: "/usr/bin/ssh",
                args: sshArgs,
                environment: env,
                execName: nil,
                currentDirectory: NSHomeDirectory()
            )
        } else {
            let validDirectory = resolveWorkingDirectory(workingDirectory)
            terminalView.startProcess(
                executable: shellPath,
                args: [],
                environment: env,
                execName: "-\(shellName)",
                currentDirectory: validDirectory
            )
        }

        return tab
    }

    @discardableResult
    func runConfiguration(
        _ config: RunConfiguration,
        repoPath: String,
        repoKey: String,
        sshHost: SSHHostConfig? = nil,
        fontSize: CGFloat
    ) -> TerminalTab {
        let shellPath = resolveLoginShell()
        let shellName = URL(fileURLWithPath: shellPath).lastPathComponent
        let effectiveAppearance = (NSApp as NSApplication?)?.effectiveAppearance
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)

        let terminalView = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        terminalView.changeScrollback(Self.maxScrollbackLines)
        applyAppearance(to: terminalView, isDark: isDark, fontSize: fontSize)

        let tab = TerminalTab(
            repoKey: repoKey,
            workingDirectory: config.resolvedWorkingDirectory(repoPath: repoPath),
            pane: .runBottom,
            kind: .run(configID: config.id, configName: config.displayName),
            title: config.displayName,
            terminalView: terminalView
        )
        let proxy = TerminalTabDelegateProxy(tab: tab, manager: self)
        tab.delegateProxy = proxy
        terminalView.processDelegate = proxy

        var repoTabs = tabsByRepo[repoKey] ?? []
        if let existingIndex = repoTabs.firstIndex(where: { $0.runConfigID == config.id }) {
            let oldTab = repoTabs[existingIndex]
            terminateTabProcess(oldTab)
            repoTabs[existingIndex] = tab
        } else {
            repoTabs.append(tab)
        }
        tabsByRepo[repoKey] = repoTabs
        selectedTabIDByRepo[repoKey] = tab.id
        selectedRunBottomTabIDByRepo[repoKey] = tab.id
        focusRequestToken += 1

        let env = buildEnvironment(extraVars: config.environmentVariables)
        let command = config.command.trimmingCharacters(in: .whitespacesAndNewlines)

        if let sshHost {
            let remoteDir = tab.workingDirectory
            terminalView.feed(text: "\u{1B}[90m$ [SSH:\(sshHost.displayLabel)] \(command)\u{1B}[0m\r\n")
            var remoteEnv: [String: String] = [:]
            for item in config.environmentVariables where item.isEnabled {
                let k = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
                if !k.isEmpty {
                    remoteEnv[k] = item.value
                }
            }
            let wrapped = SSHTransport.buildRemoteCommand(
                "cd \(SSHTransport.remotePathExpression(remoteDir)) && \(command)",
                extraEnv: remoteEnv
            )
            let sshArgs = SSHTransport.baseSSHArguments(for: sshHost, forceTTY: true) + [wrapped]
            terminalView.startProcess(
                executable: "/usr/bin/ssh",
                args: sshArgs,
                environment: env,
                execName: nil,
                currentDirectory: NSHomeDirectory()
            )
        } else {
            let validDirectory = resolveWorkingDirectory(tab.workingDirectory)
            terminalView.feed(text: "\u{1B}[90m$ \(command)\u{1B}[0m\r\n")

            let args = shellName == "fish"
                ? ["-l", "-c", command]
                : ["-l", "-i", "-c", command]

            terminalView.startProcess(
                executable: shellPath,
                args: args,
                environment: env,
                execName: nil,
                currentDirectory: validDirectory
            )
        }

        return tab
    }

    func stopRunConfiguration(configID: UUID, for repoKey: String) {
        guard let tab = tabs(for: repoKey).first(where: { $0.runConfigID == configID }),
              tab.isRunning else {
            return
        }
        tab.isClosing = true
        let pid = tab.terminalView.process.shellPid
        if pid > 0 {
            kill(-pid, SIGTERM)
        }
        tab.terminalView.terminate()
        tab.isRunning = false
        tab.terminalView.feed(text: "\r\n\u{1B}[33m[已手动停止进程]\u{1B}[0m\r\n")
    }

    func stopAllRunConfigurations(for repoKey: String) {
        for tab in tabs(for: repoKey) where tab.isRunTab && tab.isRunning {
            if let configID = tab.runConfigID {
                stopRunConfiguration(configID: configID, for: repoKey)
            }
        }
    }

    func isRunConfigurationRunning(configID: UUID, for repoKey: String) -> Bool {
        tabs(for: repoKey).contains { $0.runConfigID == configID && $0.isRunning }
    }

    func hasRunningRunConfiguration(for repoKey: String) -> Bool {
        tabs(for: repoKey).contains { $0.isRunTab && $0.isRunning }
    }

    func runningRunConfigIDs(for repoKey: String) -> Set<UUID> {
        Set(tabs(for: repoKey).compactMap { tab in
            tab.isRunning ? tab.runConfigID : nil
        })
    }

    func selectTab(id: UUID, for repoKey: String) {
        guard let tab = tabs(for: repoKey).first(where: { $0.id == id }) else { return }
        selectedTabIDByRepo[repoKey] = id
        if tab.pane == .overlay {
            selectedOverlayTabIDByRepo[repoKey] = id
        } else {
            selectedRunBottomTabIDByRepo[repoKey] = id
        }
        focusRequestToken += 1
    }

    func selectTab(id: UUID, for repoKey: String, pane: TerminalPane) {
        guard tabs(for: repoKey, pane: pane).contains(where: { $0.id == id }) else { return }
        selectedTabIDByRepo[repoKey] = id
        if pane == .overlay {
            selectedOverlayTabIDByRepo[repoKey] = id
        } else {
            selectedRunBottomTabIDByRepo[repoKey] = id
        }
        focusRequestToken += 1
    }

    @discardableResult
    func closeTab(id: UUID, for repoKey: String) -> Bool {
        guard var repoTabs = tabsByRepo[repoKey],
              let index = repoTabs.firstIndex(where: { $0.id == id }) else {
            return true
        }

        let tab = repoTabs.remove(at: index)
        let closedPane = tab.pane
        terminateTabProcess(tab)

        if repoTabs.isEmpty {
            tabsByRepo.removeValue(forKey: repoKey)
            selectedTabIDByRepo.removeValue(forKey: repoKey)
            selectedOverlayTabIDByRepo.removeValue(forKey: repoKey)
            selectedRunBottomTabIDByRepo.removeValue(forKey: repoKey)
            return true
        }

        tabsByRepo[repoKey] = repoTabs
        if selectedTabIDByRepo[repoKey] == id {
            let nextIndex = min(index, repoTabs.count - 1)
            selectedTabIDByRepo[repoKey] = repoTabs[nextIndex].id
            focusRequestToken += 1
        }

        let remainingInPane = repoTabs.filter { $0.pane == closedPane }
        if closedPane == .overlay {
            if remainingInPane.isEmpty {
                selectedOverlayTabIDByRepo.removeValue(forKey: repoKey)
            } else if selectedOverlayTabIDByRepo[repoKey] == id {
                selectedOverlayTabIDByRepo[repoKey] = remainingInPane.first?.id
            }
        } else {
            if remainingInPane.isEmpty {
                selectedRunBottomTabIDByRepo.removeValue(forKey: repoKey)
            } else if selectedRunBottomTabIDByRepo[repoKey] == id {
                selectedRunBottomTabIDByRepo[repoKey] = remainingInPane.first?.id
            }
        }
        return remainingInPane.isEmpty
    }

    func closeAllTabs(for repoKey: String) {
        guard let repoTabs = tabsByRepo.removeValue(forKey: repoKey) else { return }
        selectedTabIDByRepo.removeValue(forKey: repoKey)
        selectedOverlayTabIDByRepo.removeValue(forKey: repoKey)
        selectedRunBottomTabIDByRepo.removeValue(forKey: repoKey)
        for tab in repoTabs {
            terminateTabProcess(tab)
        }
    }

    func terminateAllSessions() {
        let allTabs = tabsByRepo.values.flatMap { $0 }
        tabsByRepo.removeAll()
        selectedTabIDByRepo.removeAll()
        selectedOverlayTabIDByRepo.removeAll()
        selectedRunBottomTabIDByRepo.removeAll()
        for tab in allTabs {
            terminateTabProcess(tab)
        }
    }

    func updateFontSize(_ size: CGFloat) {
        for repoTabs in tabsByRepo.values {
            for tab in repoTabs {
                let isDark = XcodeTheme.isDarkAppearance(tab.terminalView.effectiveAppearance)
                tab.terminalView.font = XcodeTheme.codeFont(size: size, isDark: isDark)
            }
        }
    }

    func applyAppearance(to terminalView: LocalProcessTerminalView, isDark: Bool, fontSize: CGFloat) {
        terminalView.nativeBackgroundColor = XcodeTheme.editorBackgroundColor(isDark: isDark)
        terminalView.nativeForegroundColor = XcodeTheme.plainText(isDark: isDark)
        terminalView.selectedTextBackgroundColor = XcodeTheme.editorSelectionColor(isDark: isDark)
        terminalView.font = XcodeTheme.codeFont(size: fontSize, isDark: isDark)
    }

    fileprivate func handleProcessTerminated(repoKey: String, tabID: UUID, exitCode: Int32?) {
        if let tab = tabs(for: repoKey).first(where: { $0.id == tabID }), tab.isRunTab {
            if let code = exitCode {
                if code == 0 {
                    tab.terminalView.feed(text: "\r\n\u{1B}[32m[进程已完成，退出码: 0]\u{1B}[0m\r\n")
                } else {
                    tab.terminalView.feed(text: "\r\n\u{1B}[31m[进程已退出，退出码: \(code)]\u{1B}[0m\r\n")
                }
            } else {
                tab.terminalView.feed(text: "\r\n\u{1B}[33m[进程已结束]\u{1B}[0m\r\n")
            }
            return
        }
        onTabProcessExited?(repoKey, tabID)
    }

    private func terminateTabProcess(_ tab: TerminalTab) {
        tab.isClosing = true
        tab.terminalView.processDelegate = nil
        if tab.isRunning {
            let pid = tab.terminalView.process.shellPid
            if pid > 0 {
                kill(-pid, SIGHUP)
            }
            tab.terminalView.terminate()
            tab.isRunning = false
        }
    }

    private func resolveLoginShell() -> String {
        if let pw = getpwuid(getuid()), let shellPtr = pw.pointee.pw_shell {
            let shell = String(cString: shellPtr)
            if FileManager.default.isExecutableFile(atPath: shell) {
                return shell
            }
        }
        return "/bin/zsh"
    }

    private func resolveWorkingDirectory(_ path: String) -> String {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            return path
        }
        return NSHomeDirectory()
    }

    private func buildEnvironment(extraVars: [RunEnvVar] = []) -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "VibeGit"
        if env["LANG"] == nil || env["LANG"]?.isEmpty == true {
            env["LANG"] = "en_US.UTF-8"
        }
        for item in extraVars where item.isEnabled {
            let key = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            env[key] = item.value
        }
        return env.map { "\($0.key)=\($0.value)" }
    }
}
