import Foundation

struct RunConfigurationStore: Sendable {
    let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = appSupport
                .appendingPathComponent("VibeGit", isDirectory: true)
                .appendingPathComponent("run-configurations.json")
        }
    }

    func loadAll() -> [String: RepoRunConfigurationState] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              !data.isEmpty,
              let decoded = try? JSONDecoder().decode([String: RepoRunConfigurationState].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func saveAll(_ states: [String: RepoRunConfigurationState]) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(states) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    func state(for repoPath: String) -> RepoRunConfigurationState? {
        loadAll()[repoPath]
    }

    func saveState(_ state: RepoRunConfigurationState, for repoPath: String) {
        var all = loadAll()
        all[repoPath] = state
        saveAll(all)
    }

    func removeState(for repoPath: String) {
        var all = loadAll()
        guard all.removeValue(forKey: repoPath) != nil else { return }
        saveAll(all)
    }
}
