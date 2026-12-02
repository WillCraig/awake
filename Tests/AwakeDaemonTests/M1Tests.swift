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

@Test func rapidRequestsSurviveALeaseSweep() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let socket = daemon.locations.socketPath
    let selfPid = Int32(ProcessInfo.processInfo.processIdentifier)
    _ = try retrying {
        try awakeTransact(
            try encodeRequest(.create(CreateCommand(
                owner: "lease",
                reason: "short",
                mode: .duration(seconds: 30),
                leaseSeconds: 1,
                watchPid: selfPid
            ))),
            socketPath: socket
        )
    }

    let failures = FailureList()
    let group = DispatchGroup()
    for _ in 0..<4 {
        group.enter()
        Thread {
            defer { group.leave() }
            for _ in 0..<50 {
                do {
                    _ = try awakeTransact(try encodeRequest(.status), socketPath: socket)
                    let created = try decodeCreate(try awakeTransact(
                        try encodeRequest(.create(CreateCommand(owner: "churn", reason: "blip", mode: .duration(seconds: 30)))),
                        socketPath: socket
                    ))
                    _ = try awakeTransact(try encodeRequest(.release(.id(created.hold.id))), socketPath: socket)
                } catch {
                    failures.add(String(describing: error))
                }
            }
        }.start()
    }
    group.wait()
    #expect(failures.values.isEmpty)

    let dropped = try waitUntil(timeout: 5) {
        let status = try decodeStatus(try awakeTransact(try encodeRequest(.status), socketPath: socket))
        return !status.holds.contains { $0.owner == "lease" }
    }
    #expect(dropped)
    #expect(processStillAlive(selfPid))
}

@Test func rejectedPeerCloseDoesNotDropAnotherSocket() throws {
    let good = try IsolatedDaemon()
    defer { good.cleanup() }
    let peer = PeerCredential(uid: 10, pid: 20, processPath: "/tmp/other", processStart: "1.000000")
    let bad = try IsolatedDaemon(peers: FixedPeerAuthenticator(peer: peer, daemonUID: 11))
    defer { bad.cleanup() }

    let goodSocket = good.locations.socketPath
    let badSocket = bad.locations.socketPath
    let failures = FailureList()
    let group = DispatchGroup()
    for _ in 0..<8 {
        group.enter()
        Thread {
            defer { group.leave() }
            for _ in 0..<400 {
                do {
                    _ = try awakeTransact(try encodeRequest(.status), socketPath: goodSocket)
                } catch {
                    failures.add(String(describing: error))
                }
            }
        }.start()
    }
    for _ in 0..<400 {
        _ = try? awakeTransact(try encodeRequest(.status), socketPath: badSocket)
    }
    group.wait()
    #expect(failures.values.isEmpty)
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

@Test func bundledDaemonPlistUsesBundleProgram() throws {
    let url = repoFile("App/Awake/Library/LaunchAgents/\(LaunchAgentContract.fileName)")
    let data = try Data(contentsOf: url)
    let decoded = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    let root = try #require(decoded as? [String: Any])
    #expect(root["Label"] as? String == LaunchAgentContract.label)
    #expect(root["BundleProgram"] as? String == "Contents/MacOS/awake-daemon")
    #expect(root["BundleProgram"] as? String == LaunchAgentContract.program)
    #expect(root["RunAtLoad"] as? Bool == true)
    #expect(root["KeepAlive"] as? Bool == true)
    #expect(root["ThrottleInterval"] as? Int == 10)
    #expect(root["LimitLoadToSessionType"] as? String == "Aqua")
    if root["ProgramArguments"] != nil {
        let arguments = try #require(root["ProgramArguments"] as? [String])
        for argument in arguments where argument.contains("/") {
            #expect(argument.hasPrefix("/"))
        }
    }
}

@Test func kickstartOnlyTargetsTheDefaultLaunchAgentSocket() {
    let defaultSocket = "/tmp/awake-default-\(UUID().uuidString)/awake.sock"
    let isolatedSocket = "/tmp/awake-isolated-\(UUID().uuidString)/awake.sock"

    #expect(shouldKickstartSocket(defaultSocket, defaultSocketPath: defaultSocket, environment: [:]))
    #expect(!shouldKickstartSocket(isolatedSocket, defaultSocketPath: defaultSocket, environment: [:]))
    #expect(!shouldKickstartSocket(defaultSocket, defaultSocketPath: defaultSocket, environment: ["AWAKE_NO_KICKSTART": "1"]))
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

private final class FailureList: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func add(_ item: String) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return items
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
