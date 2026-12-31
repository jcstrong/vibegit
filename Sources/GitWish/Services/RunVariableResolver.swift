import Foundation

struct RunVariableContext: Sendable, Equatable {
    var workspaceRoot: String
    var repoName: String
    var branch: String
    var port: Int?
    var stepIndex: Int?

    init(
        workspaceRoot: String,
        repoName: String = "",
        branch: String = "",
        port: Int? = nil,
        stepIndex: Int? = nil
    ) {
        self.workspaceRoot = workspaceRoot
        self.repoName = repoName.isEmpty
            ? URL(fileURLWithPath: workspaceRoot).lastPathComponent
            : repoName
        self.branch = branch
        self.port = port
        self.stepIndex = stepIndex
    }
}

enum RunVariableResolver {
    /// Resolves `${WORKSPACE_ROOT}`, `${REPO_NAME}`, `${BRANCH}`, `${PORT}`, and `${STEP_INDEX}`.
    /// Single source of truth for `${PORT}`: uses `env["PORT"]` if explicitly non-empty,
    /// otherwise falls back to `context.port` (sourced from `lifecycle.port`).
    static func resolve(
        _ input: String,
        context: RunVariableContext,
        env: [String: String] = [:]
    ) -> String {
        guard input.contains("${") else { return input }

        let resolvedPort: String = {
            if let explicit = env["PORT"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !explicit.isEmpty {
                return explicit
            }
            if let port = context.port, port > 0 {
                return String(port)
            }
            return ""
        }()

        var output = input
        output = output.replacingOccurrences(of: "${WORKSPACE_ROOT}", with: context.workspaceRoot)
        output = output.replacingOccurrences(of: "${REPO_NAME}", with: context.repoName)
        output = output.replacingOccurrences(of: "${BRANCH}", with: context.branch)
        if !resolvedPort.isEmpty {
            output = output.replacingOccurrences(of: "${PORT}", with: resolvedPort)
        }
        if let stepIndex = context.stepIndex {
            output = output.replacingOccurrences(of: "${STEP_INDEX}", with: String(stepIndex))
        }
        return output
    }

    /// Merges base config env vars with step-level overrides, injects `PORT` from `context.port`
    /// when not explicitly overridden, and resolves variable interpolation across values.
    static func mergedEnvironment(
        base: [RunEnvVar],
        stepOverrides: [RunEnvVar] = [],
        context: RunVariableContext
    ) -> [String: String] {
        var raw: [String: String] = [:]
        for item in base where item.isEnabled {
            let key = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            raw[key] = item.value
        }
        for item in stepOverrides where item.isEnabled {
            let key = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            raw[key] = item.value
        }

        // Single source of truth for PORT: inject lifecycle.port only when env did not set a non-empty PORT.
        let existingPort = raw["PORT"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if existingPort.isEmpty, let port = context.port, port > 0 {
            raw["PORT"] = String(port)
        }

        var resolved: [String: String] = [:]
        resolved.reserveCapacity(raw.count)
        for (key, value) in raw {
            resolved[key] = resolve(value, context: context, env: raw)
        }
        return resolved
    }

    /// Resolves a step or config working directory relative to `context.workspaceRoot`,
    /// falling back to `fallback` when `raw` is empty.
    static func resolveWorkingDirectory(
        _ raw: String,
        fallback: String = "",
        context: RunVariableContext,
        env: [String: String] = [:]
    ) -> String {
        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmedRaw.isEmpty
            ? fallback.trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmedRaw
        let interpolated = resolve(candidate, context: context, env: env)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if interpolated.isEmpty || interpolated == "." {
            return context.workspaceRoot
        }
        if interpolated.hasPrefix("/") {
            return (interpolated as NSString).standardizingPath
        }
        return ((context.workspaceRoot as NSString).appendingPathComponent(interpolated) as NSString).standardizingPath
    }
}
