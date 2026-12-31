import Foundation
import Observation

@MainActor
@Observable
final class CLIActivityStore {
    static let maxRecords = 100
    static let maxFieldLength = 65_536
    private static let truncationSuffix = "\n…(已截断)"

    static func defaultStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("GitWish", isDirectory: true)
            .appendingPathComponent("cli-activity-history.json")
    }

    private(set) var records: [CLIActivityRecord] = []
    private(set) var unreadCount: Int = 0
    private(set) var hasUnreadFailure: Bool = false

    let storageURL: URL?
    let maxRecordCount: Int

    var hasRunningActivity: Bool {
        records.contains { $0.status == .running }
    }

    var runningCount: Int {
        records.filter { $0.status == .running }.count
    }

    init(
        storageURL: URL? = nil,
        maxRecords: Int = CLIActivityStore.maxRecords
    ) {
        self.storageURL = storageURL
        self.maxRecordCount = max(1, maxRecords)
        if let storageURL {
            load(from: storageURL)
        }
    }

    @discardableResult
    func beginActivity(
        id: UUID = UUID(),
        kind: CLIActivityKind,
        mode: CLIExecutionMode,
        title: String,
        summary: String = "",
        agentPreset: AgentPreset,
        model: String = "",
        command: String = "",
        workingDirectory: String = "",
        repoName: String? = nil,
        prompt: String? = nil,
        startedAt: Date = Date()
    ) -> UUID {
        let record = CLIActivityRecord(
            id: id,
            kind: kind,
            mode: mode,
            title: title,
            summary: summary,
            agentPreset: agentPreset,
            model: model,
            command: command,
            workingDirectory: workingDirectory,
            repoName: repoName,
            startedAt: startedAt,
            finishedAt: nil,
            status: .running,
            exitCode: nil,
            prompt: Self.truncate(prompt),
            stdout: nil,
            stderr: nil,
            errorMessage: nil
        )
        records.insert(record, at: 0)
        trimRecordsIfNeeded()
        unreadCount += 1
        save()
        return id
    }

    func finishActivity(
        id: UUID,
        status: CLIActivityStatus,
        command: String? = nil,
        summary: String? = nil,
        exitCode: Int32? = nil,
        stdout: String? = nil,
        stderr: String? = nil,
        errorMessage: String? = nil,
        finishedAt: Date = Date()
    ) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].status = status
        records[idx].finishedAt = finishedAt
        if let command, !command.isEmpty {
            records[idx].command = command
        }
        if let summary {
            records[idx].summary = summary
        }
        if let exitCode {
            records[idx].exitCode = exitCode
        }
        if let stdout {
            records[idx].stdout = Self.truncate(stdout)
        }
        if let stderr {
            records[idx].stderr = Self.truncate(stderr)
        }
        if let errorMessage {
            records[idx].errorMessage = Self.truncate(errorMessage)
        }
        if status.isTerminalFailure {
            hasUnreadFailure = true
        }
        save()
    }

    @discardableResult
    func recordImmediate(
        id: UUID = UUID(),
        kind: CLIActivityKind,
        mode: CLIExecutionMode,
        title: String,
        summary: String = "",
        agentPreset: AgentPreset,
        model: String = "",
        command: String = "",
        workingDirectory: String = "",
        repoName: String? = nil,
        status: CLIActivityStatus,
        exitCode: Int32? = nil,
        prompt: String? = nil,
        stdout: String? = nil,
        stderr: String? = nil,
        errorMessage: String? = nil,
        timestamp: Date = Date()
    ) -> UUID {
        let record = CLIActivityRecord(
            id: id,
            kind: kind,
            mode: mode,
            title: title,
            summary: summary,
            agentPreset: agentPreset,
            model: model,
            command: command,
            workingDirectory: workingDirectory,
            repoName: repoName,
            startedAt: timestamp,
            finishedAt: status == .running ? nil : timestamp,
            status: status,
            exitCode: exitCode,
            prompt: Self.truncate(prompt),
            stdout: Self.truncate(stdout),
            stderr: Self.truncate(stderr),
            errorMessage: Self.truncate(errorMessage)
        )
        records.insert(record, at: 0)
        trimRecordsIfNeeded()
        unreadCount += 1
        if status.isTerminalFailure {
            hasUnreadFailure = true
        }
        save()
        return id
    }

    func record(id: UUID) -> CLIActivityRecord? {
        records.first { $0.id == id }
    }

    func markAllRead() {
        unreadCount = 0
        hasUnreadFailure = false
    }

    func removeRecord(id: UUID) {
        records.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        records.removeAll()
        unreadCount = 0
        hasUnreadFailure = false
        save()
    }

    private func trimRecordsIfNeeded() {
        if records.count > maxRecordCount {
            records.removeLast(records.count - maxRecordCount)
        }
    }

    static func truncate(_ value: String?, maxLength: Int = CLIActivityStore.maxFieldLength) -> String? {
        guard let value else { return nil }
        guard value.count > maxLength else { return value }
        return String(value.prefix(maxLength)) + truncationSuffix
    }

    private func load(from url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var decoded = try? decoder.decode([CLIActivityRecord].self, from: data) else { return }
        var normalized = false
        for idx in decoded.indices where decoded[idx].status == .running {
            decoded[idx].status = .cancelled
            if decoded[idx].finishedAt == nil {
                decoded[idx].finishedAt = decoded[idx].startedAt
            }
            if decoded[idx].errorMessage == nil {
                decoded[idx].errorMessage = "应用重启，上次执行状态已重置为已取消"
            }
            normalized = true
        }
        if decoded.count > maxRecordCount {
            decoded = Array(decoded.prefix(maxRecordCount))
            normalized = true
        }
        self.records = decoded
        if normalized {
            save()
        }
    }

    private func save() {
        guard let storageURL else { return }
        let snapshot = self.records
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        do {
            let parent = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            // Best-effort persistence.
        }
    }
}
