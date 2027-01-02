import Foundation
import SQLite3
import Testing
@testable import GitWish

@Suite("Agent Session Tests")
struct AgentSessionTests {
    // MARK: - Helpers

    private func makeTempDirectory(prefix: String = "gitwish-agent-test") throws -> URL {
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
        let suite = "com.gitwish.tests.agent-sessions.\(UUID().uuidString)"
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

    @Test("ReadOnlySQLite reads closed WAL database without -shm file (avoids SQLITE_CANTOPEN 14)")
    func readOnlySQLiteReadsClosedWALWithoutSHM() throws {
        let dir = try makeTempDirectory(prefix: "wal-closed-test")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("closed.db")

        var writerDB: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &writerDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let setup = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE items (id TEXT PRIMARY KEY, label TEXT);
        INSERT INTO items VALUES ('1', 'persisted');
        PRAGMA wal_checkpoint(TRUNCATE);
        """
        #expect(sqlite3_exec(writerDB, setup, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(writerDB)

        let shmPath = dbURL.path + "-shm"
        let walPath = dbURL.path + "-wal"
        // Simulate clean WAL teardown where -shm (and -wal) are absent.
        // Note: on macOS, SQLite's sqlite3_close may leave -shm/-wal until removed externally or by the CLI.
        try? FileManager.default.removeItem(atPath: shmPath)
        try? FileManager.default.removeItem(atPath: walPath)
        #expect(!FileManager.default.fileExists(atPath: shmPath))

        // Confirm raw SQLITE_OPEN_READONLY reproduces SQLITE_CANTOPEN (14) in this state.
        var rawRO: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &rawRO, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK)
        var rawStmt: OpaquePointer?
        let rawPrepRC = sqlite3_prepare_v2(rawRO, "PRAGMA table_info(\"items\")", -1, &rawStmt, nil)
        #expect(rawPrepRC == SQLITE_CANTOPEN)
        if let rawStmt { sqlite3_finalize(rawStmt) }
        sqlite3_close(rawRO)

        let (columns, rows) = try ReadOnlySQLite.withConnection(at: dbURL.path) { conn in
            let cols = try conn.tableColumns(table: "items")
            let data = try conn.query("SELECT id, label FROM items ORDER BY id")
            return (cols, data)
        }
        #expect(columns.contains("id"))
        #expect(columns.contains("label"))
        #expect(rows.count == 1)
        #expect(rows[0]["label"]?.stringValue == "persisted")
        #expect(!FileManager.default.fileExists(atPath: shmPath))
    }

    @Test("ReadOnlySQLite recovers uncheckpointed WAL data when -wal is non-empty and -shm is missing")
    func readOnlySQLiteRecoversNonEmptyWALWithoutSHM() throws {
        let srcDir = try makeTempDirectory(prefix: "wal-src-test")
        let dstDir = try makeTempDirectory(prefix: "wal-dst-test")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }
        let srcDBURL = srcDir.appendingPathComponent("active.db")
        let dstDBURL = dstDir.appendingPathComponent("active.db")

        var writerDB: OpaquePointer?
        #expect(sqlite3_open_v2(srcDBURL.path, &writerDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        defer { if let writerDB { sqlite3_close(writerDB) } }

        let setup = """
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE items (id TEXT PRIMARY KEY, label TEXT);
        INSERT INTO items VALUES ('1', 'base');
        """
        #expect(sqlite3_exec(writerDB, setup, nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(writerDB, "PRAGMA wal_checkpoint(FULL);", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(writerDB, "INSERT INTO items VALUES ('2', 'wal-only');", nil, nil, nil) == SQLITE_OK)

        let fm = FileManager.default
        try fm.copyItem(at: srcDBURL, to: dstDBURL)
        try fm.copyItem(at: URL(fileURLWithPath: srcDBURL.path + "-wal"), to: URL(fileURLWithPath: dstDBURL.path + "-wal"))
        #expect(!fm.fileExists(atPath: dstDBURL.path + "-shm"))

        let rows = try ReadOnlySQLite.withConnection(at: dstDBURL.path) { conn in
            try conn.query("SELECT id, label FROM items ORDER BY id")
        }
        #expect(rows.count == 2)
        #expect(rows[0]["label"]?.stringValue == "base")
        #expect(rows[1]["label"]?.stringValue == "wal-only")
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

    // MARK: - P2: Codex Incremental Index

    @Test("Codex builds incremental index, skips unchanged files, reparses modified file, and prunes deleted entries")
    func codexIncrementalIndexLifecycle() throws {
        let fixtures = try fixtureRootURL()
        let home = try makeTempDirectory(prefix: "codex-home")
        let appSupport = try makeTempDirectory(prefix: "codex-appsupport")
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: appSupport)
        }

        let sessionsDir = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixtures.appendingPathComponent("codex", isDirectory: true),
            to: sessionsDir
        )

        let indexURL = appSupport.appendingPathComponent("GitWish/agent-session-index/codex.json")
        let provider = CodexSessionProvider(
            homeDirectory: home,
            appSupportDirectory: appSupport,
            executableDetector: AgentExecutableDetector { _ in true }
        )
        let query = AgentSessionQuery(directory: "/tmp/codex-repo")

        // 1. Initial scan parses both fixture files and creates codex.json
        let scan1 = try provider.scanWithStats(query: query)
        #expect(scan1.parsedFileCount == 2)
        #expect(scan1.cacheHitCount == 0)
        #expect(scan1.items.map(\.sessionID) == ["codex-sess-1"])
        #expect(scan1.items[0].title == "修复 Codex 增量索引的缓存失效问题并补充测试覆盖")
        #expect(FileManager.default.fileExists(atPath: indexURL.path))

        // 2. Second scan skips both unchanged files
        let scan2 = try provider.scanWithStats(query: query)
        #expect(scan2.parsedFileCount == 0)
        #expect(scan2.cacheHitCount == 2)
        #expect(scan2.items.map(\.sessionID) == ["codex-sess-1"])

        // 3. Modify one file -> only that 1 file is re-parsed
        let file1 = sessionsDir.appendingPathComponent("2026/12/10/rollout-2026-12-10-codex-sess-1.jsonl")
        let updatedContent = """
        {"ordinal":0,"type":"session_meta","timestamp":"2026-12-10T08:00:00.000Z","payload":{"id":"codex-sess-1","cwd":"/tmp/codex-repo","timestamp":"2026-12-10T08:00:00.000Z"}}
        {"ordinal":1,"type":"event_msg","timestamp":"2026-12-10T08:05:00.000Z","payload":{"type":"user_message","message":"修改后的 Codex 标题"}}
        """
        try updatedContent.write(to: file1, atomically: true, encoding: .utf8)
        let scan3 = try provider.scanWithStats(query: query)
        #expect(scan3.parsedFileCount == 1)
        #expect(scan3.cacheHitCount == 1)
        #expect(scan3.items[0].title == "修改后的 Codex 标题")

        // 4. Delete the other file -> removed from index snapshot
        let file2 = sessionsDir.appendingPathComponent("2026/12/10/rollout-2026-12-10-codex-sess-other.jsonl")
        try FileManager.default.removeItem(at: file2)
        let scan4 = try provider.scanWithStats(query: query)
        #expect(scan4.removedEntryCount == 1)
        #expect(scan4.cacheHitCount == 1)

        // 5. Resume command escapes single quotes
        let evilItem = AgentSessionItem(
            source: .codex,
            sessionID: "id'with space",
            title: "t",
            directory: "/tmp/codex-repo",
            updatedAt: Date()
        )
        #expect(provider.resumeCommand(for: evilItem) == "codex resume 'id'\\''with space'")
    }

    // MARK: - P2: Custom Provider & Settings Persistence

    @Test("Custom provider parses tolerant JSON, filters directory, rejects invalid JSON, and escapes templates")
    func customProviderJSONAndCommandTemplates() async throws {
        let fixtures = try fixtureRootURL()
        let jsonData = try Data(contentsOf: fixtures.appendingPathComponent("custom/valid_tolerant.json"))

        let parsed = try CustomAgentSessionProvider.parseSessionsJSON(
            data: jsonData,
            fallbackDirectory: "/tmp/custom-repo",
            targetDirectory: "/tmp/custom-repo",
            includeSubdirectories: false
        )
        #expect(parsed.count == 3)
        // Sorted by updatedAt descending: ISO (2026-12-10) > 1765000100 (s) > 1765000000000 (ms)
        #expect(parsed.map(\.sessionID) == ["custom-iso", "custom-2", "custom-1"])
        #expect(parsed.first(where: { $0.sessionID == "custom-1" })?.messageCount == 12)
        #expect(parsed.first(where: { $0.sessionID == "custom-2" })?.title == "custom-2")
        #expect(parsed.first(where: { $0.sessionID == "custom-2" })?.messageCount == 5)

        // Invalid JSON reports formatChanged
        do {
            _ = try CustomAgentSessionProvider.parseSessionsJSON(
                data: Data("not-json".utf8),
                fallbackDirectory: "/tmp/custom-repo",
                targetDirectory: "/tmp/custom-repo",
                includeSubdirectories: false
            )
            Issue.record("Expected formatChanged error")
        } catch let error as AgentSessionProviderError {
            if case .formatChanged = error {
                // expected
            } else {
                Issue.record("Expected formatChanged, got \(error)")
            }
        }

        // End-to-end execution with shell escaping for spaces & quotes in {cwd}
        let tempDir = try makeTempDirectory(prefix: "custom dir 'q'")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let scriptURL = tempDir.appendingPathComponent("list.sh")
        let scriptBody = """
        #!/bin/sh
        printf '[{"id":"s-1","title":"From Script","directory":"%s","updatedAt":1765000000}]\\n' "$1"
        """
        try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let config = CustomAgentSessionSourceConfig(
            name: "DSH",
            isEnabled: true,
            listCommand: "\(AgentBridge.shellSingleQuoted(scriptURL.path)) {cwd}",
            resumeCommandTemplate: "dsh resume {id}",
            newCommand: "dsh --cwd {cwd}"
        )
        let provider = CustomAgentSessionProvider(config: config)
        let items = try await provider.fetchSessions(query: AgentSessionQuery(directory: tempDir.path))
        #expect(items.count == 1)
        #expect(items[0].sessionID == "s-1")
        #expect(items[0].title == "From Script")

        let evilItem = AgentSessionItem(
            source: .custom,
            sessionID: "abc'123",
            title: "t",
            directory: tempDir.path,
            updatedAt: Date()
        )
        #expect(provider.resumeCommand(for: evilItem) == "dsh resume 'abc'\\''123'")
        #expect(provider.newSessionCommand(in: tempDir.path) == "dsh --cwd \(AgentBridge.shellSingleQuoted(tempDir.path))")
    }

    @Test("AgentSessionSettings round-trips built-in overrides and custom sources in isolated UserDefaults")
    func settingsPersistenceRoundTrip() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        var settings = AgentSessionSettings()
        settings.includeSubdirectories = true
        settings.setConfig(
            BuiltInAgentSessionSourceConfig(
                isEnabled: false,
                executableOverride: "/opt/custom/claude",
                dataDirectoryOverride: "/tmp/custom-claude"
            ),
            for: .claude
        )
        settings.customSources = [
            CustomAgentSessionSourceConfig(
                name: "DSH",
                isEnabled: true,
                listCommand: "dsh list {cwd}",
                resumeCommandTemplate: "dsh resume {id}",
                newCommand: "dsh"
            )
        ]
        settings.save(to: defaults)

        let reloaded = AgentSessionSettings.load(from: defaults)
        #expect(reloaded == settings)
        #expect(reloaded.config(for: .claude).isEnabled == false)
        #expect(reloaded.config(for: .claude).executableOverride == "/opt/custom/claude")
        #expect(reloaded.customSources.count == 1)
        #expect(reloaded.customSources[0].name == "DSH")
    }

    // MARK: - Session File Filter: Path Normalization, Providers, Time Filter & Overlap

    @Test("Path normalization resolves symlinks, relative paths, file URIs, JSON quotes, and excludes outside paths")
    func sessionEditedPathNormalization() throws {
        let root = try makeTempDirectory(prefix: "norm-repo")
        defer { try? FileManager.default.removeItem(at: root) }

        let realRepo = root.appendingPathComponent("real-repo", isDirectory: true)
        let subDir = realRepo.appendingPathComponent("Sources", isDirectory: true)
        let linkRepo = root.appendingPathComponent("link-repo")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkRepo, withDestinationURL: realRepo)

        let existingFile = subDir.appendingPathComponent("App.swift")
        try "// hi".write(to: existingFile, atomically: true, encoding: .utf8)

        // Symlinked absolute path
        #expect(
            AgentSessionPathMatcher.relativePath(
                for: linkRepo.appendingPathComponent("Sources/App.swift").path,
                inRepoDirectory: realRepo.path
            ) == "Sources/App.swift"
        )
        // JSON-quoted path (Antigravity transcript format)
        #expect(
            AgentSessionPathMatcher.relativePath(
                for: "\"\(realRepo.path)/Sources/NewUntracked.swift\"",
                inRepoDirectory: linkRepo.path
            ) == "Sources/NewUntracked.swift"
        )
        // Relative path with ./
        #expect(
            AgentSessionPathMatcher.relativePath(
                for: "./Sources/NewUntracked.swift",
                inRepoDirectory: realRepo.path
            ) == "Sources/NewUntracked.swift"
        )
        // file:// URI
        #expect(
            AgentSessionPathMatcher.relativePath(
                for: existingFile.absoluteString,
                inRepoDirectory: realRepo.path
            ) == "Sources/App.swift"
        )
        // Outside repository must return nil
        #expect(
            AgentSessionPathMatcher.relativePath(
                for: root.appendingPathComponent("other.swift").path,
                inRepoDirectory: realRepo.path
            ) == nil
        )
    }

    @Test("Claude provider streams Edit/Write/MultiEdit/NotebookEdit paths and respects since cutoff")
    func claudeEditedFileExtraction() async throws {
        let root = try makeTempDirectory(prefix: "claude-edits")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let jsonl = root.appendingPathComponent("sess.jsonl")

        let content = """
        {"type":"assistant","timestamp":"2026-12-28T10:00:00Z","cwd":"\(repo.path)","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"\(repo.path)/OldBeforeHead.swift"}}]}}
        {"type":"assistant","timestamp":"2026-12-28T12:05:00Z","cwd":"\(repo.path)","message":{"role":"assistant","content":[{"type":"tool_use","name":"Read","input":{"file_path":"\(repo.path)/ReadOnly.swift"}},{"type":"tool_use","name":"Write","input":{"file_path":"\(repo.path)/Sources/NewUntracked.swift"}},{"type":"tool_use","name":"MultiEdit","input":{"file_path":"\(repo.path)/Sources/Shared.swift"}},{"type":"tool_use","name":"NotebookEdit","input":{"notebook_path":"\(repo.path)/Notes.ipynb"}}]}}
        """
        try content.write(to: jsonl, atomically: true, encoding: .utf8)

        let item = AgentSessionItem(
            source: .claude,
            sessionID: "c1",
            title: "Claude Feature",
            directory: repo.path,
            updatedAt: AgentSessionPathMatcher.parseTimestamp("2026-12-28T12:05:00Z")!,
            extra: ["filePath": jsonl.path]
        )
        let provider = ClaudeCodeSessionProvider(homeDirectory: root)
        let since = AgentSessionPathMatcher.parseTimestamp("2026-12-28T12:00:00Z")!

        let candidates: Set<String> = [
            "OldBeforeHead.swift",
            "ReadOnly.swift",
            "Sources/NewUntracked.swift",
            "Sources/Shared.swift",
            "Notes.ipynb",
            "Unrelated.swift"
        ]
        let edited = await provider.editedFilePaths(
            for: item,
            since: since,
            directory: repo.path,
            candidateRelativePaths: candidates
        )
        #expect(edited == Set(["Sources/NewUntracked.swift", "Sources/Shared.swift", "Notes.ipynb"]))
    }

    @Test("Antigravity provider discovers brain sessions and extracts write_file/edit_file paths from transcript.jsonl")
    func antigravityBrainDiscoveryAndEditedFiles() async throws {
        let fixtures = try fixtureRootURL()
        let home = try makeTempDirectory(prefix: "agy-brain")
        defer { try? FileManager.default.removeItem(at: home) }

        let repo = home.appendingPathComponent("gitwish", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        // Seed ~/.gemini/antigravity/conversation_summaries.db
        let agyAppDir = home.appendingPathComponent(".gemini/antigravity", isDirectory: true)
        try FileManager.default.createDirectory(at: agyAppDir, withIntermediateDirectories: true)
        let dbURL = agyAppDir.appendingPathComponent("conversation_summaries.db")
        let ddl = try String(contentsOf: fixtures.appendingPathComponent("antigravity/seed_valid.sql"), encoding: .utf8)
        let encodedURI = repo.absoluteString.replacingOccurrences(of: "'", with: "''")

        try execSQLite("""
        \(ddl)
        INSERT INTO conversation_summaries (conversation_id, title, preview, step_count, last_modified_time, workspace_uris, parent_conversation_id) VALUES
          ('brain-sess-1', 'Brain Feature', '', 12, '2026-12-28 15:52:54.882373+00:00', '["\(encodedURI)"]', '');
        """, at: dbURL)

        // Seed brain/<id>/.system_generated/logs/transcript.jsonl with JSON-quoted Path args
        let logsDir = agyAppDir
            .appendingPathComponent("brain/brain-sess-1/.system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let transcriptURL = logsDir.appendingPathComponent("transcript.jsonl")

        let transcript = """
        {"step_index":1,"created_at":"2026-12-28T15:00:00Z","tool_calls":[{"name":"edit_file","args":{"Path":"\\"\(repo.path)/BeforeHead.swift\\""}}]}
        {"step_index":2,"created_at":"2026-12-28T15:51:00Z","tool_calls":[{"name":"write_file","args":{"Path":"\\"\(repo.path)/Sources/UntrackedNew.swift\\""}},{"name":"edit_file","args":{"Path":"\\"\(repo.path)/Sources/AppState.swift\\""}},{"name":"read_file","args":{"Path":"\\"\(repo.path)/Sources/IgnoredRead.swift\\""}}]}
        """
        try transcript.write(to: transcriptURL, atomically: true, encoding: .utf8)

        let provider = AntigravityCLISessionProvider(
            homeDirectory: home,
            executableDetector: AgentExecutableDetector { _ in true }
        )

        let sessions = try await provider.fetchSessions(query: AgentSessionQuery(directory: repo.path))
        #expect(sessions.map(\.sessionID) == ["brain-sess-1"])
        #expect(sessions[0].extra["transcriptPath"] == transcriptURL.path)

        let since = AgentSessionPathMatcher.parseTimestamp("2026-12-28T15:49:00Z")!
        let edited = await provider.editedFilePaths(
            for: sessions[0],
            since: since,
            directory: repo.path,
            candidateRelativePaths: Set(["BeforeHead.swift", "Sources/UntrackedNew.swift", "Sources/AppState.swift", "Sources/IgnoredRead.swift"])
        )
        #expect(edited == Set(["Sources/UntrackedNew.swift", "Sources/AppState.swift"]))
    }

    @Test("Codex provider extracts apply_patch update/add/delete/move paths and respects since")
    func codexApplyPatchExtraction() async throws {
        let root = try makeTempDirectory(prefix: "codex-edits")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let rollout = root.appendingPathComponent("rollout-2026-12-28-s1.jsonl")

        let oldPatch = "*** Begin Patch\\n*** Update File: Old.swift\\n@@\\n-a\\n+b\\n*** End Patch"
        let newPatch = "*** Begin Patch\\n*** Update File: Sources/Core.swift\\n@@\\n-a\\n+b\\n*** Add File: Sources/Added.swift\\n+hello\\n*** Delete File: Sources/Removed.swift\\n*** End Patch"

        let content = """
        {"type":"session_meta","timestamp":"2026-12-28T10:00:00Z","payload":{"id":"codex-1","cwd":"\(repo.path)"}}
        {"type":"response_item","timestamp":"2026-12-28T10:05:00Z","payload":{"type":"custom_tool_call","name":"apply_patch","input":"\(oldPatch)"}}
        {"type":"response_item","timestamp":"2026-12-28T14:10:00Z","payload":{"type":"custom_tool_call","name":"apply_patch","input":"\(newPatch)"}}
        """
        try content.write(to: rollout, atomically: true, encoding: .utf8)

        let item = AgentSessionItem(
            source: .codex,
            sessionID: "codex-1",
            title: "Codex Patch",
            directory: repo.path,
            updatedAt: AgentSessionPathMatcher.parseTimestamp("2026-12-28T14:10:00Z")!,
            extra: ["filePath": rollout.path]
        )
        let provider = CodexSessionProvider(homeDirectory: root)
        let since = AgentSessionPathMatcher.parseTimestamp("2026-12-28T14:00:00Z")!

        let edited = await provider.editedFilePaths(
            for: item,
            since: since,
            directory: repo.path,
            candidateRelativePaths: Set(["Old.swift", "Sources/Core.swift", "Sources/Added.swift", "Sources/Removed.swift"])
        )
        #expect(edited == Set(["Sources/Core.swift", "Sources/Added.swift", "Sources/Removed.swift"]))
    }

    @Test("OpenCode provider extracts paths from session_part tool calls and summary_diffs")
    func openCodeEditedFileExtraction() async throws {
        let home = try makeTempDirectory(prefix: "opencode-edits")
        defer { try? FileManager.default.removeItem(at: home) }

        let repo = home.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        let dbURL = home.appendingPathComponent("opencode.db")
        let sinceSec: Int64 = 1_765_000_000
        let oldMs: Int64 = (sinceSec - 600) * 1000
        let newMs: Int64 = (sinceSec + 600) * 1000

        let oldToolJSON = #"{"type":"tool","name":"edit","state":{"input":{"path":"Old.swift"}}}"#
        let editToolJSON = #"{"type":"tool","name":"edit","state":{"input":{"path":"\#(repo.path)/Sources/Edited.swift"}}}"#
        let writeToolJSON = #"{"type":"tool","name":"write","state":{"input":{"path":"Sources/Created.swift"}}}"#
        let readToolJSON = #"{"type":"tool","name":"read","state":{"input":{"path":"Sources/ReadOnly.swift"}}}"#
        let summaryDiffsJSON = #"[{"file":"Sources/FromSummary.swift"}]"#

        try execSQLite("""
        CREATE TABLE session_v2 (
            id TEXT PRIMARY KEY,
            directory TEXT,
            time_updated INTEGER,
            title TEXT,
            parent_id TEXT,
            time_archived INTEGER,
            summary_diffs TEXT
        );
        CREATE TABLE session_part (
            session_id TEXT,
            type TEXT,
            time_updated INTEGER,
            data TEXT
        );
        INSERT INTO session_v2 VALUES ('oc-1', '\(repo.path)', \(newMs), 'OC Session', NULL, NULL, '\(summaryDiffsJSON)');
        INSERT INTO session_part VALUES ('oc-1', 'tool', \(oldMs), '\(oldToolJSON)');
        INSERT INTO session_part VALUES ('oc-1', 'tool', \(newMs), '\(editToolJSON)');
        INSERT INTO session_part VALUES ('oc-1', 'tool', \(newMs), '\(writeToolJSON)');
        INSERT INTO session_part VALUES ('oc-1', 'tool', \(newMs), '\(readToolJSON)');
        """, at: dbURL)

        let provider = OpenCodeSessionProvider(
            homeDirectory: home,
            dataDirectoryOverride: dbURL,
            executableDetector: AgentExecutableDetector { _ in true }
        )
        let item = AgentSessionItem(
            source: .opencode,
            sessionID: "oc-1",
            title: "OC Session",
            directory: repo.path,
            updatedAt: Date(timeIntervalSince1970: Double(newMs) / 1000.0),
            extra: ["dbPath": dbURL.path]
        )

        let edited = await provider.editedFilePaths(
            for: item,
            since: Date(timeIntervalSince1970: Double(sinceSec)),
            directory: repo.path,
            candidateRelativePaths: Set(["Old.swift", "Sources/Edited.swift", "Sources/Created.swift", "Sources/ReadOnly.swift", "Sources/FromSummary.swift"])
        )
        #expect(edited == Set(["Sources/Edited.swift", "Sources/Created.swift", "Sources/FromSummary.swift"]))
    }

    @Test("Custom provider adopts optional editedFiles field and returns empty when absent")
    func customProviderOptionalEditedFiles() async throws {
        let json = """
        [
          {
            "id": "cust-with-files",
            "title": "Custom With Files",
            "directory": "/tmp/custom-repo",
            "updatedAt": 1765000500,
            "editedFiles": ["/tmp/custom-repo/Sources/A.swift", "Sources/Untracked.swift", "/tmp/other/B.swift"]
          },
          {
            "id": "cust-no-files",
            "title": "Custom Without Files",
            "directory": "/tmp/custom-repo",
            "updatedAt": 1765000400
          }
        ]
        """
        let items = try CustomAgentSessionProvider.parseSessionsJSON(
            data: Data(json.utf8),
            fallbackDirectory: "/tmp/custom-repo",
            targetDirectory: "/tmp/custom-repo",
            includeSubdirectories: false
        )
        let provider = CustomAgentSessionProvider(
            config: CustomAgentSessionSourceConfig(name: "Custom", listCommand: "echo []")
        )
        let withFiles = items.first(where: { $0.sessionID == "cust-with-files" })!
        let withoutFiles = items.first(where: { $0.sessionID == "cust-no-files" })!

        let edited1 = await provider.editedFilePaths(
            for: withFiles,
            since: Date(timeIntervalSince1970: 1_765_000_000),
            directory: "/tmp/custom-repo",
            candidateRelativePaths: Set(["Sources/A.swift", "Sources/Untracked.swift"])
        )
        #expect(edited1 == Set(["Sources/A.swift", "Sources/Untracked.swift"]))

        let edited2 = await provider.editedFilePaths(
            for: withoutFiles,
            since: Date(timeIntervalSince1970: 1_765_000_000),
            directory: "/tmp/custom-repo",
            candidateRelativePaths: Set(["Sources/A.swift"])
        )
        #expect(edited2.isEmpty)
    }

    private struct StubEditedFilesProvider: AgentSessionProvider {
        let id: String
        let source: AgentSessionSource
        let displayName: String
        let homeDirectory: URL = URL(fileURLWithPath: "/tmp")
        let executableOverride: String? = nil
        let dataDirectoryOverride: URL? = nil
        let sessions: [AgentSessionItem]
        let editedBySessionID: [String: Set<String>]

        func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
            sessions
        }

        func resumeCommand(for item: AgentSessionItem) -> String { "stub" }
        func newSessionCommand(in directory: String) -> String { "stub" }

        func editedFilePaths(
            for item: AgentSessionItem,
            since: Date?,
            directory: String,
            candidateRelativePaths: Set<String>
        ) async -> Set<String> {
            (editedBySessionID[item.sessionID] ?? []).intersection(candidateRelativePaths)
        }
    }

    @Test("Session scan filters by HEAD time, detects overlaps, includes untracked files, and updates AppState selection & prompt context")
    @MainActor
    func sessionScanOverlapAndAppStateSelection() async {
        let headDate = Date(timeIntervalSince1970: 1_765_000_000)
        let staleSession = AgentSessionItem(
            source: .claude,
            sessionID: "stale",
            title: "Stale Before HEAD",
            directory: "/tmp/demo-repo",
            updatedAt: headDate.addingTimeInterval(-120)
        )
        let sessionA = AgentSessionItem(
            source: .claude,
            sessionID: "sess-a",
            title: "Session A Feature",
            directory: "/tmp/demo-repo",
            updatedAt: headDate.addingTimeInterval(60)
        )
        let sessionB = AgentSessionItem(
            source: .codex,
            sessionID: "sess-b",
            title: "Session B CLI",
            directory: "/tmp/demo-repo",
            updatedAt: headDate.addingTimeInterval(120)
        )

        let providerA = StubEditedFilesProvider(
            id: "claude",
            source: .claude,
            displayName: "Claude Code",
            sessions: [staleSession, sessionA],
            editedBySessionID: [
                "stale": ["Sources/TrackedA.swift"],
                "sess-a": ["Sources/TrackedA.swift", "Sources/UntrackedA.swift", "Sources/Shared.swift"]
            ]
        )
        let providerB = StubEditedFilesProvider(
            id: "codex",
            source: .codex,
            displayName: "Codex",
            sessions: [sessionB],
            editedBySessionID: [
                "sess-b": ["Sources/Shared.swift", "Sources/UntrackedB.swift"]
            ]
        )

        let dirtyPaths: Set<String> = [
            "Sources/TrackedA.swift",
            "Sources/UntrackedA.swift",
            "Sources/Shared.swift",
            "Sources/UntrackedB.swift",
            "Sources/ManualOnly.swift"
        ]

        let matches = await AgentSessionStore.scanMatchingSessions(
            providers: [providerA, providerB],
            directory: "/tmp/demo-repo",
            dirtyRelativePaths: dirtyPaths,
            since: headDate
        )

        // Stale session is excluded; sorted by updatedAt desc: sess-b then sess-a
        #expect(matches.map(\.session.sessionID) == ["sess-b", "sess-a"])
        let matchA = matches.first(where: { $0.session.sessionID == "sess-a" })!
        let matchB = matches.first(where: { $0.session.sessionID == "sess-b" })!
        #expect(matchA.matchedPaths == Set(["Sources/TrackedA.swift", "Sources/UntrackedA.swift", "Sources/Shared.swift"]))
        #expect(matchA.overlappingPaths == Set(["Sources/Shared.swift"]))
        #expect(matchB.overlappingPaths == Set(["Sources/Shared.swift"]))

        // Verify AppState.applySessionFilter checks tracked + untracked files for Session A and unchecks others
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let state = AppState(repoDefaults: defaults, autoLoadSavedRepos: false)
        defer { state.terminateAllTerminals() }
        state.workingChanges = [
            FileChange(path: "Sources/TrackedA.swift", status: .modified, isChecked: false),
            FileChange(path: "Sources/UntrackedA.swift", status: .untracked, isChecked: false),
            FileChange(path: "Sources/Shared.swift", status: .modified, isChecked: false),
            FileChange(path: "Sources/UntrackedB.swift", status: .untracked, isChecked: true),
            FileChange(path: "Sources/ManualOnly.swift", status: .modified, isChecked: true)
        ]

        state.applySessionFilter(matchA)

        let checkedPaths = Set(state.workingChanges.filter(\.isChecked).map(\.path))
        #expect(checkedPaths == Set(["Sources/TrackedA.swift", "Sources/UntrackedA.swift", "Sources/Shared.swift"]))
        #expect(state.activeSessionFilterTitle == "Session A Feature")
        #expect(state.statusBanner?.contains("含 1 个多会话重叠文件") == true)

        // Verify optional session title is reflected in commit message prompt
        let prompt = AgentPromptBuilder.buildCommitMessagePrompt(
            diffContext: "diff --git a/x b/x",
            sessionTitle: state.activeSessionFilterTitle,
            config: AgentConfig()
        )
        #expect(prompt.contains("Session A Feature"))
    }

    private func runGit(_ args: [String], in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.currentDirectoryURL = dir
        p.arguments = args
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "GitTest", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(msg)"])
        }
    }

    @Test("Per-file lastCommitDates keeps remaining uncommitted sessions visible even after another session commits newer HEAD")
    func perFileCommitCutoffSurvivesNewerHeadCommit() async throws {
        let root = try makeTempDirectory(prefix: "per-file-cutoff")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        try runGit(["init"], in: repo)
        try runGit(["config", "user.name", "Test User"], in: repo)
        try runGit(["config", "user.email", "test@example.com"], in: repo)

        // Base commit at t = 1_765_000_000 (both A.swift and B.swift exist)
        let baseDate = Date(timeIntervalSince1970: 1_765_000_000)
        try "base A\n".write(to: repo.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try "base B\n".write(to: repo.appendingPathComponent("B.swift"), atomically: true, encoding: .utf8)
        try runGit(["add", "."], in: repo)
        try runGit(["commit", "-m", "initial", "--date", "1765000000 +0000"], in: repo)

        // Simulate Session A committed A.swift later (HEAD becomes newer than Session B's edits!)
        try "committed A\n".write(to: repo.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try runGit(["add", "A.swift"], in: repo)
        try runGit(["commit", "-m", "commit session A"], in: repo)

        // Session B's edits happened AFTER baseDate but BEFORE the second commit (now HEAD)!
        try "dirty B\n".write(to: repo.appendingPathComponent("B.swift"), atomically: true, encoding: .utf8)
        try "new untracked B\n".write(to: repo.appendingPathComponent("NewB.swift"), atomically: true, encoding: .utf8)

        let sessionBTime = baseDate.addingTimeInterval(300) // much older than HEAD, but newer than B.swift's last commit!
        let sessionBISO = ISO8601DateFormatter().string(from: sessionBTime)
        let oldSessionTime = baseDate.addingTimeInterval(-300) // older than B.swift's last commit
        let oldSessionISO = ISO8601DateFormatter().string(from: oldSessionTime)

        let claudeDir = root.appendingPathComponent(".claude/projects/\(AgentSessionPathMatcher.encodeClaudeProjectPath(repo.path))", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        let sessBFile = claudeDir.appendingPathComponent("sess-b.jsonl")
        let sessBContent = """
        {"type":"user","sessionId":"sess-b","cwd":"\(repo.path)","timestamp":"\(sessionBISO)","message":{"role":"user","content":"Implement B"}}
        {"type":"assistant","sessionId":"sess-b","cwd":"\(repo.path)","timestamp":"\(sessionBISO)","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"\(repo.path)/B.swift"}},{"type":"tool_use","name":"Write","input":{"file_path":"\(repo.path)/NewB.swift"}}]}}
        """
        try sessBContent.write(to: sessBFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: sessionBTime], ofItemAtPath: sessBFile.path)

        let oldSessFile = claudeDir.appendingPathComponent("sess-old.jsonl")
        let oldSessContent = """
        {"type":"user","sessionId":"sess-old","cwd":"\(repo.path)","timestamp":"\(oldSessionISO)","message":{"role":"user","content":"Ancient Session"}}
        {"type":"assistant","sessionId":"sess-old","cwd":"\(repo.path)","timestamp":"\(oldSessionISO)","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"\(repo.path)/B.swift"}}]}}
        """
        try oldSessContent.write(to: oldSessFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: oldSessionTime], ofItemAtPath: oldSessFile.path)

        let git = GitRunner()
        let perFileDates = await git.lastCommitDates(at: repo.path, forTrackedPaths: Set(["B.swift"]))
        #expect(perFileDates["B.swift"] != nil)

        let provider = ClaudeCodeSessionProvider(
            homeDirectory: root,
            executableDetector: AgentExecutableDetector { _ in true }
        )

        // Note: `B.swift` was committed at `baseDate` (author date vs committer date: `git commit --date` sets author date,
        // while `%ct` is committer date; to make this test deterministic against `%ct`, use perFileDates explicitly shifted).
        let matches = await AgentSessionStore.scanMatchingSessions(
            providers: [provider],
            directory: repo.path,
            dirtyRelativePaths: Set(["B.swift", "NewB.swift"]),
            since: nil,
            sinceByRelativePath: ["B.swift": baseDate]
        )

        // Session B MUST be detected (including untracked NewB.swift) even though HEAD is newer!
        // Ancient session edited B.swift before B.swift's last commit, so it is excluded!
        #expect(matches.map(\.session.sessionID) == ["sess-b"])
        #expect(matches[0].matchedPaths == Set(["B.swift", "NewB.swift"]))
    }

    @Test("AppState highlights multiple uncommitted sessions and sequentially generates messages & commits each session")
    @MainActor
    func sequentialCommitBySessionsEndToEnd() async throws {
        let root = try makeTempDirectory(prefix: "seq-commit-sessions")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        try runGit(["init"], in: repo)
        try runGit(["config", "user.name", "Test User"], in: repo)
        try runGit(["config", "user.email", "test@example.com"], in: repo)

        try "init\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "shared0\n".write(to: repo.appendingPathComponent("Shared.swift"), atomically: true, encoding: .utf8)
        try runGit(["add", "."], in: repo)
        try runGit(["commit", "-m", "chore: initial commit"], in: repo)

        // Create uncommitted edits from two sessions + 1 manual unattributed file
        try "shared1\n".write(to: repo.appendingPathComponent("Shared.swift"), atomically: true, encoding: .utf8)
        try "feature1\n".write(to: repo.appendingPathComponent("FeatureOne.swift"), atomically: true, encoding: .utf8)
        try "feature2\n".write(to: repo.appendingPathComponent("FeatureTwo.swift"), atomically: true, encoding: .utf8)
        try "manual\n".write(to: repo.appendingPathComponent("Manual.txt"), atomically: true, encoding: .utf8)

        let now = Date()
        let sess1 = AgentSessionItem(
            source: .claude,
            sessionID: "seq-1",
            title: "First Feature",
            directory: repo.path,
            updatedAt: now.addingTimeInterval(10)
        )
        let sess2 = AgentSessionItem(
            source: .codex,
            sessionID: "seq-2",
            title: "Second Feature",
            directory: repo.path,
            updatedAt: now.addingTimeInterval(20)
        )

        let stubProvider = StubEditedFilesProvider(
            id: "stub",
            source: .claude,
            displayName: "Stub",
            sessions: [sess1, sess2],
            editedBySessionID: [
                "seq-1": ["FeatureOne.swift", "Shared.swift"],
                "seq-2": ["FeatureTwo.swift", "Shared.swift"]
            ]
        )
        let store = AgentSessionStore(providers: [stubProvider])

        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        final class CapturedBox: @unchecked Sendable {
            var contexts: [String] = []
        }
        let captured = CapturedBox()

        let state = AppState(
            repoDefaults: defaults,
            autoLoadSavedRepos: false,
            enableIPCServer: false,
            agentSessionStore: store,
            commitMessageGenerateHandler: { diffContext, _, _, _ in
                captured.contexts.append(diffContext)
                if diffContext.contains("First Feature") {
                    return "feat: add first feature"
                }
                if diffContext.contains("Second Feature") {
                    return "feat: add second feature"
                }
                return "chore: update"
            }
        )
        defer { state.terminateAllTerminals() }

        // Configure headless preset so sequential commit proceeds without opening settings
        state.agentConfig.preset = .claudeCode

        let repoItem = RepoItem(
            name: "repo",
            path: repo.path,
            branch: "main",
            dirtyCount: 4,
            worktrees: [],
            isWorktree: false
        )
        state.repos = [repoItem]
        state.activeRepoID = repoItem.id
        await state.refreshActiveRepo(forceReloadLog: true)

        await state.scanSessionsForWorkingChanges()
        #expect(state.sessionFilterMatches.count == 2)
        #expect(state.hasMultipleUncommittedSessions == true)

        let committed = await state.performSequentialCommitBySessions()
        #expect(committed == 2)
        #expect(captured.contexts.count == 2)
        // Chronological order: First Feature committed before Second Feature
        #expect(captured.contexts[0].contains("First Feature"))
        #expect(captured.contexts[1].contains("Second Feature"))

        // Verify git log contains both session commits in order and only Manual.txt remains uncommitted
        let git = GitRunner()
        let commits = try await git.log(at: repo.path, limit: 5)
        #expect(commits.count == 3)
        #expect(commits[0].subject == "feat: add second feature")
        #expect(commits[1].subject == "feat: add first feature")
        #expect(commits[2].subject == "chore: initial commit")

        let remainingPaths = Set(state.committableWorkingChanges.map(\.path))
        #expect(remainingPaths == Set(["Manual.txt"]))
        #expect(state.hasMultipleUncommittedSessions == false)
    }

    // MARK: - Primary Sidebar, Fast/Low-Effort Utility Sessions & agy Resumable Filter

    @Test("AgentSessions lives in PrimarySidebarTab and stays active when opening a session terminal")
    @MainActor
    func primarySidebarAgentSessionsBehavior() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let state = AppState(repoDefaults: defaults, autoLoadSavedRepos: false)
        defer { state.terminateAllTerminals() }

        state.selectSidebarTab(.agentSessions)
        #expect(state.activeSidebarTab == .agentSessions)
        #expect(state.lastSidebarTab == .agentSessions)

        let item = AgentSessionItem(
            source: .claude,
            sessionID: "sess-sidebar-1",
            title: "Regular dev task",
            directory: FileManager.default.temporaryDirectory.path,
            updatedAt: Date()
        )
        let tab = state.openAgentSession(item, startProcess: false)
        #expect(tab != nil)
        #expect(state.showTerminalOverlay == true)
        #expect(state.activeSidebarTab == .agentSessions)

        // Closing terminal overlay must keep agentSessions tab open.
        state.closeTerminalOverlay()
        #expect(state.showTerminalOverlay == false)
        #expect(state.activeSidebarTab == .agentSessions)
    }

    @Test("Closing last terminal tab preserves agent session list when agentSessions sidebar is active")
    @MainActor
    func closingLastTerminalTabPreservesAgentSessions() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let state = AppState(repoDefaults: defaults, autoLoadSavedRepos: false)
        defer { state.terminateAllTerminals() }

        let sessionItem = AgentSessionItem(
            source: .claude,
            sessionID: "sess-keep-1",
            title: "Keep me visible",
            directory: state.activeTerminalWorkingDirectory,
            updatedAt: Date()
        )
        let provider = CountingStubProvider(id: "claude", source: .claude, result: .success([sessionItem]))
        state.agentSessionStore.updateProviders([provider])
        state.selectSidebarTab(.agentSessions)
        await state.agentSessionStore.refreshAndWait(
            directory: state.activeTerminalWorkingDirectory,
            isRemote: false,
            force: true
        )
        #expect(state.agentSessionStore.groups.first?.sessions.map(\.sessionID) == ["sess-keep-1"])

        // Close last tab directly via closeTerminalTab
        let tab1 = try #require(state.openAgentSession(sessionItem, startProcess: false))
        #expect(state.showTerminalOverlay == true)
        state.closeTerminalTab(id: tab1.id, pane: .overlay)
        #expect(state.showTerminalOverlay == false)
        #expect(state.activeSidebarTab == .agentSessions)
        #expect(state.agentSessionStore.groups.first?.sessions.map(\.sessionID) == ["sess-keep-1"])

        // Close last tab via closeActivePanel
        _ = try #require(state.openAgentSession(sessionItem, startProcess: false))
        #expect(state.showTerminalOverlay == true)
        state.closeActivePanel()
        #expect(state.showTerminalOverlay == false)
        #expect(state.activeSidebarTab == .agentSessions)
        #expect(state.agentSessionStore.groups.first?.sessions.map(\.sessionID) == ["sess-keep-1"])
    }

    @Test("Merged terminal icon toggles Agent Sessions sidebar and Terminal overlay while preserving terminal across sidebar switches")
    @MainActor
    func mergedTerminalAndAgentSessionsToggle() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let state = AppState(repoDefaults: defaults, autoLoadSavedRepos: false)
        defer { state.terminateAllTerminals() }

        // Start on Git with terminal closed
        state.activeSidebarTab = .git
        state.showTerminalOverlay = false

        // 1. Clicking merged Terminal icon opens Agent Sessions sidebar + Terminal overlay
        state.toggleTerminalOverlay()
        #expect(state.activeSidebarTab == .agentSessions)
        #expect(state.showTerminalOverlay == true)

        // 2. Clicking File Explorer replaces left sidebar without closing right Terminal overlay
        state.selectSidebarTab(.files)
        #expect(state.activeSidebarTab == .files)
        #expect(state.showTerminalOverlay == true)

        // 3. Clicking Terminal icon while on Files switches left sidebar back to Agent Sessions and keeps Terminal open
        state.toggleTerminalOverlay()
        #expect(state.activeSidebarTab == .agentSessions)
        #expect(state.showTerminalOverlay == true)

        // 4. Clicking Terminal icon while both Agent Sessions and Terminal are active closes both
        state.toggleTerminalOverlay()
        #expect(state.showTerminalOverlay == false)
        #expect(state.activeSidebarTab == nil)

        // 5. When Agent Sessions sidebar is open without Terminal, clicking Terminal icon re-opens Terminal and keeps sidebar
        state.selectSidebarTab(.agentSessions)
        #expect(state.activeSidebarTab == .agentSessions)
        #expect(state.showTerminalOverlay == false)
        state.toggleTerminalOverlay()
        #expect(state.showTerminalOverlay == true)
        #expect(state.activeSidebarTab == .agentSessions)
    }

    @Test("Git utility sessions are tagged, classified, and separated from regular dev sessions")
    @MainActor
    func utilitySessionClassificationAndFiltering() async throws {
        let commitItem = AgentSessionItem(
            source: .claude,
            sessionID: "u-commit",
            title: "[GitWish:commit] feat: update UI",
            directory: "/repo",
            updatedAt: Date()
        )
        let conflictItem = AgentSessionItem(
            source: .antigravityCLI,
            sessionID: "u-conflict",
            title: "[GitWish:conflict] resolve main merge",
            directory: "/repo",
            updatedAt: Date()
        )
        let errorItem = AgentSessionItem(
            source: .claude,
            sessionID: "u-error",
            title: "[GitWish:error-explain] fatal: rejected",
            directory: "/repo",
            updatedAt: Date()
        )
        let runConfigItem = AgentSessionItem(
            source: .codex,
            sessionID: "u-run",
            title: "[GitWish:run-config] discover commands",
            directory: "/repo",
            updatedAt: Date()
        )
        let regularItem = AgentSessionItem(
            source: .claude,
            sessionID: "dev-1",
            title: "Refactor checkout flow",
            directory: "/repo",
            updatedAt: Date()
        )

        #expect(commitItem.utilitySessionKind == .commit)
        #expect(commitItem.displayTitleWithoutUtilityTag == "feat: update UI")
        #expect(conflictItem.utilitySessionKind == .conflict)
        #expect(errorItem.utilitySessionKind == .error)
        #expect(runConfigItem.utilitySessionKind == .runConfig)
        #expect(regularItem.utilitySessionKind == nil)
        #expect(regularItem.isGitWishUtilitySession == false)

        let store = AgentSessionStore(providers: [])
        store.groups = [
            AgentSessionStore.SourceGroup(
                id: "claude",
                source: .claude,
                displayName: "Claude Code",
                sessions: [regularItem, commitItem, conflictItem, errorItem, runConfigItem]
            )
        ]

        #expect(store.regularSessionCount == 1)
        #expect(store.gitTaskSessionCount == 4)

        // Default filter is .regular so Git utility sessions never clutter normal dev sessions.
        #expect(store.categoryFilter == .regular)
        #expect(store.filteredGroups.flatMap(\.sessions).map(\.sessionID) == ["dev-1"])

        store.categoryFilter = .gitTasks
        #expect(store.filteredGroups.flatMap(\.sessions).count == 4)

        // Prompts include machine-readable tags on line 1.
        let cfg = AgentConfig(preset: .claudeCode)
        #expect(AgentPromptBuilder.buildCommitMessagePrompt(diffContext: "+a", config: cfg).hasPrefix(GitWishSessionTag.commit))
        #expect(AgentPromptBuilder.buildConflictResolutionPrompt(conflictPaths: ["a.swift"], branch: "main", repoPath: "/repo", config: cfg).hasPrefix(GitWishSessionTag.conflict))
        #expect(AgentPromptBuilder.buildErrorAnalysisPrompt(title: "Err", detail: "fail", branch: "main", repoPath: "/repo", config: cfg).hasPrefix(GitWishSessionTag.errorExplain))
        #expect(AgentPromptBuilder.buildErrorFixPrompt(title: "Err", detail: "fail", branch: "main", repoPath: "/repo", config: cfg).hasPrefix(GitWishSessionTag.errorFix))
        #expect(AgentPromptBuilder.buildRunConfigDiscoveryPrompt(repoPath: "/repo", existingConfigNames: []).hasPrefix(GitWishSessionTag.runConfig))
    }

    @Test("AgentConfig persists utilityModel/utilityEffort and AgentBridge uses fast model, low effort, and non-persistent mode")
    func agentBridgeFastLowEffortCommands() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        #expect(AgentPreset.antigravity.defaultUtilityModel == "")
        #expect(AgentPreset.antigravity.supportsLiveModelDiscovery == true)

        let saved = AgentConfig(preset: .antigravity, utilityModel: "gemini-4-neon-low", utilityEffort: .low)
        saved.save(to: defaults)
        let loaded = AgentConfig.load(from: defaults)
        #expect(loaded.preset == .antigravity)
        #expect(loaded.utilityModel == "gemini-4-neon-low")
        #expect(loaded.utilityEffort == .low)
        #expect(loaded.effectiveUtilityModel == "gemini-4-neon-low")

        let explicitAgyCmd = try AgentBridge.buildHeadlessCommand(config: loaded).command
        #expect(explicitAgyCmd == "agy --output-format text --disable-slash-commands --model 'gemini-4-neon-low' --effort low -p=\"$(cat)\"")

        #expect(AgentPreset.claudeCode.defaultUtilityModel == "")
        let claudeDefault = AgentConfig(preset: .claudeCode)
        let claudeCmd = try AgentBridge.buildHeadlessCommand(config: claudeDefault).command
        #expect(claudeCmd.contains("--no-session-persistence"))
        #expect(!claudeCmd.contains("--model"))
        #expect(claudeCmd.contains("--effort low"))

        let claudeHaiku = AgentConfig(preset: .claudeCode, utilityModel: "haiku")
        let claudeHaikuCmd = try AgentBridge.buildHeadlessCommand(config: claudeHaiku).command
        #expect(claudeHaikuCmd.contains("--no-session-persistence"))
        #expect(claudeHaikuCmd.contains("--model 'haiku'"))
        #expect(claudeHaikuCmd.contains("--effort low"))

        let agyDefault = AgentConfig(preset: .antigravity)
        let agyCmd = try AgentBridge.buildHeadlessCommand(config: agyDefault).command
        #expect(agyCmd == "agy --output-format text --disable-slash-commands --effort low -p=\"$(cat)\"")
        #expect(!agyCmd.contains("-p --output-format"))
        #expect(!agyCmd.contains("--model"))
        #expect(!agyCmd.contains("carbon"))
        #expect(AgentPreset.antigravity.headlessPreview == "agy --output-format text --disable-slash-commands -p=\"$(cat)\"")

        let agyInteractive = try AgentBridge.buildInteractiveShellCommand(prompt: "hi", config: agyDefault)
        #expect(agyInteractive.contains("agy --effort medium -i \"$PROMPT\""))
        #expect(!agyInteractive.contains("--model"))

        let agyCommitInteractive = try AgentBridge.buildInteractiveShellCommand(prompt: "hi", config: agyDefault, taskKind: .commitMessage)
        #expect(agyCommitInteractive.contains("agy --effort low -i \"$PROMPT\""))

        #expect(AgentPreset.opencode.defaultUtilityModel == "")
        #expect(AgentPreset.opencode.supportsLiveModelDiscovery == true)
        let opencodeDefault = AgentConfig(preset: .opencode)
        #expect(opencodeDefault.isHeadlessConfigured == true)
        #expect(opencodeDefault.isInteractiveConfigured == true)
        let opencodeCmd = try AgentBridge.buildHeadlessCommand(config: opencodeDefault).command
        #expect(opencodeCmd == "opencode run --archived")
        #expect(!opencodeCmd.contains("-m"))

        let opencodeModelConfig = AgentConfig(preset: .opencode, utilityModel: "opencode/claude-haiku-5-5")
        let opencodeModelCmd = try AgentBridge.buildHeadlessCommand(config: opencodeModelConfig).command
        #expect(opencodeModelCmd == "opencode run --archived -m 'opencode/claude-haiku-5-5'")

        let opencodeInteractive = try AgentBridge.buildInteractiveShellCommand(prompt: "hi", config: opencodeDefault)
        #expect(opencodeInteractive.contains("opencode --prompt \"$PROMPT\""))
    }

    @Test("AgentConfig persists independent per-task model/effort and commit prompt avoids verbose bullets")
    func agentConfigPerTaskAndConcisePrompt() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let saved = AgentConfig(
            preset: .antigravity,
            taskConfigs: [
                .commitMessage: AgentTaskModelConfig(model: "fast-model", effort: .low),
                .conflictResolution: AgentTaskModelConfig(model: "smart-model", effort: .high),
                .errorAnalysis: AgentTaskModelConfig(model: "mid-model", effort: .medium)
            ]
        )
        saved.save(to: defaults)
        let loaded = AgentConfig.load(from: defaults)

        #expect(loaded.effectiveModel(for: .commitMessage) == "fast-model")
        #expect(loaded.effectiveEffort(for: .commitMessage) == .low)
        #expect(loaded.effectiveModel(for: .conflictResolution) == "smart-model")
        #expect(loaded.effectiveEffort(for: .conflictResolution) == .high)
        #expect(loaded.effectiveModel(for: .errorAnalysis) == "mid-model")
        #expect(loaded.effectiveEffort(for: .errorAnalysis) == .medium)

        let commitCmd = try AgentBridge.buildHeadlessCommand(config: loaded, taskKind: .commitMessage).command
        #expect(commitCmd.contains("--model 'fast-model'"))
        #expect(commitCmd.contains("--effort low"))

        let errorCmd = try AgentBridge.buildHeadlessCommand(config: loaded, taskKind: .errorAnalysis).command
        #expect(errorCmd.contains("--model 'mid-model'"))
        #expect(errorCmd.contains("--effort medium"))

        let conflictCmd = try AgentBridge.buildInteractiveShellCommand(prompt: "fix", config: loaded, taskKind: .conflictResolution)
        #expect(conflictCmd.contains("--model 'smart-model'"))
        #expect(conflictCmd.contains("--effort high"))

        let prompt = AgentTaskKind.commitMessage.defaultPrompt(language: .zh, useConventionalCommits: true)
        #expect(prompt.contains("single crisp subject line"))
        #expect(prompt.contains("Do NOT add bullet points"))
    }

    @Test("AgentBridge.runHeadlessDetailed streams output snapshots incrementally")
    func agentBridgeStreamsOutputSnapshots() async {
        final class SnapshotRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var snapshots: [String] = []
            func append(_ value: String) {
                lock.lock()
                snapshots.append(value)
                lock.unlock()
            }
            func all() -> [String] {
                lock.lock()
                defer { lock.unlock() }
                return snapshots
            }
        }

        let script = "printf 'feat: '; sleep 0.15; printf '流式输出提交信息\\n'"
        let config = AgentConfig(preset: .custom, customHeadlessCommand: "sh -c \"\(script)\"")
        let recorder = SnapshotRecorder()
        let outcome = await AgentBridge().runHeadlessDetailed(
            prompt: "",
            workingDirectory: NSTemporaryDirectory(),
            config: config,
            onOutputSnapshot: { snapshot in
                recorder.append(snapshot)
            }
        )
        #expect(outcome.error == nil)
        let snapshots = recorder.all()
        #expect(snapshots.count >= 2)
        #expect(snapshots.first?.contains("feat:") == true)
        #expect(snapshots.last?.contains("流式输出提交信息") == true)
    }

    @Test("AgentBridge parses live model discovery output for agy and opencode")
    func agentBridgeParsesLiveModelLists() {
        let agyOutput = """
        \u{001B}[32m\r⠋ Fetching available models...\r⠙ Fetching available models...\rgemini-4-neon-low             Gemini Neon (Low)\u{001B}[0m
        gemini-4-neon-high            Gemini Neon (High)
        gemini-4-neon-low             Gemini Neon (Low)
        Error: ignored diagnostic line
        Usage: agy models
        Fetching something else
        """
        let agyModels = AgentBridge.parseAvailableModels(output: agyOutput, for: .antigravity)
        #expect(agyModels == [
            AgentModelOption(id: "gemini-4-neon-low", displayName: "Gemini Neon (Low)"),
            AgentModelOption(id: "gemini-4-neon-high", displayName: "Gemini Neon (High)")
        ])

        let opencodeOutput = """

        \u{001B}[0mopencode/claude-haiku-5-5
        opencode/gemini-4-neon
        opencode/claude-haiku-5-5
        Error: failed to refresh one provider
        some status message with spaces
        """
        let opencodeModels = AgentBridge.parseAvailableModels(output: opencodeOutput, for: .opencode)
        #expect(opencodeModels == [
            AgentModelOption(id: "opencode/claude-haiku-5-5"),
            AgentModelOption(id: "opencode/gemini-4-neon")
        ])
    }

    @Test("AntigravityCLISessionProvider only returns sessions with local CLI trajectory DB when onlyResumableInCLI is true")
    func agyProviderFiltersToResumableCLISessions() async throws {
        let root = try makeTempDirectory(prefix: "agy-resumable")
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let cliDir = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        let cliConvDir = cliDir.appendingPathComponent("conversations", isDirectory: true)
        let appDir = home.appendingPathComponent(".gemini/antigravity", isDirectory: true)
        let appConvDir = appDir.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cliConvDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appConvDir, withIntermediateDirectories: true)

        let ddl = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT,
            preview TEXT,
            step_count INTEGER,
            last_modified_time TEXT,
            workspace_uris TEXT,
            parent_conversation_id TEXT
        );
        """
        let repoURI = repo.absoluteString.replacingOccurrences(of: "'", with: "''")

        // CLI DB contains 1 resumable CLI session AND 1 synced summary whose trajectory is missing locally.
        try execSQLite("""
        \(ddl)
        INSERT INTO conversation_summaries VALUES
          ('cli-resumable', 'CLI Resumable', '', 5, '2026-12-28 10:00:00+00:00', '["\(repoURI)"]', ''),
          ('cli-stale-sync', 'App Synced Without Local DB', '', 3, '2026-12-28 11:00:00+00:00', '["\(repoURI)"]', '');
        """, at: cliDir.appendingPathComponent("conversation_summaries.db"))

        // Only `cli-resumable.db` exists inside antigravity-cli/conversations/.
        try Data("stub".utf8).write(to: cliConvDir.appendingPathComponent("cli-resumable.db"))

        // App DB contains an App-only session with a local trajectory DB in antigravity/conversations/.
        try execSQLite("""
        \(ddl)
        INSERT INTO conversation_summaries VALUES
          ('app-only', 'Desktop App Only', '', 8, '2026-12-28 12:00:00+00:00', '["\(repoURI)"]', '');
        """, at: appDir.appendingPathComponent("conversation_summaries.db"))
        try Data("stub".utf8).write(to: appConvDir.appendingPathComponent("app-only.db"))

        let provider = AntigravityCLISessionProvider(
            homeDirectory: home,
            executableDetector: AgentExecutableDetector { _ in true }
        )

        // Sidebar query: onlyResumableInCLI = true -> includes sessions backed by local trajectory DB in either CLI or App dirs, excludes stale summary.
        let resumable = try await provider.fetchSessions(
            query: AgentSessionQuery(directory: repo.path, onlyResumableInCLI: true)
        )
        #expect(Set(resumable.map(\.sessionID)) == Set(["cli-resumable", "app-only"]))

        // Attribution query: onlyResumableInCLI = false -> includes orphaned summary too!
        let all = try await provider.fetchSessions(
            query: AgentSessionQuery(directory: repo.path, onlyResumableInCLI: false)
        )
        #expect(Set(all.map(\.sessionID)) == Set(["app-only", "cli-stale-sync", "cli-resumable"]))
    }

    // MARK: - Shell Mutation Attribution, Step-Completion Timestamp & Unattributed Filter

    @Test("AgentSessionShellPathParser extracts mutated paths and ignores read-only commands")
    func shellMutationPathExtraction() throws {
        let root = try makeTempDirectory(prefix: "shell-parser")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let destDir = repo.appendingPathComponent("Sources/Core", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let candidates: Set<String> = [
            "Sources/Old.swift",
            "Sources/New.swift",
            "Sources/Moved.swift",
            "Sources/Core/Moved.swift",
            "Sources/Deleted.swift",
            "Sources/Downloaded.css",
            "Sources/Redirected.txt",
            "Sources/PyMoved.swift",
            "Sources/PyDeleted.swift",
            "Sources/ReadOnly.swift"
        ]
        let filter = AgentSessionEditedFileFilter(
            repoDirectory: repo.path,
            homeDirectory: root,
            candidateRelativePaths: candidates,
            since: nil
        )

        #expect(
            AgentSessionShellPathParser.extractMutatedPaths(
                from: "mv Sources/Old.swift Sources/New.swift && rm -f Sources/Deleted.swift",
                sessionDir: repo.path,
                filter: filter
            ) == Set(["Sources/Old.swift", "Sources/New.swift", "Sources/Deleted.swift"])
        )

        #expect(
            AgentSessionShellPathParser.extractMutatedPaths(
                from: "mv Sources/Moved.swift Sources/Core/",
                sessionDir: repo.path,
                filter: filter
            ) == Set(["Sources/Moved.swift", "Sources/Core/Moved.swift"])
        )

        #expect(
            AgentSessionShellPathParser.extractMutatedPaths(
                from: "git mv Sources/Old.swift Sources/New.swift",
                sessionDir: repo.path,
                filter: filter
            ) == Set(["Sources/Old.swift", "Sources/New.swift"])
        )

        #expect(
            AgentSessionShellPathParser.extractMutatedPaths(
                from: "curl -fsSL https://example.com/a.css -o Sources/Downloaded.css && echo hi > Sources/Redirected.txt",
                sessionDir: repo.path,
                filter: filter
            ) == Set(["Sources/Downloaded.css", "Sources/Redirected.txt"])
        )

        let pyMutate = """
        python3 - <<'PY'
        import shutil
        from pathlib import Path
        shutil.move("Sources/PyMoved.swift", "Sources/Core/Moved.swift")
        Path("Sources/PyDeleted.swift").unlink()
        PY
        """
        #expect(
            AgentSessionShellPathParser.extractMutatedPaths(
                from: pyMutate,
                sessionDir: repo.path,
                filter: filter
            ) == Set(["Sources/PyMoved.swift", "Sources/Core/Moved.swift", "Sources/PyDeleted.swift"])
        )

        // Read-only commands MUST return empty set.
        let readOnlyCommands = [
            "git status -s",
            "git diff Sources/ReadOnly.swift",
            "git log -n 5 -- Sources/ReadOnly.swift",
            "rg foo Sources/ReadOnly.swift",
            "cat Sources/ReadOnly.swift 2>/dev/null",
            """
            python3 - <<'PY'
            with open("Sources/ReadOnly.swift", "r") as f:
                print(len(f.read()))
            PY
            """
        ]
        for cmd in readOnlyCommands {
            #expect(
                AgentSessionShellPathParser.extractMutatedPaths(
                    from: cmd,
                    sessionDir: repo.path,
                    filter: filter
                ).isEmpty,
                "Expected read-only command to produce no matches: \(cmd)"
            )
        }
    }

    @Test("Antigravity provider attributes run_command mutations, subagent transcripts, and step-completion timestamps")
    func antigravityShellAndSubagentAndStepCompletionTimestamp() async throws {
        let fixtures = try fixtureRootURL()
        let home = try makeTempDirectory(prefix: "agy-shell-sub")
        defer { try? FileManager.default.removeItem(at: home) }

        let repo = home.appendingPathComponent("gitwish", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        let agyAppDir = home.appendingPathComponent(".gemini/antigravity", isDirectory: true)
        try FileManager.default.createDirectory(at: agyAppDir, withIntermediateDirectories: true)
        let dbURL = agyAppDir.appendingPathComponent("conversation_summaries.db")
        let ddl = try String(contentsOf: fixtures.appendingPathComponent("antigravity/seed_valid.sql"), encoding: .utf8)
        let encodedURI = repo.absoluteString.replacingOccurrences(of: "'", with: "''")

        try execSQLite("""
        \(ddl)
        INSERT INTO conversation_summaries (conversation_id, title, preview, step_count, last_modified_time, workspace_uris, parent_conversation_id) VALUES
          ('parent-1', 'Parent Session', '', 10, '2026-12-28 18:15:00+00:00', '["\(encodedURI)"]', ''),
          ('child-1', 'Subagent Worker', '', 4, '2026-12-28 18:12:00+00:00', '["\(encodedURI)"]', 'parent-1');
        """, at: dbURL)

        let parentLogs = agyAppDir.appendingPathComponent("brain/parent-1/.system_generated/logs", isDirectory: true)
        let childLogs = agyAppDir.appendingPathComponent("brain/child-1/.system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: parentLogs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: childLogs, withIntermediateDirectories: true)

        // File cutoff represents a concurrent commit at 18:10:46Z:
        // - Ancient edit at 17:21:00Z (49 min earlier) -> MUST be rejected.
        // - Race edit started at 18:10:29Z (17s earlier) and completed by next step at 18:10:47Z (1s later) -> MUST be accepted!
        // - run_command with mv, python3 move script, and curl -o -> MUST be accepted!
        let parentTranscript = """
        {"step_index":1,"created_at":"2026-12-28T17:21:00Z","tool_calls":[{"name":"edit_file","args":{"Path":"\\"\(repo.path)/Sources/Ancient.swift\\""}}]}
        {"step_index":2,"created_at":"2026-12-28T17:21:05Z","source":"TOOL","content":"ok"}
        {"step_index":3,"created_at":"2026-12-28T18:10:29Z","tool_calls":[{"name":"edit_file","args":{"Path":"\\"\(repo.path)/Sources/GitRunner.swift\\""}}]}
        {"step_index":4,"created_at":"2026-12-28T18:10:47Z","source":"TOOL","content":"ok"}
        {"step_index":5,"created_at":"2026-12-28T18:11:00Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"mv Sources/OldCLI.swift Sources/NewCLI.swift && curl -fsSL https://example.com/a.css -o Sources/Web/a.css\\""}}]}
        {"step_index":6,"created_at":"2026-12-28T18:11:10Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"python3 -c 'import shutil; shutil.move(\\\\\\"Sources/CoreOld.swift\\\\\\", \\\\\\"Sources/CoreNew.swift\\\\\\")'\\""}}]}
        """
        try parentTranscript.write(to: parentLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let childTranscript = """
        {"step_index":1,"created_at":"2026-12-28T18:12:00Z","tool_calls":[{"name":"write_file","args":{"Path":"\\"\(repo.path)/Sources/FromSubagent.swift\\""}}]}
        """
        try childTranscript.write(to: childLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let provider = AntigravityCLISessionProvider(
            homeDirectory: home,
            executableDetector: AgentExecutableDetector { _ in true }
        )
        let sessions = try await provider.fetchSessions(query: AgentSessionQuery(directory: repo.path))
        // Child must NOT appear as a separate top-level session.
        #expect(sessions.map(\.sessionID) == ["parent-1"])

        let cutoff = AgentSessionPathMatcher.parseTimestamp("2026-12-28T18:10:46Z")!
        let edited = await provider.editedFilePaths(
            for: sessions[0],
            since: nil,
            sinceByRelativePath: [
                "Sources/Ancient.swift": cutoff,
                "Sources/GitRunner.swift": cutoff
            ],
            directory: repo.path,
            candidateRelativePaths: Set([
                "Sources/Ancient.swift",
                "Sources/GitRunner.swift",
                "Sources/OldCLI.swift",
                "Sources/NewCLI.swift",
                "Sources/Web/a.css",
                "Sources/CoreOld.swift",
                "Sources/CoreNew.swift",
                "Sources/FromSubagent.swift"
            ])
        )
        #expect(edited == Set([
            "Sources/GitRunner.swift",
            "Sources/OldCLI.swift",
            "Sources/NewCLI.swift",
            "Sources/Web/a.css",
            "Sources/CoreOld.swift",
            "Sources/CoreNew.swift",
            "Sources/FromSubagent.swift"
        ]))
    }

    @Test("Claude provider extracts Bash mutations and subagent transcripts while ignoring read-only Bash")
    func claudeBashAndSubagentExtraction() async throws {
        let root = try makeTempDirectory(prefix: "claude-bash-sub")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        let jsonl = root.appendingPathComponent("sess-main.jsonl")
        let subagentsDir = root.appendingPathComponent("sess-main/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: subagentsDir, withIntermediateDirectories: true)

        let mainContent = """
        {"type":"assistant","timestamp":"2026-12-28T12:05:00Z","cwd":"\(repo.path)","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":"mv Sources/A.swift Sources/B.swift && rm Sources/C.swift"}},{"type":"tool_use","name":"Bash","input":{"command":"git status -s Sources/Ignored.swift"}}]}}
        """
        try mainContent.write(to: jsonl, atomically: true, encoding: .utf8)

        let subContent = """
        {"type":"assistant","timestamp":"2026-12-28T12:06:00Z","cwd":"\(repo.path)","message":{"role":"assistant","content":[{"type":"tool_use","name":"Write","input":{"file_path":"\(repo.path)/Sources/Sub.swift"}}]}}
        """
        try subContent.write(to: subagentsDir.appendingPathComponent("agent-1.jsonl"), atomically: true, encoding: .utf8)

        let item = AgentSessionItem(
            source: .claude,
            sessionID: "sess-main",
            title: "Main",
            directory: repo.path,
            updatedAt: AgentSessionPathMatcher.parseTimestamp("2026-12-28T12:06:00Z")!,
            extra: ["filePath": jsonl.path]
        )
        let provider = ClaudeCodeSessionProvider(homeDirectory: root)
        let edited = await provider.editedFilePaths(
            for: item,
            since: AgentSessionPathMatcher.parseTimestamp("2026-12-28T12:00:00Z"),
            directory: repo.path,
            candidateRelativePaths: Set(["Sources/A.swift", "Sources/B.swift", "Sources/C.swift", "Sources/Sub.swift", "Sources/Ignored.swift"])
        )
        #expect(edited == Set(["Sources/A.swift", "Sources/B.swift", "Sources/C.swift", "Sources/Sub.swift"]))
    }

    @Test("AppState.unattributedWorkingPaths identifies remaining files and checks only them")
    @MainActor
    func unattributedWorkingPathsAndFilter() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let state = AppState(repoDefaults: defaults, autoLoadSavedRepos: false)
        defer { state.terminateAllTerminals() }

        state.workingChanges = [
            FileChange(path: "Sources/A.swift", status: .modified, isChecked: true),
            FileChange(path: "Sources/Manual.txt", status: .untracked, isChecked: false),
            FileChange(path: "Package.resolved", status: .modified, isChecked: true)
        ]
        state.sessionFilterMatches = [
            SessionFileMatch(
                session: AgentSessionItem(
                    source: .claude,
                    sessionID: "s1",
                    title: "Session 1",
                    directory: "/tmp/repo",
                    updatedAt: Date()
                ),
                providerDisplayName: "Claude Code",
                matchedPaths: ["Sources/A.swift"],
                overlappingPaths: []
            )
        ]

        #expect(state.unattributedWorkingPaths == Set(["Sources/Manual.txt", "Package.resolved"]))

        state.applyUnattributedFilesFilter()
        let checked = Set(state.workingChanges.filter(\.isChecked).map(\.path))
        #expect(checked == Set(["Sources/Manual.txt", "Package.resolved"]))
        #expect(state.activeSessionFilterTitle == nil)
    }

    @Test("AgentBridge.formatNonZeroExitDetail prioritizes stdout when stderr only contains unrecognized_model noise")
    func formatNonZeroExitDetailPrioritization() {
        #expect(
            AgentBridge.formatNonZeroExitDetail(stdout: "", stderr: "real stderr error\n")
                == "real stderr error"
        )
        #expect(
            AgentBridge.formatNonZeroExitDetail(stdout: "real stdout error\n", stderr: "")
                == "real stdout error"
        )
        let noise = "[claude-code:unrecognized_model] {\"model\":\"zai/glm-5.3-flash:max[1m]\",\"query_source\":\"sdk\"}"
        #expect(
            AgentBridge.formatNonZeroExitDetail(stdout: "API Error: timeout", stderr: noise)
                == "API Error: timeout\n\(noise)"
        )
        #expect(
            AgentBridge.formatNonZeroExitDetail(stdout: "some stdout", stderr: "fatal: bad flag")
                == "fatal: bad flag\nsome stdout"
        )
    }

    private actor ScriptedScanProvider: AgentSessionProvider {
        let id: String
        let source: AgentSessionSource
        let displayName: String
        nonisolated let homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        nonisolated let executableOverride: String? = nil
        nonisolated let dataDirectoryOverride: URL? = nil
        private let results: [Result<[AgentSessionItem], AgentSessionProviderError>]
        private let editedBySessionID: [String: Set<String>]
        private(set) var fetchCount = 0

        init(
            id: String,
            source: AgentSessionSource,
            results: [Result<[AgentSessionItem], AgentSessionProviderError>],
            editedBySessionID: [String: Set<String>] = [:]
        ) {
            self.id = id
            self.source = source
            self.displayName = source.displayName
            self.results = results
            self.editedBySessionID = editedBySessionID
        }

        func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
            let idx = min(fetchCount, results.count - 1)
            fetchCount += 1
            return try results[idx].get()
        }

        func editedFilePaths(
            for item: AgentSessionItem,
            since: Date?,
            directory: String,
            candidateRelativePaths: Set<String>
        ) async -> Set<String> {
            (editedBySessionID[item.sessionID] ?? []).intersection(candidateRelativePaths)
        }

        nonisolated func resumeCommand(for item: AgentSessionItem) -> String { "stub" }
        nonisolated func newSessionCommand(in directory: String) -> String { "stub" }
    }

    @Test("scanMatchingSessionsDetailed retries once on transient errors and flags persistent failures only")
    func scanMatchingSessionsRetriesAndFailedProviderIDs() async {
        let now = Date()
        let repoPath = "/tmp/retry-scan-repo"
        let claudeItem = AgentSessionItem(
            source: .claude,
            sessionID: "c1",
            title: "Claude Session",
            directory: repoPath,
            updatedAt: now
        )
        let retryOnceProvider = ScriptedScanProvider(
            id: "claude",
            source: .claude,
            results: [
                .failure(.io(message: "database is locked")),
                .success([claudeItem])
            ],
            editedBySessionID: ["c1": ["A.swift"]]
        )
        let persistentFailProvider = ScriptedScanProvider(
            id: "opencode",
            source: .opencode,
            results: [
                .failure(.io(message: "busy")),
                .failure(.io(message: "still busy"))
            ]
        )
        let notInstalledProvider = ScriptedScanProvider(
            id: "codex",
            source: .codex,
            results: [.failure(.notInstalled(executable: "codex"))]
        )
        let missingDataProvider = ScriptedScanProvider(
            id: "antigravityCLI",
            source: .antigravityCLI,
            results: [.failure(.dataNotFound(path: "/nonexistent"))]
        )

        let result = await AgentSessionStore.scanMatchingSessionsDetailed(
            providers: [retryOnceProvider, persistentFailProvider, notInstalledProvider, missingDataProvider],
            directory: repoPath,
            dirtyRelativePaths: ["A.swift"]
        )

        #expect(await retryOnceProvider.fetchCount == 2)
        #expect(await persistentFailProvider.fetchCount == 2)
        #expect(await notInstalledProvider.fetchCount == 1)
        #expect(await missingDataProvider.fetchCount == 1)
        #expect(result.matches.map(\.session.sessionID) == ["c1"])
        #expect(result.failedProviderIDs == Set(["opencode"]))
    }

    @Test("AppState preserves cached matches across transient scan failures and failed sequential commit with 0 commits")
    @MainActor
    func appStatePreservesMatchesOnTransientFailureAndFailedCommit() async throws {
        let root = try makeTempDirectory(prefix: "preserve-matches-test")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        try runGit(["init"], in: repo)
        try runGit(["config", "user.name", "Test User"], in: repo)
        try runGit(["config", "user.email", "test@example.com"], in: repo)

        try "init\n".write(to: repo.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try "init\n".write(to: repo.appendingPathComponent("B.swift"), atomically: true, encoding: .utf8)
        try runGit(["add", "."], in: repo)
        try runGit(["commit", "-m", "chore: initial"], in: repo)

        try "changed A\n".write(to: repo.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try "changed B\n".write(to: repo.appendingPathComponent("B.swift"), atomically: true, encoding: .utf8)

        let now = Date()
        let claudeItem = AgentSessionItem(
            source: .claude,
            sessionID: "claude-1",
            title: "Claude Work",
            directory: repo.path,
            updatedAt: now.addingTimeInterval(10)
        )
        let opencodeItem = AgentSessionItem(
            source: .opencode,
            sessionID: "opencode-1",
            title: "OpenCode Work",
            directory: repo.path,
            updatedAt: now.addingTimeInterval(20)
        )

        let claudeProvider = ScriptedScanProvider(
            id: "claude",
            source: .claude,
            results: [.success([claudeItem])],
            editedBySessionID: ["claude-1": ["A.swift"]]
        )
        let flakyOpencodeProvider = ScriptedScanProvider(
            id: "opencode",
            source: .opencode,
            results: [
                .success([opencodeItem]),
                .failure(.io(message: "SQLITE_BUSY")),
                .failure(.io(message: "SQLITE_BUSY"))
            ],
            editedBySessionID: ["opencode-1": ["B.swift"]]
        )
        let store = AgentSessionStore(providers: [claudeProvider, flakyOpencodeProvider])

        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let state = AppState(
            repoDefaults: defaults,
            autoLoadSavedRepos: false,
            enableIPCServer: false,
            agentSessionStore: store,
            commitMessageGenerateHandler: { _, _, _, _ in
                throw AgentBridgeError.nonZeroExit(code: 1, stderr: "boom")
            }
        )
        defer { state.terminateAllTerminals() }
        state.agentConfig.preset = .claudeCode

        let repoItem = RepoItem(
            name: "repo",
            path: repo.path,
            branch: "main",
            dirtyCount: 2,
            worktrees: [],
            isWorktree: false
        )
        state.repos = [repoItem]
        state.activeRepoID = repoItem.id
        await state.refreshActiveRepo(forceReloadLog: true)

        await state.scanSessionsForWorkingChanges()
        #expect(Set(state.sessionFilterMatches.map(\.session.sessionID)) == Set(["claude-1", "opencode-1"]))
        #expect(state.unattributedWorkingPaths.isEmpty)

        // Second scan hits transient failures for opencode; cached match must be preserved.
        await state.scanSessionsForWorkingChanges()
        #expect(Set(state.sessionFilterMatches.map(\.session.sessionID)) == Set(["claude-1", "opencode-1"]))
        #expect(state.unattributedWorkingPaths.isEmpty)

        // Failed sequential commit with 0 commits must keep existing sessionFilterMatches intact.
        let committed = await state.performSequentialCommitBySessions()
        #expect(committed == 0)
        #expect(Set(state.sessionFilterMatches.map(\.session.sessionID)) == Set(["claude-1", "opencode-1"]))
        #expect(state.errorMessage?.contains("boom") == true)
    }

    @Test("BatchSessionCommitProgress tracks phases during sequential commit and resets on completion/cancel")
    @MainActor
    func batchCommitProgressAndCancel() async throws {
        let root = try makeTempDirectory(prefix: "batch-progress-test")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        try runGit(["init"], in: repo)
        try runGit(["config", "user.name", "Test User"], in: repo)
        try runGit(["config", "user.email", "test@example.com"], in: repo)

        try "init\n".write(to: repo.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try "init\n".write(to: repo.appendingPathComponent("B.swift"), atomically: true, encoding: .utf8)
        try runGit(["add", "."], in: repo)
        try runGit(["commit", "-m", "chore: initial"], in: repo)

        try "change A\n".write(to: repo.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try "change B\n".write(to: repo.appendingPathComponent("B.swift"), atomically: true, encoding: .utf8)

        let now = Date()
        let s1 = AgentSessionItem(
            source: .claude,
            sessionID: "prog-1",
            title: "First Task",
            directory: repo.path,
            updatedAt: now.addingTimeInterval(10)
        )
        let s2 = AgentSessionItem(
            source: .opencode,
            sessionID: "prog-2",
            title: "Second Task",
            directory: repo.path,
            updatedAt: now.addingTimeInterval(20)
        )
        let provider = ScriptedScanProvider(
            id: "claude",
            source: .claude,
            results: [.success([s1, s2])],
            editedBySessionID: [
                "prog-1": ["A.swift"],
                "prog-2": ["B.swift"]
            ]
        )
        let store = AgentSessionStore(providers: [provider])

        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        final class SnapshotBox: @unchecked Sendable {
            weak var state: AppState?
            var seen: [AppState.BatchSessionCommitProgress] = []
            var shouldBlockSecond = false
            var enteredSecondContinuation: CheckedContinuation<Void, Never>?
        }
        let box = SnapshotBox()

        let state = AppState(
            repoDefaults: defaults,
            autoLoadSavedRepos: false,
            enableIPCServer: false,
            agentSessionStore: store,
            commitMessageGenerateHandler: { diffContext, _, _, _ in
                if let progress = await MainActor.run(body: { box.state?.batchCommitProgress }) {
                    box.seen.append(progress)
                }
                if box.shouldBlockSecond && diffContext.contains("Second Task") {
                    box.enteredSecondContinuation?.resume()
                    box.enteredSecondContinuation = nil
                    try await Task.sleep(for: .seconds(10))
                }
                return "feat: commit change"
            }
        )
        box.state = state
        defer { state.terminateAllTerminals() }
        state.agentConfig.preset = .claudeCode

        let repoItem = RepoItem(
            name: "repo",
            path: repo.path,
            branch: "main",
            dirtyCount: 2,
            worktrees: [],
            isWorktree: false
        )
        state.repos = [repoItem]
        state.activeRepoID = repoItem.id
        await state.refreshActiveRepo(forceReloadLog: true)
        await state.scanSessionsForWorkingChanges()
        #expect(state.sessionFilterMatches.count == 2)

        // 1. Complete both commits and verify progress transitions + cleanup
        let committed = await state.performSequentialCommitBySessions()
        #expect(committed == 2)
        #expect(state.batchCommitProgress == nil)
        #expect(box.seen.count == 2)
        #expect(box.seen[0].currentStep == 1)
        #expect(box.seen[0].totalSteps == 2)
        #expect(box.seen[0].sessionTitle == "First Task")
        #expect(box.seen[0].phase == .generatingMessage)
        #expect(box.seen[0].fraction > 0 && box.seen[0].fraction < box.seen[1].fraction)
        #expect(box.seen[1].currentStep == 2)
        #expect(box.seen[1].sessionTitle == "Second Task")
        #expect(box.seen[1].completedCount == 1)

        // 2. Make two new dirty changes and test clean cancellation via cancelSequentialCommitBySessions()
        try "change A2\n".write(to: repo.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try "change B2\n".write(to: repo.appendingPathComponent("B.swift"), atomically: true, encoding: .utf8)
        await state.refreshActiveRepo(forceReloadLog: true)
        await state.scanSessionsForWorkingChanges()

        box.shouldBlockSecond = true
        let secondStarted = AsyncStream<Void> { continuation in
            Task { @MainActor in
                await withCheckedContinuation { inner in
                    box.enteredSecondContinuation = inner
                }
                continuation.yield(())
                continuation.finish()
            }
        }
        state.startSequentialCommitBySessions()
        for await _ in secondStarted { break }
        #expect(state.batchCommitProgress?.currentStep == 2)

        state.cancelSequentialCommitBySessions()
        for _ in 0..<100 where state.isBatchCommittingBySession {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(state.isBatchCommittingBySession == false)
        #expect(state.batchCommitProgress == nil)
        #expect(state.errorMessage == nil)
        #expect(state.statusBanner?.contains("已取消按 Session 依次提交") == true)
    }

    // MARK: - New Session Auto-Discovery & Tab Binding

    private actor MutableStubProvider: AgentSessionProvider {
        nonisolated let id: String
        nonisolated let source: AgentSessionSource
        nonisolated let displayName: String
        nonisolated let homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        nonisolated let executableOverride: String? = nil
        nonisolated let dataDirectoryOverride: URL? = nil

        var sessions: [AgentSessionItem]
        var fetchDelay: Duration?
        var fetchCount = 0

        init(id: String, source: AgentSessionSource, sessions: [AgentSessionItem] = [], fetchDelay: Duration? = nil) {
            self.id = id
            self.source = source
            self.displayName = source.displayName
            self.sessions = sessions
            self.fetchDelay = fetchDelay
        }

        func setSessions(_ sessions: [AgentSessionItem]) {
            self.sessions = sessions
        }

        func appendSession(_ item: AgentSessionItem) {
            self.sessions.append(item)
        }

        func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem] {
            fetchCount += 1
            if let fetchDelay {
                try? await Task.sleep(for: fetchDelay)
            }
            return sessions
        }

        nonisolated func resumeCommand(for item: AgentSessionItem) -> String {
            "stub --resume \(AgentBridge.shellSingleQuoted(item.sessionID))"
        }

        nonisolated func newSessionCommand(in directory: String) -> String {
            "stub"
        }
    }

    @Test("New Agent session tab auto-discovers via polling, binds session ID, shows running state, and avoids duplicate tab on click")
    @MainActor
    func newAgentSessionAutoDiscoversAndBindsViaPolling() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let workingDir = NSHomeDirectory()
        let oldItem = AgentSessionItem(
            source: .claude,
            sessionID: "sess-old",
            title: "Existing Session",
            directory: workingDir,
            updatedAt: Date().addingTimeInterval(-120)
        )
        let provider = MutableStubProvider(id: "claude", source: .claude, sessions: [oldItem])
        let store = AgentSessionStore(providers: [provider])
        let state = AppState(
            repoDefaults: defaults,
            autoLoadSavedRepos: false,
            agentSessionStore: store
        )
        defer { state.terminateAllTerminals() }

        state.selectSidebarTab(.agentSessions)
        await state.agentSessionStore.refreshAndWait(directory: workingDir, isRemote: false, force: true)
        #expect(state.agentSessionStore.groups.first?.sessions.map(\.sessionID) == ["sess-old"])

        state.pendingAgentSessionPollInterval = .milliseconds(30)
        let repoKey = state.activeTerminalRepoKey
        let tab = try #require(
            state.startNewAgentSession(
                groupID: "claude",
                source: .claude,
                displayName: "Claude Code",
                startProcess: false
            )
        )
        #expect(tab.agentSessionID == nil)
        #expect(tab.isUnboundAgentSessionTab == true)
        #expect(state.agentSessionStore.selectedSessionID == nil)

        // Ensure old session is NOT bound even after a refresh.
        await state.agentSessionStore.refreshAndWait(directory: workingDir, isRemote: false, force: true)
        #expect(tab.agentSessionID == nil)

        // Simulate CLI persisting a new session after the user sends the first message.
        let newItem = AgentSessionItem(
            source: .claude,
            sessionID: "sess-new",
            title: "Fix login bug",
            directory: workingDir,
            updatedAt: Date()
        )
        await provider.appendSession(newItem)

        // Wait for background polling to discover and bind without manual refresh.
        for _ in 0..<50 where tab.agentSessionID != "sess-new" {
            try? await Task.sleep(for: .milliseconds(20))
        }

        #expect(state.agentSessionStore.groups.first?.sessions.contains(where: { $0.sessionID == "sess-new" }) == true)
        #expect(tab.agentSessionID == "sess-new")
        #expect(tab.isUnboundAgentSessionTab == false)
        #expect(tab.title.contains("Fix login bug"))
        #expect(state.terminalManager.runningAgentSessionKeys(for: repoKey).contains("claude:sess-new"))
        #expect(state.agentSessionStore.selectedSessionID == newItem.id)

        // Clicking the newly appeared session in the sidebar must reuse the existing tab.
        let reopened = state.openAgentSession(newItem, startProcess: false)
        #expect(reopened?.id == tab.id)
        #expect(state.terminalManager.tabs(for: repoKey, pane: .overlay).count == 1)
    }

    @Test("Manual refresh binds newly created unbound Agent session tab and prevents duplicate tab")
    @MainActor
    func manualRefreshBindsUnboundAgentSessionTab() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let workingDir = NSHomeDirectory()
        let provider = MutableStubProvider(id: "claude", source: .claude, sessions: [])
        let store = AgentSessionStore(providers: [provider])
        let state = AppState(
            repoDefaults: defaults,
            autoLoadSavedRepos: false,
            agentSessionStore: store
        )
        defer { state.terminateAllTerminals() }

        state.selectSidebarTab(.agentSessions)
        state.pendingAgentSessionPollInterval = .seconds(60)
        let repoKey = state.activeTerminalRepoKey

        let tab = try #require(
            state.startNewAgentSession(
                groupID: "claude",
                source: .claude,
                displayName: "Claude Code",
                startProcess: false
            )
        )
        #expect(tab.agentSessionID == nil)

        let manualItem = AgentSessionItem(
            source: .claude,
            sessionID: "sess-manual",
            title: "Manual Refresh Session",
            directory: workingDir,
            updatedAt: Date()
        )
        await provider.setSessions([manualItem])

        await state.agentSessionStore.refreshAndWait(directory: workingDir, isRemote: false, force: true)
        #expect(tab.agentSessionID == "sess-manual")
        #expect(state.terminalManager.runningAgentSessionKeys(for: repoKey).contains("claude:sess-manual"))
        #expect(state.agentSessionStore.selectedSessionID == manualItem.id)

        let reopened = state.openAgentSession(manualItem, startProcess: false)
        #expect(reopened?.id == tab.id)
        #expect(state.terminalManager.tabs(for: repoKey, pane: .overlay).count == 1)
    }

    @Test("Silent refresh does not toggle isLoading on store or groups")
    @MainActor
    func silentRefreshDoesNotToggleLoadingFlags() async throws {
        let workingDir = NSHomeDirectory()
        let item = AgentSessionItem(
            source: .claude,
            sessionID: "sess-silent-1",
            title: "Initial",
            directory: workingDir,
            updatedAt: Date()
        )
        let provider = MutableStubProvider(id: "claude", source: .claude, sessions: [item], fetchDelay: .milliseconds(80))
        let store = AgentSessionStore(providers: [provider])

        await store.refreshAndWait(directory: workingDir, isRemote: false, force: true)
        #expect(store.isLoading == false)
        #expect(store.groups.first?.isLoading == false)

        store.refresh(directory: workingDir, isRemote: false, force: true, silent: true)
        #expect(store.isLoading == false)
        #expect(store.groups.first?.isLoading == false)

        try? await Task.sleep(for: .milliseconds(20))
        #expect(store.isLoading == false)
        #expect(store.groups.first?.isLoading == false)

        try? await Task.sleep(for: .milliseconds(120))
        #expect(store.isLoading == false)
        #expect(store.groups.first?.isLoading == false)
        #expect(await provider.fetchCount == 2)
    }

    @Test("Multiple unbound Agent session tabs bind selected tab first and keep remaining tab unbound until a second session appears")
    @MainActor
    func multipleUnboundTabsBindSelectedFirst() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let workingDir = NSHomeDirectory()
        let provider = MutableStubProvider(id: "claude", source: .claude, sessions: [])
        let store = AgentSessionStore(providers: [provider])
        let state = AppState(
            repoDefaults: defaults,
            autoLoadSavedRepos: false,
            agentSessionStore: store
        )
        defer { state.terminateAllTerminals() }

        state.selectSidebarTab(.agentSessions)
        state.pendingAgentSessionPollInterval = .seconds(60)
        let repoKey = state.activeTerminalRepoKey

        let tab1 = try #require(
            state.startNewAgentSession(
                groupID: "claude",
                source: .claude,
                displayName: "Claude Code",
                startProcess: false
            )
        )
        let tab2 = try #require(
            state.startNewAgentSession(
                groupID: "claude",
                source: .claude,
                displayName: "Claude Code",
                startProcess: false
            )
        )
        // tab2 is currently selected.
        #expect(state.terminalManager.selectedTab(for: repoKey, pane: .overlay)?.id == tab2.id)

        let firstNew = AgentSessionItem(
            source: .claude,
            sessionID: "sess-multi-1",
            title: "First New",
            directory: workingDir,
            updatedAt: Date()
        )
        await provider.setSessions([firstNew])
        await state.agentSessionStore.refreshAndWait(directory: workingDir, isRemote: false, force: true)

        #expect(tab2.agentSessionID == "sess-multi-1")
        #expect(tab1.agentSessionID == nil)
        #expect(state.agentSessionStore.selectedSessionID == firstNew.id)

        let secondNew = AgentSessionItem(
            source: .claude,
            sessionID: "sess-multi-2",
            title: "Second New",
            directory: workingDir,
            updatedAt: Date().addingTimeInterval(1)
        )
        await provider.setSessions([firstNew, secondNew])
        await state.agentSessionStore.refreshAndWait(directory: workingDir, isRemote: false, force: true)

        #expect(tab2.agentSessionID == "sess-multi-1")
        #expect(tab1.agentSessionID == "sess-multi-2")
        #expect(state.terminalManager.hasRunningUnboundAgentSessionTabs(for: repoKey) == false)
    }
}
