import Foundation

enum RunConfigurationSource: String, Codable, Sendable, Hashable {
    case detected
    case manual
    case ai
}

struct RunEnvVar: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var key: String
    var value: String
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        isEnabled: Bool = true
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.isEnabled = isEnabled
    }
}

struct RunConfiguration: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var command: String
    var workingDirectory: String
    var environmentVariables: [RunEnvVar]
    var source: RunConfigurationSource

    init(
        id: UUID = UUID(),
        name: String,
        command: String,
        workingDirectory: String = "",
        environmentVariables: [RunEnvVar] = [],
        source: RunConfigurationSource = .manual
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.workingDirectory = workingDirectory
        self.environmentVariables = environmentVariables
        self.source = source
    }

    var displayName: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            return trimmedName
        }
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedCommand.isEmpty ? "未命名配置" : trimmedCommand
    }

    func resolvedWorkingDirectory(repoPath: String) -> String {
        let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." {
            return repoPath
        }
        if trimmed.hasPrefix("/") {
            return (trimmed as NSString).standardizingPath
        }
        return ((repoPath as NSString).appendingPathComponent(trimmed) as NSString).standardizingPath
    }
}

struct RepoRunConfigurationState: Codable, Equatable, Sendable {
    var configurations: [RunConfiguration]
    var selectedConfigurationID: UUID?

    init(
        configurations: [RunConfiguration] = [],
        selectedConfigurationID: UUID? = nil
    ) {
        self.configurations = configurations
        self.selectedConfigurationID = selectedConfigurationID
    }
}
