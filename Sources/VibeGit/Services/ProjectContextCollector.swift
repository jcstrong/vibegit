import Foundation

enum ProjectContextCollector {
    private static let ignoredDirectories: Set<String> = [
        ".git", ".build", "node_modules", "dist", ".DerivedData", "DerivedData",
        ".swiftpm", ".next", ".nuxt", "target", "vendor", "__pycache__", ".venv", "venv"
    ]

    private static let keyManifestFiles: [(name: String, maxChars: Int)] = [
        ("package.json", 2200),
        ("Package.swift", 2200),
        ("Makefile", 1800),
        ("go.mod", 900),
        ("Cargo.toml", 1400),
        ("pyproject.toml", 1400),
        ("Dockerfile", 1200),
        ("docker-compose.yml", 1400),
        ("docker-compose.yaml", 1400),
        ("compose.yml", 1400),
        ("compose.yaml", 1400),
        ("README.md", 1500)
    ]

    static func collect(
        at repoPath: String,
        existingConfigs: [RunConfiguration],
        maxBytes: Int = 12_000
    ) -> String {
        let fm = FileManager.default
        var sections: [String] = []

        // 1. Directory tree (root + 1 level deep)
        let treeLines = collectShallowTree(at: repoPath, fileManager: fm, maxEntries: 80)
        if !treeLines.isEmpty {
            sections.append("## Project Structure\n" + treeLines.joined(separator: "\n"))
        }

        // 2. Existing run configurations summary
        if !existingConfigs.isEmpty {
            var cfgLines: [String] = []
            for cfg in existingConfigs {
                let portStr = cfg.targetPort.map { " :\($0)" } ?? ""
                let wdStr = cfg.workingDirectory.isEmpty ? "." : cfg.workingDirectory
                let stepsDesc = cfg.effectiveSteps.enumerated().map { idx, step in
                    "  \(idx + 1). [\(step.displayName)] `\(step.command)`"
                }.joined(separator: "\n")
                cfgLines.append("- id=\(cfg.id.uuidString) name=\"\(cfg.displayName)\" mode=\(cfg.mode.rawValue)\(portStr) cwd=\"\(wdStr)\"\n\(stepsDesc)")
            }
            sections.append("## Existing Run Configurations\n" + cfgLines.joined(separator: "\n"))
        } else {
            sections.append("## Existing Run Configurations\n(none)")
        }

        // 3. Key manifests
        for (fileName, charLimit) in keyManifestFiles {
            let url = URL(fileURLWithPath: repoPath, isDirectory: true).appendingPathComponent(fileName)
            guard fm.fileExists(atPath: url.path),
                  let content = try? String(contentsOf: url, encoding: .utf8) else {
                continue
            }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let snippet = trimmed.count > charLimit
                ? String(trimmed.prefix(charLimit)) + "\n... (truncated)"
                : trimmed
            sections.append("## \(fileName)\n\(snippet)")
        }

        let joined = sections.joined(separator: "\n\n")
        return truncateUTF8(joined, maxBytes: maxBytes)
    }

    private static func collectShallowTree(
        at repoPath: String,
        fileManager: FileManager,
        maxEntries: Int
    ) -> [String] {
        var entries: [String] = []
        guard let rootItems = try? fileManager.contentsOfDirectory(atPath: repoPath) else {
            return entries
        }

        let sortedRoot = rootItems.sorted()
        for item in sortedRoot {
            if entries.count >= maxEntries { break }
            if item == ".DS_Store" || item == ".git" || ignoredDirectories.contains(item) {
                continue
            }
            let fullPath = (repoPath as NSString).appendingPathComponent(item)
            var isDir: ObjCBool = false
            fileManager.fileExists(atPath: fullPath, isDirectory: &isDir)
            if isDir.boolValue {
                entries.append("\(item)/")
                if let children = try? fileManager.contentsOfDirectory(atPath: fullPath) {
                    let sortedChildren = children.sorted()
                    for child in sortedChildren.prefix(12) {
                        if entries.count >= maxEntries { break }
                        if child == ".DS_Store" || ignoredDirectories.contains(child) {
                            continue
                        }
                        let childPath = (fullPath as NSString).appendingPathComponent(child)
                        var childIsDir: ObjCBool = false
                        fileManager.fileExists(atPath: childPath, isDirectory: &childIsDir)
                        entries.append("  \(child)\(childIsDir.boolValue ? "/" : "")")
                    }
                }
            } else {
                entries.append(item)
            }
        }
        return entries
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let suffix = "\n... (context truncated)"
        let budget = max(0, maxBytes - suffix.utf8.count)
        var bytes = 0
        var endIndex = text.startIndex
        for idx in text.indices {
            let charBytes = String(text[idx]).utf8.count
            if bytes + charBytes > budget { break }
            bytes += charBytes
            endIndex = text.index(after: idx)
        }
        return String(text[..<endIndex]) + suffix
    }
}
