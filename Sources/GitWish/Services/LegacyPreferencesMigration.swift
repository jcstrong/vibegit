import Foundation
import OSLog

// MARK: - LegacyPreferencesMigration

/// 启动时自动将旧版 VibeGit（以及无 Bundle ID 裸可执行文件时期）的 UserDefaults 偏好与
/// Application Support 数据一次性迁移至 GitWish。
///
/// 迁移规则：
/// - UserDefaults：按优先级 `GitWish` → `com.vibegit.VibeGit` → `VibeGit`（裸运行 `swift run GitWish`
///   时排除自身域名 `GitWish`）读取；将 `vibegit.*` 键映射为 `gitwish.*`，只补缺、不覆盖；
///   跳过已废弃的 `*.ai.*`、`*.showAIDrawer` 与旧迁移标记键；完成后写入新标记键确保只执行一次。
/// - Application Support：当 `~/Library/Application Support/GitWish` 不存在或为空（忽略 `.DS_Store`
///   与 `ipc.sock`）且旧 `VibeGit` 目录存在时，逐项复制配置文件、索引与历史记录；跳过 `ipc.sock`、
///   socket 类型文件、`ai_sessions` 与 `.DS_Store`。
/// - 任何失败仅记录日志（OSLog + stderr），绝不删除旧数据，并继续启动。
enum LegacyPreferencesMigration {
    /// 当前与旧版 Application Support 目录名。
    static let currentAppSupportFolderName = "GitWish"
    static let legacyAppSupportFolderName = "VibeGit"

    /// 历史偏好域名。
    static let legacyBareGitWishDomain = "GitWish"
    static let legacyPackagedVibeGitDomain = "com.vibegit.VibeGit"
    static let legacyBareVibeGitDomain = "VibeGit"

    /// 键名前缀映射规则。
    static let legacyKeyPrefix = "vibegit."
    static let currentKeyPrefix = "gitwish."

    /// 写入新偏好域的一次性迁移标记键。
    static let migratedFlagKey = "gitwish.legacyMigration.preferencesCompleted"

    /// 旧版一次性迁移标记键（迁移时跳过）。
    static let legacyMigratedFlagKey = "vibegit.legacyPreferencesMigrated"

    private static let logger = Logger(subsystem: "dev.wishworks.gitwish", category: "migration")

    enum AppSupportMigrationOutcome: Equatable, Sendable {
        case skippedNoLegacy
        case skippedDestinationNotEmpty
        case migrated(copiedItems: [String])
        case partialFailure(copiedItems: [String], failedItems: [String])
        case failed(reason: String)
    }

    /// App 入口调用：先迁移 Application Support 目录，再一次性迁移旧 UserDefaults 偏好。
    static func performIfNeeded(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        defaults: UserDefaults = .standard,
        appSupportBaseURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        _ = migrateAppSupportIfNeeded(appSupportBaseURL: appSupportBaseURL, fileManager: fileManager)

        let legacyDomains: [String]
        if let bundleIdentifier, bundleIdentifier != legacyBareGitWishDomain {
            legacyDomains = [legacyBareGitWishDomain, legacyPackagedVibeGitDomain, legacyBareVibeGitDomain]
                .filter { $0 != bundleIdentifier }
        } else {
            // 裸可执行文件运行 `swift run GitWish` 时 `.standard` 就是 `GitWish` 域，不可将自身作为来源。
            legacyDomains = [legacyPackagedVibeGitDomain, legacyBareVibeGitDomain]
        }

        migratePreferences(into: defaults, fromLegacyDomains: legacyDomains)
    }

    /// 从多个旧域名按优先级迁移至 `defaults`（先命中者优先；只补缺、不覆盖；完成后写标记键）。
    @discardableResult
    static func migratePreferences(
        into defaults: UserDefaults,
        fromLegacyDomains legacyDomains: [String]
    ) -> Int {
        guard !defaults.bool(forKey: migratedFlagKey) else { return 0 }

        var migratedCount = 0
        for domain in legacyDomains {
            guard let legacy = defaults.persistentDomain(forName: domain), !legacy.isEmpty else {
                continue
            }
            for (rawKey, value) in legacy {
                if rawKey == legacyMigratedFlagKey || rawKey == migratedFlagKey { continue }
                if isLegacyAIKey(rawKey) { continue }

                let targetKey: String
                if rawKey.hasPrefix(legacyKeyPrefix) {
                    targetKey = currentKeyPrefix + rawKey.dropFirst(legacyKeyPrefix.count)
                } else if rawKey.hasPrefix(currentKeyPrefix) {
                    targetKey = rawKey
                } else {
                    // 跳过系统/WebKit 私有键（如 com.apple.*、NSWindow Frame 等）。
                    continue
                }

                if defaults.object(forKey: targetKey) == nil {
                    defaults.set(value, forKey: targetKey)
                    migratedCount += 1
                }
            }
        }

        defaults.set(true, forKey: migratedFlagKey)
        if migratedCount > 0 {
            logInfo("Migrated \(migratedCount) UserDefaults entries into GitWish from legacy domains: \(legacyDomains.joined(separator: ", "))")
        } else {
            logInfo("No new legacy UserDefaults entries migrated (checked: \(legacyDomains.joined(separator: ", ")))")
        }
        return migratedCount
    }

    /// 当新 `GitWish` Application Support 目录不存在或为空且旧 `VibeGit` 目录存在时，自动复制旧数据。
    @discardableResult
    static func migrateAppSupportIfNeeded(
        appSupportBaseURL: URL? = nil,
        fileManager: FileManager = .default
    ) -> AppSupportMigrationOutcome {
        guard let baseDir = appSupportBaseURL
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else {
            let reason = "Unable to resolve Application Support directory."
            logError(reason)
            return .failed(reason: reason)
        }

        let legacyDir = baseDir.appendingPathComponent(legacyAppSupportFolderName, isDirectory: true)
        let newDir = baseDir.appendingPathComponent(currentAppSupportFolderName, isDirectory: true)

        var legacyIsDir: ObjCBool = false
        guard fileManager.fileExists(atPath: legacyDir.path, isDirectory: &legacyIsDir), legacyIsDir.boolValue else {
            return .skippedNoLegacy
        }

        var newExistsIsDir: ObjCBool = false
        if fileManager.fileExists(atPath: newDir.path, isDirectory: &newExistsIsDir) {
            guard newExistsIsDir.boolValue else {
                let reason = "Destination path exists and is not a directory: \(newDir.path)"
                logError(reason)
                return .failed(reason: reason)
            }
            do {
                let existing = try fileManager.contentsOfDirectory(atPath: newDir.path)
                let meaningfulEntries = existing.filter { $0 != ".DS_Store" && $0 != "ipc.sock" }
                if !meaningfulEntries.isEmpty {
                    return .skippedDestinationNotEmpty
                }
            } catch {
                let reason = "Failed to inspect destination directory \(newDir.path): \(error.localizedDescription)"
                logError(reason)
                return .failed(reason: reason)
            }
        }

        do {
            try fileManager.createDirectory(at: newDir, withIntermediateDirectories: true)
        } catch {
            let reason = "Failed to create destination directory \(newDir.path): \(error.localizedDescription)"
            logError(reason)
            return .failed(reason: reason)
        }

        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: legacyDir,
                includingPropertiesForKeys: [.fileResourceTypeKey],
                options: []
            )
        } catch {
            let reason = "Failed to list legacy directory \(legacyDir.path): \(error.localizedDescription)"
            logError(reason)
            return .failed(reason: reason)
        }

        var copiedItems: [String] = []
        var failedItems: [String] = []

        for srcURL in entries {
            let name = srcURL.lastPathComponent
            if name == ".DS_Store" || name == "ipc.sock" || name == "ai_sessions" {
                continue
            }
            if let values = try? srcURL.resourceValues(forKeys: [.fileResourceTypeKey]),
               values.fileResourceType == .socket {
                continue
            }

            let dstURL = newDir.appendingPathComponent(name)
            do {
                if fileManager.fileExists(atPath: dstURL.path) {
                    continue
                }
                try fileManager.copyItem(at: srcURL, to: dstURL)
                copiedItems.append(name)
            } catch {
                failedItems.append(name)
                logError("Failed to migrate '\(name)' from \(legacyDir.path) to \(newDir.path): \(error.localizedDescription)")
            }
        }

        if !failedItems.isEmpty {
            logError("Completed Application Support migration with failures; legacy data preserved at \(legacyDir.path). Copied: \(copiedItems), failed: \(failedItems)")
            return .partialFailure(copiedItems: copiedItems, failedItems: failedItems)
        }
        logInfo("Migrated \(copiedItems.count) item(s) from \(legacyDir.path) to \(newDir.path): \(copiedItems.joined(separator: ", "))")
        return .migrated(copiedItems: copiedItems)
    }

    static func isLegacyAIKey(_ key: String) -> Bool {
        key.hasPrefix("vibegit.ai.")
            || key == "vibegit.showAIDrawer"
            || key.hasPrefix("gitwish.ai.")
            || key == "gitwish.showAIDrawer"
    }

    /// 主动清除旧版本遗留的 AI 配置（含 API Key、Token）与当前 `GitWish/ai_sessions` 目录；
    /// 不触碰旧 `VibeGit` 目录中的任何数据。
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
                .appendingPathComponent(currentAppSupportFolderName, isDirectory: true)
                .appendingPathComponent("ai_sessions", isDirectory: true)
            if FileManager.default.fileExists(atPath: sessionsDir.path) {
                try? FileManager.default.removeItem(at: sessionsDir)
            }
        }
    }

    private static func logInfo(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }

    private static func logError(_ message: String) {
        logger.error("\(message, privacy: .public)")
        fputs("[GitWish Migration] \(message)\n", stderr)
    }
}
