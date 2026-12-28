import Foundation
import Darwin

public enum IPCClientError: LocalizedError, Equatable, Sendable {
    case socketNotFound(String)
    case connectionFailed(String)
    case invalidSocketPath(String)
    case timeout
    case protocolError(String)
    case serverError(String)

    public var isGUIUnavailable: Bool {
        switch self {
        case .socketNotFound, .connectionFailed:
            return true
        case .invalidSocketPath, .timeout, .protocolError, .serverError:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case let .socketNotFound(path):
            return "未检测到运行中的 VibeGit GUI（socket 不存在：\(path)）"
        case let .connectionFailed(reason):
            return "无法连接到 VibeGit GUI：\(reason)"
        case let .invalidSocketPath(path):
            return "IPC socket 路径过长或无效：\(path)"
        case .timeout:
            return "等待 VibeGit GUI 响应超时"
        case let .protocolError(reason):
            return "IPC 协议错误：\(reason)"
        case let .serverError(reason):
            return reason
        }
    }
}

public struct IPCClient: Sendable {
    public let socketURL: URL
    public let timeoutSeconds: TimeInterval

    public init(
        socketURL: URL = IPCProtocol.defaultSocketURL(),
        timeoutSeconds: TimeInterval = 5.0
    ) {
        self.socketURL = socketURL
        self.timeoutSeconds = timeoutSeconds
    }

    public func send(_ command: IPCCommand, requestID: String? = nil) throws -> IPCPayload {
        let resolvedRequestID = requestID
            ?? ProcessInfo.processInfo.environment[IPCProtocol.envRequestIDKey]
            ?? UUID().uuidString

        let path = socketURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            throw IPCClientError.socketNotFound(path)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCClientError.connectionFailed(String(cString: strerror(errno)))
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(
            tv_sec: Int(max(1, timeoutSeconds)),
            tv_usec: __darwin_suseconds_t((timeoutSeconds - floor(timeoutSeconds)) * 1_000_000)
        )
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxPathLen else {
            throw IPCClientError.invalidSocketPath(path)
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { dest in
                for (index, byte) in pathBytes.enumerated() {
                    dest[index] = byte
                }
            }
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            throw IPCClientError.connectionFailed(String(cString: strerror(errno)))
        }

        let request = IPCRequest(id: resolvedRequestID, command: command)
        var encoded: Data
        do {
            encoded = try JSONEncoder().encode(request)
        } catch {
            throw IPCClientError.protocolError("请求编码失败：\(error.localizedDescription)")
        }
        encoded.append(0x0A) // newline delimiter

        try writeAll(fd: fd, data: encoded)
        let responseLine = try readLine(fd: fd, maxBytes: IPCProtocol.maxMessageBytes)

        let response: IPCResponse
        do {
            response = try JSONDecoder().decode(IPCResponse.self, from: responseLine)
        } catch {
            throw IPCClientError.protocolError("响应解析失败：\(error.localizedDescription)")
        }

        guard response.ok else {
            throw IPCClientError.serverError(response.error ?? "GUI 返回未知错误")
        }
        guard let payload = response.payload else {
            throw IPCClientError.protocolError("GUI 响应缺少 payload")
        }
        return payload
    }

    private func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        throw IPCClientError.timeout
                    }
                    throw IPCClientError.connectionFailed(String(cString: strerror(errno)))
                }
                totalWritten += written
            }
        }
    }

    private func readLine(fd: Int32, maxBytes: Int) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while result.count < maxBytes {
            let bytesRead = Darwin.read(fd, &buffer, buffer.count)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    throw IPCClientError.timeout
                }
                throw IPCClientError.connectionFailed(String(cString: strerror(errno)))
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
        guard !result.isEmpty else {
            throw IPCClientError.protocolError("GUI 未返回数据")
        }
        return result
    }
}
