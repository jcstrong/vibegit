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
    case agentSession(source: AgentSessionSource, sessionID: String?)
}

@MainActor
@Observable
final class TerminalTab: Identifiable {
    let id: UUID
    let repoKey: String
    let workingDirectory: String
    let pane: TerminalPane
    var kind: TerminalTabKind
    var title: String
    var isRunning: Bool
    var exitCode: Int32?
    let terminalView: LocalProcessTerminalView

    // Agent session binding state (used when launching a new unbound session tab)
    var agentSessionGroupID: String?
    var pendingSessionStartedAt: Date?
    var pendingKnownSessionIDs: Set<String> = []

    // Multi-step workflow & lifecycle runtime state
    var runConfigMode: RunTaskMode?
    var runConfigPort: Int?
    var stepStates: [RunStepExecutionState] = []
    var portStatus: RunPortStatus = .idle
    var startedAt: Date?
    var finishedAt: Date?
    var notifyOnComplete: Bool = false

    fileprivate var isClosing = false
    fileprivate var delegateProxy: TerminalTabDelegateProxy?
    fileprivate var stepEventsURL: URL?
    fileprivate var cleanupURLs: [URL] = []
    fileprivate var monitorTask: Task<Void, Never>?
    fileprivate var launchPrepTask: Task<Void, Never>?
    fileprivate var postStartTask: Task<Void, Never>?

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

    var isAgentSessionTab: Bool {
        if case .agentSession = kind { return true }
        return false
    }

    var agentSessionSource: AgentSessionSource? {
        if case let .agentSession(source, _) = kind {
            return source
        }
        return nil
    }

    var agentSessionID: String? {
        if case let .agentSession(_, sessionID) = kind {
            return sessionID
        }
        return nil
    }

    var isUnboundAgentSessionTab: Bool {
        if case let .agentSession(_, sessionID) = kind {
            return sessionID == nil
        }
        return false
    }

    var stepSummaryText: String? {
        guard !stepStates.isEmpty else { return nil }
        let total = stepStates.count
        if let running = stepStates.first(where: {
            if case .running = $0.status { return true }
            return false
        }) {
            return "\(running.stepIndex + 1)/\(total) \(running.name)"
        }
        if let failed = stepStates.first(where: {
            if case .failed = $0.status { return true }
            return false
        }) {
            return "失败 \(failed.stepIndex + 1)/\(total)"
        }
        let succeededCount = stepStates.filter {
            if case .succeeded = $0.status { return true }
            return false
        }.count
        if succeededCount == total {
            return "完成 \(total)/\(total)"
        }
        return "\(succeededCount)/\(total)"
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
        guard let tab, !tab.isRunTab, !tab.isAgentSessionTab else { return }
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
    var onAgentSessionTabExited: ((String, UUID, AgentSessionSource?) -> Void)?

    private static let maxScrollbackLines = 5000

    func tabs(for repoKey: String) -> [TerminalTab] {
        tabsByRepo[repoKey] ?? []
    }

    func tabs(for repoKey: String, pane: TerminalPane) -> [TerminalTab] {
        tabs(for: repoKey).filter { $0.pane == pane }
    }

    func runTab(for configID: UUID, repoKey: String) -> TerminalTab? {
        tabs(for: repoKey).first { $0.runConfigID == configID }
    }

    func agentSessionTab(
        sessionID: String,
        repoKey: String,
        source: AgentSessionSource? = nil
    ) -> TerminalTab? {
        let overlayTabs = tabs(for: repoKey, pane: .overlay)
        return overlayTabs.first { tab in
            guard case let .agentSession(tabSource, tabSessionID) = tab.kind else { return false }
            guard tabSessionID == sessionID else { return false }
            if let source {
                return tabSource == source
            }
            return true
        }
    }

    func runningAgentSessionKeys(for repoKey: String) -> Set<String> {
        Set(tabs(for: repoKey, pane: .overlay).compactMap { tab in
            guard tab.isRunning,
                  case let .agentSession(source, sessionID) = tab.kind,
                  let sessionID else {
                return nil
            }
            return "\(source.rawValue):\(sessionID)"
        })
    }

    func hasRunningUnboundAgentSessionTabs(for repoKey: String) -> Bool {
        tabs(for: repoKey, pane: .overlay).contains { $0.isRunning && $0.isUnboundAgentSessionTab }
    }

    @discardableResult
    func bindAgentSession(tabID: UUID, repoKey: String, item: AgentSessionItem) -> Bool {
        guard let tab = tabs(for: repoKey, pane: .overlay).first(where: { $0.id == tabID }),
              case let .agentSession(tabSource, nil) = tab.kind,
              tabSource == item.source else {
            return false
        }
        tab.kind = .agentSession(source: item.source, sessionID: item.sessionID)
        let shortTitle = AgentSessionPathMatcher.sanitizeTitle(item.title, fallback: item.sessionID, maxLength: 24)
        tab.title = "\(item.source.displayName) · \(shortTitle)"
        tab.pendingSessionStartedAt = nil
        tab.pendingKnownSessionIDs = []
        return true
    }

    func updateFallbackAgentSessionTitle(tabID: UUID, repoKey: String, item: AgentSessionItem) {
        guard let tab = tabs(for: repoKey, pane: .overlay).first(where: { $0.id == tabID }),
              case let .agentSession(tabSource, tabSessionID) = tab.kind,
              tabSource == item.source,
              tabSessionID == item.sessionID else {
            return
        }
        let fallbackShort = AgentSessionPathMatcher.sanitizeTitle(nil, fallback: item.sessionID, maxLength: 24)
        let fallbackTitle = "\(item.source.displayName) · \(fallbackShort)"
        let trimmedItemTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard tab.title == fallbackTitle, !trimmedItemTitle.isEmpty, trimmedItemTitle != item.sessionID else {
            return
        }
        let shortTitle = AgentSessionPathMatcher.sanitizeTitle(item.title, fallback: item.sessionID, maxLength: 24)
        tab.title = "\(item.source.displayName) · \(shortTitle)"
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
    func launchAgentTab(
        for repoKey: String,
        workingDirectory: String,
        title: String,
        shellCommand: String,
        extraEnv: [String: String] = [:],
        fontSize: CGFloat
    ) -> TerminalTab {
        let shellPath = resolveLoginShell()
        let effectiveAppearance = (NSApp as NSApplication?)?.effectiveAppearance
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)
        let terminalView = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        terminalView.changeScrollback(Self.maxScrollbackLines)
        applyAppearance(to: terminalView, isDark: isDark, fontSize: fontSize)

        let tab = TerminalTab(
            repoKey: repoKey,
            workingDirectory: workingDirectory,
            pane: .overlay,
            title: title,
            terminalView: terminalView
        )
        let proxy = TerminalTabDelegateProxy(tab: tab, manager: self)
        tab.delegateProxy = proxy
        terminalView.processDelegate = proxy

        var repoTabs = tabsByRepo[repoKey] ?? []
        repoTabs.append(tab)
        tabsByRepo[repoKey] = repoTabs
        selectedTabIDByRepo[repoKey] = tab.id
        selectedOverlayTabIDByRepo[repoKey] = tab.id
        focusRequestToken += 1

        let env = buildEnvironment(extraMap: extraEnv)
        let validDirectory = resolveWorkingDirectory(workingDirectory)
        let quotedShell = AgentBridge.shellSingleQuoted(shellPath)
        let wrappedCommand = "\(shellCommand); exec \(quotedShell) -l"
        terminalView.startProcess(
            executable: shellPath,
            args: ["-l", "-c", wrappedCommand],
            environment: env,
            execName: nil,
            currentDirectory: validDirectory
        )

        return tab
    }

    /// Launches an Agent CLI session (resume or new) directly in a login shell `-l -c <cmd>`
    /// WITHOUT appending `; exec shell -l` so process exit fires `processTerminated` and triggers list refresh.
    @discardableResult
    func launchAgentSessionTab(
        for repoKey: String,
        workingDirectory: String,
        source: AgentSessionSource,
        sessionID: String?,
        title: String,
        shellCommand: String,
        fontSize: CGFloat,
        startProcess: Bool = true,
        groupID: String? = nil,
        knownSessionIDs: Set<String> = [],
        startedAt: Date = Date()
    ) -> TerminalTab {
        let shellPath = resolveLoginShell()
        let effectiveAppearance = (NSApp as NSApplication?)?.effectiveAppearance
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)
        let terminalView = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        terminalView.changeScrollback(Self.maxScrollbackLines)
        applyAppearance(to: terminalView, isDark: isDark, fontSize: fontSize)

        let tab = TerminalTab(
            repoKey: repoKey,
            workingDirectory: workingDirectory,
            pane: .overlay,
            kind: .agentSession(source: source, sessionID: sessionID),
            title: title,
            terminalView: terminalView
        )
        tab.agentSessionGroupID = groupID ?? source.rawValue
        if sessionID == nil {
            tab.pendingSessionStartedAt = startedAt
            tab.pendingKnownSessionIDs = knownSessionIDs
        }
        let proxy = TerminalTabDelegateProxy(tab: tab, manager: self)
        tab.delegateProxy = proxy
        terminalView.processDelegate = proxy

        var repoTabs = tabsByRepo[repoKey] ?? []
        repoTabs.append(tab)
        tabsByRepo[repoKey] = repoTabs
        selectedTabIDByRepo[repoKey] = tab.id
        selectedOverlayTabIDByRepo[repoKey] = tab.id
        focusRequestToken += 1

        if startProcess {
            let env = buildEnvironment()
            let validDirectory = resolveWorkingDirectory(workingDirectory)
            terminalView.startProcess(
                executable: shellPath,
                args: ["-l", "-c", shellCommand],
                environment: env,
                execName: nil,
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
        branch: String = "",
        repoName: String = "",
        sshHost: SSHHostConfig? = nil,
        fontSize: CGFloat
    ) -> TerminalTab {
        let effectiveAppearance = (NSApp as NSApplication?)?.effectiveAppearance
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)

        let terminalView = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        terminalView.changeScrollback(Self.maxScrollbackLines)
        applyAppearance(to: terminalView, isDark: isDark, fontSize: fontSize)

        let context = RunVariableContext(
            workspaceRoot: repoPath,
            repoName: repoName,
            branch: branch,
            port: config.targetPort
        )
        let mergedEnvMap = RunVariableResolver.mergedEnvironment(
            base: config.environmentVariables,
            context: context
        )
        let resolvedWD = RunVariableResolver.resolveWorkingDirectory(
            config.workingDirectory,
            context: context,
            env: mergedEnvMap
        )

        let tab = TerminalTab(
            repoKey: repoKey,
            workingDirectory: resolvedWD,
            pane: .runBottom,
            kind: .run(configID: config.id, configName: config.displayName),
            title: config.displayName,
            terminalView: terminalView
        )
        tab.runConfigMode = config.mode
        tab.runConfigPort = config.targetPort
        tab.notifyOnComplete = config.lifecycle?.postStart?.notifyOnComplete ?? false
        tab.startedAt = Date()
        tab.portStatus = config.targetPort != nil ? .starting : .idle
        tab.stepStates = config.effectiveSteps.enumerated().map { idx, step in
            RunStepExecutionState(id: step.id, stepIndex: idx, name: step.displayName, status: .pending)
        }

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

        if let sshHost {
            launchRemoteConfiguration(config, on: tab, context: context, mergedEnv: mergedEnvMap, sshHost: sshHost)
            return tab
        }

        let needsPortCleanup = config.lifecycle?.restartPolicy == .gracefulPortKill && config.targetPort != nil
        let processNameTarget = config.lifecycle?.processName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let needsProcessCleanup = config.lifecycle?.restartPolicy == .processNameKill && !processNameTarget.isEmpty

        if needsPortCleanup || needsProcessCleanup {
            let gracefulTimeout = config.lifecycle?.gracefulTimeoutSeconds ?? 3
            let portToFree = needsPortCleanup ? config.targetPort : nil
            let procToFree = needsProcessCleanup ? processNameTarget : nil

            let tabID = tab.id
            let repoKey = tab.repoKey
            tab.launchPrepTask = Task { @MainActor [weak self] in
                guard let self else { return }
                if let portToFree {
                    await RunPortProcessManager.gracefulStopPort(
                        portToFree,
                        timeoutSeconds: gracefulTimeout
                    ) { [weak self] message in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  let target = self.tabs(for: repoKey).first(where: { $0.id == tabID }),
                                  !target.isClosing else { return }
                            target.terminalView.feed(text: "\u{1B}[90m[\(message)]\u{1B}[0m\r\n")
                        }
                    }
                }
                if let procToFree {
                    await RunPortProcessManager.gracefulStopProcessName(
                        procToFree,
                        timeoutSeconds: gracefulTimeout
                    ) { [weak self] message in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  let target = self.tabs(for: repoKey).first(where: { $0.id == tabID }),
                                  !target.isClosing else { return }
                            target.terminalView.feed(text: "\u{1B}[90m[\(message)]\u{1B}[0m\r\n")
                        }
                    }
                }
                guard !Task.isCancelled,
                      let target = self.tabs(for: repoKey).first(where: { $0.id == tabID }),
                      !target.isClosing else { return }
                self.launchLocalPreparedConfiguration(
                    config,
                    on: target,
                    context: context,
                    mergedEnv: mergedEnvMap
                )
            }
        } else {
            launchLocalPreparedConfiguration(
                config,
                on: tab,
                context: context,
                mergedEnv: mergedEnvMap
            )
        }

        return tab
    }

    private func launchLocalPreparedConfiguration(
        _ config: RunConfiguration,
        on tab: TerminalTab,
        context: RunVariableContext,
        mergedEnv: [String: String]
    ) {
        let env = buildEnvironment(extraMap: mergedEnv)
        do {
            let prepared = try RunWorkflowRunner.prepareLaunch(config: config, context: context)
            tab.stepEventsURL = prepared.eventsURL
            tab.cleanupURLs = prepared.cleanupURLs

            let validDirectory = resolveWorkingDirectory(prepared.workingDirectory)
            tab.terminalView.startProcess(
                executable: "/bin/zsh",
                args: [prepared.scriptURL.path],
                environment: env,
                execName: nil,
                currentDirectory: validDirectory
            )

            startMonitoring(tab: tab, config: config, context: context, mergedEnv: mergedEnv)
        } catch {
            // Fallback: execute single command directly if temp script creation fails
            let shellPath = resolveLoginShell()
            let shellName = URL(fileURLWithPath: shellPath).lastPathComponent
            let command = RunVariableResolver.resolve(
                config.command.trimmingCharacters(in: .whitespacesAndNewlines),
                context: context,
                env: mergedEnv
            )
            let validDirectory = resolveWorkingDirectory(tab.workingDirectory)
            tab.terminalView.feed(text: "\u{1B}[90m$ \(command)\u{1B}[0m\r\n")
            let args = shellName == "fish" ? ["-l", "-c", command] : ["-l", "-i", "-c", command]
            tab.terminalView.startProcess(
                executable: shellPath,
                args: args,
                environment: env,
                execName: nil,
                currentDirectory: validDirectory
            )
        }
    }

    private func launchRemoteConfiguration(
        _ config: RunConfiguration,
        on tab: TerminalTab,
        context: RunVariableContext,
        mergedEnv: [String: String],
        sshHost: SSHHostConfig
    ) {
        let env = buildEnvironment(extraMap: mergedEnv)
        let activeSteps = config.effectiveSteps
        let joinedCommand = activeSteps.map { step in
            let stepEnv = RunVariableResolver.mergedEnvironment(
                base: config.environmentVariables,
                stepOverrides: step.environmentVariables,
                context: context
            )
            let resolvedCmd = RunVariableResolver.resolve(
                step.command.trimmingCharacters(in: .whitespacesAndNewlines),
                context: context,
                env: stepEnv
            )
            let stepWD = step.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            if !stepWD.isEmpty && stepWD != "." {
                let interpolated = RunVariableResolver.resolve(stepWD, context: context, env: stepEnv)
                return "(cd \(SSHTransport.remotePathExpression(interpolated)) && \(resolvedCmd))"
            }
            return resolvedCmd
        }.joined(separator: " && ")

        let remoteDir = tab.workingDirectory
        tab.terminalView.feed(text: "\u{1B}[90m$ [SSH:\(sshHost.displayLabel)] \(joinedCommand)\u{1B}[0m\r\n")
        let wrapped = SSHTransport.buildRemoteCommand(
            "cd \(SSHTransport.remotePathExpression(remoteDir)) && \(joinedCommand)",
            extraEnv: mergedEnv
        )
        let sshArgs = SSHTransport.baseSSHArguments(for: sshHost, forceTTY: true) + [wrapped]
        tab.terminalView.startProcess(
            executable: "/usr/bin/ssh",
            args: sshArgs,
            environment: env,
            execName: nil,
            currentDirectory: NSHomeDirectory()
        )
    }

    private func startMonitoring(
        tab: TerminalTab,
        config: RunConfiguration,
        context: RunVariableContext,
        mergedEnv: [String: String]
    ) {
        tab.monitorTask?.cancel()
        let port = config.mode == .service ? config.targetPort : nil
        let postStart = config.lifecycle?.postStart

        tab.monitorTask = Task { @MainActor [weak self, weak tab] in
            var tick = 0
            while !Task.isCancelled, let self, let tab, tab.isRunning, !tab.isClosing {
                self.syncStepEvents(for: tab)
                if let port, tick % 10 == 0 {
                    let listening = await RunPortProcessManager.isPortListening(port)
                    if !Task.isCancelled && tab.isRunning && !tab.isClosing {
                        tab.portStatus = listening ? .listening(port: port) : .starting
                    }
                }
                tick += 1
                try? await Task.sleep(for: .milliseconds(150))
            }
        }

        if let postStart,
           (postStart.healthCheckURL?.isEmpty == false || postStart.openURLOnReady?.isEmpty == false) {
            let tabID = tab.id
            let repoKey = tab.repoKey
            tab.postStartTask?.cancel()
            tab.postStartTask = Task { [weak self] in
                await RunWorkflowRunner.runPostStartActions(
                    postStart,
                    context: context,
                    env: mergedEnv,
                    isStillRunning: { [weak self] in
                        guard let manager = self else { return false }
                        return await MainActor.run {
                            guard let target = manager.tabs(for: repoKey).first(where: { $0.id == tabID }) else {
                                return false
                            }
                            return target.isRunning && !target.isClosing
                        }
                    },
                    onReady: { [weak self] in
                        guard let manager = self else { return }
                        Task { @MainActor in
                            guard let target = manager.tabs(for: repoKey).first(where: { $0.id == tabID }),
                                  let port = target.runConfigPort else { return }
                            target.portStatus = .listening(port: port)
                        }
                    }
                )
            }
        }
    }

    private func syncStepEvents(for tab: TerminalTab) {
        guard let eventsURL = tab.stepEventsURL, !tab.stepStates.isEmpty else { return }
        let events = RunWorkflowRunner.readEvents(from: eventsURL)
        guard !events.isEmpty else { return }

        var states = tab.stepStates
        for event in events {
            guard event.index >= 0, event.index < states.count else { continue }
            switch event.event {
            case "step_start":
                if case .pending = states[event.index].status {
                    states[event.index].status = .running(startedAt: Date())
                }
            case "step_end":
                let code = event.exitCode ?? 0
                let dur = max(0, event.durationMs ?? 0)
                if code == 0 {
                    states[event.index].status = .succeeded(durationMs: dur)
                } else {
                    states[event.index].status = .failed(exitCode: code, durationMs: dur)
                }
            default:
                break
            }
        }
        tab.stepStates = states
    }

    private func finalizeRunTab(_ tab: TerminalTab, exitCode: Int32?, stoppedManually: Bool) {
        tab.launchPrepTask?.cancel()
        tab.launchPrepTask = nil
        tab.monitorTask?.cancel()
        tab.monitorTask = nil
        tab.postStartTask?.cancel()
        tab.postStartTask = nil
        tab.finishedAt = Date()

        syncStepEvents(for: tab)

        if !tab.stepStates.isEmpty {
            var states = tab.stepStates
            for idx in states.indices {
                switch states[idx].status {
                case .running(let startedAt):
                    let elapsed = max(0, Int(Date().timeIntervalSince(startedAt) * 1000))
                    if stoppedManually {
                        states[idx].status = .failed(exitCode: 143, durationMs: elapsed)
                    } else if let code = exitCode, code != 0 {
                        states[idx].status = .failed(exitCode: code, durationMs: elapsed)
                    } else {
                        states[idx].status = .succeeded(durationMs: elapsed)
                    }
                case .pending:
                    if stoppedManually || (exitCode ?? 0) != 0 {
                        states[idx].status = .skipped
                    }
                default:
                    break
                }
            }
            tab.stepStates = states
        }

        if stoppedManually {
            tab.portStatus = .stopped
        } else if exitCode == 0 {
            tab.portStatus = .stopped
            if tab.runConfigMode == .oneshot && tab.notifyOnComplete {
                RunWorkflowRunner.sendNotification(
                    title: "运行完成",
                    body: "\(tab.title) 已成功执行完成"
                )
            }
        } else {
            tab.portStatus = .failed
        }

        let urlsToClean = tab.cleanupURLs
        tab.cleanupURLs = []
        tab.stepEventsURL = nil
        if !urlsToClean.isEmpty {
            RunWorkflowRunner.cleanup(urlsToClean)
        }
    }

    func stopRunConfiguration(configID: UUID, for repoKey: String) {
        guard let tab = tabs(for: repoKey).first(where: { $0.runConfigID == configID }),
              tab.isRunning else {
            return
        }
        tab.isClosing = true
        tab.launchPrepTask?.cancel()
        tab.launchPrepTask = nil
        let pid = tab.terminalView.process.shellPid
        if pid > 0 {
            kill(-pid, SIGTERM)
        }
        tab.terminalView.terminate()
        tab.isRunning = false
        finalizeRunTab(tab, exitCode: 143, stoppedManually: true)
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

    /// Reads recent text output directly from SwiftTerm's buffer without modifying shell HISTFILE or preexec.
    func recentTerminalOutput(
        for tab: TerminalTab,
        maxLines: Int = 120,
        maxChars: Int = 8000
    ) -> String {
        let data = tab.terminalView.getBufferAsData(kind: .active, encoding: .utf8)
        guard let raw = String(data: data, encoding: .utf8), !raw.isEmpty else {
            return ""
        }
        var lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }

        while let last = lines.last, last.isEmpty {
            lines.removeLast()
        }
        if lines.count > maxLines {
            lines = Array(lines.suffix(maxLines))
        }
        let joined = lines.joined(separator: "\n")
        if joined.count > maxChars {
            return String(joined.suffix(maxChars))
        }
        return joined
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

    func handleProcessTerminated(repoKey: String, tabID: UUID, exitCode: Int32?) {
        if let tab = tabs(for: repoKey).first(where: { $0.id == tabID }), tab.isRunTab {
            finalizeRunTab(tab, exitCode: exitCode, stoppedManually: false)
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
        if let tab = tabs(for: repoKey).first(where: { $0.id == tabID }), tab.isAgentSessionTab {
            tab.isRunning = false
            tab.exitCode = exitCode
            if let code = exitCode {
                if code == 0 {
                    tab.terminalView.feed(text: "\r\n\u{1B}[90m[Agent 会话已退出，退出码: 0]\u{1B}[0m\r\n")
                } else {
                    tab.terminalView.feed(text: "\r\n\u{1B}[31m[Agent 会话已退出，退出码: \(code)]\u{1B}[0m\r\n")
                }
            } else {
                tab.terminalView.feed(text: "\r\n\u{1B}[90m[Agent 会话已结束]\u{1B}[0m\r\n")
            }
            onAgentSessionTabExited?(repoKey, tabID, tab.agentSessionSource)
            return
        }
        onTabProcessExited?(repoKey, tabID)
    }

    private func terminateTabProcess(_ tab: TerminalTab) {
        tab.isClosing = true
        tab.launchPrepTask?.cancel()
        tab.launchPrepTask = nil
        tab.monitorTask?.cancel()
        tab.monitorTask = nil
        tab.postStartTask?.cancel()
        tab.postStartTask = nil
        tab.terminalView.processDelegate = nil
        if tab.isRunning {
            let pid = tab.terminalView.process.shellPid
            if pid > 0 {
                kill(-pid, SIGHUP)
            }
            tab.terminalView.terminate()
            tab.isRunning = false
        }
        let urlsToClean = tab.cleanupURLs
        tab.cleanupURLs = []
        tab.stepEventsURL = nil
        if !urlsToClean.isEmpty {
            RunWorkflowRunner.cleanup(urlsToClean)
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

    private func buildEnvironment(extraMap: [String: String] = [:]) -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "GitWish"
        if env["LANG"] == nil || env["LANG"]?.isEmpty == true {
            env["LANG"] = "en_US.UTF-8"
        }
        for (key, value) in extraMap {
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { continue }
            env[trimmedKey] = value
        }
        return env.map { "\($0.key)=\($0.value)" }
    }
}
