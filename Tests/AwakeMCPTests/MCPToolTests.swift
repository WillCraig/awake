import AwakeCore
import AwakeMCP
import AwakeTestSupport
import Foundation
import Testing

@Test func detachFalseWatchesTheCaller() throws {
    let now = Date()
    let zone = TimeZone(secondsFromGMT: 0)!
    let command = try makeCreateCommand(
        CreateHoldInput(owner: "cursor", reason: "running UI tests", mode: "duration", duration: "2m"),
        callerPid: 4242,
        now: now,
        timeZone: zone
    )
    #expect(command.interactive == false)
    #expect(command.display == false)
    #expect(command.watchPid == 4242)
    if case .duration(let seconds) = command.mode {
        #expect(seconds == 120)
    } else {
        Issue.record("expected duration")
    }
}

@Test func detachTrueDoesNotWatchTheCaller() throws {
    let command = try makeCreateCommand(
        CreateHoldInput(owner: "cursor", reason: "overnight", mode: "indefinite", detach: true),
        callerPid: 4242,
        now: Date(),
        timeZone: .current
    )
    #expect(command.watchPid == nil)
    #expect(command.mode == .indefinite)
}

@Test func releaseHoldHasNoAllAndChecksOwner() throws {
    let mine = hold(owner: "cursor", creator: 7)
    let theirs = hold(owner: "cli", creator: 99)
    #expect(throws: AwakeFailure.self) {
        try planMCPRelease(holds: [mine], callerPid: 7, id: nil, owner: nil, rejectsAll: true)
    }
    let mismatch = #expect(throws: AwakeFailure.self) {
        try planMCPRelease(holds: [theirs], callerPid: 7, id: theirs.id, owner: nil, rejectsAll: false)
    }
    #expect(mismatch?.code == "owner_mismatch")
    let matched = try planMCPRelease(holds: [theirs], callerPid: 7, id: theirs.id, owner: "cli", rejectsAll: false)
    #expect(matched == [theirs.id])
    let own = try planMCPRelease(holds: [mine], callerPid: 7, id: mine.id, owner: nil, rejectsAll: false)
    #expect(own == [mine.id])
    let wrongOwner = #expect(throws: AwakeFailure.self) {
        try planMCPRelease(holds: [mine], callerPid: 7, id: mine.id, owner: "cli", rejectsAll: false)
    }
    #expect(wrongOwner?.code == "owner_mismatch")
}

@Test func productLookupIgnoresTheToolchainAndHonorsTheOverride() {
    let toolchain = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm"
    #expect(productDirectory(fromBundlePath: toolchain) == nil)
    #expect(productDirectory(fromBundlePath: "/tmp/awake/.build/debug/awakePackageTests.xctest") == "/tmp/awake/.build/debug")
    #expect(productDirectory(fromBundlePath: "/tmp/awake/.build/debug/awakePackageTests.xctest/Contents/MacOS") == "/tmp/awake/.build/debug")

    let fallbacks = buildProductFallbacks(name: "awake-mcp", start: URL(fileURLWithPath: #filePath))
    #expect(fallbacks.contains { $0.hasSuffix(".build/debug/awake-mcp") })
    #expect(fallbacks.contains { $0.hasSuffix(".build/out/Products/Debug/awake-mcp") })
}

@Test func childEnvironmentDoesNotMutateTheProcess() {
    let before = ProcessInfo.processInfo.environment["AWAKE_SOCKET"]
    let locations = makeIsolatedLocations()
    let child = childEnvironment(locations: locations, base: ["AWAKE_SOCKET": "/tmp/shared.sock", "PATH": "/bin"])
    #expect(child["AWAKE_SOCKET"] == locations.socketPath)
    #expect(child["AWAKE_STATE_DIR"] == locations.directory.path)
    #expect(child["AWAKE_OWNER"] == nil)
    #expect(child["PATH"] == "/bin")
    #expect(ProcessInfo.processInfo.environment["AWAKE_SOCKET"] == before)
}

@Test func skillNamesTheFourTools() throws {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("skills/awake/SKILL.md")
    let text = try String(contentsOf: url, encoding: .utf8)
    for name in AwakeMCP.toolNames {
        #expect(text.contains("`\(name)`"))
    }
    #expect(text.contains("There is no \"release all\" tool."))
}

private func hold(owner: String, creator: Int32) -> Hold {
    Hold(
        id: UUID(),
        owner: owner,
        reason: "work",
        state: .active,
        interactive: false,
        mode: .indefinite,
        display: false,
        createdAt: Date(),
        hardExpiresAt: Date().addingTimeInterval(3600),
        lease: .none,
        liveness: [.hardTTL],
        watchPid: nil,
        watchPidStart: nil,
        creatorPid: creator,
        creatorPidStart: "1.000000",
        creatorProcess: "awake-mcp",
        clamped: false
    )
}
