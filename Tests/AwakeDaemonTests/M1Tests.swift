import AwakeCore
import AwakeDaemon
import AwakeTestSupport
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

    let peer = PeerCredential(uid: 10, pid: 20, processPath: "/tmp/other", processStart: "1.000000")
    let daemon = try IsolatedDaemon(peers: FixedPeerAuthenticator(peer: peer, daemonUID: 11))
    defer { daemon.cleanup() }
    let failure = #expect(throws: AwakeFailure.self) {
        try retrying {
            try awakeTransact(try encodeRequest(.status), socketPath: daemon.locations.socketPath)
        }
    }
    #expect(failure?.code == "daemon_unavailable")
}

@Test func restartDropsExpiredLeaseAndKeepsTheRemainder() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let socket = daemon.locations.socketPath
    let state = daemon.locations.directory.appendingPathComponent("state.json")
    let selfPid = Int32(ProcessInfo.processInfo.processIdentifier)
    _ = try retrying {
        try awakeTransact(
            try encodeRequest(.create(CreateCommand(owner: "cli", reason: "stays", mode: .duration(seconds: 7200)))),
            socketPath: socket
        )
    }
    let leased = try decodeCreate(try awakeTransact(
        try encodeRequest(.create(CreateCommand(
            owner: "cli",
            reason: "heartbeat",
            mode: .duration(seconds: 7200),
            leaseSeconds: 5,
            watchPid: selfPid
        ))),
        socketPath: socket
    ))
    daemon.stop()
    let saved = try String(contentsOf: state, encoding: .utf8)
    #expect(saved.contains("heartbeat"))
    #expect(saved.contains("stays"))
    let expiry = try #require(leased.hold.lease.expiresAt)
    let expired = waitUntil(timeout: 30) { Date() > expiry.addingTimeInterval(0.25) }
    #expect(expired)
    #expect(processStillAlive(selfPid))

    let restarted = try AwakeServer(
        locations: daemon.locations,
        backend: InMemoryPowerAssertionBackend()
    )
    try restarted.startForTests()
    defer { restarted.stopForTests() }
    let status = try decodeStatus(try retrying {
        try awakeTransact(try encodeRequest(.status), socketPath: socket)
    })
    #expect(status.holds.map(\.reason) == ["stays"])
    #expect(status.effective.keepingSystemAwake)
    #expect(processStillAlive(selfPid))
}

@Test func heartbeatExpiresWhileTheWatchedProcessIsAlive() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let socket = daemon.locations.socketPath
    let selfPid = Int32(ProcessInfo.processInfo.processIdentifier)
    _ = try retrying {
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
    let dropped = try waitUntil(timeout: 10) {
        let status = try decodeStatus(try awakeTransact(try encodeRequest(.status), socketPath: socket))
        return status.holds.isEmpty && !status.effective.keepingSystemAwake
    }
    #expect(dropped)
    #expect(processStillAlive(selfPid))
}

@Test func fortyEightHoursIsClampedAtTheSocket() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let outcome = try decodeCreate(try retrying {
        try awakeTransact(
            try encodeRequest(.create(CreateCommand(owner: "cli", reason: "long", mode: .duration(seconds: 48 * 3600)))),
            socketPath: daemon.locations.socketPath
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
