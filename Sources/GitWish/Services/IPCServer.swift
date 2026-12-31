import Foundation
import Darwin

/// Lightweight local Unix domain socket JSON-lines server hosted by the GitWish GUI.
final class IPCServer: @unchecked Sendable {
    typealias RequestHandler = @Sendable (IPCRequest) async -> IPCResponse

    let socketURL: URL

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var isStopped = false
    private let acceptQueue = DispatchQueue(label: "dev.wishworks.gitwish.ipc.accept", qos: .utility)

    init(socketURL: URL = IPCProtocol.defaultSocketURL()) {
        self.socketURL = socketURL
    }

    deinit {
        stop()
    }

    func start(handler: @escaping RequestHandler) throws {
        lock.lock()
        defer { lock.unlock() }

        guard listenFD < 0 else { return }
        isStopped = false

        let path = socketURL.path
        let parentDir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        // Remove stale socket file if present.
        if FileManager.default.fileExists(atPath: path) {
            unlink(path)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCClientError.connectionFailed(String(cString: strerror(errno)))
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxPathLen else {
            close(fd)
            throw IPCClientError.invalidSocketPath(path)
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { dest in
                for (index, byte) in pathBytes.enumerated() {
                    dest[index] = byte
                }
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let msg = String(cString: strerror(errno))
            close(fd)
            throw IPCClientError.connectionFailed("bind failed: \(msg)")
        }

        // Restrict socket permissions to the current user only.
        chmod(path, 0o600)

        guard listen(fd, 16) == 0 else {
            let msg = String(cString: strerror(errno))
            close(fd)
            unlink(path)
            throw IPCClientError.connectionFailed("listen failed: \(msg)")
        }

        self.listenFD = fd

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd, handler: handler)
        }
    }

    func stop() {
        lock.lock()
        guard !isStopped || listenFD >= 0 else {
            lock.unlock()
            return
        }
        isStopped = true
        let fd = listenFD
        listenFD = -1
        lock.unlock()

        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        unlink(socketURL.path)
    }

    private func acceptLoop(listenFD: Int32, handler: @escaping RequestHandler) {
        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    accept(listenFD, sa, &clientLen)
                }
            }
            if clientFD < 0 {
                let err = errno
                lock.lock()
                let stopped = isStopped
                lock.unlock()
                if stopped || err == EBADF || err == EINVAL {
                    break
                }
                if err == EINTR {
                    continue
                }
                continue
            }

            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            DispatchQueue.global(qos: .userInitiated).async {
                Self.handleClient(clientFD: clientFD, handler: handler)
            }
        }
    }

    private static func handleClient(clientFD: Int32, handler: @escaping RequestHandler) {
        guard let lineData = readLine(fd: clientFD, maxBytes: 4 * 1024 * 1024) else {
            close(clientFD)
            return
        }

        let request: IPCRequest
        do {
            request = try JSONDecoder().decode(IPCRequest.self, from: lineData)
        } catch {
            let errResponse = IPCResponse.failure(id: "invalid", error: "无法解析 IPC 请求：\(error.localizedDescription)")
            writeResponse(errResponse, to: clientFD)
            close(clientFD)
            return
        }

        Task {
            let response = await handler(request)
            writeResponse(response, to: clientFD)
            close(clientFD)
        }
    }

    private static func writeResponse(_ response: IPCResponse, to fd: Int32) {
        guard var data = try? JSONEncoder().encode(response) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    break
                }
                totalWritten += written
            }
        }
    }

    private static func readLine(fd: Int32, maxBytes: Int) -> Data? {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while result.count < maxBytes {
            let bytesRead = Darwin.read(fd, &buffer, buffer.count)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if bytesRead == 0 {
                break
            }
            if let newlineIdx = buffer[..<bytesRead].firstIndex(of: 0x0A) {
                result.append(contentsOf: buffer[..<newlineIdx])
                return result
            }
            result.append(contentsOf: buffer[..<bytesRead])
        }
        return result.isEmpty ? nil : result
    }
}
