import Foundation

// MARK: - LegacyPreferencesMigration

/// 把“无 Bundle ID 的裸可执行文件”时期写入的偏好，一次性迁移到正式 .app 的偏好域。
///
/// `UserDefaults.standard` 的持久化域名取决于主 Bundle 的标识符：直接运行 SwiftPM 产物
/// （`swift run` / IDE 直接 Run）时没有 Bundle ID，域名退化为可执行文件名 `VibeGit`；
/// 打包成 `VibeGit.app` 后域名为 Bundle ID（如 `com.vibegit.VibeGit`）。
/// 不迁移的话，首次启动打包版会丢失已保存的仓库列表、AI 配置、布局等设置。
///
/// 规则：只补缺、不覆盖；无论旧域是否存在都只执行一次（以标记键为准），
/// 避免用户在打包版里“重置为默认”的设置在下次启动时又被旧域写回。
enum LegacyPreferencesMigration {
    /// 裸可执行文件时期的偏好域名（= 可执行文件名 / Package 名）。
    static let legacyDomain = "VibeGit"

    /// 写入新偏好域的一次性标记键。
    static let migratedFlagKey = "vibegit.legacyPreferencesMigrated"

    /// App 入口调用：仅当运行在带 Bundle ID 的正式 Bundle 中时迁移一次。
    /// - Parameters:
    ///   - bundleIdentifier: 当前主 Bundle 标识符；为 nil 说明仍是裸可执行文件，偏好域没变，无需迁移。
    ///   - defaults: 承接迁移的偏好，默认 `.standard`。
    static func performIfNeeded(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        defaults: UserDefaults = .standard
    ) {
        guard let bundleIdentifier, bundleIdentifier != legacyDomain else { return }
        migrate(into: defaults, fromLegacyDomain: legacyDomain)
    }

    /// 把 `legacyDomain` 中、`defaults` 尚不存在的键补进去，随后写入一次性标记。
    /// 跳过已废弃的 `vibegit.ai.*` 和 `vibegit.showAIDrawer` 键，确保旧 API Key 不会被迁移。
    static func migrate(into defaults: UserDefaults, fromLegacyDomain legacyDomain: String) {
        guard !defaults.bool(forKey: migratedFlagKey) else { return }

        if let legacy = defaults.persistentDomain(forName: legacyDomain) {
            for (key, value) in legacy where key != migratedFlagKey {
                if isLegacyAIKey(key) { continue }
                if defaults.object(forKey: key) == nil {
                    defaults.set(value, forKey: key)
                }
            }
        }
        defaults.set(true, forKey: migratedFlagKey)
    }

    static func isLegacyAIKey(_ key: String) -> Bool {
        key.hasPrefix("vibegit.ai.") || key == "vibegit.showAIDrawer"
    }

    /// 主动清除旧版本遗留的 AI 配置（含 API Key、Token）与本地 AI 会话目录。
    static func purgeLegacyAIKeys(
        from defaults: UserDefaults = .standard,
        appSupportDirectory: URL? = nil
    ) {
        for key in defaults.dictionaryRepresentation().keys where isLegacyAIKey(key) {
            defaults.removeObject(forKey: key)
        }

        let resolvedAppSupport = appSupportDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        if let resolvedAppSupport {
            let sessionsDir = resolvedAppSupport
                .appendingPathComponent("VibeGit", isDirectory: true)
                .appendingPathComponent("ai_sessions", isDirectory: true)
            if FileManager.default.fileExists(atPath: sessionsDir.path) {
                try? FileManager.default.removeItem(at: sessionsDir)
            }
        }
    }
}
