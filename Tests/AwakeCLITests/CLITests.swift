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

@Test func emptyStatusNamesTheDaemonList() throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let status = StatusDocument(
        ok: true,
        version: 1,
        daemon: DaemonIdentity(pid: 1, version: "0.0.0", startedAt: now, socketPath: "/tmp/awake.sock"),
        assertions: AssertionReport(
            preventUserIdleSystemSleep: AssertionFace(active: false, id: nil),
            preventUserIdleDisplaySleep: AssertionFace(active: false, id: nil)
        ),
        effective: EffectiveStatus(
            keepingSystemAwake: false,
            keepingDisplayAwake: false,
            holdCount: 0,
            earliestHardExpiry: nil
        ),
        holds: []
    )
    #expect(renderStatus(status, now: now) == "Nothing in the daemon list is holding this Mac awake.\n")
    let data = try encodeStatus(status, timeZone: TimeZone(secondsFromGMT: 0)!)
    let text = String(decoding: data, as: UTF8.self)
    #expect(!text.contains("daemon list"))
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect((object["holds"] as? [Any])?.isEmpty == true)
    #expect(object["ok"] as? Bool == true)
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
