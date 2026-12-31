import Foundation
import AppKit
import UserNotifications

struct RunWorkflowPreparedLaunch: Sendable {
    let scriptURL: URL
    let eventsURL: URL
    let workingDirectory: String
    let cleanupURLs: [URL]
}

struct RunWorkflowStepEvent: Decodable, Sendable, Equatable {
    let event: String
    let index: Int
    let exitCode: Int32?
    let durationMs: Int?
}

enum RunWorkflowRunner {
    /// Generates a temporary zsh wrapper script and sibling `.jsonl` events file for executing
    /// a single-step or multi-step `RunConfiguration` inside a SwiftTerm PTY.
    static func prepareLaunch(
        config: RunConfiguration,
        context: RunVariableContext
    ) throws -> RunWorkflowPreparedLaunch {
        let activeSteps = config.effectiveSteps
        guard !activeSteps.isEmpty else {
            throw NSError(
                domain: "GitWish.RunWorkflowRunner",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "运行配置没有可执行的步骤"]
            )
        }

        let runID = UUID().uuidString.lowercased()
        let tempDir = FileManager.default.temporaryDirectory
        let scriptURL = tempDir.appendingPathComponent("gitwish-run-\(runID).sh")
        let eventsURL = tempDir.appendingPathComponent("gitwish-run-\(runID).jsonl")

        let baseEnv = RunVariableResolver.mergedEnvironment(
            base: config.environmentVariables,
            context: context
        )
        let defaultWD = RunVariableResolver.resolveWorkingDirectory(
            config.workingDirectory,
            context: context,
            env: baseEnv
        )

        var lines: [String] = []
        lines.append("#!/bin/zsh")
        lines.append("zmodload zsh/datetime 2>/dev/null || true")
        lines.append("VG_EVENTS=\(shellQuote(eventsURL.path))")
        lines.append("VG_CHILD_PID=\"\"")
        lines.append("vg_now_ms() {")
        lines.append("  if [[ -n \"${EPOCHREALTIME:-}\" ]]; then")
        lines.append("    local raw=\"$EPOCHREALTIME\"")
        lines.append("    local secs=\"${raw%%.*}\"")
        lines.append("    local frac=\"${raw#*.}000\"")
        lines.append("    print -r -- \"$(( secs * 1000 + 10#${frac[1,3]} ))\"")
        lines.append("  else")
        lines.append("    print -r -- \"$(( $(date +%s) * 1000 ))\"")
        lines.append("  fi")
        lines.append("}")
        lines.append("vg_emit() {")
        lines.append("  print -r -- \"$1\" >> \"$VG_EVENTS\"")
        lines.append("}")
        lines.append("vg_kill_child_group() {")
        lines.append("  if [[ -n \"$VG_CHILD_PID\" ]]; then")
        lines.append("    kill -TERM -\"$VG_CHILD_PID\" 2>/dev/null || kill -TERM \"$VG_CHILD_PID\" 2>/dev/null || true")
        lines.append("  fi")
        lines.append("}")
        lines.append("vg_cleanup() {")
        lines.append("  vg_kill_child_group")
        lines.append("  rm -f \(shellQuote(scriptURL.path)) \(shellQuote(eventsURL.path)) 2>/dev/null || true")
        lines.append("}")
        lines.append("trap 'vg_kill_child_group; exit 130' INT")
        lines.append("trap 'vg_kill_child_group; exit 143' TERM HUP")
        lines.append(": > \"$VG_EVENTS\"")

        let totalSteps = activeSteps.count
        for (idx, step) in activeSteps.enumerated() {
            var stepContext = context
            stepContext.stepIndex = idx + 1

            let stepEnv = RunVariableResolver.mergedEnvironment(
                base: config.environmentVariables,
                stepOverrides: step.environmentVariables,
                context: stepContext
            )
            let stepWD = RunVariableResolver.resolveWorkingDirectory(
                step.workingDirectory,
                fallback: defaultWD,
                context: stepContext,
                env: stepEnv
            )
            let resolvedCmd = RunVariableResolver.resolve(
                step.command.trimmingCharacters(in: .whitespacesAndNewlines),
                context: stepContext,
                env: stepEnv
            )
            let stepName = step.displayName

            lines.append("")
            lines.append("# --- Step \(idx + 1)/\(totalSteps): \(stepName) ---")
            if totalSteps > 1 {
                lines.append("printf '\\033[1;36m[%d/%d] %s\\033[0m\\r\\n' \(idx + 1) \(totalSteps) \(shellQuote(stepName))")
            }
            lines.append("printf '\\033[90m$ %s\\033[0m\\r\\n' \(shellQuote(resolvedCmd))")
            lines.append("vg_emit \(shellQuote("{\"event\":\"step_start\",\"index\":\(idx)}"))")
            lines.append("VG_STEP_START=$(vg_now_ms)")
            lines.append("if ! cd \(shellQuote(stepWD)); then")
            lines.append("  VG_RC=$?")
            lines.append("  VG_STEP_END=$(vg_now_ms)")
            lines.append("  VG_DUR=$(( VG_STEP_END - VG_STEP_START ))")
            lines.append("  vg_emit \"{\\\"event\\\":\\\"step_end\\\",\\\"index\\\":\(idx),\\\"exitCode\\\":${VG_RC},\\\"durationMs\\\":${VG_DUR}}\"")
            if step.onFailure == .abort {
                lines.append("  exit $VG_RC")
            } else {
                lines.append("  printf '\\033[33m[步骤 \(idx + 1) 失败 (exit %d)，按策略继续执行]\\033[0m\\r\\n' \"$VG_RC\"")
            }
            lines.append("else")

            // Build per-step subshell exports so env overrides stay scoped to this step
            var envPrefix = ""
            for key in stepEnv.keys.sorted() {
                if let value = stepEnv[key], isValidShellIdentifier(key) {
                    envPrefix += "export \(key)=\(shellQuote(value))\n"
                }
            }

            let stepScriptContent = "\(envPrefix)\(resolvedCmd)"
            let heredocTag = "VG_STEP_EOF_\(idx)_\(runID.prefix(6))"

            if let timeout = step.timeoutSeconds, timeout > 0 {
                // Run step in background with timeout watchdog
                lines.append("  /bin/zsh -l -c \"$(cat <<'\(heredocTag)'")
                lines.append(stepScriptContent)
                lines.append(heredocTag)
                lines.append(")\" &")
                lines.append("  VG_CHILD_PID=$!")
                lines.append("  ( sleep \(timeout); if kill -0 \"$VG_CHILD_PID\" 2>/dev/null; then printf '\\r\\n\\033[31m[步骤超时 (%ds)，正在终止...]\\033[0m\\r\\n'; kill -TERM -\"$VG_CHILD_PID\" 2>/dev/null || kill -TERM \"$VG_CHILD_PID\" 2>/dev/null || true; sleep 1; kill -KILL -\"$VG_CHILD_PID\" 2>/dev/null || kill -KILL \"$VG_CHILD_PID\" 2>/dev/null || true; fi ) &")
                lines.append("  VG_WATCHDOG_PID=$!")
                lines.append("  wait \"$VG_CHILD_PID\"")
                lines.append("  VG_RC=$?")
                lines.append("  VG_CHILD_PID=\"\"")
                lines.append("  kill \"$VG_WATCHDOG_PID\" 2>/dev/null || true")
                lines.append("  wait \"$VG_WATCHDOG_PID\" 2>/dev/null || true")
            } else {
                lines.append("  /bin/zsh -l -c \"$(cat <<'\(heredocTag)'")
                lines.append(stepScriptContent)
                lines.append(heredocTag)
                lines.append(")\"")
                lines.append("  VG_RC=$?")
            }

            lines.append("  VG_STEP_END=$(vg_now_ms)")
            lines.append("  VG_DUR=$(( VG_STEP_END - VG_STEP_START ))")
            lines.append("  vg_emit \"{\\\"event\\\":\\\"step_end\\\",\\\"index\\\":\(idx),\\\"exitCode\\\":${VG_RC},\\\"durationMs\\\":${VG_DUR}}\"")
            lines.append("  if [[ \"$VG_RC\" -ne 0 ]]; then")
            if step.onFailure == .abort {
                lines.append("    exit $VG_RC")
            } else {
                lines.append("    printf '\\033[33m[步骤 \(idx + 1) 失败 (exit %d)，按策略继续执行]\\033[0m\\r\\n' \"$VG_RC\"")
            }
            lines.append("  fi")
            lines.append("fi")
        }

        lines.append("")
        lines.append("exit 0")
        lines.append("")

        let scriptBody = lines.joined(separator: "\n")
        try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: scriptURL.path
        )
        FileManager.default.createFile(atPath: eventsURL.path, contents: Data())

        return RunWorkflowPreparedLaunch(
            scriptURL: scriptURL,
            eventsURL: eventsURL,
            workingDirectory: defaultWD,
            cleanupURLs: [scriptURL, eventsURL]
        )
    }

    static func readEvents(from url: URL) -> [RunWorkflowStepEvent] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let text = String(data: data, encoding: .utf8) else {
            return []
        }
        let decoder = JSONDecoder()
        var events: [RunWorkflowStepEvent] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let lineData = trimmed.data(using: .utf8),
                  let event = try? decoder.decode(RunWorkflowStepEvent.self, from: lineData) else {
                continue
            }
            events.append(event)
        }
        return events
    }

    static func cleanup(_ urls: [URL]) {
        let fm = FileManager.default
        for url in urls {
            try? fm.removeItem(at: url)
        }
    }

    /// Runs optional post-start actions (`healthCheckURL`, `openURLOnReady`, completion notification).
    static func runPostStartActions(
        _ postStart: RunPostStartAction,
        context: RunVariableContext,
        env: [String: String] = [:],
        isStillRunning: @escaping @Sendable () async -> Bool,
        onReady: (@Sendable () -> Void)? = nil
    ) async {
        var ready = true
        if let rawHealthURL = postStart.healthCheckURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawHealthURL.isEmpty {
            let resolvedURLStr = RunVariableResolver.resolve(rawHealthURL, context: context, env: env)
            if let healthURL = URL(string: resolvedURLStr) {
                ready = false
                let timeout = TimeInterval(max(1, postStart.healthCheckTimeoutSeconds))
                let deadline = Date().addingTimeInterval(timeout)
                let sessionConfig = URLSessionConfiguration.ephemeral
                sessionConfig.timeoutIntervalForRequest = 2
                let session = URLSession(configuration: sessionConfig)

                while Date() < deadline && !Task.isCancelled {
                    if !(await isStillRunning()) {
                        return
                    }
                    var request = URLRequest(url: healthURL)
                    request.httpMethod = "GET"
                    if let (_, response) = try? await session.data(for: request),
                       let http = response as? HTTPURLResponse,
                       (200..<300).contains(http.statusCode) {
                        ready = true
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }

        guard ready, !Task.isCancelled, await isStillRunning() else { return }
        onReady?()

        if let rawOpenURL = postStart.openURLOnReady?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawOpenURL.isEmpty {
            let resolved = RunVariableResolver.resolve(rawOpenURL, context: context, env: env)
            if let url = URL(string: resolved) {
                await MainActor.run {
                    _ = NSWorkspace.shared.open(url)
                }
            }
        }
    }

    /// Sends a macOS notification when running inside an app bundle (safe no-op in `swift test`).
    static func sendNotification(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "gitwish-run-\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request)
        }
    }

    static func shellQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func isValidShellIdentifier(_ key: String) -> Bool {
        guard let first = key.first else { return false }
        let isValidFirst = first.isLetter || first == "_"
        guard isValidFirst else { return false }
        return key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }
}
