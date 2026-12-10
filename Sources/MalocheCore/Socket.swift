import Foundation

public enum SocketError: Error, Equatable {
    /// Another server still answers on the path.
    case inUse
    /// No server at the path, the app is not running.
    case notListening
    case pathTooLong
    case system(String, Int32)
}

/// A Unix socket only the user can open: each connection sends one request line and gets one answer line.
/// Connections are served on their own threads, never in the cooperative pool, which waiting callers may fill.
public final class SocketServer: @unchecked Sendable {
    private let path: String
    private let handler: @Sendable (Data) -> Data
    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var stopped = false

    /// `handler` runs on the connection's thread and may block it.
    public init(path: String, handler: @escaping @Sendable (Data) -> Data) {
        self.path = path
        self.handler = handler
    }

    /// Replaces a socket left by a run that ended without stopping, never one that still answers.
    public func start() throws {
        let address = try UnixSocket.address(path)
        try FileManager.default.createDirectory(
            at: URL(filePath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: path) {
            if UnixSocket.answers(address) { throw SocketError.inUse }
            unlink(path)
        }
        let fd = try UnixSocket.make()
        guard UnixSocket.bind(fd, address) == 0 else { throw UnixSocket.fail("bind", closing: fd) }
        guard chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
            unlink(path)
            throw UnixSocket.fail("listen", closing: fd)
        }
        lock.withLock {
            descriptor = fd
            stopped = false
        }
        Thread { [self] in serve(fd) }.start()
    }

    public func stop() {
        guard close() else { return }
        unlink(path)
    }

    /// Ends like a crash, the socket file stays behind.
    func abandon() {
        close()
    }

    @discardableResult
    private func close() -> Bool {
        let fd = lock.withLock {
            defer {
                descriptor = -1
                stopped = true
            }
            return descriptor
        }
        guard fd >= 0 else { return false }
        Darwin.close(fd)
        return true
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func serve(_ fd: Int32) {
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while !isStopped {
            // a closed descriptor does not wake a blocked accept, polling checks the stop flag in between
            guard poll(&ready, 1, 250) > 0, !isStopped else { continue }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            let handler = handler
            Thread { Self.answer(client, handler: handler) }.start()
        }
    }

    /// A slow or silent client only holds up its own thread, for at most five seconds in all.
    private static func answer(_ client: Int32, handler: @Sendable (Data) -> Data) {
        defer { Darwin.close(client) }
        UnixSocket.configure(client, timeout: 5)
        guard let line = UnixSocket.readLine(client, limit: 1 << 16, until: .now + 5) else { return }
        UnixSocket.write(client, handler(line) + Data([0x0A]))
    }
}

public enum SocketClient {
    /// Sends one request line and waits for the answer line on a dispatch thread, so callers in the cooperative pool
    /// never block it.
    public static func send(_ line: Data, to path: String, timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try sendBlocking(line, to: path, timeout: timeout) })
            }
        }
    }

    static func sendBlocking(_ line: Data, to path: String, timeout: TimeInterval) throws -> Data {
        let address = try UnixSocket.address(path)
        let fd = try UnixSocket.make()
        defer { Darwin.close(fd) }
        UnixSocket.configure(fd, timeout: timeout)
        guard UnixSocket.connect(fd, address) == 0 else {
            throw errno == ENOENT || errno == ECONNREFUSED ? SocketError.notListening : .system("connect", errno)
        }
        guard UnixSocket.write(fd, line + Data([0x0A])) else { throw SocketError.system("write", errno) }
        guard let answer = UnixSocket.readLine(fd, limit: 1 << 26, until: .now + timeout) else {
            throw SocketError.system("read", errno)
        }
        return answer
    }
}

public enum SocketPath {
    /// Next to the database, where the system does not clean up; a home too long for a socket address falls back to
    /// the per-user temporary folder.
    public static func path(bundleIdentifier: String, applicationSupport: URL = .applicationSupportDirectory) -> String
    {
        let path = applicationSupport.appending(path: bundleIdentifier, directoryHint: .isDirectory)
            .appending(path: "maloche.sock").path(percentEncoded: false)
        return path.utf8.count < 104 ? path : temporaryPath(bundleIdentifier: bundleIdentifier)
    }

    static func temporaryPath(bundleIdentifier: String) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let folder =
            length > 0
            ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            : NSTemporaryDirectory()
        return URL(filePath: folder, directoryHint: .isDirectory).appending(path: "\(bundleIdentifier).sock").path
    }
}

enum UnixSocket {
    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw SocketError.pathTooLong }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    static func make() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    static func fail(_ call: String, closing fd: Int32) -> SocketError {
        let error = SocketError.system(call, errno)
        Darwin.close(fd)
        return error
    }

    static func bind(_ fd: Int32, _ address: sockaddr_un) -> Int32 {
        var address = address
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    static func connect(_ fd: Int32, _ address: sockaddr_un) -> Int32 {
        var address = address
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    /// Whether a server still accepts connections at the address.
    static func answers(_ address: sockaddr_un) -> Bool {
        guard let fd = try? make() else { return false }
        defer { Darwin.close(fd) }
        return connect(fd, address) == 0
    }

    static func configure(_ fd: Int32, timeout: TimeInterval) {
        var time = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - timeout.rounded(.down)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    @discardableResult
    static func write(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    /// Up to the first newline or the end, nil when nothing came, the read failed, `deadline` passed or the line is
    /// longer than `limit`.
    static func readLine(_ fd: Int32, limit: Int, until deadline: Date) -> Data? {
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while line.count <= limit {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else {
                errno = EAGAIN
                return nil
            }
            let polled = poll(&ready, 1, Int32(min(left * 1000, 60_000).rounded(.up)))
            if polled < 0, errno == EINTR { continue }
            guard polled > 0 else { return nil }
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            guard count > 0 else { return line.isEmpty ? nil : line }
            if let newline = chunk[..<count].firstIndex(of: 0x0A) {
                return line + chunk[..<newline]
            }
            line.append(contentsOf: chunk[..<count])
        }
        return nil
    }
}
