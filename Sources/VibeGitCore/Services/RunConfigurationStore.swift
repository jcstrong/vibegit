import Foundation

public struct RunConfigurationStore: Sendable {
    public static let projectDirectoryName = ".vibegit"
    public static let projectConfigFileName = "run-configs.json"
    public static let localOverrideFileName = "run-configs.local.json"
    public static let localOverrideExcludeEntry = ".vibegit/run-configs.local.json"

    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = appSupport
                .appendingPathComponent("VibeGit", isDirectory: true)
                .appendingPathComponent("run-configurations.json")
        }
    }

    public static func projectConfigURL(for repoPath: String) -> URL {
        URL(fileURLWithPath: repoPath, isDirectory: true)
            .appendingPathComponent(projectDirectoryName, isDirectory: true)
            .appendingPathComponent(projectConfigFileName)
    }

    public static func localOverrideURL(for repoPath: String) -> URL {
        URL(fileURLWithPath: repoPath, isDirectory: true)
            .appendingPathComponent(projectDirectoryName, isDirectory: true)
            .appendingPathComponent(localOverrideFileName)
    }

    // MARK: - AppSupport Store (Selected ID, Remote Repos, Legacy Fallback)

    public func loadAll() -> [String: RepoRunConfigurationState] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              !data.isEmpty,
              let decoded = try? JSONDecoder().decode([String: RepoRunConfigurationState].self, from: data) else {
            return [:]
        }
        return decoded
    }

    public func saveAll(_ states: [String: RepoRunConfigurationState]) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(states) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    /// Loads merged project configurations when `.vibegit/run-configs.json` (or `.local.json`) exists;
    /// otherwise falls back to the AppSupport store. Never creates `.vibegit/`.
    public func state(for repoPath: String) -> RepoRunConfigurationState? {
        let appSupportState = loadAll()[repoPath]
        if let projectConfigs = loadProjectConfigurations(for: repoPath) {
            return RepoRunConfigurationState(
                configurations: projectConfigs,
                selectedConfigurationID: appSupportState?.selectedConfigurationID
            )
        }
        return appSupportState
    }

    public func saveState(_ state: RepoRunConfigurationState, for repoPath: String) {
        var all = loadAll()
        all[repoPath] = state
        saveAll(all)
    }

    /// Persists only the selected configuration ID in AppSupport without touching `.vibegit/`.
    public func saveSelectedConfigurationID(_ id: UUID?, for repoPath: String) {
        var all = loadAll()
        var entry = all[repoPath] ?? RepoRunConfigurationState()
        entry.selectedConfigurationID = id
        all[repoPath] = entry
        saveAll(all)
    }

    public func removeState(for repoPath: String) {
        var all = loadAll()
        guard all.removeValue(forKey: repoPath) != nil else { return }
        saveAll(all)
    }

    // MARK: - Project-Level `.vibegit/run-configs.json` & `.local.json`

    public func hasProjectConfigFile(for repoPath: String) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: Self.projectConfigURL(for: repoPath).path)
            || fm.fileExists(atPath: Self.localOverrideURL(for: repoPath).path)
    }

    /// Reads and merges `.vibegit/run-configs.json` with optional `.vibegit/run-configs.local.json`.
    /// Returns `nil` when neither project file exists. Never creates directories or files.
    public func loadProjectConfigurations(for repoPath: String) -> [RunConfiguration]? {
        let fm = FileManager.default
        let sharedURL = Self.projectConfigURL(for: repoPath)
        let localURL = Self.localOverrideURL(for: repoPath)

        let hasShared = fm.fileExists(atPath: sharedURL.path)
        let hasLocal = fm.fileExists(atPath: localURL.path)
        guard hasShared || hasLocal else { return nil }

        var configs: [RunConfiguration] = []
        if hasShared, let data = try? Data(contentsOf: sharedURL), !data.isEmpty {
            if let doc = try? JSONDecoder().decode(RunConfigFileDocument.self, from: data) {
                configs = doc.configurations
            } else if let array = try? JSONDecoder().decode([RunConfiguration].self, from: data) {
                configs = array
            }
        }

        if hasLocal, let localData = try? Data(contentsOf: localURL), !localData.isEmpty,
           let localDoc = try? JSONDecoder().decode(RunLocalOverrideDocument.self, from: localData) {
            configs = Self.mergeLocalOverrides(localDoc, into: configs)
        }

        return configs
    }

    public static func mergeLocalOverrides(
        _ localDoc: RunLocalOverrideDocument,
        into base: [RunConfiguration]
    ) -> [RunConfiguration] {
        var result: [RunConfiguration] = []
        result.reserveCapacity(base.count + localDoc.extraConfigurations.count)

        for var config in base {
            let trimmedName = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchingOverride = localDoc.overrides.first { override in
                if let oid = override.id, oid == config.id {
                    return true
                }
                if let oname = override.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !oname.isEmpty,
                   oname == trimmedName {
                    return true
                }
                return false
            }

            if let override = matchingOverride {
                if override.disabled == true {
                    continue
                }
                if let port = override.port {
                    var lifecycle = config.lifecycle ?? RunLifecycleConfig()
                    lifecycle.port = port
                    config.lifecycle = lifecycle
                }
                if let wd = override.workingDirectory {
                    config.workingDirectory = wd
                }
                if let overrideEnv = override.environmentVariables, !overrideEnv.isEmpty {
                    var mergedEnv = config.environmentVariables
                    for item in overrideEnv {
                        let key = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !key.isEmpty else { continue }
                        if let idx = mergedEnv.firstIndex(where: { $0.key.trimmingCharacters(in: .whitespacesAndNewlines) == key }) {
                            mergedEnv[idx].value = item.value
                            mergedEnv[idx].isEnabled = item.isEnabled
                        } else {
                            mergedEnv.append(item)
                        }
                    }
                    config.environmentVariables = mergedEnv
                }
                config.isLocalOverride = true
            }

            result.append(config)
        }

        for var extra in localDoc.extraConfigurations {
            extra.isLocalOverride = true
            extra.isLocalOnly = true
            if let existingIndex = result.firstIndex(where: { $0.id == extra.id }) {
                result[existingIndex] = extra
            } else {
                result.append(extra)
            }
        }

        return result
    }

    /// Writes shared project configurations to `<repoPath>/.vibegit/run-configs.json`.
    /// Creates `.vibegit/` strictly on this explicit save call.
    public func saveProjectConfigurations(_ configs: [RunConfiguration], for repoPath: String) {
        let sharedURL = Self.projectConfigURL(for: repoPath)
        let dir = sharedURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let sharedConfigs = configs.filter { !$0.isLocalOnly }
        let doc = RunConfigFileDocument(schemaVersion: 2, configurations: sharedConfigs)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(doc) else { return }
        try? data.write(to: sharedURL, options: [.atomic])
    }

    /// Writes machine-local overrides to `<repoPath>/.vibegit/run-configs.local.json`
    /// and automatically registers it in `<repo>/.git/info/exclude` without touching `.gitignore`.
    public func saveLocalOverrideDocument(_ doc: RunLocalOverrideDocument, for repoPath: String) {
        let localURL = Self.localOverrideURL(for: repoPath)
        let dir = localURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(doc) else { return }
        try? data.write(to: localURL, options: [.atomic])

        ensureExcludedInGitInfo(repoPath: repoPath, entry: Self.localOverrideExcludeEntry)
    }

    /// Ensures `entry` is listed in `<gitDir>/info/exclude` (supports standard `.git` dir and worktree `.git` file).
    public func ensureExcludedInGitInfo(repoPath: String, entry: String) {
        let fm = FileManager.default
        guard let gitDirURL = Self.resolveGitDirectory(for: repoPath, fileManager: fm) else {
            return
        }

        let infoDir = gitDirURL.appendingPathComponent("info", isDirectory: true)
        let excludeURL = infoDir.appendingPathComponent("exclude")

        let existingContent = (try? String(contentsOf: excludeURL, encoding: .utf8)) ?? ""
        let existingLines = existingContent
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }

        guard !existingLines.contains(entry) else { return }

        try? fm.createDirectory(at: infoDir, withIntermediateDirectories: true)
        var updated = existingContent
        if !updated.isEmpty && !updated.hasSuffix("\n") {
            updated.append("\n")
        }
        updated.append("\(entry)\n")
        try? updated.write(to: excludeURL, atomically: true, encoding: .utf8)
    }

    private static func resolveGitDirectory(for repoPath: String, fileManager: FileManager) -> URL? {
        let dotGitURL = URL(fileURLWithPath: repoPath, isDirectory: true).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: dotGitURL.path, isDirectory: &isDir) else {
            return nil
        }
        if isDir.boolValue {
            return dotGitURL
        }
        // Worktree / submodule `.git` file containing `gitdir: <path>`
        guard let content = try? String(contentsOf: dotGitURL, encoding: .utf8) else {
            return nil
        }
        let firstLine = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.hasPrefix("gitdir:") }
        guard let firstLine else { return nil }
        let rawPath = String(firstLine.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespaces)
        guard !rawPath.isEmpty else { return nil }
        if rawPath.hasPrefix("/") {
            return URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL
        }
        return URL(fileURLWithPath: repoPath, isDirectory: true)
            .appendingPathComponent(rawPath, isDirectory: true)
            .standardizedFileURL
    }
}
