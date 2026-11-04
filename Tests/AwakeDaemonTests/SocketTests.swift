import AwakeCore
import AwakeDaemon
import Foundation
import Testing

@Test func serveRoundTripAndSocketMode() throws {
    let directory = "/tmp/awake-sock-\(UUID().uuidString)"
    let socket = directory + "/awake.sock"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let server = try AwakeServer(locations: AwakeLocations(directory: URL(fileURLWithPath: directory), socketPath: socket))
    try server.startForTests()
    defer { server.stopForTests() }

    #expect(posixModeBits(socket) == 0o600)
    let created = try retry {
        try transact(.create(CreateCommand(owner: "cli", reason: "m0", display: true, mode: .duration(seconds: 120))), socket: socket)
    }
    let outcome = try decodeCreate(created)
    #expect(outcome.hold.reason == "m0")
    #expect(outcome.hold.display)

    let statusData = try transact(.status, socket: socket)
    let status = try decodeStatus(statusData)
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

@Test func refusesADifferentProtocolVersion() throws {
    let directory = "/tmp/awake-ver-\(UUID().uuidString)"
    let socket = directory + "/awake.sock"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let server = try AwakeServer(locations: AwakeLocations(directory: URL(fileURLWithPath: directory), socketPath: socket))
    try server.startForTests()
    defer { server.stopForTests() }
    let body = Data(#"{"version":99,"op":"status"}"#.utf8)
    let response = try retry { try awakeTransact(body, socketPath: socket) }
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

private func retry<T>(_ body: () throws -> T) throws -> T {
    var last: Error?
    for _ in 0..<50 {
        do {
            return try body()
        } catch {
            last = error
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
    throw last ?? AwakeFailure.daemonUnavailable("timed out waiting for awake serve")
}
