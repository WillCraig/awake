import AwakeAssertions
import AwakeCore
import CPlatform
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

func ignoreBrokenPipes() {
    awake_ignore_sigpipe()
}

func streamSocketType() -> Int32 {
    #if canImport(Glibc)
    Int32(SOCK_STREAM.rawValue)
    #else
    SOCK_STREAM
    #endif
}

func writeSunPath(_ path: String, to addr: inout sockaddr_un) throws {
    let bytes = Array(path.utf8) + [0]
    let capacity = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count <= capacity else {
        throw AwakeFailure.usage("socket path is too long")
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for index in 0..<raw.count {
            raw[index] = 0
        }
        raw.copyBytes(from: bytes)
    }
}

func makeAddress(_ path: String) throws -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    #if os(macOS)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    #endif
    try writeSunPath(path, to: &addr)
    return addr
}

func unixSocketAccepts(_ path: String) -> Bool {
    guard FileManager.default.fileExists(atPath: path) else { return false }
    let fd = socket(AF_UNIX, streamSocketType(), 0)
    if fd < 0 { return false }
    defer { close(fd) }
    guard var addr = try? makeAddress(path) else { return false }
    let rc = withUnsafePointer(to: &addr) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
            connect(fd, sap, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    return rc == 0
}

func bindUnixSocket(_ path: String) throws -> Int32 {
    ignoreBrokenPipes()
    if unixSocketAccepts(path) {
        throw AwakeFailure.usage("awake serve is already running at \(path)")
    }
    _ = path.withCString { unlink($0) }
    let fd = socket(AF_UNIX, streamSocketType(), 0)
    if fd < 0 {
        throw AwakeFailure.usage("could not open a socket")
    }
    var addr = try makeAddress(path)
    let bound = withUnsafePointer(to: &addr) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
            bind(fd, sap, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if bound != 0 {
        close(fd)
        throw AwakeFailure.usage("could not bind \(path)")
    }
    if listen(fd, 16) != 0 {
        close(fd)
        throw AwakeFailure.usage("could not listen on \(path)")
    }
    let modeSet = path.withCString { chmod($0, mode_t(0o600)) }
    if modeSet != 0 {
        close(fd)
        throw AwakeFailure.usage("could not set permissions on \(path)")
    }
    return fd
}

func connectUnixSocket(_ path: String) throws -> Int32 {
    ignoreBrokenPipes()
    let fd = socket(AF_UNIX, streamSocketType(), 0)
    if fd < 0 {
        throw AwakeFailure.daemonUnavailable("could not open a socket")
    }
    var addr = try makeAddress(path)
    let rc = withUnsafePointer(to: &addr) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
            connect(fd, sap, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if rc != 0 {
        let error = errno
        close(fd)
        if error == ENOENT || error == ECONNREFUSED {
            throw AwakeFailure.daemonUnavailable("awake serve is not running")
        }
        throw AwakeFailure.daemonUnavailable("could not connect to \(path)")
    }
    return fd
}

func setReceiveTimeout(_ fd: Int32, seconds: Int) {
    var timeout = timeval(tv_sec: time_t(seconds), tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
}

func writeAll(_ fd: Int32, data: Data) throws {
    try data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var written = 0
        while written < data.count {
            let (n, err) = readOrWriteErrno { write(fd, base.advanced(by: written), data.count - written) }
            if n < 0 {
                if err == EINTR { continue }
                throw AwakeFailure.daemonUnavailable("could not write to awake serve")
            }
            if n == 0 {
                throw AwakeFailure.daemonUnavailable("could not write to awake serve")
            }
            written += n
        }
    }
}

func readLine(_ fd: Int32, limit: Int = 1_000_000) throws -> Data {
    var buffer = Data()
    var byte = [UInt8](repeating: 0, count: 4096)
    while !buffer.contains(10) {
        let (n, err) = byte.withUnsafeMutableBytes { raw -> (Int, Int32) in
            guard let base = raw.baseAddress else { return (-1, EINVAL) }
            return readOrWriteErrno { read(fd, base, raw.count) }
        }
        if n == 0 {
            // A real peer close leaves errno alone. Darwin can report a
            // receive timeout as a zero-length read with EAGAIN; that is
            // not EOF, and treating it as one drops a live request.
            if err == EINTR { continue }
            if err == EAGAIN || err == EWOULDBLOCK || err == ETIMEDOUT {
                throw AwakeFailure.daemonUnavailable("could not read from awake serve")
            }
            break
        }
        if n < 0 {
            if err == EINTR { continue }
            throw AwakeFailure.daemonUnavailable("could not read from awake serve")
        }
        buffer.append(byte, count: n)
        if buffer.count > limit {
            throw AwakeFailure.usage("request is too large")
        }
    }
    if let newline = buffer.firstIndex(of: 10) {
        return buffer.prefix(upTo: newline)
    }
    return buffer
}

private func readOrWriteErrno(_ body: () -> Int) -> (Int, Int32) {
    errno = 0
    let n = body()
    return (n, errno)
}

public func awakeTransactOrKickstart(_ request: Data, socketPath: String) throws -> Data {
    do {
        return try awakeTransact(request, socketPath: socketPath)
    } catch let failure as AwakeFailure where failure.code == "daemon_unavailable" {
        guard shouldKickstartSocket(socketPath) else {
            throw failure
        }
        guard shouldKickstartDaemon(makeLaunchAgentController().currentStatus()) else {
            throw failure
        }
        try makeDaemonKickstarter().kickstart()
        let deadline = Date().addingTimeInterval(5)
        var last = failure
        while Date() < deadline {
            do {
                return try awakeTransact(request, socketPath: socketPath)
            } catch let retry as AwakeFailure {
                last = retry
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        throw last
    }
}

public func awakeTransact(_ request: Data, socketPath: String) throws -> Data {
    let fd = try connectUnixSocket(socketPath)
    defer { close(fd) }
    setReceiveTimeout(fd, seconds: 10)
    var line = request
    if line.last != 10 {
        line.append(10)
    }
    try writeAll(fd, data: line)
    let response = try readLine(fd)
    if response.isEmpty {
        throw AwakeFailure.daemonUnavailable("awake serve closed the connection")
    }
    return response
}

public protocol PeerAuthenticating: Sendable {
    var daemonUID: UInt32 { get }
    func credential(for fd: Int32) -> PeerCredential?
}

public struct SystemPeerAuthenticator: PeerAuthenticating {
    public init() {}

    public var daemonUID: UInt32 { UInt32(getuid()) }

    public func credential(for fd: Int32) -> PeerCredential? {
        peerOf(fd, processes: SystemProcessTable())
    }
}

public struct FixedPeerAuthenticator: PeerAuthenticating {
    public var peer: PeerCredential
    public var daemonUID: UInt32

    public init(peer: PeerCredential, daemonUID: UInt32) {
        self.peer = peer
        self.daemonUID = daemonUID
    }

    public func credential(for fd: Int32) -> PeerCredential? { peer }
}

func peerOf(_ fd: Int32, processes: SystemProcessTable) -> PeerCredential? {
    var uid: UInt32 = 0
    var pid: Int32 = 0
    if awake_peer_credential(fd, &uid, &pid) != 0 {
        return nil
    }
    let snapshot = processes.process(pid: pid)
    return PeerCredential(
        uid: uid,
        pid: pid,
        processPath: snapshot?.path ?? "",
        processStart: snapshot?.start ?? "0.000000"
    )
}

func stringFromCChars(_ chars: [CChar]) -> String {
    let bytes = chars.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
}

public struct SystemProcessTable: ProcessTable {
    public init() {}

    public func process(pid: Int32) -> ProcessSnapshot? {
        var alive: Int32 = 0
        var sec: Int64 = 0
        var usec: Int64 = 0
        var path = [CChar](repeating: 0, count: 4096)
        let rc = path.withUnsafeMutableBufferPointer { buffer -> Int32 in
            awake_proc_lookup(pid, &alive, &sec, &usec, buffer.baseAddress, Int32(buffer.count))
        }
        if rc != 0 { return nil }
        return ProcessSnapshot(
            alive: alive != 0,
            start: formatProcessStart(sec: sec, usec: usec),
            path: stringFromCChars(path)
        )
    }
}

public struct EmptyAppListing: AppListing {
    public init() {}

    public func runningApplications() -> [ListedApp] { [] }

    public func systemKnowsBundleIdentifier(_ bundleIdentifier: String) -> Bool { false }
}

public func makePowerBackend() -> any PowerAssertionBackend {
    #if canImport(IOKit)
    return IOKitPowerAssertionBackend()
    #else
    return InMemoryPowerAssertionBackend()
    #endif
}
