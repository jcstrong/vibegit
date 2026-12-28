import Foundation
import Darwin

public enum CLIInstallerError: LocalizedError, Sendable {
    case bundledBinaryMissing

    public var errorDescription: String? {
        switch self {
        case .bundledBinaryMissing:
            return "未找到内置的 vibegit 可执行文件（请先通过 scripts/build-app.sh 或 swift build 构建）"
        }
    }
}

public enum CLIInstaller {
    public static let binaryName = "vibegit"
    public static let pathExportLine = "export PATH=\"$HOME/.local/bin:$PATH\""

    public static var defaultInstallDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
    }

    public static var defaultInstallURL: URL {
        defaultInstallDirectory.appendingPathComponent(binaryName)
    }

    public struct InstallStatus: Equatable, Sendable {
        public let bundledBinaryURL: URL?
        public let installURL: URL
        public let isInstalled: Bool
        public let pointsToCurrentBinary: Bool
        public let isInstallDirInShellPATH: Bool
        public let pathExportLine: String

        public init(
            bundledBinaryURL: URL?,
            installURL: URL,
            isInstalled: Bool,
            pointsToCurrentBinary: Bool,
            isInstallDirInShellPATH: Bool,
            pathExportLine: String = CLIInstaller.pathExportLine
        ) {
            self.bundledBinaryURL = bundledBinaryURL
            self.installURL = installURL
            self.isInstalled = isInstalled
            self.pointsToCurrentBinary = pointsToCurrentBinary
            self.isInstallDirInShellPATH = isInstallDirInShellPATH
            self.pathExportLine = pathExportLine
        }
    }

    public static func resolveBundledBinaryURL(
        bundleURL: URL = Bundle.main.bundleURL,
        executableURL: URL? = Bundle.main.executableURL
    ) -> URL? {
        let fm = FileManager.default
        let helpersCandidate = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent(binaryName)
        if fm.isExecutableFile(atPath: helpersCandidate.path) {
            return helpersCandidate.resolvingSymlinksInPath().standardizedFileURL
        }
        if let executableURL {
            let dir = executableURL.deletingLastPathComponent()
            for candidateName in [binaryName, "vibegit-cli"] {
                let sibling = dir.appendingPathComponent(candidateName)
                if fm.isExecutableFile(atPath: sibling.path) {
                    return sibling.resolvingSymlinksInPath().standardizedFileURL
                }
            }
        }
        return nil
    }

    public static func isDirectoryInLoginShellPATH(_ directoryPath: String) async -> Bool {
        let target = URL(fileURLWithPath: directoryPath).standardizedFileURL.path
        let shell: String = {
            if let envShell = ProcessInfo.processInfo.environment["SHELL"],
               !envShell.isEmpty,
               FileManager.default.isExecutableFile(atPath: envShell) {
                return envShell
            }
            return "/bin/zsh"
        }()

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.executableURL = URL(fileURLWithPath: shell)
                process.arguments = ["-l", "-c", "printf \"%s\" \"$PATH\""]
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    _ = errPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()

                    let rawPath = String(data: data, encoding: .utf8) ?? ""
                    let home = FileManager.default.homeDirectoryForCurrentUser.path
                    let components = rawPath.split(separator: ":").map { raw -> String in
                        var s = String(raw)
                        if s.hasPrefix("~/") {
                            s = home + String(s.dropFirst(1))
                        } else if s == "~" {
                            s = home
                        } else if s.hasPrefix("$HOME") {
                            s = home + String(s.dropFirst("$HOME".count))
                        }
                        return URL(fileURLWithPath: s).standardizedFileURL.path
                    }
                    continuation.resume(returning: components.contains(target))
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    public static func checkStatus(installDirectory: URL = defaultInstallDirectory) async -> InstallStatus {
        let bundled = resolveBundledBinaryURL()
        let installURL = installDirectory.appendingPathComponent(binaryName)
        let entryExists = pathEntryExists(installURL.path)
        let resolvedDest = try? FileManager.default.destinationOfSymbolicLink(atPath: installURL.path)
        let pointsToCurrent: Bool
        if entryExists, let bundled, let resolvedDest {
            let resolvedURL = URL(fileURLWithPath: resolvedDest, relativeTo: installDirectory)
                .resolvingSymlinksInPath()
                .standardizedFileURL
            pointsToCurrent = resolvedURL.path == bundled.path
        } else {
            pointsToCurrent = false
        }

        let inPATH = await isDirectoryInLoginShellPATH(installDirectory.path)
        return InstallStatus(
            bundledBinaryURL: bundled,
            installURL: installURL,
            isInstalled: entryExists,
            pointsToCurrentBinary: pointsToCurrent,
            isInstallDirInShellPATH: inPATH
        )
    }

    @discardableResult
    public static func install(
        from sourceBinaryURL: URL? = nil,
        into installDirectory: URL = defaultInstallDirectory
    ) throws -> URL {
        guard let source = sourceBinaryURL ?? resolveBundledBinaryURL(),
              FileManager.default.isExecutableFile(atPath: source.path) else {
            throw CLIInstallerError.bundledBinaryMissing
        }

        let fm = FileManager.default
        try fm.createDirectory(at: installDirectory, withIntermediateDirectories: true)

        let destURL = installDirectory.appendingPathComponent(binaryName)
        if pathEntryExists(destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.createSymbolicLink(at: destURL, withDestinationURL: source.resolvingSymlinksInPath().standardizedFileURL)
        return destURL
    }

    public static func uninstall(from installDirectory: URL = defaultInstallDirectory) throws {
        let destURL = installDirectory.appendingPathComponent(binaryName)
        if pathEntryExists(destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
    }

    /// Uses `lstat` so broken symlinks are properly detected.
    private static func pathEntryExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }
}
