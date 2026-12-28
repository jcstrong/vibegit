import Foundation

/// Locates static `MarkdownWeb` assets reliably across:
/// - packaged `.app` bundles (`Contents/Resources/VibeGit_VibeGit.bundle/MarkdownWeb`)
/// - SwiftPM `swift run` build output (`<binDir>/VibeGit_VibeGit.bundle/MarkdownWeb`)
/// - `swift test` runs (source-tree fallback)
/// without ever invoking `Bundle.module`'s uncatchable `fatalError`.
enum MarkdownResourceLocator {
    private static let allowedFiles: [String: String] = [
        "index.html": "text/html; charset=utf-8",
        "github-markdown.css": "text/css; charset=utf-8",
        "editor.css": "text/css; charset=utf-8",
        "purify.min.js": "text/javascript; charset=utf-8",
        "highlight.min.js": "text/javascript; charset=utf-8",
        "editor.js": "text/javascript; charset=utf-8"
    ]

    static func locateWebRootDirectory() -> URL? {
        let fm = FileManager.default
        let bundleName = "VibeGit_VibeGit.bundle"

        var candidates: [URL] = []

        func appendBundleCandidates(_ bundleURL: URL) {
            if let resURL = Bundle(url: bundleURL)?.resourceURL {
                candidates.append(resURL.appendingPathComponent("MarkdownWeb"))
            }
            candidates.append(bundleURL.appendingPathComponent("Contents/Resources/MarkdownWeb"))
            candidates.append(bundleURL.appendingPathComponent("MarkdownWeb"))
        }

        if let resURL = Bundle.main.resourceURL {
            appendBundleCandidates(resURL.appendingPathComponent(bundleName))
            candidates.append(resURL.appendingPathComponent("MarkdownWeb"))
        }

        let mainBundleURL = Bundle.main.bundleURL
        appendBundleCandidates(mainBundleURL.appendingPathComponent(bundleName))

        if let execURL = Bundle.main.executableURL {
            let execDir = execURL.deletingLastPathComponent()
            appendBundleCandidates(execDir.appendingPathComponent(bundleName))
        }

        for bundle in Bundle.allBundles {
            if let url = bundle.resourceURL {
                candidates.append(url.appendingPathComponent("MarkdownWeb"))
                appendBundleCandidates(url.appendingPathComponent(bundleName))
            }
        }

        // Source-tree fallback for `swift test` and local dev runs
        let thisFileURL = URL(fileURLWithPath: #filePath)
        let vibeGitDir = thisFileURL
            .deletingLastPathComponent() // Markdown
            .deletingLastPathComponent() // Services
            .deletingLastPathComponent() // VibeGit
        candidates.append(vibeGitDir.appendingPathComponent("Resources/MarkdownWeb"))

        for dir in candidates {
            let indexPath = dir.appendingPathComponent("index.html").path
            if fm.fileExists(atPath: indexPath) {
                return dir
            }
        }
        return nil
    }

    static func loadAppAsset(named fileName: String) -> (data: Data, mimeType: String)? {
        guard let mimeType = allowedFiles[fileName],
              let rootDir = locateWebRootDirectory() else {
            return nil
        }
        let fileURL = rootDir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return (data, mimeType)
    }
}
