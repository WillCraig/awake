import AwakeCore
import AwakeDaemon
import AwakeTestSupport
import Foundation
import Testing

@Test func serveRoundTripAndSocketMode() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let socket = daemon.locations.socketPath

    #expect(posixModeBits(socket) == 0o600)
    let created = try retrying {
        try transact(.create(CreateCommand(owner: "cli", reason: "m0", display: true, mode: .duration(seconds: 120))), socket: socket)
    }
    let outcome = try decodeCreate(created)
    #expect(outcome.hold.reason == "m0")
    #expect(outcome.hold.display)

    var status = try decodeStatus(try transact(.status, socket: socket))
    _ = try waitUntil(timeout: 2) {
        status = try decodeStatus(try transact(.status, socket: socket))
        return status.daemon.socketPath == socket
            && status.effective.keepingSystemAwake
            && status.effective.keepingDisplayAwake
            && status.holds.count == 1
    }
    #expect(status.daemon.socketPath == socket)
    #expect(status.effective.keepingSystemAwake)
    #expect(status.effective.keepingDisplayAwake)
    #expect(status.daemon.launchAgent == "not_registered")
    #expect(status.holds.count == 1)

    let released = try transact(.release(.owner("cli")), socket: socket)
    #expect(try decodeRelease(released).count == 1)
    let after = try decodeStatus(try transact(.status, socket: socket))
    #expect(after.holds.isEmpty)
    #expect(!after.effective.keepingSystemAwake)

    let missing = try transact(.release(.id(UUID())), socket: socket)
    let failure = decodeFailure(missing)
    #expect(failure?.code == "hold_not_found")
}

@Test func menuHoldRoundTripStaysInteractiveAndReleasesByOwner() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let socket = daemon.locations.socketPath
    let created = try retrying {
        try transact(
            .create(CreateCommand(
                owner: "menu",
                reason: "menu: 24h",
                interactive: true,
                display: true,
                mode: .duration(seconds: 24 * 3600)
            )),
            socket: socket
        )
    }
    let outcome = try decodeCreate(created)
    #expect(outcome.hold.interactive)
    #expect(outcome.hold.clamped == false)
    let hard = try #require(outcome.hold.hardExpiresAt)
    let span = hard.timeIntervalSince(outcome.hold.createdAt)
    #expect(abs(span - TimeInterval(24 * 3600)) < 2)

    let dark = try decodeHoldResponse(try transact(.setDisplay(id: outcome.hold.id, enabled: false), socket: socket))
    #expect(dark.display == false)
    #expect(dark.hardExpiresAt == outcome.hold.hardExpiresAt)
    var status = try decodeStatus(try transact(.status, socket: socket))
    #expect(status.holds.map(\.reason) == ["menu: 24h"])
    #expect(status.effective.keepingSystemAwake)
    #expect(!status.effective.keepingDisplayAwake)

    let released = try decodeRelease(try transact(.release(.owner("menu")), socket: socket))
    #expect(released == [outcome.hold.id])
    status = try decodeStatus(try transact(.status, socket: socket))
    #expect(status.holds.isEmpty)
}

@Test func refusesADifferentProtocolVersion() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let socket = daemon.locations.socketPath
    let body = Data(#"{"version":99,"op":"status"}"#.utf8)
    let response = try retrying { try awakeTransact(body, socketPath: socket) }
    #expect(decodeFailure(response)?.code == "usage")
}

@Test func ownProcessLookupSeesThisTest() {
    let snapshot = SystemProcessTable().process(pid: Int32(ProcessInfo.processInfo.processIdentifier))
    #expect(snapshot?.alive == true)
    #expect(snapshot?.path.isEmpty == false)
    #expect(snapshot?.start.isEmpty == false)
}

private func transact(_ request: ClientRequest, socket: String) throws -> Data {
    try awakeTransact(try encodeRequest(request), socketPath: socket)
}
