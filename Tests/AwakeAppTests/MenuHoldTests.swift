import AwakeApp
import AwakeCore
import Foundation
import Testing

private let zone = TimeZone(identifier: "America/New_York")!

private func date(_ hour: Int, _ minute: Int, day: Int = 4) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
}

private func clock(at wall: Date) -> ManualClock {
    ManualClock(AwakeTime(wall: wall, monotonic: 10_000, timeZone: zone))
}

private func peer() -> PeerCredential {
    PeerCredential(uid: 1, pid: 4, processPath: "/Applications/Awake.app/Contents/MacOS/AwakeMenuBar", processStart: "1.000000")
}

private func makeEngine(clock manual: ManualClock, apps: FakeApps = FakeApps()) throws -> HoldEngine {
    try HoldEngine(
        backend: InMemoryPowerAssertionBackend(),
        processes: FakeProcesses(),
        files: ScriptedFiles(),
        apps: apps,
        store: nil,
        clock: manual,
        identity: DaemonIdentity(pid: 7, version: "0.0.0", startedAt: manual.time.wall, socketPath: "/tmp/awake.sock")
    )
}

@Test func menuDurationsStayInteractiveAndUnclamped() throws {
    let now = date(14, 0)
    let manual = clock(at: now)
    let engine = try makeEngine(clock: manual)
    let caller = peer()

    let five = try menuHoldCommand(request: .hours(5), display: true, now: now, timeZone: zone)
    let eight = try menuHoldCommand(request: .hours(8), display: false, now: now, timeZone: zone)
    let day = try menuHoldCommand(request: .duration(hours: 24, minutes: 0), display: true, now: now, timeZone: zone)
    let forever = try menuHoldCommand(request: .indefinite, display: true, now: now, timeZone: zone)
    #expect(five.interactive && eight.interactive && day.interactive && forever.interactive)
    #expect(five.owner == menuHoldOwner)
    #expect(eight.reason == "menu: 8h")
    #expect(day.reason == "menu: 24h")

    let fiveHold = try engine.create(five, peer: caller).hold
    let eightHold = try engine.create(eight, peer: caller).hold
    let dayHold = try engine.create(day, peer: caller).hold
    let foreverHold = try engine.create(forever, peer: caller).hold

    #expect(fiveHold.hardExpiresAt == now.addingTimeInterval(5 * 3600))
    #expect(fiveHold.clamped == false)
    #expect(eightHold.hardExpiresAt == now.addingTimeInterval(8 * 3600))
    #expect(eightHold.clamped == false)
    #expect(dayHold.hardExpiresAt == now.addingTimeInterval(24 * 3600))
    #expect(dayHold.clamped == false)
    #expect(foreverHold.hardExpiresAt == nil)
    #expect(foreverHold.clamped == false)
    #expect(foreverHold.interactive)

    let agentDay = try engine.create(
        CreateCommand(owner: "cli", reason: "render", display: false, mode: .duration(seconds: 24 * 3600)),
        peer: caller
    ).hold
    #expect(agentDay.clamped)
    #expect(agentDay.hardExpiresAt == now.addingTimeInterval(TimeInterval(Policy.absoluteMaxSeconds)))

    #expect(throws: AwakeFailure.self) {
        try menuHoldCommand(request: .duration(hours: 25, minutes: 0), display: false, now: now, timeZone: zone)
    }
}

@Test func menuHoldIsOnTheDaemonAndSurvivesQuit() throws {
    let now = date(14, 0)
    let manual = clock(at: now)
    let engine = try makeEngine(clock: manual)
    let transport = EngineTransport(engine: engine, peer: peer())

    let started = try startMenuHold(request: .hours(8), display: true, now: now, timeZone: zone, transport: transport)
    guard case .daemon(let hold) = started else {
        Issue.record("menu session should be a daemon hold")
        return
    }
    #expect(hold.owner == menuHoldOwner)
    #expect(hold.interactive)
    #expect(hold.reason == "menu: 8h")
    #expect(engine.status().holds.map(\.id) == [hold.id])
    #expect(engine.status().effective.keepingSystemAwake)
    #expect(engine.status().effective.keepingDisplayAwake)
    #expect(menuQuitAction(daemonOwnsAssertion: true) == .leaveDaemonHold)
    #expect(engine.status().holds.count == 1)

    let stopped = try stopMenuSession(daemonHoldID: nil, transport: transport)
    #expect(stopped == .endLocal)
    #expect(engine.status().holds.count == 1)

    let released = try stopMenuSession(daemonHoldID: hold.id, transport: transport)
    #expect(released == .releasedDaemon)
    #expect(engine.status().holds.isEmpty)
    #expect(!engine.status().effective.keepingSystemAwake)
}

@Test func awakeOffReleasesTheMenuHoldByOwnerOrAll() throws {
    let now = date(9, 0)
    let manual = clock(at: now)
    let engine = try makeEngine(clock: manual)
    let transport = EngineTransport(engine: engine, peer: peer())
    _ = try startMenuHold(request: .indefinite, display: false, now: now, timeZone: zone, transport: transport)
    _ = try engine.create(
        CreateCommand(owner: "cli", reason: "rendering", mode: .duration(seconds: 3600)),
        peer: peer()
    )
    let status = engine.status()
    #expect(status.holds.map(\.owner).sorted() == ["cli", "menu"])
    #expect(adoptedMenuHold(in: status.holds)?.reason == "menu: indefinitely")

    let menuOnly = try engine.release(.owner(menuHoldOwner))
    #expect(menuOnly.count == 1)
    #expect(engine.status().holds.map(\.owner) == ["cli"])

    _ = try startMenuHold(request: .minutes(15), display: false, now: now, timeZone: zone, transport: transport)
    let all = try engine.release(.all)
    #expect(all.count == 2)
    #expect(engine.status().holds.isEmpty)
}

@Test func replacingAMenuHoldLeavesOneInteractiveSession() throws {
    let now = date(14, 0)
    let manual = clock(at: now)
    let engine = try makeEngine(clock: manual)
    let transport = EngineTransport(engine: engine, peer: peer())
    _ = try startMenuHold(request: .indefinite, display: true, now: now, timeZone: zone, transport: transport)
    let replacement = try startMenuHold(request: .hours(5), display: false, now: now, timeZone: zone, transport: transport)
    guard case .daemon(let hold) = replacement else {
        Issue.record("replacement should stay on the daemon")
        return
    }
    #expect(engine.status().holds.map(\.id) == [hold.id])
    #expect(hold.reason == "menu: 5h")
    #expect(hold.display == false)
    #expect(engine.status().effective.keepingSystemAwake)
    #expect(!engine.status().effective.keepingDisplayAwake)
}

@Test func displayToggleUpdatesTheDaemonHold() throws {
    let now = date(14, 0)
    let manual = clock(at: now)
    let engine = try makeEngine(clock: manual)
    let transport = EngineTransport(engine: engine, peer: peer())
    guard case .daemon(let hold) = try startMenuHold(request: .indefinite, display: true, now: now, timeZone: zone, transport: transport) else {
        Issue.record("expected a daemon hold")
        return
    }
    let dark = try transport.setDisplay(id: hold.id, enabled: false)
    #expect(dark.display == false)
    #expect(dark.hardExpiresAt == nil)
    #expect(engine.status().effective.keepingSystemAwake)
    #expect(!engine.status().effective.keepingDisplayAwake)
    let lit = try transport.setDisplay(id: dark.id, enabled: true)
    #expect(lit.display)
    #expect(engine.status().effective.keepingDisplayAwake)
}

@Test func daemonDownKeepsALocalSessionAndQuitEndsIt() throws {
    let now = date(14, 0)
    let transport = UnavailableTransport()
    let started = try startMenuHold(request: .hours(8), display: true, now: now, timeZone: zone, transport: transport)
    #expect(started == .local)
    #expect(transport.creates == 1)
    #expect(menuQuitAction(daemonOwnsAssertion: false) == .endLocalSession)
}

@Test func aRefusedReplacementKeepsTheExistingMenuHold() throws {
    let now = date(14, 0)
    let manual = clock(at: now)
    let engine = try makeEngine(clock: manual)
    let transport = EngineTransport(engine: engine, peer: peer())
    _ = try startMenuHold(request: .indefinite, display: true, now: now, timeZone: zone, transport: transport)
    #expect(throws: AwakeFailure.self) {
        try startMenuHold(
            request: .whileFile(path: "/", settleSeconds: Policy.defaultSettleSeconds),
            display: false,
            now: now,
            timeZone: zone,
            transport: transport
        )
    }
    #expect(engine.status().holds.map(\.reason) == ["menu: indefinitely"])
}

@Test func aRefusedMenuHoldDoesNotFallBackToLocal() throws {
    let now = date(14, 0)
    let transport = RefusingTransport()
    #expect(throws: AwakeFailure.self) {
        try startMenuHold(request: .indefinite, display: false, now: now, timeZone: zone, transport: transport)
    }
    #expect(transport.creates == 1)
}

@Test func menuSessionProjectsTheDaemonHold() throws {
    let now = date(14, 22)
    let manual = clock(at: now)
    let engine = try makeEngine(clock: manual)
    let command = try menuHoldCommand(request: .until(hour: 18, minute: 0), display: false, now: now, timeZone: zone)
    let hold = try engine.create(command, peer: peer()).hold
    let session = menuSession(from: hold)
    #expect(sessionStatusTitle(session, now: now, timeZone: zone) == "Until 18:00")
    #expect(hold.interactive)
    #expect(hold.hardExpiresAt == date(18, 0))
    #expect(hold.clamped == false)

    let wire = try decodeRequest(try encodeRequest(.create(command), timeZone: zone))
    guard case .create(let decoded) = wire else {
        Issue.record("create did not round-trip")
        return
    }
    #expect(decoded.interactive)
    #expect(decoded.owner == menuHoldOwner)
    if case .until(let when, _) = decoded.mode {
        #expect(when == date(18, 0))
    } else {
        Issue.record("until mode did not round-trip")
    }

    let display = try decodeRequest(try encodeRequest(.setDisplay(id: hold.id, enabled: true)))
    guard case .setDisplay(let id, let enabled) = display else {
        Issue.record("display update did not round-trip")
        return
    }
    #expect(id == hold.id)
    #expect(enabled)
}

private final class EngineTransport: MenuHoldTransport, @unchecked Sendable {
    let engine: HoldEngine
    let peer: PeerCredential

    init(engine: HoldEngine, peer: PeerCredential) {
        self.engine = engine
        self.peer = peer
    }

    func create(_ command: CreateCommand) throws -> Hold {
        try engine.create(command, peer: peer).hold
    }

    func release(_ selector: ReleaseSelector) throws {
        _ = try engine.release(selector)
    }

    func setDisplay(id: UUID, enabled: Bool) throws -> Hold {
        try engine.setDisplay(id: id, enabled: enabled)
    }

    func currentHolds() throws -> [Hold] {
        engine.status().holds
    }
}

private final class UnavailableTransport: MenuHoldTransport, @unchecked Sendable {
    var creates = 0

    func create(_ command: CreateCommand) throws -> Hold {
        creates += 1
        throw AwakeFailure.daemonUnavailable("awake serve is not running")
    }

    func release(_ selector: ReleaseSelector) throws {
        throw AwakeFailure.daemonUnavailable("awake serve is not running")
    }

    func setDisplay(id: UUID, enabled: Bool) throws -> Hold {
        throw AwakeFailure.daemonUnavailable("awake serve is not running")
    }

    func currentHolds() throws -> [Hold] {
        throw AwakeFailure.daemonUnavailable("awake serve is not running")
    }
}

private final class RefusingTransport: MenuHoldTransport, @unchecked Sendable {
    var creates = 0

    func create(_ command: CreateCommand) throws -> Hold {
        creates += 1
        throw AwakeFailure.policy("refusing to watch /")
    }

    func release(_ selector: ReleaseSelector) throws {}

    func setDisplay(id: UUID, enabled: Bool) throws -> Hold {
        throw AwakeFailure.holdNotFound("missing")
    }

    func currentHolds() throws -> [Hold] { [] }
}

private final class FakeProcesses: ProcessTable, @unchecked Sendable {
    func process(pid: Int32) -> ProcessSnapshot? { nil }
}

private final class ScriptedFiles: FileProber, @unchecked Sendable {
    func probe(path: String) -> FileProbe { .missing }
}

private final class FakeApps: AppListing, @unchecked Sendable {
    func runningApplications() -> [ListedApp] { [] }
    func systemKnowsBundleIdentifier(_ bundleIdentifier: String) -> Bool { false }
}
