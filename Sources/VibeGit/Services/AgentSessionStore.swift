import Foundation
import Observation

@MainActor
@Observable
final class AgentSessionStore {
    struct SourceGroup: Identifiable, Equatable, Sendable {
        let id: String
        let source: AgentSessionSource
        let displayName: String
        var sessions: [AgentSessionItem]
        var error: AgentSessionProviderError?
        var isLoading: Bool

        init(
            id: String,
            source: AgentSessionSource,
            displayName: String,
            sessions: [AgentSessionItem] = [],
            error: AgentSessionProviderError? = nil,
            isLoading: Bool = false
        ) {
            self.id = id
            self.source = source
            self.displayName = displayName
            self.sessions = sessions
            self.error = error
            self.isLoading = isLoading
        }
    }

    static let dedupIntervalSeconds: TimeInterval = 2.0

    var groups: [SourceGroup] = []
    var isLoading: Bool = false
    var isUnsupportedRemote: Bool = false
    var includeSubdirectories: Bool = false
    var searchText: String = ""
    var selectedSessionID: String? = nil
    var currentDirectory: String? = nil

    private var providers: [any AgentSessionProvider]
    private var providersByID: [String: any AgentSessionProvider] = [:]
    private let homeDirectory: URL
    private let appSupportDirectory: URL?
    private let executableDetector: AgentExecutableDetector

    private var refreshTask: Task<Void, Never>?
    private var generation: Int = 0
    private var lastLoadedNormalizedDirectory: String?
    private var lastLoadedIncludeSubdirectories: Bool = false
    private var lastLoadedAt: Date?

    init(
        providers: [any AgentSessionProvider],
        includeSubdirectories: Bool = false,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportDirectory: URL? = nil,
        executableDetector: AgentExecutableDetector = .default
    ) {
        self.providers = providers
        self.includeSubdirectories = includeSubdirectories
        self.homeDirectory = homeDirectory
        self.appSupportDirectory = appSupportDirectory
        self.executableDetector = executableDetector
        rebuildProviderIndex()
    }

    convenience init(
        settings: AgentSessionSettings,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportDirectory: URL? = nil,
        executableDetector: AgentExecutableDetector = .default
    ) {
        let built = Self.makeProviders(
            from: settings,
            homeDirectory: homeDirectory,
            appSupportDirectory: appSupportDirectory,
            executableDetector: executableDetector
        )
        self.init(
            providers: built,
            includeSubdirectories: settings.includeSubdirectories,
            homeDirectory: homeDirectory,
            appSupportDirectory: appSupportDirectory,
            executableDetector: executableDetector
        )
    }

    static func makeProviders(
        from settings: AgentSessionSettings,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportDirectory: URL? = nil,
        executableDetector: AgentExecutableDetector = .default
    ) -> [any AgentSessionProvider] {
        var list: [any AgentSessionProvider] = []

        let claudeConfig = settings.config(for: .claude)
        if claudeConfig.isEnabled {
            list.append(
                ClaudeCodeSessionProvider(
                    homeDirectory: homeDirectory,
                    executableOverride: claudeConfig.normalizedExecutableOverride,
                    dataDirectoryOverride: claudeConfig.normalizedDataDirectoryOverride(homeDirectory: homeDirectory),
                    executableDetector: executableDetector
                )
            )
        }

        let agyConfig = settings.config(for: .antigravityCLI)
        if agyConfig.isEnabled {
            list.append(
                AntigravityCLISessionProvider(
                    homeDirectory: homeDirectory,
                    executableOverride: agyConfig.normalizedExecutableOverride,
                    dataDirectoryOverride: agyConfig.normalizedDataDirectoryOverride(homeDirectory: homeDirectory),
                    executableDetector: executableDetector
                )
            )
        }

        let opencodeConfig = settings.config(for: .opencode)
        if opencodeConfig.isEnabled {
            list.append(
                OpenCodeSessionProvider(
                    homeDirectory: homeDirectory,
                    executableOverride: opencodeConfig.normalizedExecutableOverride,
                    dataDirectoryOverride: opencodeConfig.normalizedDataDirectoryOverride(homeDirectory: homeDirectory),
                    executableDetector: executableDetector
                )
            )
        }

        // Codex & Custom providers are registered in P2.
        return list
    }

    var activeProviders: [any AgentSessionProvider] {
        providers
    }

    func updateSettings(_ settings: AgentSessionSettings) {
        self.includeSubdirectories = settings.includeSubdirectories
        self.providers = Self.makeProviders(
            from: settings,
            homeDirectory: homeDirectory,
            appSupportDirectory: appSupportDirectory,
            executableDetector: executableDetector
        )
        rebuildProviderIndex()
        invalidateDedupCache()
    }

    func updateProviders(_ providers: [any AgentSessionProvider]) {
        self.providers = providers
        rebuildProviderIndex()
        invalidateDedupCache()
    }

    private func rebuildProviderIndex() {
        var map: [String: any AgentSessionProvider] = [:]
        for provider in providers {
            map[provider.id] = provider
        }
        providersByID = map
    }

    private func invalidateDedupCache() {
        lastLoadedNormalizedDirectory = nil
        lastLoadedAt = nil
    }

    var filteredGroups: [SourceGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else {
            return groups
        }
        return groups.map { group in
            var copy = group
            copy.sessions = group.sessions.filter { item in
                item.title.lowercased().contains(query)
                    || item.sessionID.lowercased().contains(query)
            }
            return copy
        }
    }

    var flattenedVisibleSessions: [AgentSessionItem] {
        filteredGroups.flatMap(\.sessions)
    }

    func resumeCommand(for item: AgentSessionItem) -> String? {
        if let provider = providersByID[item.source.rawValue] {
            return provider.resumeCommand(for: item)
        }
        if let matched = providers.first(where: { $0.source == item.source }) {
            return matched.resumeCommand(for: item)
        }
        return nil
    }

    func newSessionCommand(forGroupID groupID: String, in directory: String) -> String? {
        providersByID[groupID]?.newSessionCommand(in: directory)
    }

    func provider(for item: AgentSessionItem) -> (any AgentSessionProvider)? {
        if let provider = providersByID[item.source.rawValue] {
            return provider
        }
        return providers.first(where: { $0.source == item.source })
    }

    /// Refreshes session lists across all enabled providers concurrently off the main thread.
    /// Deduplicates requests for the same normalized directory & subdirectory mode within 2 seconds unless `force == true`.
    func refresh(
        directory: String?,
        isRemote: Bool,
        force: Bool = false,
        now: Date = Date()
    ) {
        if isRemote {
            cancelAndReleaseCache()
            isUnsupportedRemote = true
            return
        }
        guard let directory, !directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            cancelAndReleaseCache()
            return
        }

        isUnsupportedRemote = false
        let normalizedDir = AgentSessionPathMatcher.normalizePath(directory, homeDirectory: homeDirectory)
        let includeSubs = includeSubdirectories

        if !force,
           lastLoadedNormalizedDirectory == normalizedDir,
           lastLoadedIncludeSubdirectories == includeSubs,
           let lastLoadedAt,
           now.timeIntervalSince(lastLoadedAt) < Self.dedupIntervalSeconds {
            return
        }

        refreshTask?.cancel()
        generation += 1
        let activeGeneration = generation
        currentDirectory = normalizedDir
        isLoading = true

        // Keep existing group structure with loading flags if directory matches, otherwise initialize placeholders.
        let snapshotProviders = providers
        if groups.count == snapshotProviders.count,
           zip(groups, snapshotProviders).allSatisfy({ $0.id == $1.id }),
           lastLoadedNormalizedDirectory == normalizedDir {
            groups = groups.map { g in
                var copy = g
                copy.isLoading = true
                return copy
            }
        } else {
            groups = snapshotProviders.map { provider in
                SourceGroup(
                    id: provider.id,
                    source: provider.source,
                    displayName: provider.displayName,
                    sessions: [],
                    error: nil,
                    isLoading: true
                )
            }
        }

        let query = AgentSessionQuery(directory: normalizedDir, includeSubdirectories: includeSubs)
        refreshTask = Task { [weak self] in
            let results = await Self.fetchAllConcurrently(providers: snapshotProviders, query: query)
            guard !Task.isCancelled else { return }
            guard let self, self.generation == activeGeneration else { return }
            self.groups = results
            self.isLoading = false
            self.lastLoadedNormalizedDirectory = normalizedDir
            self.lastLoadedIncludeSubdirectories = includeSubs
            self.lastLoadedAt = Date()
            if let selectedID = self.selectedSessionID,
               !results.flatMap(\.sessions).contains(where: { $0.id == selectedID }) {
                self.selectedSessionID = nil
            }
            self.refreshTask = nil
        }
    }

    /// Cancels any in-flight fetch task and clears cached session lists to keep resident memory low.
    func cancelAndReleaseCache() {
        refreshTask?.cancel()
        refreshTask = nil
        generation += 1
        groups = []
        isLoading = false
        isUnsupportedRemote = false
        selectedSessionID = nil
        currentDirectory = nil
        invalidateDedupCache()
    }

    /// Runs a single refresh cycle and awaits completion (useful for tests).
    func refreshAndWait(directory: String?, isRemote: Bool, force: Bool = false) async {
        refresh(directory: directory, isRemote: isRemote, force: force)
        if let task = refreshTask {
            await task.value
        }
    }

    private nonisolated static func fetchAllConcurrently(
        providers: [any AgentSessionProvider],
        query: AgentSessionQuery
    ) async -> [SourceGroup] {
        guard !providers.isEmpty else { return [] }

        return await withTaskGroup(of: (Int, SourceGroup).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask {
                    do {
                        let items = try await provider.fetchSessions(query: query)
                        let sorted = items.sorted { $0.updatedAt > $1.updatedAt }
                        return (
                            index,
                            SourceGroup(
                                id: provider.id,
                                source: provider.source,
                                displayName: provider.displayName,
                                sessions: sorted,
                                error: nil,
                                isLoading: false
                            )
                        )
                    } catch is CancellationError {
                        return (
                            index,
                            SourceGroup(
                                id: provider.id,
                                source: provider.source,
                                displayName: provider.displayName,
                                sessions: [],
                                error: nil,
                                isLoading: false
                            )
                        )
                    } catch let providerError as AgentSessionProviderError {
                        return (
                            index,
                            SourceGroup(
                                id: provider.id,
                                source: provider.source,
                                displayName: provider.displayName,
                                sessions: [],
                                error: providerError,
                                isLoading: false
                            )
                        )
                    } catch {
                        return (
                            index,
                            SourceGroup(
                                id: provider.id,
                                source: provider.source,
                                displayName: provider.displayName,
                                sessions: [],
                                error: .io(message: error.localizedDescription),
                                isLoading: false
                            )
                        )
                    }
                }
            }

            var ordered: [(Int, SourceGroup)] = []
            ordered.reserveCapacity(providers.count)
            for await entry in group {
                ordered.append(entry)
            }
            ordered.sort { $0.0 < $1.0 }
            return ordered.map(\.1)
        }
    }
}
