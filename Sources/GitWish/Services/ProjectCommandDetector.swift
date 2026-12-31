import Foundation

enum ProjectCommandDetector {
    private struct DedupeKey: Hashable {
        let command: String
        let workingDirectory: String
    }

    static func detect(in repoPath: String) -> [RunConfiguration] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: repoPath, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        var results: [RunConfiguration] = []
        var seen = Set<DedupeKey>()

        func appendUnique(name: String, command: String, workingDirectory: String = "") {
            let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCommand.isEmpty else { return }
            let key = DedupeKey(command: trimmedCommand, workingDirectory: workingDirectory)
            guard seen.insert(key).inserted else { return }
            results.append(
                RunConfiguration(
                    name: name,
                    command: trimmedCommand,
                    workingDirectory: workingDirectory,
                    environmentVariables: [],
                    source: .detected
                )
            )
        }

        // 1. Node.js / package.json
        let packageJSONPath = (repoPath as NSString).appendingPathComponent("package.json")
        if fm.fileExists(atPath: packageJSONPath),
           let data = try? Data(contentsOf: URL(fileURLWithPath: packageJSONPath)),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let scripts = json["scripts"] as? [String: Any],
           !scripts.isEmpty {
            let prefix = nodeRunnerPrefix(in: repoPath, fileManager: fm)
            let priorityOrder = ["dev", "start", "serve", "preview", "build", "test", "lint"]
            let scriptNames = scripts.keys.sorted { lhs, rhs in
                let lIdx = priorityOrder.firstIndex(of: lhs) ?? Int.max
                let rIdx = priorityOrder.firstIndex(of: rhs) ?? Int.max
                if lIdx != rIdx { return lIdx < rIdx }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
            for script in scriptNames.prefix(10) {
                appendUnique(name: "\(prefix) \(script)", command: "\(prefix) \(script)")
            }
        }

        // 2. SwiftPM / Package.swift
        let packageSwiftPath = (repoPath as NSString).appendingPathComponent("Package.swift")
        if fm.fileExists(atPath: packageSwiftPath),
           let content = try? String(contentsOfFile: packageSwiftPath, encoding: .utf8) {
            let targets = extractSwiftExecutableTargets(from: content)
            if !targets.isEmpty {
                for target in targets {
                    appendUnique(name: "swift run \(target)", command: "swift run \(target)")
                }
            } else if content.contains("executable") {
                appendUnique(name: "swift run", command: "swift run")
            }
            appendUnique(name: "swift build", command: "swift build")
            appendUnique(name: "swift test", command: "swift test")
        }

        // 3. Rust / Cargo.toml
        let cargoPath = (repoPath as NSString).appendingPathComponent("Cargo.toml")
        if fm.fileExists(atPath: cargoPath) {
            appendUnique(name: "cargo run", command: "cargo run")
            appendUnique(name: "cargo test", command: "cargo test")
            appendUnique(name: "cargo build", command: "cargo build")
        }

        // 4. Go / go.mod
        let goModPath = (repoPath as NSString).appendingPathComponent("go.mod")
        if fm.fileExists(atPath: goModPath) {
            appendUnique(name: "go run .", command: "go run .")
            appendUnique(name: "go test ./...", command: "go test ./...")
            appendUnique(name: "go build ./...", command: "go build ./...")
        }

        // 5. Makefile
        let makefilePath = (repoPath as NSString).appendingPathComponent("Makefile")
        if fm.fileExists(atPath: makefilePath),
           let content = try? String(contentsOfFile: makefilePath, encoding: .utf8) {
            let targets = extractMakefileTargets(from: content)
            for target in targets.prefix(6) {
                appendUnique(name: "make \(target)", command: "make \(target)")
            }
        }

        // 6. Python / manage.py & pyproject.toml
        let managePyPath = (repoPath as NSString).appendingPathComponent("manage.py")
        if fm.fileExists(atPath: managePyPath) {
            appendUnique(name: "Django runserver", command: "python3 manage.py runserver")
        }
        let pyprojectPath = (repoPath as NSString).appendingPathComponent("pyproject.toml")
        if fm.fileExists(atPath: pyprojectPath) {
            let uvLockPath = (repoPath as NSString).appendingPathComponent("uv.lock")
            let poetryLockPath = (repoPath as NSString).appendingPathComponent("poetry.lock")
            if fm.fileExists(atPath: uvLockPath) {
                appendUnique(name: "uv run pytest", command: "uv run pytest")
            } else if fm.fileExists(atPath: poetryLockPath) {
                appendUnique(name: "poetry run pytest", command: "poetry run pytest")
            } else {
                let testsDirPath = (repoPath as NSString).appendingPathComponent("tests")
                let pyprojectContent = (try? String(contentsOfFile: pyprojectPath, encoding: .utf8)) ?? ""
                if fm.fileExists(atPath: testsDirPath) || pyprojectContent.localizedCaseInsensitiveContains("pytest") {
                    appendUnique(name: "pytest", command: "pytest")
                }
            }
        }

        // 7. Docker Compose
        let composeFiles = ["docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml"]
        if composeFiles.contains(where: { fm.fileExists(atPath: (repoPath as NSString).appendingPathComponent($0)) }) {
            appendUnique(name: "docker compose up", command: "docker compose up")
        }

        return results
    }

    static func mergeDetected(_ detected: [RunConfiguration], into existing: [RunConfiguration]) -> [RunConfiguration] {
        let preserved = existing.filter { $0.source != .detected }
        var seen = Set(preserved.map {
            DedupeKey(
                command: $0.command.trimmingCharacters(in: .whitespacesAndNewlines),
                workingDirectory: $0.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        })
        var merged = preserved
        for item in detected {
            let key = DedupeKey(
                command: item.command.trimmingCharacters(in: .whitespacesAndNewlines),
                workingDirectory: item.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if seen.insert(key).inserted {
                merged.append(item)
            }
        }
        return merged
    }

    private static func nodeRunnerPrefix(in repoPath: String, fileManager: FileManager) -> String {
        let bunLockB = (repoPath as NSString).appendingPathComponent("bun.lockb")
        let bunLock = (repoPath as NSString).appendingPathComponent("bun.lock")
        if fileManager.fileExists(atPath: bunLockB) || fileManager.fileExists(atPath: bunLock) {
            return "bun run"
        }
        let pnpmLock = (repoPath as NSString).appendingPathComponent("pnpm-lock.yaml")
        if fileManager.fileExists(atPath: pnpmLock) {
            return "pnpm run"
        }
        let yarnLock = (repoPath as NSString).appendingPathComponent("yarn.lock")
        if fileManager.fileExists(atPath: yarnLock) {
            return "yarn"
        }
        return "npm run"
    }

    private static func extractSwiftExecutableTargets(from content: String) -> [String] {
        let pattern = #"\.executableTarget\s*\([^)]*?name\s*:\s*"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let nsContent = content as NSString
        let matches = regex.matches(in: content, range: NSRange(location: 0, length: nsContent.length))
        var names: [String] = []
        for match in matches where match.numberOfRanges >= 2 {
            let name = nsContent.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && !names.contains(name) {
                names.append(name)
            }
        }
        return names
    }

    private static func extractMakefileTargets(from content: String) -> [String] {
        let pattern = #"^([A-Za-z0-9_.-]+)\s*:(?!=)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return []
        }
        let nsContent = content as NSString
        let matches = regex.matches(in: content, range: NSRange(location: 0, length: nsContent.length))
        var rawTargets: [String] = []
        for match in matches where match.numberOfRanges >= 2 {
            let target = nsContent.substring(with: match.range(at: 1))
            if target.hasPrefix(".") || target == "PHONY" { continue }
            if !rawTargets.contains(target) {
                rawTargets.append(target)
            }
        }

        let priorityOrder = ["dev", "run", "start", "build", "test"]
        return rawTargets.sorted { lhs, rhs in
            let lIdx = priorityOrder.firstIndex(of: lhs) ?? Int.max
            let rIdx = priorityOrder.firstIndex(of: rhs) ?? Int.max
            if lIdx != rIdx { return lIdx < rIdx }
            return false
        }
    }
}
