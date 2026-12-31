import Foundation

// 程序入口。旧偏好迁移必须在任何 `UserDefaults.standard` 读取之前完成
// （`AppState()` 在 App 结构体初始化时就会读取），因此放在 main.swift 顶层，
// 而不是 AppDelegate 的回调里。
LegacyPreferencesMigration.performIfNeeded()
LegacyPreferencesMigration.purgeLegacyAIKeys()
GitWishApp.main()
