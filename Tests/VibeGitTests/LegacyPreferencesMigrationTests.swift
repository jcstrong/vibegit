import Foundation
import Testing
@testable import VibeGit

@Suite("LegacyPreferencesMigration Tests", .serialized)
struct LegacyPreferencesMigrationTests {
    private let legacySuite = "vibegit.test.legacyPrefs.legacy"
    private let currentSuite = "vibegit.test.legacyPrefs.current"

    private func makeDefaults() throws -> (legacy: UserDefaults, current: UserDefaults) {
        let legacy = try #require(UserDefaults(suiteName: legacySuite))
        let current = try #require(UserDefaults(suiteName: currentSuite))
        legacy.removePersistentDomain(forName: legacySuite)
        current.removePersistentDomain(forName: currentSuite)
        return (legacy, current)
    }

    private func cleanUp() {
        UserDefaults.standard.removePersistentDomain(forName: legacySuite)
        UserDefaults.standard.removePersistentDomain(forName: currentSuite)
    }

    @Test("迁移只补缺不覆盖，且只执行一次")
    func migratesMissingKeysWithoutOverriding() throws {
        let (legacy, current) = try makeDefaults()
        defer { cleanUp() }

        legacy.set(["/tmp/a", "/tmp/b"], forKey: "vibegit.savedRepoPaths")
        legacy.set(true, forKey: "vibegit.showLogPanel")
        legacy.set("sk-legacy-should-skip", forKey: "vibegit.ai.apiKey")
        legacy.set("legacy-model", forKey: "vibegit.ai.model")
        legacy.set(true, forKey: "vibegit.showAIDrawer")

        LegacyPreferencesMigration.migrate(into: current, fromLegacyDomain: legacySuite)

        #expect(current.stringArray(forKey: "vibegit.savedRepoPaths") == ["/tmp/a", "/tmp/b"])
        #expect(current.bool(forKey: "vibegit.showLogPanel"))
        #expect(current.object(forKey: "vibegit.ai.apiKey") == nil)
        #expect(current.object(forKey: "vibegit.ai.model") == nil)
        #expect(current.object(forKey: "vibegit.showAIDrawer") == nil)
        #expect(current.bool(forKey: LegacyPreferencesMigration.migratedFlagKey))

        // 之后再改旧域，不应被二次迁移（否则打包版里“重置为默认”会被旧域写回）
        legacy.set(["/tmp/c"], forKey: "vibegit.savedRepoPaths")
        current.removeObject(forKey: "vibegit.showLogPanel")
        LegacyPreferencesMigration.migrate(into: current, fromLegacyDomain: legacySuite)

        #expect(current.stringArray(forKey: "vibegit.savedRepoPaths") == ["/tmp/a", "/tmp/b"])
        #expect(!current.bool(forKey: "vibegit.showLogPanel"))
    }

    @Test("purgeLegacyAIKeys 清除所有旧 AI 键与会话目录，保留非 AI 偏好")
    func purgesLegacyAIKeysAndSessionDirectory() throws {
        let (_, current) = try makeDefaults()
        defer { cleanUp() }

        current.set(["/tmp/repo"], forKey: "vibegit.savedRepoPaths")
        current.set("sk-secret", forKey: "vibegit.ai.apiKey")
        current.set("[]", forKey: "vibegit.ai.profiles")
        current.set("ghp_secret", forKey: "vibegit.ai.githubToken")
        current.set(true, forKey: "vibegit.showAIDrawer")

        let tempAppSupport = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibegit-purge-test-\(UUID().uuidString)", isDirectory: true)
        let sessionsDir = tempAppSupport
            .appendingPathComponent("VibeGit", isDirectory: true)
            .appendingPathComponent("ai_sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        try "{}".write(to: sessionsDir.appendingPathComponent("index.json"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempAppSupport) }

        LegacyPreferencesMigration.purgeLegacyAIKeys(from: current, appSupportDirectory: tempAppSupport)

        #expect(current.stringArray(forKey: "vibegit.savedRepoPaths") == ["/tmp/repo"])
        #expect(current.object(forKey: "vibegit.ai.apiKey") == nil)
        #expect(current.object(forKey: "vibegit.ai.profiles") == nil)
        #expect(current.object(forKey: "vibegit.ai.githubToken") == nil)
        #expect(current.object(forKey: "vibegit.showAIDrawer") == nil)
        #expect(!FileManager.default.fileExists(atPath: sessionsDir.path))
    }

    @Test("旧偏好域不存在时仅写入一次性标记")
    func marksMigratedWhenLegacyDomainMissing() throws {
        let (_, current) = try makeDefaults()
        defer { cleanUp() }

        LegacyPreferencesMigration.migrate(into: current, fromLegacyDomain: legacySuite)

        #expect(current.bool(forKey: LegacyPreferencesMigration.migratedFlagKey))
        #expect(current.persistentDomain(forName: currentSuite)?.count == 1)
    }

    @Test("裸可执行文件（无 Bundle ID）不触发迁移")
    func skipsWithoutBundleIdentifier() throws {
        let (legacy, current) = try makeDefaults()
        defer { cleanUp() }

        legacy.set(true, forKey: "vibegit.showLogPanel")
        LegacyPreferencesMigration.performIfNeeded(bundleIdentifier: nil, defaults: current)

        #expect(current.object(forKey: "vibegit.showLogPanel") == nil)
        #expect(!current.bool(forKey: LegacyPreferencesMigration.migratedFlagKey))
    }
}
