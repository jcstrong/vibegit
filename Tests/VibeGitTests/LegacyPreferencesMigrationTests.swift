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
        legacy.set("legacy-model", forKey: "vibegit.ai.model")
        current.set("current-model", forKey: "vibegit.ai.model")

        LegacyPreferencesMigration.migrate(into: current, fromLegacyDomain: legacySuite)

        #expect(current.stringArray(forKey: "vibegit.savedRepoPaths") == ["/tmp/a", "/tmp/b"])
        #expect(current.bool(forKey: "vibegit.showLogPanel"))
        #expect(current.string(forKey: "vibegit.ai.model") == "current-model")
        #expect(current.bool(forKey: LegacyPreferencesMigration.migratedFlagKey))

        // 之后再改旧域，不应被二次迁移（否则打包版里“重置为默认”会被旧域写回）
        legacy.set(["/tmp/c"], forKey: "vibegit.savedRepoPaths")
        current.removeObject(forKey: "vibegit.showLogPanel")
        LegacyPreferencesMigration.migrate(into: current, fromLegacyDomain: legacySuite)

        #expect(current.stringArray(forKey: "vibegit.savedRepoPaths") == ["/tmp/a", "/tmp/b"])
        #expect(!current.bool(forKey: "vibegit.showLogPanel"))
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
