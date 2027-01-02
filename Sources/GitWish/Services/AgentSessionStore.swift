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

    enum SessionCategoryFilter: String, CaseIterable, Identifiable, Sendable {
        case regular
        case gitTasks

        var id: String { rawValue }

        var title: String {
            switch self {
            case .regular: return "开发会话"
            case .gitTasks: return "Git 任务"
            }
        }
    }

    var groups: [SourceGroup] = []
    var isLoading: Bool = false
    var isUnsupportedRemote: Bool = false
    var includeSubdirectories: Bool = false
    var searchText: String = ""
    var categoryFilter: SessionCategoryFilter = .regular
    var selectedSessionID: String? = nil
    var currentDirectory: String? = nil
    var onRefreshCompleted: ((_ normalizedDirectory: String, _ groups: [SourceGroup]) -> Void)?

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

        let codexConfig = settings.config(for: .codex)
        if codexConfig.isEnabled {
            list.append(
                CodexSessionProvider(
                    homeDirectory: homeDirectory,
                    executableOverride: codexConfig.normalizedExecutableOverride,
                    dataDirectoryOverride: codexConfig.normalizedDataDirectoryOverride(homeDirectory: homeDirectory),
                    appSupportDirectory: appSupportDirectory,
                    executableDetector: executableDetector
                )
            )
        }

        for custom in settings.customSources where custom.isEnabled {
            list.append(
                CustomAgentSessionProvider(
                    config: custom,
                    homeDirectory: homeDirectory
                )
            )
        }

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

    var regularSessionCount: Int {
        groups.reduce(0) { $0 + $1.sessions.filter { !$0.isGitWishUtilitySession }.count }
    }

    var gitTaskSessionCount: Int {
        groups.reduce(0) { $0 + $1.sessions.filter(\.isGitWishUtilitySession).count }
    }

    var filteredGroups: [SourceGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return groups.map { group in
            var copy = group
            copy.sessions = group.sessions.filter { item in
                let matchesCategory: Bool = switch categoryFilter {
                case .regular: !item.isGitWishUtilitySession
                case .gitTasks: item.isGitWishUtilitySession
                }
                guard matchesCategory else { return false }
                guard !query.isEmpty else { return true }
                return item.title.lowercased().contains(query)
                    || item.sessionID.lowercased().contains(query)
            }
            return copy
        }
    }

    var flattenedVisibleSessions: [AgentSessionItem] {
        filteredGroups.flatMap(\.sessions)
    }

    var regularFilteredGroups: [SourceGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return groups.map { group in
            var copy = group
            copy.sessions = group.sessions.filter { item in
                guard !item.isGitWishUtilitySession else { return false }
                guard !query.isEmpty else { return true }
                return item.title.lowercased().contains(query)
                    || item.sessionID.lowercased().contains(query)
            }
            return copy
        }
    }

    var flattenedRegularVisibleSessions: [AgentSessionItem] {
        regularFilteredGroups.flatMap(\.sessions)
    }

    var gitTaskSessions: [AgentSessionItem] {
        groups
            .flatMap(\.sessions)
            .filter(\.isGitWishUtilitySession)
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.id < rhs.id
            }
    }

    func resumeCommand(for item: AgentSessionItem) -> String? {
        if let groupID = item.extra["groupID"], let provider = providersByID[groupID] {
            return provider.resumeCommand(for: item)
        }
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
    /// When `silent == true`, skips loading-indicator mutations and returns early if a refresh is already in flight.
    func refresh(
        directory: String?,
        isRemote: Bool,
        force: Bool = false,
        silent: Bool = false,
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

        if silent && refreshTask != nil {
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

        let snapshotProviders = providers
        if !silent {
            isLoading = true
            // Keep existing group structure with loading flags if directory matches, otherwise initialize placeholders.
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
        }

        let query = AgentSessionQuery(
            directory: normalizedDir,
            includeSubdirectories: includeSubs,
            onlyResumableInCLI: true
        )
        refreshTask = Task { [weak self] in
            let results = await Self.fetchAllConcurrently(providers: snapshotProviders, query: query)
            guard !Task.isCancelled else { return }
            guard let self, self.generation == activeGeneration else { return }
            if !silent || self.groups != results {
                self.groups = results
            }
            self.isLoading = false
            self.lastLoadedNormalizedDirectory = normalizedDir
            self.lastLoadedIncludeSubdirectories = includeSubs
            self.lastLoadedAt = Date()
            if let selectedID = self.selectedSessionID,
               !results.flatMap(\.sessions).contains(where: { $0.id == selectedID }) {
                self.selectedSessionID = nil
            }
            self.refreshTask = nil
            self.onRefreshCompleted?(normalizedDir, results)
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
    func refreshAndWait(directory: String?, isRemote: Bool, force: Bool = false, silent: Bool = false) async {
        refresh(directory: directory, isRemote: isRemote, force: force, silent: silent)
        if let task = refreshTask {
            await task.value
        }
    }

    struct SessionScanResult: Sendable {
        let matches: [SessionFileMatch]
        let failedProviderIDs: Set<String>
    }

    private nonisolated static func isTransientScanError(_ error: Error) -> Bool {
        if error is CancellationError {
            return false
        }
        if let providerError = error as? AgentSessionProviderError {
            switch providerError {
            case .notInstalled, .dataNotFound:
                return false
            case .formatChanged, .io:
                return true
            }
        }
        return true
    }

    /// On-demand async scan across enabled providers to find active sessions that edited
    /// any of `dirtyRelativePaths` (using per-file last-commit timestamps when supplied,
    /// or optional global `since` cutoff).
    func scanMatchingSessions(
        directory: String,
        dirtyRelativePaths: Set<String>,
        since: Date? = nil,
        sinceByRelativePath: [String: Date] = [:],
        maxSessionsPerProvider: Int = 30
    ) async -> [SessionFileMatch] {
        await scanMatchingSessionsDetailed(
            directory: directory,
            dirtyRelativePaths: dirtyRelativePaths,
            since: since,
            sinceByRelativePath: sinceByRelativePath,
            maxSessionsPerProvider: maxSessionsPerProvider
        ).matches
    }

    func scanMatchingSessionsDetailed(
        directory: String,
        dirtyRelativePaths: Set<String>,
        since: Date? = nil,
        sinceByRelativePath: [String: Date] = [:],
        maxSessionsPerProvider: Int = 30
    ) async -> SessionScanResult {
        let snapshotProviders = providers
        let includeSubs = includeSubdirectories
        let homeDir = homeDirectory
        return await Self.scanMatchingSessionsDetailed(
            providers: snapshotProviders,
            directory: directory,
            includeSubdirectories: includeSubs,
            dirtyRelativePaths: dirtyRelativePaths,
            since: since,
            sinceByRelativePath: sinceByRelativePath,
            maxSessionsPerProvider: maxSessionsPerProvider,
            homeDirectory: homeDir
        )
    }

    nonisolated static func scanMatchingSessions(
        providers: [any AgentSessionProvider],
        directory: String,
        includeSubdirectories: Bool = false,
        dirtyRelativePaths: Set<String>,
        since: Date? = nil,
        sinceByRelativePath: [String: Date] = [:],
        maxSessionsPerProvider: Int = 30,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async -> [SessionFileMatch] {
        await scanMatchingSessionsDetailed(
            providers: providers,
            directory: directory,
            includeSubdirectories: includeSubdirectories,
            dirtyRelativePaths: dirtyRelativePaths,
            since: since,
            sinceByRelativePath: sinceByRelativePath,
            maxSessionsPerProvider: maxSessionsPerProvider,
            homeDirectory: homeDirectory
        ).matches
    }

    nonisolated static func scanMatchingSessionsDetailed(
        providers: [any AgentSessionProvider],
        directory: String,
        includeSubdirectories: Bool = false,
        dirtyRelativePaths: Set<String>,
        since: Date? = nil,
        sinceByRelativePath: [String: Date] = [:],
        maxSessionsPerProvider: Int = 30,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async -> SessionScanResult {
        guard !providers.isEmpty, !dirtyRelativePaths.isEmpty else {
            return SessionScanResult(matches: [], failedProviderIDs: [])
        }
        let normalizedDir = AgentSessionPathMatcher.normalizePath(directory, homeDirectory: homeDirectory)
        guard !normalizedDir.isEmpty else {
            return SessionScanResult(matches: [], failedProviderIDs: [])
        }

        let query = AgentSessionQuery(directory: normalizedDir, includeSubdirectories: includeSubdirectories)

        // Compute Stage-1 session floor timestamp:
        // - If an explicit global `since` is given, use it.
        // - Otherwise, if every dirty file has a per-file last-commit timestamp, use the earliest one;
        //   if any dirty file is untracked (no commit timestamp), scan the most recent sessions (capped).
        let stage1FloorDate: Date?
        if let since {
            stage1FloorDate = since
        } else if !sinceByRelativePath.isEmpty,
                  dirtyRelativePaths.allSatisfy({ sinceByRelativePath[$0] != nil }) {
            stage1FloorDate = dirtyRelativePaths.compactMap { sinceByRelativePath[$0] }.min()
        } else {
            stage1FloorDate = nil
        }

        // Stage 1: fetch recent sessions concurrently across all enabled providers.
        struct Stage1ProviderResult: Sendable {
            let candidates: [(provider: any AgentSessionProvider, item: AgentSessionItem)]
            let failedProviderID: String?
        }

        let stage1Results: [Stage1ProviderResult] = await withTaskGroup(
            of: Stage1ProviderResult.self
        ) { group in
            for provider in providers {
                group.addTask {
                    var fetchedItems: [AgentSessionItem]?
                    var lastError: Error?

                    for attempt in 0..<2 {
                        guard !Task.isCancelled else {
                            return Stage1ProviderResult(candidates: [], failedProviderID: nil)
                        }
                        do {
                            fetchedItems = try await provider.fetchSessions(query: query)
                            lastError = nil
                            break
                        } catch {
                            lastError = error
                            if !Self.isTransientScanError(error) {
                                return Stage1ProviderResult(candidates: [], failedProviderID: nil)
                            }
                            if attempt == 0 {
                                try? await Task.sleep(for: .milliseconds(150))
                            }
                        }
                    }

                    guard let items = fetchedItems else {
                        if let lastError, Self.isTransientScanError(lastError), !Task.isCancelled {
                            return Stage1ProviderResult(candidates: [], failedProviderID: provider.id)
                        }
                        return Stage1ProviderResult(candidates: [], failedProviderID: nil)
                    }

                    let sorted = items.sorted { $0.updatedAt > $1.updatedAt }
                    let filtered = sorted.filter { item in
                        guard !item.isGitWishUtilitySession else { return false }
                        guard let floor = stage1FloorDate else { return true }
                        return item.updatedAt.timeIntervalSince(floor) >= -AgentSessionEditedFileFilter.sinceToleranceSeconds
                    }
                    let capped = maxSessionsPerProvider > 0
                        ? Array(filtered.prefix(maxSessionsPerProvider))
                        : filtered
                    return Stage1ProviderResult(
                        candidates: capped.map { (provider, $0) },
                        failedProviderID: nil
                    )
                }
            }
            var collected: [Stage1ProviderResult] = []
            for await batch in group {
                collected.append(batch)
            }
            return collected
        }

        var activeCandidates: [(provider: any AgentSessionProvider, item: AgentSessionItem)] = []
        var failedProviderIDs: Set<String> = []
        for result in stage1Results {
            activeCandidates.append(contentsOf: result.candidates)
            if let failedID = result.failedProviderID {
                failedProviderIDs.insert(failedID)
            }
        }

        guard !activeCandidates.isEmpty else {
            return SessionScanResult(matches: [], failedProviderIDs: failedProviderIDs)
        }

        // Stage 2: concurrently extract edited paths for each active session and intersect with dirty files.
        struct RawMatch: Sendable {
            let item: AgentSessionItem
            let providerDisplayName: String
            let matchedPaths: Set<String>
        }

        let rawMatches: [RawMatch] = await withTaskGroup(of: RawMatch?.self) { group in
            for candidate in activeCandidates {
                let provider = candidate.provider
                let item = candidate.item
                group.addTask {
                    let paths = await provider.editedFilePaths(
                        for: item,
                        since: since,
                        sinceByRelativePath: sinceByRelativePath,
                        directory: normalizedDir,
                        candidateRelativePaths: dirtyRelativePaths
                    )
                    let intersected = paths.intersection(dirtyRelativePaths)
                    guard !intersected.isEmpty else { return nil }
                    return RawMatch(
                        item: item,
                        providerDisplayName: provider.displayName,
                        matchedPaths: intersected
                    )
                }
            }
            var collected: [RawMatch] = []
            for await result in group {
                if let result {
                    collected.append(result)
                }
            }
            return collected
        }

        guard !rawMatches.isEmpty else {
            return SessionScanResult(matches: [], failedProviderIDs: failedProviderIDs)
        }

        // Stage 3: detect multi-session overlapping paths.
        var pathFrequency: [String: Int] = [:]
        for match in rawMatches {
            for path in match.matchedPaths {
                pathFrequency[path, default: 0] += 1
            }
        }

        let finalMatches = rawMatches.map { match in
            let overlaps = match.matchedPaths.filter { (pathFrequency[$0] ?? 0) > 1 }
            return SessionFileMatch(
                session: match.item,
                providerDisplayName: match.providerDisplayName,
                matchedPaths: match.matchedPaths,
                overlappingPaths: overlaps
            )
        }

        let sortedMatches = finalMatches.sorted { lhs, rhs in
            if lhs.session.updatedAt != rhs.session.updatedAt {
                return lhs.session.updatedAt > rhs.session.updatedAt
            }
            if lhs.matchedCount != rhs.matchedCount {
                return lhs.matchedCount > rhs.matchedCount
            }
            return lhs.id < rhs.id
        }
        return SessionScanResult(matches: sortedMatches, failedProviderIDs: failedProviderIDs)
    }

    struct WorktreeSessionSummary: Equatable, Sendable {
        let count: Int
        let latestTitle: String?
        let latestUpdatedAt: Date?
    }

    /// Non-mutating session summary lookup for a given directory (used by worktree delete inspection).
    func inspectSessions(forDirectory directory: String) async -> WorktreeSessionSummary {
        let trimmed = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !providers.isEmpty else {
            return WorktreeSessionSummary(count: 0, latestTitle: nil, latestUpdatedAt: nil)
        }
        let normalizedDir = AgentSessionPathMatcher.normalizePath(trimmed, homeDirectory: homeDirectory)
        let query = AgentSessionQuery(
            directory: normalizedDir,
            includeSubdirectories: false,
            limit: 30,
            onlyResumableInCLI: false
        )
        let groups = await Self.fetchAllConcurrently(providers: providers, query: query)
        let regularSessions = groups
            .flatMap(\.sessions)
            .filter { !$0.isGitWishUtilitySession }
            .sorted { $0.updatedAt > $1.updatedAt }
        return WorktreeSessionSummary(
            count: regularSessions.count,
            latestTitle: regularSessions.first?.title,
            latestUpdatedAt: regularSessions.first?.updatedAt
        )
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
