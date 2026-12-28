import Foundation
import WebKit
import UniformTypeIdentifiers

/// Thread-safe registry tracking live `WKURLSchemeTask`s so callbacks never touch a task after
/// `webView(_:stop:)` (which would throw an uncatchable ObjC `NSInternalInconsistencyException`).
final class ActiveSchemeTaskRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var activeIDs = Set<ObjectIdentifier>()

    func register(_ task: any WKURLSchemeTask) {
        lock.lock()
        activeIDs.insert(ObjectIdentifier(task))
        lock.unlock()
    }

    func unregister(_ task: any WKURLSchemeTask) {
        lock.lock()
        activeIDs.remove(ObjectIdentifier(task))
        lock.unlock()
    }

    func claimIfActive(_ task: any WKURLSchemeTask) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeIDs.remove(ObjectIdentifier(task)) != nil
    }
}

/// Serves allowlisted bundled static assets under `vibegit-app://markdown/<file>` with strict CSP headers.
final class MarkdownAppSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "vibegit-app"

    private let taskRegistry = ActiveSchemeTaskRegistry()
    private let allowRemoteImagesProvider: @MainActor () -> Bool

    init(allowRemoteImagesProvider: @escaping @MainActor () -> Bool) {
        self.allowRemoteImagesProvider = allowRemoteImagesProvider
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        taskRegistry.register(urlSchemeTask)
        guard let url = urlSchemeTask.request.url,
              url.host == "markdown" else {
            finishWithStatus(404, task: urlSchemeTask, url: urlSchemeTask.request.url)
            return
        }

        let fileName = url.lastPathComponent
        guard let asset = MarkdownResourceLocator.loadAppAsset(named: fileName) else {
            finishWithStatus(404, task: urlSchemeTask, url: url)
            return
        }

        let allowRemote = allowRemoteImagesProvider()
        var headers: [String: String] = [
            "Content-Type": asset.mimeType,
            "Content-Length": "\(asset.data.count)",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff"
        ]

        if fileName == "index.html" {
            let imgSrc = allowRemote
                ? "vibegit-repo: vibegit-app: https: data:"
                : "vibegit-repo: vibegit-app: data:"
            headers["Content-Security-Policy"] =
                "default-src 'none'; script-src vibegit-app:; style-src vibegit-app:; img-src \(imgSrc); font-src vibegit-app:; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"
        }

        guard taskRegistry.claimIfActive(urlSchemeTask) else { return }
        if let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) {
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(asset.data)
            urlSchemeTask.didFinish()
        } else {
            urlSchemeTask.didFailWithError(URLError(.cannotLoadFromNetwork))
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        taskRegistry.unregister(urlSchemeTask)
    }

    private func finishWithStatus(_ code: Int, task: any WKURLSchemeTask, url: URL?) {
        guard taskRegistry.claimIfActive(task) else { return }
        if let url,
           let response = HTTPURLResponse(
               url: url,
               statusCode: code,
               httpVersion: "HTTP/1.1",
               headerFields: ["Content-Type": "text/plain; charset=utf-8"]
           ) {
            task.didReceive(response)
            task.didFinish()
        } else {
            task.didFailWithError(URLError(.fileDoesNotExist))
        }
    }
}

/// Serves repository-local (and SSH-remote) images safely under `vibegit-repo://<token>/<relPath>`.
/// Enforces realpath jailing inside the active repository root, blocks `.git/`, restricts MIME to images,
/// and caps payload size (20 MB local / 10 MB SSH).
final class MarkdownRepoSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "vibegit-repo"
    static let maxLocalImageBytes = 20 * 1024 * 1024
    static let maxRemoteImageBytes = 10 * 1024 * 1024

    private struct RepoBinding {
        let location: RepoLocation
        let resolvedLocalRoot: String?
        let imageCache: NSCache<NSString, NSData>
    }

    private let lock = NSLock()
    private var bindings: [String: RepoBinding] = [:]
    private let taskRegistry = ActiveSchemeTaskRegistry()
    private let sshTransport = SSHTransport()

    private static let allowedImageExtensions: [String: String] = [
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
        "svg": "image/svg+xml",
        "ico": "image/x-icon",
        "bmp": "image/bmp",
        "tif": "image/tiff",
        "tiff": "image/tiff",
        "avif": "image/avif",
        "heic": "image/heic"
    ]

    /// Registers an isolated random token for a repository location and returns the token string.
    func registerRepo(location: RepoLocation) -> String {
        let token = UUID().uuidString.lowercased()
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 32 * 1024 * 1024
        let resolvedRoot: String? = switch location {
        case let .local(path):
            URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        case .ssh:
            nil
        }
        lock.lock()
        bindings[token] = RepoBinding(
            location: location,
            resolvedLocalRoot: resolvedRoot,
            imageCache: cache
        )
        lock.unlock()
        return token
    }

    func revokeToken(_ token: String?) {
        guard let token else { return }
        lock.lock()
        bindings.removeValue(forKey: token)
        lock.unlock()
    }

    func revokeAll() {
        lock.lock()
        bindings.removeAll()
        lock.unlock()
    }

    /// Resolves and validates a relative path inside a local repository root.
    /// Exposed as internal static for security unit tests.
    static func safeLocalImageURL(repoRoot: String, relativePath: String) -> (url: URL, mimeType: String)? {
        guard let cleanRel = sanitizeRelativePath(relativePath) else { return nil }

        let resolvedRoot = URL(fileURLWithPath: repoRoot)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        let rootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"

        let candidate = URL(fileURLWithPath: resolvedRoot)
            .appendingPathComponent(cleanRel)
            .standardizedFileURL
        let resolvedFile = candidate.resolvingSymlinksInPath().standardizedFileURL
        let resolvedPath = resolvedFile.path

        // Must stay strictly inside realpath(repoRoot) and never enter `.git/`
        guard resolvedPath.hasPrefix(rootPrefix) else { return nil }
        let innerRel = String(resolvedPath.dropFirst(rootPrefix.count))
        if innerRel == ".git" || innerRel.hasPrefix(".git/") || innerRel.contains("/.git/") {
            return nil
        }

        guard let mime = resolvedImageMIME(for: resolvedFile) else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedPath),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size >= 0 && size <= maxLocalImageBytes else {
            return nil
        }

        return (resolvedFile, mime)
    }

    static func sanitizeRelativePath(_ rawPath: String) -> String? {
        let decoded = rawPath.removingPercentEncoding ?? rawPath
        let trimmed = decoded.hasPrefix("/") ? String(decoded.dropFirst()) : decoded
        guard !trimmed.isEmpty else { return nil }

        var components: [String] = []
        for part in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if components.isEmpty { return nil } // Path traversal escape attempt
                components.removeLast()
            } else {
                if part == ".git" { return nil }
                components.append(String(part))
            }
        }
        guard !components.isEmpty else { return nil }
        return components.joined(separator: "/")
    }

    private static func resolvedImageMIME(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if let mapped = allowedImageExtensions[ext] {
            return mapped
        }
        if let utType = UTType(filenameExtension: ext),
           utType.conforms(to: .image),
           let mime = utType.preferredMIMEType {
            return mime
        }
        return nil
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        taskRegistry.register(urlSchemeTask)
        guard let url = urlSchemeTask.request.url,
              let token = url.host?.lowercased(),
              let binding = bindingFor(token: token) else {
            finishWithError(statusCode: 403, task: urlSchemeTask, url: urlSchemeTask.request.url)
            return
        }

        let rawPath = url.path
        switch binding.location {
        case .local:
            guard let root = binding.resolvedLocalRoot,
                  let resolved = Self.safeLocalImageURL(repoRoot: root, relativePath: rawPath),
                  let data = try? Data(contentsOf: resolved.url) else {
                finishWithError(statusCode: 404, task: urlSchemeTask, url: url)
                return
            }
            deliverImageData(data, mimeType: resolved.mimeType, task: urlSchemeTask, url: url)

        case let .ssh(host, remotePath):
            guard let cleanRel = Self.sanitizeRelativePath(rawPath) else {
                finishWithError(statusCode: 403, task: urlSchemeTask, url: url)
                return
            }
            let ext = (cleanRel as NSString).pathExtension.lowercased()
            guard let mime = Self.allowedImageExtensions[ext] else {
                finishWithError(statusCode: 403, task: urlSchemeTask, url: url)
                return
            }

            let cacheKey = cleanRel as NSString
            if let cached = binding.imageCache.object(forKey: cacheKey) {
                deliverImageData(cached as Data, mimeType: mime, task: urlSchemeTask, url: url)
                return
            }

            let remoteFullPath = binding.location.appendingRelativePath(cleanRel)
            let transport = self.sshTransport
            let cache = binding.imageCache
            let registry = self.taskRegistry
            let maxBytes = Self.maxRemoteImageBytes

            Task { @MainActor in
                do {
                    let data = try await transport.readRemoteFile(
                        host: host,
                        remoteFilePath: remoteFullPath,
                        maxBytes: maxBytes + 1
                    )
                    guard data.count <= maxBytes else {
                        Self.completeError(registry: registry, statusCode: 413, task: urlSchemeTask, url: url)
                        return
                    }
                    cache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
                    Self.completeData(registry: registry, data: data, mimeType: mime, task: urlSchemeTask, url: url)
                } catch {
                    Self.completeError(registry: registry, statusCode: 404, task: urlSchemeTask, url: url)
                }
            }
            _ = remotePath
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        taskRegistry.unregister(urlSchemeTask)
    }

    private func bindingFor(token: String) -> RepoBinding? {
        lock.lock()
        defer { lock.unlock() }
        return bindings[token]
    }

    private func deliverImageData(_ data: Data, mimeType: String, task: any WKURLSchemeTask, url: URL) {
        Self.completeData(registry: taskRegistry, data: data, mimeType: mimeType, task: task, url: url)
    }

    private func finishWithError(statusCode: Int, task: any WKURLSchemeTask, url: URL?) {
        Self.completeError(registry: taskRegistry, statusCode: statusCode, task: task, url: url)
    }

    private static func completeData(
        registry: ActiveSchemeTaskRegistry,
        data: Data,
        mimeType: String,
        task: any WKURLSchemeTask,
        url: URL
    ) {
        guard registry.claimIfActive(task) else { return }
        let headers: [String: String] = [
            "Content-Type": mimeType,
            "Content-Length": "\(data.count)",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
            // Prevent script execution even if SVG is navigated directly
            "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'"
        ]
        if let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) {
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        } else {
            task.didFailWithError(URLError(.cannotLoadFromNetwork))
        }
    }

    private static func completeError(
        registry: ActiveSchemeTaskRegistry,
        statusCode: Int,
        task: any WKURLSchemeTask,
        url: URL?
    ) {
        guard registry.claimIfActive(task) else { return }
        if let url,
           let response = HTTPURLResponse(
               url: url,
               statusCode: statusCode,
               httpVersion: "HTTP/1.1",
               headerFields: ["Content-Type": "text/plain"]
           ) {
            task.didReceive(response)
            task.didFinish()
        } else {
            task.didFailWithError(URLError(.fileDoesNotExist))
        }
    }
}
