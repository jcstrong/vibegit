import Foundation
import SQLite3
import Testing
@testable import VibeGit

@Suite("Agent Session Tests")
struct AgentSessionTests {
    // MARK: - Helpers

    private func makeTempDirectory(prefix: String = "vibegit-agent-test") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func fixtureRootURL() throws -> URL {
        guard let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil) else {
            throw NSError(domain: "AgentSessionTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Fixtures bundle not found"])
        }
        return url.appendingPathComponent("AgentSessions", isDirectory: true)
    }

    private func execSQLite(_ sql: String, at dbURL: URL) throws {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard rc == SQLITE_OK, let handle = db else {
            if let db { sqlite3_close(db) }
            throw NSError(domain: "SQLite", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: "Failed to open \(dbURL.path)"])
        }
        defer { sqlite3_close(handle) }
        var errMsg: UnsafeMutablePointer<CChar>?
        let execRC = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if execRC != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            throw NSError(domain: "SQLite", code: Int(execRC), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "com.vibegit.tests.agent-sessions.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    // MARK: - Path, Title, Timestamp & Escaping

    @Test("Claude path encoding collision is prevented by secondary cwd check and title truncates to 60 chars")
    func claudeCollisionAndTitleTruncation() async throws {
        let fixtures = try fixtureRootURL()
        let home = try makeTempDirectory(prefix: "claude-home")
        defer { try? FileManager.default.removeItem(at: home) }

        let targetProjects = home
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: targetProjects.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixtures.appendingPathComponent("claude/projects", isDirectory: true),
            to: targetProjects
        )

        let provider = ClaudeCodeSessionProvider(
            homeDirectory: home,
            executableDetector: AgentExecutableDetector { _ in true }
        )

        // Exact match for /tmp/collision-demo must exclude /tmp/collision_demo and /tmp/collision-demo/sub
        let dashSessions = try await provider.fetchSessions(
            query: AgentSessionQuery(directory: "/tmp/collision-demo", includeSubdirectories: false)
        )
        #expect(dashSessions.count == 1)
        #expect(dashSessions[0].sessionID == "sess-dash")
        #expect(dashSessions[0].title.count == 60)
        #expect(dashSessions[0].title.hasSuffix("…"))

        // Exact match for /tmp/collision_demo must return only sess-underscore
        let underscoreSessions = try await provider.fetchSessions(
            query: AgentSessionQuery(directory: "/tmp/collision_demo", includeSubdirectories: false)
        )
        #expect(underscoreSessions.map(\.sessionID) == ["sess-underscore"])

        // Include subdirectories for /tmp/collision-demo must include sess-sub but STILL exclude sess-underscore
        let withSub = try await provider.fetchSessions(
            query: AgentSessionQuery(directory: "/tmp/collision-demo", includeSubdirectories: true)
        )
        #expect(Set(withSub.map(\.sessionID)) == Set(["sess-dash", "sess-sub"]))
        #expect(withSub.first(where: { $0.sessionID == "sess-sub" })?.title == "子目录会话标题")
    }

    @Test("Path matching resolves symlinks and prevents partial prefix false positives")
    func pathMatcherSymlinksAndPrefixes() throws {
        let root = try makeTempDirectory(prefix: "symlink-test")
        defer { try? FileManager.default.removeItem(at: root) }

        let realRepo = root.appendingPathComponent("real-repo", isDirectory: true)
        let siblingRepo = root.appendingPathComponent("real-repo2", isDirectory: true)
        let subDir = realRepo.appendingPathComponent("packages/app", isDirectory: true)
        let linkRepo = root.appendingPathComponent("link-repo")

        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingRepo, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkRepo, withDestinationURL: realRepo)

        #expect(AgentSessionPathMatcher.matches(
            sessionDirectory: linkRepo.path,
            targetDirectory: realRepo.path,
            includeSubdirectories: false
        ))
        #expect(AgentSessionPathMatcher.matches(
            sessionDirectory: subDir.path,
            targetDirectory: linkRepo.path,
            includeSubdirectories: true
        ))
        #expect(!AgentSessionPathMatcher.matches(
            sessionDirectory: subDir.path,
            targetDirectory: realRepo.path,
            includeSubdirectories: false
        ))
        #expect(!AgentSessionPathMatcher.matches(
            sessionDirectory: siblingRepo.path,
            targetDirectory: realRepo.path,
            includeSubdirectories: true
        ))
    }

    @Test("Resume commands safely escape single quotes, spaces, and shell metacharacters")
    func resumeCommandEscaping() {
        let evilID = "abc'def; rm -rf / $(whoami) `id`"
        let item = AgentSessionItem(
            source: .claude,
            sessionID: evilID,
            title: "t",
            directory: "/tmp/a 'b'",
            updatedAt: Date()
        )
        let claude = ClaudeCodeSessionProvider()
        #expect(claude.resumeCommand(for: item) == "claude --resume 'abc'\\''def; rm -rf / $(whoami) `id`'")

        let agy = AntigravityCLISessionProvider()
        #expect(agy.resumeCommand(for: item) == "agy --conversation 'abc'\\''def; rm -rf / $(whoami) `id`'")

        let opencode = OpenCodeSessionProvider()
        #expect(opencode.resumeCommand(for: item) == "opencode -s 'abc'\\''def; rm -rf / $(whoami) `id`'")
    }

    // MARK: - SQLite (WAL, Schema Check, Timestamps, Filters)

    @Test("ReadOnlySQLite sees live WAL writes without immutable=1 staleness")
    func readOnlySQLiteWALVisibility() throws {
        let dir = try makeTempDirectory(prefix: "wal-test")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("wal.db")

        var writerDB: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &writerDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        defer { if let writerDB { sqlite3_close(writerDB) } }

        let setup = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE items (id TEXT PRIMARY KEY, label TEXT);
        INSERT INTO items VALUES ('1', 'first');
        """
        #expect(sqlite3_exec(writerDB, setup, nil, nil, nil) == SQLITE_OK)

        // First read sees 'first'
        let rows1 = try ReadOnlySQLite.withConnection(at: dbURL.path) { conn in
            try conn.query("SELECT id, label FROM items ORDER BY id")
        }
        #expect(rows1.count == 1)

        // Commit a second row while writer keeps WAL active (not checkpointed yet)
        #expect(sqlite3_exec(writerDB, "INSERT INTO items VALUES ('2', 'second');", nil, nil, nil) == SQLITE_OK)

        // Second read MUST see 'second' immediately (would fail if immutable=1 were used)
        let rows2 = try ReadOnlySQLite.withConnection(at: dbURL.path) { conn in
            try conn.query("SELECT id, label FROM items ORDER BY id")
        }
        #expect(rows2.count == 2)
        #expect(rows2[1]["label"]?.stringValue == "second")
    }

    @Test("OpenCode validates columns, filters parent/archived, and parses millisecond timestamps")
    func openCodeSchemaAndFilters() async throws {
        let fixtures = try fixtureRootURL()
        let home = try makeTempDirectory(prefix: "opencode-home")
        defer { try? FileManager.default.removeItem(at: home) }

        let ocDir = home.appendingPathComponent(".local/share/opencode", isDirectory: true)
        try FileManager.default.createDirectory(at: ocDir, withIntermediateDirectories: true)
        let dbURL = ocDir.appendingPathComponent("opencode.db")

        let validDDL = try String(contentsOf: fixtures.appendingPathComponent("opencode/seed_valid.sql"), encoding: .utf8)
        let expectedMs: Int64 = 1_765_000_000_500 // 2025-12-06T... in milliseconds
        try execSQLite("""
        \(validDDL)
        INSERT INTO session_v2 (id, directory, title, slug, parent_id, time_archived, time_updated) VALUES
          ('oc-main', '/tmp/my-repo', '主会话', 'main-slug', NULL, NULL, \(expectedMs)),
          ('oc-child', '/tmp/my-repo', '子会话', 'child-slug', 'oc-main', NULL, \(expectedMs + 1000)),
          ('oc-archived', '/tmp/my-repo', '已归档', 'arch-slug', '', 1765000002000, \(expectedMs + 2000)),
          ('oc-slug-only', '/tmp/my-repo', '', 'fallback-slug', '', 0, \(expectedMs - 10000)),
          ('oc-other', '/tmp/other-repo', '其他仓库', 'other', NULL, NULL, \(expectedMs + 3000));
        """, at: dbURL)

        let provider = OpenCodeSessionProvider(
            homeDirectory: home,
            executableDetector: AgentExecutableDetector { _ in true }
        )
        let sessions = try await provider.fetchSessions(
            query: AgentSessionQuery(directory: "/tmp/my-repo", includeSubdirectories: false)
        )
        #expect(sessions.map(\.sessionID) == ["oc-main", "oc-slug-only"])
        #expect(sessions[0].title == "主会话")
        #expect(sessions[1].title == "fallback-slug")
        #expect(abs(sessions[0].updatedAt.timeIntervalSince1970 - (Double(expectedMs) / 1000.0)) < 0.001)

        // Missing column DB must report formatChanged
        let badDir = try makeTempDirectory(prefix: "opencode-bad")
        defer { try? FileManager.default.removeItem(at: badDir) }
        let badDB = badDir.appendingPathComponent("opencode.db")
        let badDDL = try String(contentsOf: fixtures.appendingPathComponent("opencode/seed_missing_col.sql"), encoding: .utf8)
        try execSQLite(badDDL, at: badDB)

        let badProvider = OpenCodeSessionProvider(
            homeDirectory: home,
            dataDirectoryOverride: badDB,
            executableDetector: AgentExecutableDetector { _ in true }
        )
        await #expect(throws: AgentSessionProviderError.self) {
            _ = try await badProvider.fetchSessions(query: AgentSessionQuery(directory: "/tmp/my-repo"))
        }
        do {
            _ = try await badProvider.fetchSessions(query: AgentSessionQuery(directory: "/tmp/my-repo"))
        } catch let error as AgentSessionProviderError {
            if case .formatChanged = error {
                // expected
            } else {
                Issue.record("Expected formatChanged, got \(error)")
            }
        }
    }

    @Test("AntigravityCLI decodes percent-encoded file URIs, microsecond timestamps, and filters children")
    func antigravityCLISessionParsing() async throws {
        let fixtures = try fixtureRootURL()
        let home = try makeTempDirectory(prefix: "agy-home")
        defer { try? FileManager.default.removeItem(at: home) }

        let repoURL = home.appendingPathComponent("My Project/代码仓", isDirectory: true)
        let subURL = repoURL.appendingPathComponent("subpkg", isDirectory: true)
        try FileManager.default.createDirectory(at: subURL, withIntermediateDirectories: true)

        let agyDir = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        try FileManager.default.createDirectory(at: agyDir, withIntermediateDirectories: true)
        let dbURL = agyDir.appendingPathComponent("conversation_summaries.db")

        let ddl = try String(contentsOf: fixtures.appendingPathComponent("antigravity/seed_valid.sql"), encoding: .utf8)
        let encodedRepoURI = repoURL.absoluteString.replacingOccurrences(of: "'", with: "''")
        let encodedSubURI = subURL.absoluteString.replacingOccurrences(of: "'", with: "''")

        try execSQLite("""
        \(ddl)
        INSERT INTO conversation_summaries (conversation_id, title, preview, step_count, last_modified_time, workspace_uris, parent_conversation_id) VALUES
          ('conv-top', '', '来自 preview 的回退标题', 18, '2026-11-23 06:01:34.911763+00:00', '["\(encodedRepoURI)"]', ''),
          ('conv-child', '子对话应过滤', 'child', 5, '2026-11-24 06:01:34.000000+00:00', '["\(encodedRepoURI)"]', 'conv-top'),
          ('conv-sub', '子目录对话', 'sub', 7, '2026-11-25 06:01:34.500000+00:00', '["\(encodedSubURI)"]', '');
        """, at: dbURL)

        let provider = AntigravityCLISessionProvider(
            homeDirectory: home,
            executableDetector: AgentExecutableDetector { _ in true }
        )

        let exact = try await provider.fetchSessions(
            query: AgentSessionQuery(directory: repoURL.path, includeSubdirectories: false)
        )
        #expect(exact.map(\.sessionID) == ["conv-top"])
        #expect(exact[0].title == "来自 preview 的回退标题")
        #expect(exact[0].messageCount == 18)
        #expect(exact[0].updatedAt.timeIntervalSince1970 > 1_795_000_000)

        let withSub = try await provider.fetchSessions(
            query: AgentSessionQuery(directory: repoURL.path, includeSubdirectories: true)
        )
        #expect(withSub.map(\.sessionID) == ["conv-sub", "conv-top"])
    }

    // MARK: - Store: Error Isolation, Dedup, Cancellation & Remote

    private actor CountingStubProvider: AgentSessionProvider {
        nonisolated let id: String
        nonisolated let source: AgentSessionSource
        nonisolated let displayName: String
        nonisolated let homeDirectory: URL = URL(fileURLWithPath: "/tmp")
        nonisolated let executableOverride: String? = nil
        nonisolated let dataDirectoryOverride: URL? = nil

        var fetchCount = 0
        let result: Result<[AgentSessionItem], AgentSessionProviderError>

        init(id: String, source: AgentSessionSource, result: Result<[AgentSessionItem], AgentSessionProviderError>) {
            self.id = id
            self.source = source
            self.displayName = source.displayName
            self.result = result
        }

        func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
            fetchCount += 1
            return try result.get()
        }

        nonisolated func resumeCommand(for item: AgentSessionItem) -> String {
            "stub --resume \(AgentBridge.shellSingleQuoted(item.sessionID))"
        }

        nonisolated func newSessionCommand(in directory: String) -> String {
            "stub"
        }
    }

    @Test("AgentSessionStore isolates provider errors, deduplicates within 2s, handles remote, and releases cache")
    @MainActor
    func storeErrorIsolationDedupAndCache() async {
        let okItem = AgentSessionItem(
            source: .claude,
            sessionID: "s1",
            title: "OK Session",
            directory: "/tmp/store-repo",
            updatedAt: Date()
        )
        let okProvider = CountingStubProvider(id: "claude", source: .claude, result: .success([okItem]))
        let errProvider = CountingStubProvider(
            id: "opencode",
            source: .opencode,
            result: .failure(.formatChanged(reason: "missing col"))
        )

        let store = AgentSessionStore(providers: [okProvider, errProvider])
        await store.refreshAndWait(directory: "/tmp/store-repo", isRemote: false, force: false)

        #expect(store.groups.count == 2)
        #expect(store.groups[0].sessions.map(\.sessionID) == ["s1"])
        #expect(store.groups[0].error == nil)
        #expect(store.groups[1].sessions.isEmpty)
        #expect(store.groups[1].error == .formatChanged(reason: "missing col"))
        #expect(await okProvider.fetchCount == 1)

        // Second non-forced refresh within 2s is deduplicated
        await store.refreshAndWait(directory: "/tmp/store-repo", isRemote: false, force: false)
        #expect(await okProvider.fetchCount == 1)

        // Forced refresh bypasses dedup
        await store.refreshAndWait(directory: "/tmp/store-repo", isRemote: false, force: true)
        #expect(await okProvider.fetchCount == 2)

        // SSH remote clears cache and flags unsupported
        await store.refreshAndWait(directory: "/remote/repo", isRemote: true, force: true)
        #expect(store.isUnsupportedRemote == true)
        #expect(store.groups.isEmpty)

        // Cancel & release resets all cached state
        store.cancelAndReleaseCache()
        #expect(store.groups.isEmpty)
        #expect(store.currentDirectory == nil)
        #expect(store.isUnsupportedRemote == false)
    }

    // MARK: - Terminal Tab Reuse & Lifecycle

    @Test("AppState reuses running Agent session tab, replaces exited tab, and triggers refresh on exit")
    @MainActor
    func agentSessionTabReuseAndExitRefresh() async {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let stubItem = AgentSessionItem(
            source: .claude,
            sessionID: "sess-reuse-1",
            title: "Reuse Me",
            directory: "/tmp/reuse-repo",
            updatedAt: Date()
        )
        let provider = CountingStubProvider(id: "claude", source: .claude, result: .success([stubItem]))
        let store = AgentSessionStore(providers: [provider])
        let state = AppState(
            repoDefaults: defaults,
            autoLoadSavedRepos: false,
            agentSessionStore: store
        )
        defer { state.terminateAllTerminals() }

        let repoKey = state.activeTerminalRepoKey

        // 1. First click creates a new agent session tab
        let tab1 = state.openAgentSession(stubItem, startProcess: false)
        #expect(tab1 != nil)
        #expect(state.terminalManager.tabs(for: repoKey, pane: .overlay).count == 1)
        #expect(tab1?.agentSessionID == "sess-reuse-1")
        #expect(tab1?.agentSessionSource == .claude)

        // 2. Second click while running focuses the SAME tab
        let tab2 = state.openAgentSession(stubItem, startProcess: false)
        #expect(tab2?.id == tab1?.id)
        #expect(state.terminalManager.tabs(for: repoKey, pane: .overlay).count == 1)

        // 3. Simulate process termination -> tab stays open (not auto-closed), triggers refresh
        try? await Task.sleep(for: .milliseconds(50))
        let countBeforeExit = await provider.fetchCount
        state.terminalManager.handleProcessTerminated(repoKey: repoKey, tabID: tab1!.id, exitCode: 0)
        #expect(tab1?.isRunning == false)
        #expect(state.terminalManager.tabs(for: repoKey, pane: .overlay).count == 1)
        try? await Task.sleep(for: .milliseconds(80))
        let countAfterExit = await provider.fetchCount
        #expect(countAfterExit > countBeforeExit)

        // 4. Clicking exited tab closes old tab and opens a fresh one
        let tab3 = state.openAgentSession(stubItem, startProcess: false)
        #expect(tab3 != nil)
        #expect(tab3?.id != tab1?.id)
        #expect(state.terminalManager.tabs(for: repoKey, pane: .overlay).count == 1)
    }
}
