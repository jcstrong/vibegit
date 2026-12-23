import Foundation
import AppKit
import Observation
import SwiftTerm
import Darwin

@MainActor
@Observable
final class TerminalTab: Identifiable {
    let id: UUID
    let repoKey: String
    let workingDirectory: String
    var title: String
    var isRunning: Bool
    let terminalView: LocalProcessTerminalView

    fileprivate var isClosing = false
    fileprivate var delegateProxy: TerminalTabDelegateProxy?

    init(
        id: UUID = UUID(),
        repoKey: String,
        workingDirectory: String,
        title: String,
        terminalView: LocalProcessTerminalView
    ) {
        self.id = id
        self.repoKey = repoKey
        self.workingDirectory = workingDirectory
        self.title = title
        self.isRunning = true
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
        guard let tab else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        tab.title = trimmed
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard let tab, let manager else { return }
        tab.isRunning = false
        guard !tab.isClosing else { return }
        manager.handleProcessTerminated(repoKey: tab.repoKey, tabID: tab.id)
    }
}

@MainActor
@Observable
final class TerminalSessionManager {
    var tabsByRepo: [String: [TerminalTab]] = [:]
    var selectedTabIDByRepo: [String: UUID] = [:]
    var focusRequestToken: Int = 0

    var onTabProcessExited: ((String, UUID) -> Void)?

    private static let maxScrollbackLines = 5000

    func tabs(for repoKey: String) -> [TerminalTab] {
        tabsByRepo[repoKey] ?? []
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

    func ensureInitialTab(for repoKey: String, workingDirectory: String, fontSize: CGFloat) {
        guard tabs(for: repoKey).isEmpty else { return }
        createTab(for: repoKey, workingDirectory: workingDirectory, fontSize: fontSize)
    }

    @discardableResult
    func createTab(for repoKey: String, workingDirectory: String, fontSize: CGFloat) -> TerminalTab {
        let existingCount = tabs(for: repoKey).count
        let shellPath = resolveLoginShell()
        let shellName = URL(fileURLWithPath: shellPath).lastPathComponent
        let defaultTitle = existingCount == 0 ? shellName : "\(shellName) (\(existingCount + 1))"

        let effectiveAppearance = (NSApp as NSApplication?)?.effectiveAppearance
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)
        let terminalView = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        terminalView.changeScrollback(Self.maxScrollbackLines)
        applyAppearance(to: terminalView, isDark: isDark, fontSize: fontSize)

        let tab = TerminalTab(
            repoKey: repoKey,
            workingDirectory: workingDirectory,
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
        focusRequestToken += 1

        let env = buildEnvironment()
        let validDirectory = resolveWorkingDirectory(workingDirectory)
        terminalView.startProcess(
            executable: shellPath,
            args: [],
            environment: env,
            execName: "-\(shellName)",
            currentDirectory: validDirectory
        )

        return tab
    }

    func selectTab(id: UUID, for repoKey: String) {
        guard tabs(for: repoKey).contains(where: { $0.id == id }) else { return }
        selectedTabIDByRepo[repoKey] = id
        focusRequestToken += 1
    }

    @discardableResult
    func closeTab(id: UUID, for repoKey: String) -> Bool {
        guard var repoTabs = tabsByRepo[repoKey],
              let index = repoTabs.firstIndex(where: { $0.id == id }) else {
            return tabs(for: repoKey).isEmpty
        }

        let tab = repoTabs.remove(at: index)
        terminateTabProcess(tab)

        if repoTabs.isEmpty {
            tabsByRepo.removeValue(forKey: repoKey)
            selectedTabIDByRepo.removeValue(forKey: repoKey)
            return true
        }

        tabsByRepo[repoKey] = repoTabs
        if selectedTabIDByRepo[repoKey] == id {
            let nextIndex = min(index, repoTabs.count - 1)
            selectedTabIDByRepo[repoKey] = repoTabs[nextIndex].id
            focusRequestToken += 1
        }
        return false
    }

    func closeAllTabs(for repoKey: String) {
        guard let repoTabs = tabsByRepo.removeValue(forKey: repoKey) else { return }
        selectedTabIDByRepo.removeValue(forKey: repoKey)
        for tab in repoTabs {
            terminateTabProcess(tab)
        }
    }

    func terminateAllSessions() {
        let allTabs = tabsByRepo.values.flatMap { $0 }
        tabsByRepo.removeAll()
        selectedTabIDByRepo.removeAll()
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

    fileprivate func handleProcessTerminated(repoKey: String, tabID: UUID) {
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

    private func buildEnvironment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "VibeGit"
        if env["LANG"] == nil || env["LANG"]?.isEmpty == true {
            env["LANG"] = "en_US.UTF-8"
        }
        return env.map { "\($0.key)=\($0.value)" }
    }
}
