import AwakeCore
import AwakeDaemon
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Test func differentUserIsRejected() throws {
    #expect(peerIsAllowed(peerUID: 10, daemonUID: 10))
    #expect(!peerIsAllowed(peerUID: 10, daemonUID: 11))

    let directory = "/tmp/awake-uid-\(UUID().uuidString)"
    let socket = directory + "/awake.sock"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let peer = PeerCredential(uid: 10, pid: 20, processPath: "/tmp/other", processStart: "1.000000")
    let server = try AwakeServer(
        locations: AwakeLocations(directory: URL(fileURLWithPath: directory), socketPath: socket),
        peers: FixedPeerAuthenticator(peer: peer, daemonUID: 11)
    )
    try server.startForTests()
    defer { server.stopForTests() }
    let failure = #expect(throws: AwakeFailure.self) {
        try retry {
            try awakeTransact(
                try encodeRequest(.status),
                socketPath: socket
            )
        }
    }
    #expect(failure?.code == "daemon_unavailable")
}

@Test func restartDropsExpiredLeaseAndKeepsTheRemainder() throws {
    let directory = "/tmp/awake-restart-\(UUID().uuidString)"
    let socket = directory + "/awake.sock"
    let state = URL(fileURLWithPath: directory).appendingPathComponent("state.json")
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let server = try AwakeServer(locations: AwakeLocations(directory: URL(fileURLWithPath: directory), socketPath: socket))
    try server.startForTests()
    let selfPid = Int32(ProcessInfo.processInfo.processIdentifier)
    _ = try retry {
        try awakeTransact(
            try encodeRequest(.create(CreateCommand(owner: "cli", reason: "stays", mode: .duration(seconds: 7200)))),
            socketPath: socket
        )
    }
    _ = try awakeTransact(
        try encodeRequest(.create(CreateCommand(
            owner: "cli",
            reason: "heartbeat",
            mode: .duration(seconds: 7200),
            leaseSeconds: 5,
            watchPid: selfPid
        ))),
        socketPath: socket
    )
    server.stopForTests()
    let saved = try String(contentsOf: state, encoding: .utf8)
    #expect(saved.contains("heartbeat"))
    #expect(saved.contains("stays"))
    Thread.sleep(forTimeInterval: 6)
    #expect(processStillAlive(selfPid))

    let restarted = try AwakeServer(locations: AwakeLocations(directory: URL(fileURLWithPath: directory), socketPath: socket))
    try restarted.startForTests()
    defer { restarted.stopForTests() }
    let status = try decodeStatus(try retry {
        try awakeTransact(try encodeRequest(.status), socketPath: socket)
    })
    #expect(status.holds.map(\.reason) == ["stays"])
    #expect(status.effective.keepingSystemAwake)
    #expect(processStillAlive(selfPid))
}

@Test func heartbeatExpiresWhileTheWatchedProcessIsAlive() throws {
    let directory = "/tmp/awake-lease-\(UUID().uuidString)"
    let socket = directory + "/awake.sock"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let server = try AwakeServer(locations: AwakeLocations(directory: URL(fileURLWithPath: directory), socketPath: socket))
    try server.startForTests()
    defer { server.stopForTests() }
    let selfPid = Int32(ProcessInfo.processInfo.processIdentifier)
    _ = try retry {
        try awakeTransact(
            try encodeRequest(.create(CreateCommand(
                owner: "cli",
                reason: "leased",
                mode: .duration(seconds: 7200),
                leaseSeconds: 1,
                watchPid: selfPid
            ))),
            socketPath: socket
        )
    }
    Thread.sleep(forTimeInterval: 3)
    let status = try decodeStatus(try awakeTransact(try encodeRequest(.status), socketPath: socket))
    #expect(status.holds.isEmpty)
    #expect(!status.effective.keepingSystemAwake)
    #expect(processStillAlive(selfPid))
}

@Test func fortyEightHoursIsClampedAtTheSocket() throws {
    let directory = "/tmp/awake-clamp-\(UUID().uuidString)"
    let socket = directory + "/awake.sock"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let server = try AwakeServer(locations: AwakeLocations(directory: URL(fileURLWithPath: directory), socketPath: socket))
    try server.startForTests()
    defer { server.stopForTests() }
    let outcome = try decodeCreate(try retry {
        try awakeTransact(
            try encodeRequest(.create(CreateCommand(owner: "cli", reason: "long", mode: .duration(seconds: 48 * 3600)))),
            socketPath: socket
        )
    })
    #expect(outcome.hold.clamped)
    #expect(outcome.warnings.contains("clamped to 12h"))
    let remaining = try #require(outcome.hold.hardExpiresAt).timeIntervalSinceNow
    #expect(remaining <= TimeInterval(Policy.absoluteMaxSeconds) + 2)
    #expect(remaining > TimeInterval(Policy.absoluteMaxSeconds) - 5)
}

@Test func launchAgentPlistIsAUserAgent() throws {
    let plist = try String(contentsOf: repoFile("App/Awake/Library/LaunchAgents/com.willcraig.awake.daemon.plist"), encoding: .utf8)
    #expect(plist.contains("<string>\(LaunchAgentContract.label)</string>"))
    #expect(plist.contains("<string>\(LaunchAgentContract.program)</string>"))
    #expect(plist.contains("<key>RunAtLoad</key>"))
    #expect(plist.contains("<key>KeepAlive</key>"))
    #expect(plist.contains("<integer>10</integer>"))
    #expect(plist.contains("<string>Aqua</string>"))
    #expect(!plist.contains("disablesleep"))
    #expect(!plist.contains("<string>root</string>"))
    #expect(shouldKickstartDaemon(.enabled))
    #expect(!shouldKickstartDaemon(.notRegistered))
    #expect(!shouldKickstartDaemon(.requiresApproval))
    #expect(!shouldKickstartDaemon(.notFound))
}

@Test func testsDoNotRegisterALaunchAgent() throws {
    let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let files = try FileManager.default.subpathsOfDirectory(atPath: tests.path).filter { $0.hasSuffix(".swift") }
    let service = "SMApp" + "Service"
    for relative in files {
        let text = try String(contentsOf: tests.appendingPathComponent(relative), encoding: .utf8)
        #expect(!text.contains(service))
    }
}

private func processStillAlive(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0
}

private func repoFile(_ relative: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(relative)
}

private func retry<T>(_ body: () throws -> T) throws -> T {
    var last: Error?
    for _ in 0..<50 {
        do { return try body() } catch {
            last = error
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
    throw last ?? AwakeFailure.daemonUnavailable("timed out waiting for awake serve")
}
