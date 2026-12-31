import Foundation
import Security

struct MCPEnvelope: Codable {
    let token: UUID
    let call: MCPCall
}

/// One reader and one writer. Retained across callbacks so shutdown never races fd reuse.
final class MCPChannel: Sendable {
    let fd: Int32

    init(_ fd: Int32, timeout: Int) {
        self.fd = fd
        var one: Int32 = 1
        var interval = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &interval, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &interval, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    deinit { close(fd) }
    func disconnect() { shutdown(fd, SHUT_RDWR) }

    // Check the kernel's audit token, not a PID supplied by the host. Both processes
    // are modes of the same signed executable, including in local ad-hoc builds.
    func verifiedPeer() -> pid_t? {
        var uid = uid_t.max, gid = gid_t.max
        var audit = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: audit))
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &audit, &size) == 0,
              size == MemoryLayout.size(ofValue: audit) else { return nil }
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: audit) { Data($0) }]
        var peer: SecCode?, own: SecCode?
        let flags = SecCSFlags()
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, flags, &peer) == errSecSuccess,
              SecCodeCopySelf(flags, &own) == errSecSuccess, let peer, let own,
              SecCodeCheckValidity(peer, flags, nil) == errSecSuccess,
              let expected = signature(own), signature(peer) == expected else { return nil }
        return pid_t(bitPattern: audit.val.5)
    }

    private func signature(_ code: SecCode) -> Data? {
        var identity: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &identity) == errSecSuccess, let identity,
              SecCodeCopySigningInformation(identity, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    }

    func sendFrame<T: Encodable>(_ value: T) -> Bool {
        guard let data = try? JSONEncoder().encode(value), data.count <= 65536 else { return false }
        var size = UInt32(data.count).bigEndian
        var frame = withUnsafeBytes(of: &size) { Data($0) }
        frame.append(data)
        // Never wait on a client that isn't draining its socket. Partial writes close the session.
        return frame.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) == $0.count }
    }

    func receiveFrame<T: Decodable>(_ type: T.Type) -> T? {
        var size: UInt32 = 0
        guard recv(fd, &size, 4, MSG_WAITALL) == 4, (1...65536).contains(size.bigEndian) else { return nil }
        var data = Data(count: Int(size.bigEndian))
        guard data.withUnsafeMutableBytes({ recv(fd, $0.baseAddress, $0.count, MSG_WAITALL) }) == data.count else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

struct MCPEndpoint: Sendable {
    let directory: String
    var path: String { directory + "/stdio.sock" }

    init(fixture: UUID? = nil) {
        directory = "/private/tmp/paste-mcp-\(geteuid())" + (fixture.map { "-\($0)" } ?? "")
    }

    private func privateDirectory() -> Bool {
        var info = stat()
        return lstat(directory, &info) == 0 && info.st_uid == geteuid() &&
            info.st_mode & S_IFMT == S_IFDIR && info.st_mode & 0o777 == 0o700
    }

    private func openSocket(server: Bool) -> Int32? {
        guard privateDirectory() else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let length = socklen_t(MemoryLayout.size(ofValue: addr))
        addr.sun_len = UInt8(length)
        guard path.utf8CString.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8CString.map { UInt8(bitPattern: $0) }) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                server ? Darwin.bind(fd, $0, length) : Darwin.connect(fd, $0, length)
            }
        }
        guard result == 0 else { close(fd); return nil }
        return fd
    }

    func client() -> MCPChannel? {
        guard let fd = openSocket(server: false) else { return nil }
        let channel = MCPChannel(fd, timeout: 55)
        guard channel.verifiedPeer() != nil else { return nil }
        return channel
    }

    @MainActor
    func listenForClients(_ acceptClient: @escaping @MainActor (MCPChannel) -> Void) -> DispatchSourceRead? {
        guard mkdir(directory, 0o700) == 0 || errno == EEXIST, privateDirectory() else { return nil }
        let lock = open(directory, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard lock >= 0 else { return nil }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { close(lock); return nil }
        unlink(path)
        guard let fd = openSocket(server: true) else { close(lock); return nil }
        guard chmod(path, 0o600) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, listen(fd, 8) == 0 else {
            close(fd); unlink(path); close(lock); return nil
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler {
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            _ = fcntl(peer, F_SETFL, 0)
            acceptClient(MCPChannel(peer, timeout: 300))
        }
        source.setCancelHandler { close(fd); unlink(path); close(lock) }
        source.resume()
        return source
    }
}

struct MCPStdio {
    let endpoint: MCPEndpoint
    private var channel: MCPChannel?
    private var token: UUID?

    init(endpoint: MCPEndpoint) { self.endpoint = endpoint }

    private mutating func invoke(_ request: MCPCall) -> MCPResult {
        if channel == nil {
            guard let connection = endpoint.client(), let credential = connection.receiveFrame(UUID.self) else {
                return MCPResult(error: "paste_not_running_or_disabled", enabled: false, authorized: false)
            }
            channel = connection
            token = credential
        }
        guard let channel, let token, channel.sendFrame(MCPEnvelope(token: token, call: request)),
              let result = channel.receiveFrame(MCPResult.self) else {
            self.channel = nil
            self.token = nil
            return MCPResult(error: "disconnected", authorized: false)
        }
        if (result.authorized == false && result.error != nil) || result.error == "rate_limited" {
            self.channel = nil
            self.token = nil
        }
        return result
    }

    mutating func run() {
        var rpc = MCPProtocol()
        var line = Data()
        var bytes = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return }
            for byte in bytes.prefix(count) {
                guard byte == 10 else {
                    guard line.count < 65536 else { return }
                    line.append(byte)
                    continue
                }
                if var response = rpc.respond(line, call: { invoke($0) }) {
                    response.append(10)
                    do { try FileHandle.standardOutput.write(contentsOf: response) } catch { return }
                }
                line.removeAll(keepingCapacity: true)
            }
        }
    }
}
