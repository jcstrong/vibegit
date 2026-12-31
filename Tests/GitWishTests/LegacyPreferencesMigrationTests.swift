import Foundation
import Testing
@testable import GitWish

@Suite("LegacyPreferencesMigration Tests", .serialized)
struct LegacyPreferencesMigrationTests {
    private let legacyBareSuite = "gitwish.test.legacyPrefs.bareVibeGit"
    private let legacyPackagedSuite = "gitwish.test.legacyPrefs.packagedVibeGit"
    private let legacyBareGitWishSuite = "gitwish.test.legacyPrefs.bareGitWish"
    private let currentSuite = "gitwish.test.legacyPrefs.current"

    private func makeDefaults() throws -> (
        bareGitWish: UserDefaults,
        packagedVibeGit: UserDefaults,
        bareVibeGit: UserDefaults,
        current: UserDefaults
    ) {
        let suites = [legacyBareGitWishSuite, legacyPackagedSuite, legacyBareSuite, currentSuite]
        var list: [UserDefaults] = []
        for suite in suites {
            let defaults = try #require(UserDefaults(suiteName: suite))
            defaults.removePersistentDomain(forName: suite)
            list.append(defaults)
        }
        return (list[0], list[1], list[2], list[3])
    }

    private func cleanUp() {
        for suite in [legacyBareGitWishSuite, legacyPackagedSuite, legacyBareSuite, currentSuite] {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("按优先级将 vibegit.* 映射为 gitwish.*，只补缺不覆盖，仅执行一次且保留旧域")
    func migratesWithPriorityAndKeyRemappingWithoutDeletingLegacy() throws {
        let (bareGitWish, packagedVibeGit, bareVibeGit, current) = try makeDefaults()
        defer { cleanUp() }

        bareGitWish.set(["/tmp/gitwish-bare"], forKey: "gitwish.savedRepoPaths")
        packagedVibeGit.set(["/tmp/vibegit-packaged"], forKey: "vibegit.savedRepoPaths")
        packagedVibeGit.set(true, forKey: "vibegit.showLogPanel")
        packagedVibeGit.set("antigravity", forKey: "vibegit.agent.preset")
        packagedVibeGit.set([200.0], forKey: "vibegit.split.main.sidebar")
        packagedVibeGit.set(true, forKey: "vibegit.legacyPreferencesMigrated")
        packagedVibeGit.set("sk-legacy-should-skip", forKey: "vibegit.ai.apiKey")
        packagedVibeGit.set("legacy-model", forKey: "vibegit.ai.model")
        packagedVibeGit.set(true, forKey: "vibegit.showAIDrawer")
        packagedVibeGit.set("private", forKey: "com.apple.WebPrivacy.Test")
        bareVibeGit.set(false, forKey: "vibegit.showLogPanel")
        bareVibeGit.set(14.0, forKey: "vibegit.editorFontSize")

        // 模拟新域已有一个自定义键，不应被旧域覆盖
        current.set("codex", forKey: "gitwish.agent.preset")

        LegacyPreferencesMigration.migratePreferences(
            into: current,
            fromLegacyDomains: [legacyBareGitWishSuite, legacyPackagedSuite, legacyBareSuite]
        )

        #expect(current.stringArray(forKey: "gitwish.savedRepoPaths") == ["/tmp/gitwish-bare"])
        #expect(current.bool(forKey: "gitwish.showLogPanel"))
        #expect(current.double(forKey: "gitwish.editorFontSize") == 14.0)
        #expect(current.string(forKey: "gitwish.agent.preset") == "codex")
        #expect(current.array(forKey: "gitwish.split.main.sidebar") as? [Double] == [200.0])
        #expect(current.object(forKey: "gitwish.ai.apiKey") == nil)
        #expect(current.object(forKey: "gitwish.ai.model") == nil)
        #expect(current.object(forKey: "gitwish.showAIDrawer") == nil)
        #expect(current.object(forKey: "vibegit.legacyPreferencesMigrated") == nil)
        #expect(current.object(forKey: "gitwish.legacyPreferencesMigrated") == nil)
        #expect(current.object(forKey: "com.apple.WebPrivacy.Test") == nil)
        #expect(current.bool(forKey: LegacyPreferencesMigration.migratedFlagKey))

        // 旧域必须原样保留
        #expect(packagedVibeGit.stringArray(forKey: "vibegit.savedRepoPaths") == ["/tmp/vibegit-packaged"])

        // 之后再改旧域，不应被二次迁移
        packagedVibeGit.set(["/tmp/changed"], forKey: "vibegit.savedRepoPaths")
        current.removeObject(forKey: "gitwish.showLogPanel")
        LegacyPreferencesMigration.migratePreferences(
            into: current,
            fromLegacyDomains: [legacyBareGitWishSuite, legacyPackagedSuite, legacyBareSuite]
        )
        #expect(current.stringArray(forKey: "gitwish.savedRepoPaths") == ["/tmp/gitwish-bare"])
        #expect(!current.bool(forKey: "gitwish.showLogPanel"))
    }

    @Test("裸可执行文件（无 Bundle ID）仅跳过自身域，仍迁移旧 VibeGit Application Support 与标记")
    func bareExecutablePerformsAppSupportMigrationAndMarksCompleted() throws {
        let (_, _, _, current) = try makeDefaults()
        let tempBase = try makeTempDir(prefix: "gitwish-bare-appsupport")
        defer {
            cleanUp()
            try? FileManager.default.removeItem(at: tempBase)
        }

        let legacyDir = tempBase.appendingPathComponent("VibeGit", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try "{\"a\":1}".write(to: legacyDir.appendingPathComponent("run-configurations.json"), atomically: true, encoding: .utf8)

        LegacyPreferencesMigration.performIfNeeded(
            bundleIdentifier: nil,
            defaults: current,
            appSupportBaseURL: tempBase
        )

        #expect(current.bool(forKey: LegacyPreferencesMigration.migratedFlagKey))
        #expect(FileManager.default.fileExists(atPath: tempBase.appendingPathComponent("GitWish/run-configurations.json").path))
        #expect(FileManager.default.fileExists(atPath: legacyDir.appendingPathComponent("run-configurations.json").path))
    }

    @Test("Application Support 迁移复制旧配置/会话/历史，跳过 ipc.sock 与 ai_sessions，且保留旧目录")
    func migratesAppSupportDirectorySafely() throws {
        let fm = FileManager.default
        let tempBase = try makeTempDir(prefix: "gitwish-appsupport-mig")
        defer { try? fm.removeItem(at: tempBase) }

        let legacyDir = tempBase.appendingPathComponent("VibeGit", isDirectory: true)
        let indexDir = legacyDir.appendingPathComponent("agent-session-index", isDirectory: true)
        let oldAISessions = legacyDir.appendingPathComponent("ai_sessions", isDirectory: true)
        try fm.createDirectory(at: indexDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: oldAISessions, withIntermediateDirectories: true)

        try "{\"configs\":[]}".write(to: legacyDir.appendingPathComponent("run-configurations.json"), atomically: true, encoding: .utf8)
        try "[{\"id\":\"1\"}]".write(to: legacyDir.appendingPathComponent("cli-activity-history.json"), atomically: true, encoding: .utf8)
        try "{\"codex\":true}".write(to: indexDir.appendingPathComponent("codex.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: oldAISessions.appendingPathComponent("old.json"), atomically: true, encoding: .utf8)
        try "socket".write(to: legacyDir.appendingPathComponent("ipc.sock"), atomically: true, encoding: .utf8)

        let outcome = LegacyPreferencesMigration.migrateAppSupportIfNeeded(appSupportBaseURL: tempBase)
        if case let .migrated(copied) = outcome {
            #expect(Set(copied) == Set(["run-configurations.json", "cli-activity-history.json", "agent-session-index"]))
        } else {
            Issue.record("Expected .migrated outcome, got \(outcome)")
        }

        let newDir = tempBase.appendingPathComponent("GitWish", isDirectory: true)
        #expect(try String(contentsOf: newDir.appendingPathComponent("run-configurations.json"), encoding: .utf8) == "{\"configs\":[]}")
        #expect(try String(contentsOf: newDir.appendingPathComponent("cli-activity-history.json"), encoding: .utf8) == "[{\"id\":\"1\"}]")
        #expect(try String(contentsOf: newDir.appendingPathComponent("agent-session-index/codex.json"), encoding: .utf8) == "{\"codex\":true}")
        #expect(!fm.fileExists(atPath: newDir.appendingPathComponent("ipc.sock").path))
        #expect(!fm.fileExists(atPath: newDir.appendingPathComponent("ai_sessions").path))

        // 旧目录完全保留
        #expect(fm.fileExists(atPath: legacyDir.appendingPathComponent("run-configurations.json").path))
        #expect(fm.fileExists(atPath: oldAISessions.appendingPathComponent("old.json").path))

        // 若新目录已非空，跳过迁移且不覆盖
        try "{\"configs\":[\"new\"]}".write(to: newDir.appendingPathComponent("run-configurations.json"), atomically: true, encoding: .utf8)
        let secondOutcome = LegacyPreferencesMigration.migrateAppSupportIfNeeded(appSupportBaseURL: tempBase)
        #expect(secondOutcome == .skippedDestinationNotEmpty)
        #expect(try String(contentsOf: newDir.appendingPathComponent("run-configurations.json"), encoding: .utf8) == "{\"configs\":[\"new\"]}")
    }

    @Test("Application Support 迁移目标不可写时返回失败且绝不删除旧数据")
    func appSupportMigrationFailurePreservesLegacyData() throws {
        let fm = FileManager.default
        let tempBase = try makeTempDir(prefix: "gitwish-appsupport-fail")
        defer { try? fm.removeItem(at: tempBase) }

        let legacyDir = tempBase.appendingPathComponent("VibeGit", isDirectory: true)
        try fm.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let configURL = legacyDir.appendingPathComponent("run-configurations.json")
        try "{\"keep\":true}".write(to: configURL, atomically: true, encoding: .utf8)

        // 用普通文件占住 GitWish 路径，模拟无法创建目录的异常情况
        try "blocker".write(to: tempBase.appendingPathComponent("GitWish"), atomically: true, encoding: .utf8)

        let outcome = LegacyPreferencesMigration.migrateAppSupportIfNeeded(appSupportBaseURL: tempBase)
        if case .failed = outcome {
            // expected
        } else {
            Issue.record("Expected .failed outcome, got \(outcome)")
        }

        #expect(fm.fileExists(atPath: configURL.path))
        #expect(try String(contentsOf: configURL, encoding: .utf8) == "{\"keep\":true}")
    }

    @Test("purgeLegacyAIKeys 仅清除当前偏好与 GitWish/ai_sessions，不触碰旧 VibeGit 目录")
    func purgesLegacyAIKeysAndCurrentSessionDirectoryWithoutTouchingLegacyDir() throws {
        let (_, _, _, current) = try makeDefaults()
        let tempAppSupport = try makeTempDir(prefix: "gitwish-purge-test")
        defer {
            cleanUp()
            try? FileManager.default.removeItem(at: tempAppSupport)
        }

        current.set(["/tmp/repo"], forKey: "gitwish.savedRepoPaths")
        current.set("sk-secret", forKey: "vibegit.ai.apiKey")
        current.set("sk-secret-2", forKey: "gitwish.ai.apiKey")
        current.set("[]", forKey: "gitwish.ai.profiles")
        current.set(true, forKey: "vibegit.showAIDrawer")
        current.set(true, forKey: "gitwish.showAIDrawer")

        let currentSessionsDir = tempAppSupport
            .appendingPathComponent("GitWish", isDirectory: true)
            .appendingPathComponent("ai_sessions", isDirectory: true)
        let legacySessionsDir = tempAppSupport
            .appendingPathComponent("VibeGit", isDirectory: true)
            .appendingPathComponent("ai_sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: currentSessionsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacySessionsDir, withIntermediateDirectories: true)
        try "{}".write(to: currentSessionsDir.appendingPathComponent("index.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: legacySessionsDir.appendingPathComponent("index.json"), atomically: true, encoding: .utf8)

        LegacyPreferencesMigration.purgeLegacyAIKeys(from: current, appSupportDirectory: tempAppSupport)

        #expect(current.stringArray(forKey: "gitwish.savedRepoPaths") == ["/tmp/repo"])
        #expect(current.object(forKey: "vibegit.ai.apiKey") == nil)
        #expect(current.object(forKey: "gitwish.ai.apiKey") == nil)
        #expect(current.object(forKey: "gitwish.ai.profiles") == nil)
        #expect(current.object(forKey: "vibegit.showAIDrawer") == nil)
        #expect(current.object(forKey: "gitwish.showAIDrawer") == nil)
        #expect(!FileManager.default.fileExists(atPath: currentSessionsDir.path))
        #expect(FileManager.default.fileExists(atPath: legacySessionsDir.path))
    }

    @Test("旧偏好域不存在时仅写入一次性标记")
    func marksMigratedWhenLegacyDomainMissing() throws {
        let (_, _, _, current) = try makeDefaults()
        defer { cleanUp() }

        LegacyPreferencesMigration.migratePreferences(into: current, fromLegacyDomains: [legacyBareSuite])

        #expect(current.bool(forKey: LegacyPreferencesMigration.migratedFlagKey))
        #expect(current.persistentDomain(forName: currentSuite)?.count == 1)
    }
}
