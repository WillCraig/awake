import AwakeCore
import Foundation
import Testing
@testable import awake

@Test func leaseFlagWithoutAValueBecomesSixtySeconds() {
    let args = normalizeLeaseArguments(["on", "--lease", "--for", "2h", "--reason", "rendering"])
    #expect(args == ["on", "--lease", "60s", "--for", "2h", "--reason", "rendering"])
    let explicit = normalizeLeaseArguments(["on", "--lease", "30s", "--reason", "rendering", "--for", "1h"])
    #expect(explicit == ["on", "--lease", "30s", "--reason", "rendering", "--for", "1h"])
}

@Test func parsesOnOffAndStatus() throws {
    let on = try #require(try Awake.parseAsRoot(["on", "--for", "2h", "--reason", "rendering", "--display"]) as? On)
    #expect(on.duration == "2h")
    #expect(on.reason == "rendering")
    #expect(on.display)

    let until = try #require(try Awake.parseAsRoot(["on", "--until", "18:00", "--reason", "build"]) as? On)
    #expect(until.until == "18:00")
    #expect(until.display == false)

    let off = try #require(try Awake.parseAsRoot(["off", "--all"]) as? Off)
    #expect(off.all)

    let status = try #require(try Awake.parseAsRoot(["status", "--json"]) as? Status)
    #expect(status.global.json)

    let serve = try #require(try Awake.parseAsRoot(["serve", "--socket", "/tmp/awake.sock"]) as? Serve)
    #expect(serve.global.socket == "/tmp/awake.sock")

    #expect(try Awake.parseAsRoot(["install"]) is Install)
    #expect(try Awake.parseAsRoot(["uninstall"]) is Uninstall)
}

@Test func locationsFollowTheEnvironment() {
    let home = URL(fileURLWithPath: "/Users/will")
    let fromEnv = resolveLocations(
        socketFlag: nil,
        environment: ["AWAKE_STATE_DIR": "/tmp/awake-state", "AWAKE_SOCKET": "/tmp/awake-state/custom.sock"],
        home: home
    )
    #expect(fromEnv.socketPath == "/tmp/awake-state/custom.sock")
    #expect(fromEnv.directory.path == "/tmp/awake-state")

    let flag = resolveLocations(socketFlag: "/tmp/other.sock", environment: [:], home: home)
    #expect(flag.socketPath == "/tmp/other.sock")
}
