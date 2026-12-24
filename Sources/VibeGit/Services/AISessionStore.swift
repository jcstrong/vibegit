import Foundation

/// Low-memory on-disk store for AI Git sessions.
/// Only lightweight `AISessionSummary` items stay in memory; full `AISessionDetail` JSON files
/// are loaded on demand and released when switching sessions or closing the drawer.
actor AISessionStore {
    static let maxStoredSessions = 200

    private let baseDirectory: URL
    private let indexFileURL: URL
    private let sessionsDirectoryURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(baseDirectory: URL? = nil) {
        let resolvedBase: URL
        if let baseDirectory {
            resolvedBase = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            resolvedBase = appSupport
                .appendingPathComponent("VibeGit", isDirectory: true)
                .appendingPathComponent("ai_sessions", isDirectory: true)
        }
        self.baseDirectory = resolvedBase
        self.indexFileURL = resolvedBase.appendingPathComponent("index.json")
        self.sessionsDirectoryURL = resolvedBase.appendingPathComponent("details", isDirectory: true)

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    private func ensureDirectories() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: sessionsDirectoryURL.path) {
            try fm.createDirectory(at: sessionsDirectoryURL, withIntermediateDirectories: true)
        }
    }

    private func detailFileURL(for id: UUID) -> URL {
        sessionsDirectoryURL.appendingPathComponent("\(id.uuidString).json")
    }

    func loadIndex() -> [AISessionSummary] {
        guard FileManager.default.fileExists(atPath: indexFileURL.path),
              let data = try? Data(contentsOf: indexFileURL),
              let summaries = try? decoder.decode([AISessionSummary].self, from: data) else {
            return []
        }
        return summaries.sorted { $0.updatedAt > $1.updatedAt }
    }

    func loadDetail(id: UUID) -> AISessionDetail? {
        let url = detailFileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let detail = try? decoder.decode(AISessionDetail.self, from: data) else {
            return nil
        }
        return detail
    }

    @discardableResult
    func saveSession(_ detail: AISessionDetail) throws -> [AISessionSummary] {
        try ensureDirectories()
        let detailData = try encoder.encode(detail)
        try detailData.write(to: detailFileURL(for: detail.id), options: .atomic)

        var summaries = loadIndex()
        let updatedSummary = detail.toSummary()
        if let idx = summaries.firstIndex(where: { $0.id == detail.id }) {
            summaries[idx] = updatedSummary
        } else {
            summaries.insert(updatedSummary, at: 0)
        }
        summaries.sort { $0.updatedAt > $1.updatedAt }

        // Prune oldest sessions beyond cap to keep disk and index bounded
        if summaries.count > Self.maxStoredSessions {
            let overflow = summaries.suffix(from: Self.maxStoredSessions)
            for item in overflow {
                try? FileManager.default.removeItem(at: detailFileURL(for: item.id))
            }
            summaries = Array(summaries.prefix(Self.maxStoredSessions))
        }

        let indexData = try encoder.encode(summaries)
        try indexData.write(to: indexFileURL, options: .atomic)
        return summaries
    }

    @discardableResult
    func deleteSession(id: UUID) throws -> [AISessionSummary] {
        try ensureDirectories()
        try? FileManager.default.removeItem(at: detailFileURL(for: id))
        var summaries = loadIndex()
        summaries.removeAll { $0.id == id }
        let indexData = try encoder.encode(summaries)
        try indexData.write(to: indexFileURL, options: .atomic)
        return summaries
    }

    @discardableResult
    func clearSessions(forRepoPath repoPath: String?) throws -> [AISessionSummary] {
        try ensureDirectories()
        var summaries = loadIndex()
        if let repoPath {
            let toRemove = summaries.filter { $0.repoPath == repoPath }
            for item in toRemove {
                try? FileManager.default.removeItem(at: detailFileURL(for: item.id))
            }
            summaries.removeAll { $0.repoPath == repoPath }
        } else {
            for item in summaries {
                try? FileManager.default.removeItem(at: detailFileURL(for: item.id))
            }
            summaries.removeAll()
        }
        let indexData = try encoder.encode(summaries)
        try indexData.write(to: indexFileURL, options: .atomic)
        return summaries
    }
}
