import Foundation

public struct RunConfigurationStore: Sendable {
    public static let projectDirectoryName = ".gitwish"
    public static let projectConfigFileName = "run-configs.json"
    public static let localOverrideFileName = "run-configs.local.json"
    public static let localOverrideExcludeEntry = ".gitwish/run-configs.local.json"

    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = appSupport
                .appendingPathComponent("GitWish", isDirectory: true)
                .appendingPathComponent("run-configurations.json")
        }
    }

    public static func projectConfigURL(for repoPath: String) -> URL {
        URL(fileURLWithPath: repoPath, isDirectory: true)
            .appendingPathComponent(projectDirectoryName, isDirectory: true)
            .appendingPathComponent(projectConfigFileName)
    }

    public static func sharedProjectConfigURL(
        for repoPath: String,
        fileManager: FileManager = .default
    ) -> URL {
        let identity = GitProjectIdentity.resolveLocal(repoPath: repoPath, fileManager: fileManager)
        if let primary = identity.primaryWorktreePath {
            return projectConfigURL(for: primary)
        }
        return projectConfigURL(for: identity.worktreePath)
    }

    public static func localOverrideURL(for repoPath: String) -> URL {
        URL(fileURLWithPath: repoPath, isDirectory: true)
            .appendingPathComponent(projectDirectoryName, isDirectory: true)
            .appendingPathComponent(localOverrideFileName)
    }

    public static func isRemoteRepoKey(_ key: String) -> Bool {
        key.hasPrefix("ssh://")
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

    /// Loads merged project configurations when `.gitwish/run-configs.json` (or `.local.json`) exists;
    /// otherwise falls back to the AppSupport store keyed by `projectKey`. Never creates `.gitwish/`.
    public func state(for repoPath: String, projectKey: String? = nil) -> RepoRunConfigurationState? {
        let isRemote = Self.isRemoteRepoKey(repoPath)
        let worktreeKey = isRemote ? repoPath : GitProjectIdentity.resolveLocal(repoPath: repoPath).worktreePath
        let resolvedProjectKey = projectKey ?? GitProjectIdentity.projectKey(forRepoID: repoPath, isRemote: isRemote)

        let all = loadAll()
        let wtEntry = all[worktreeKey] ?? all[repoPath]
        let projEntry = all[resolvedProjectKey]
        let selectedID = wtEntry?.selectedConfigurationID ?? projEntry?.selectedConfigurationID

        if !isRemote {
            let sharedConfigs = loadSharedProjectConfigurations(for: repoPath)
            let localDoc = loadLocalOverrideDocument(for: repoPath)

            if sharedConfigs != nil || localDoc != nil {
                let base: [RunConfiguration]
                if let sharedConfigs {
                    base = sharedConfigs
                } else if let appSupportConfigs = (projEntry ?? wtEntry)?.configurations, !appSupportConfigs.isEmpty {
                    base = appSupportConfigs
                } else {
                    base = []
                }
                let merged = localDoc.map { Self.mergeLocalOverrides($0, into: base) } ?? base
                return RepoRunConfigurationState(
                    configurations: merged,
                    selectedConfigurationID: selectedID
                )
            }
        }

        if let baseEntry = projEntry ?? wtEntry {
            return RepoRunConfigurationState(
                configurations: baseEntry.configurations,
                selectedConfigurationID: selectedID
            )
        }
        return nil
    }

    public func saveState(_ state: RepoRunConfigurationState, for repoPath: String, projectKey: String? = nil) {
        let isRemote = Self.isRemoteRepoKey(repoPath)
        let worktreeKey = isRemote ? repoPath : GitProjectIdentity.resolveLocal(repoPath: repoPath).worktreePath
        let resolvedProjectKey = projectKey ?? GitProjectIdentity.projectKey(forRepoID: repoPath, isRemote: isRemote)

        var all = loadAll()
        if resolvedProjectKey == worktreeKey {
            if repoPath != worktreeKey {
                all.removeValue(forKey: repoPath)
            }
            all[worktreeKey] = state
        } else {
            let existingProjSelected = all[resolvedProjectKey]?.selectedConfigurationID
            all[resolvedProjectKey] = RepoRunConfigurationState(
                configurations: state.configurations,
                selectedConfigurationID: existingProjSelected ?? state.selectedConfigurationID
            )
            if repoPath != worktreeKey {
                all.removeValue(forKey: repoPath)
            }
            all[worktreeKey] = RepoRunConfigurationState(
                configurations: [],
                selectedConfigurationID: state.selectedConfigurationID
            )
        }
        saveAll(all)
    }

    /// Persists only the selected configuration ID in AppSupport without touching `.gitwish/`.
    public func saveSelectedConfigurationID(_ id: UUID?, for repoPath: String) {
        let isRemote = Self.isRemoteRepoKey(repoPath)
        let worktreeKey = isRemote ? repoPath : GitProjectIdentity.resolveLocal(repoPath: repoPath).worktreePath
        var all = loadAll()
        var entry = all[worktreeKey] ?? all[repoPath] ?? RepoRunConfigurationState()
        if repoPath != worktreeKey {
            all.removeValue(forKey: repoPath)
        }
        entry.selectedConfigurationID = id
        all[worktreeKey] = entry
        saveAll(all)
    }

    public func removeState(for repoPath: String) {
        let isRemote = Self.isRemoteRepoKey(repoPath)
        let worktreeKey = isRemote ? repoPath : GitProjectIdentity.resolveLocal(repoPath: repoPath).worktreePath
        var all = loadAll()
        let removedNormalized = all.removeValue(forKey: worktreeKey) != nil
        let removedRaw = repoPath != worktreeKey && all.removeValue(forKey: repoPath) != nil
        guard removedNormalized || removedRaw else { return }
        saveAll(all)
    }

    // MARK: - Project-Level `.gitwish/run-configs.json` & `.local.json`

    public func hasProjectConfigFile(for repoPath: String) -> Bool {
        guard !Self.isRemoteRepoKey(repoPath) else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: Self.sharedProjectConfigURL(for: repoPath, fileManager: fm).path)
            || fm.fileExists(atPath: Self.projectConfigURL(for: repoPath).path)
            || fm.fileExists(atPath: Self.localOverrideURL(for: repoPath).path)
    }

    /// Loads only the shared base configurations (never merged with `.local.json`).
    /// Prefers `<primaryWorktree>/.gitwish/run-configs.json`, falling back to `<repoPath>/.gitwish/run-configs.json`.
    /// Never creates directories or files.
    public func loadSharedProjectConfigurations(for repoPath: String) -> [RunConfiguration]? {
        guard !Self.isRemoteRepoKey(repoPath) else { return nil }
        let fm = FileManager.default
        let sharedURL = Self.sharedProjectConfigURL(for: repoPath, fileManager: fm)
        if fm.fileExists(atPath: sharedURL.path) {
            return Self.decodeConfigurations(from: sharedURL) ?? []
        }

        let worktreeURL = Self.projectConfigURL(for: repoPath)
        if worktreeURL.standardizedFileURL.path != sharedURL.standardizedFileURL.path,
           fm.fileExists(atPath: worktreeURL.path) {
            return Self.decodeConfigurations(from: worktreeURL) ?? []
        }

        return nil
    }

    public func loadLocalOverrideDocument(for repoPath: String) -> RunLocalOverrideDocument? {
        guard !Self.isRemoteRepoKey(repoPath) else { return nil }
        let localURL = Self.localOverrideURL(for: repoPath)
        guard FileManager.default.fileExists(atPath: localURL.path),
              let localData = try? Data(contentsOf: localURL),
              !localData.isEmpty,
              let localDoc = try? JSONDecoder().decode(RunLocalOverrideDocument.self, from: localData) else {
            return nil
        }
        return localDoc
    }

    public func removeLocalOverrideDocument(for repoPath: String) {
        guard !Self.isRemoteRepoKey(repoPath) else { return }
        let localURL = Self.localOverrideURL(for: repoPath)
        guard FileManager.default.fileExists(atPath: localURL.path) else { return }
        try? FileManager.default.removeItem(at: localURL)
    }

    /// Reads and merges shared `.gitwish/run-configs.json` with optional worktree `.gitwish/run-configs.local.json`.
    /// Returns `nil` when neither project file exists. Never creates directories or files.
    public func loadProjectConfigurations(for repoPath: String) -> [RunConfiguration]? {
        guard !Self.isRemoteRepoKey(repoPath) else { return nil }
        let shared = loadSharedProjectConfigurations(for: repoPath)
        let localDoc = loadLocalOverrideDocument(for: repoPath)
        guard shared != nil || localDoc != nil else { return nil }

        let base = shared ?? []
        if let localDoc {
            return Self.mergeLocalOverrides(localDoc, into: base)
        }
        return base
    }

    private static func decodeConfigurations(from url: URL) -> [RunConfiguration]? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return nil
        }
        if let doc = try? JSONDecoder().decode(RunConfigFileDocument.self, from: data) {
            return doc.configurations
        }
        if let array = try? JSONDecoder().decode([RunConfiguration].self, from: data) {
            return array
        }
        return nil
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

    /// Writes shared project configurations to `<primaryWorktree>/.gitwish/run-configs.json`
    /// (or `<repoPath>/.gitwish/run-configs.json` for standard/bare repos).
    /// Creates `.gitwish/` strictly on this explicit save call.
    public func saveProjectConfigurations(_ configs: [RunConfiguration], for repoPath: String) {
        guard !Self.isRemoteRepoKey(repoPath) else { return }
        let sharedURL = Self.sharedProjectConfigURL(for: repoPath)
        let dir = sharedURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let sharedConfigs = configs.filter { !$0.isLocalOnly }
        let doc = RunConfigFileDocument(schemaVersion: 2, configurations: sharedConfigs)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(doc) else { return }
        try? data.write(to: sharedURL, options: [.atomic])
    }

    /// Writes machine-local overrides to `<repoPath>/.gitwish/run-configs.local.json`
    /// and automatically registers it in `<commonGitDir>/info/exclude` without touching `.gitignore`.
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

    /// Ensures `entry` is listed in `<commonGitDir>/info/exclude`.
    /// Git only reads `info/exclude` from the common git directory for linked worktrees.
    public func ensureExcludedInGitInfo(repoPath: String, entry: String) {
        let fm = FileManager.default
        guard let commonGitDirURL = GitProjectIdentity.resolveLocal(repoPath: repoPath, fileManager: fm).commonGitDirURL else {
            return
        }

        let infoDir = commonGitDirURL.appendingPathComponent("info", isDirectory: true)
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
}
