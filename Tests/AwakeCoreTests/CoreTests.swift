import AwakeCore
import Foundation
import Testing

private let zone = TimeZone(identifier: "America/New_York")!

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

private func clockAtDefault() -> ManualClock {
    clock(at: date(2026, 11, 4, 14, 0))
}

private func clock(at wall: Date, monotonic: TimeInterval = 1_000) -> ManualClock {
    ManualClock(AwakeTime(wall: wall, monotonic: monotonic, timeZone: zone))
}

@Test func durationGrammar() throws {
    #expect(try parseDuration("2h") == 7200)
    #expect(try parseDuration("90m") == 5400)
    #expect(try parseDuration("1h30m") == 5400)
    #expect(try parseDuration("45s") == 45)
    #expect(try parseDuration("1h30m15s") == 5415)
    #expect(throws: AwakeFailure.self) { try parseDuration("2") }
    #expect(throws: AwakeFailure.self) { try parseDuration("0s") }
    #expect(throws: AwakeFailure.self) { try parseDuration("") }
    #expect(throws: AwakeFailure.self) { try parseDuration("30m1h") }
}

@Test func untilClockRollsAndISODoesNot() throws {
    let afternoon = date(2026, 11, 4, 14, 22)
    let later = try parseUntil("18:00", now: afternoon, timeZone: zone)
    #expect(later.rolledToNextDay == false)
    #expect(later.date == date(2026, 11, 4, 18, 0))

    let evening = date(2026, 11, 4, 19, 0)
    let rolled = try parseUntil("18:00", now: evening, timeZone: zone)
    #expect(rolled.rolledToNextDay == true)
    #expect(rolled.date == date(2026, 11, 5, 18, 0))

    let exact = try parseUntil("18:00:00", now: date(2026, 11, 4, 18, 0), timeZone: zone)
    #expect(exact.rolledToNextDay == true)

    let iso = try parseUntil("2026-11-05T18:00:00-05:00", now: evening, timeZone: zone)
    #expect(iso.rolledToNextDay == false)
    #expect(iso.date == date(2026, 11, 5, 18, 0))
    #expect(throws: AwakeFailure.self) {
        try parseUntil("2026-11-03T18:00:00-05:00", now: evening, timeZone: zone)
    }
}

@Test func isoOffsetRoundTrip() {
    let wall = date(2026, 11, 4, 16, 22)
    let text = ISOOffset.format(wall, timeZone: zone)
    #expect(text == "2026-11-04T16:22:00-05:00")
    #expect(ISOOffset.parse(text) == wall)
    #expect(ISOOffset.parse("2026-11-04T21:22:00Z") == wall)
}

@Test func clampCapsLongRequestsAndKeepsShortOnes() throws {
    let now = clock(at: date(2026, 11, 4, 14, 0)).time
    let halfHour = now.wall.addingTimeInterval(30 * 60)
    let short = try clampExpiry(now: now, interactive: false, requestedEnd: halfHour, hardMaxSeconds: nil)
    #expect(short.clamped == false)
    #expect(short.hardExpiresAt == halfHour)

    let twoDays = now.wall.addingTimeInterval(48 * 3600)
    let long = try clampExpiry(now: now, interactive: false, requestedEnd: twoDays, hardMaxSeconds: nil)
    #expect(long.clamped == true)
    #expect(long.hardExpiresAt == now.wall.addingTimeInterval(TimeInterval(Policy.absoluteMaxSeconds)))

    let indefinite = try clampExpiry(now: now, interactive: false, requestedEnd: nil, hardMaxSeconds: nil)
    #expect(indefinite.clamped == false)
    #expect(indefinite.appliedSeconds == Policy.defaultHardMaxSeconds)

    let hugeCeiling = try clampExpiry(now: now, interactive: false, requestedEnd: nil, hardMaxSeconds: 48 * 3600)
    #expect(hugeCeiling.clamped == true)
    #expect(hugeCeiling.appliedSeconds == Policy.absoluteMaxSeconds)

    let tighter = try clampExpiry(now: now, interactive: false, requestedEnd: now.wall.addingTimeInterval(2 * 3600), hardMaxSeconds: 3600)
    #expect(tighter.clamped == true)
    #expect(tighter.appliedSeconds == 3600)

    #expect(throws: AwakeFailure.self) {
        try clampExpiry(now: now, interactive: false, requestedEnd: nil, hardMaxSeconds: 0)
    }

    let menu = try clampExpiry(now: now, interactive: true, requestedEnd: nil, hardMaxSeconds: nil)
    #expect(menu.hardExpiresAt == nil)
    #expect(menu.clamped == false)

    var fractional = now
    fractional.wall = fractional.wall.addingTimeInterval(0.8)
    let clockTime = date(2026, 11, 4, 18, 0)
    let exact = try clampExpiry(now: fractional, interactive: false, requestedEnd: clockTime, hardMaxSeconds: nil)
    #expect(exact.clamped == false)
    #expect(exact.hardExpiresAt == clockTime)
}

@Test func mergeAssertionsFromTheLiveSet() {
    let now = date(2026, 11, 4, 14, 0)
    #expect(mergeAssertions(holds: []).system == nil)
    #expect(mergeAssertions(holds: []).display == nil)

    let system = makeHold(owner: "cli", reason: "rendering", display: false, expiry: now.addingTimeInterval(3600))
    let merged = mergeAssertions(holds: [system])
    #expect(merged.system?.details == "cli: rendering")
    #expect(merged.display == nil)
    #expect(merged.system?.expiresAt == system.hardExpiresAt)

    let display = makeHold(owner: "cursor", reason: "demo", display: true, expiry: now.addingTimeInterval(600))
    let both = mergeAssertions(holds: [system, display])
    #expect(both.system != nil)
    #expect(both.display?.details == "cursor: demo")
    #expect(both.system?.expiresAt == display.hardExpiresAt)

    let after = mergeAssertions(holds: [system])
    #expect(after.display == nil)
    #expect(after.system?.details == "cli: rendering")

    let forever = makeHold(owner: "will", reason: "reading", display: false, expiry: nil, interactive: true, mode: .indefinite)
    let mixed = mergeAssertions(holds: [forever, system])
    #expect(mixed.system?.expiresAt == nil)

    let noisy = (0..<20).map { _ in makeHold(owner: "cli", reason: String(repeating: "x", count: 40), display: false, expiry: now) }
    #expect(assertionDetails(noisy).count == Policy.detailsLimit)
}

@Test func renewDoesNotMoveTheHardExpiry() throws {
    let now = date(2026, 11, 4, 14, 0)
    var hold = makeHold(owner: "cli", reason: "job", display: false, expiry: now.addingTimeInterval(3600))
    hold.lease = Lease(required: true, seconds: 60, expiresAt: now.addingTimeInterval(60))
    let hard = hold.hardExpiresAt
    let renewed = renewLease(hold: hold, now: now.addingTimeInterval(30))
    #expect(renewed.changed)
    #expect(renewed.lease.expiresAt == now.addingTimeInterval(90))
    #expect(hard == hold.hardExpiresAt)

    let nearEnd = renewLease(hold: hold, now: now.addingTimeInterval(3590))
    #expect(nearEnd.lease.expiresAt == hard)

    hold.lease.required = false
    let untouched = renewLease(hold: hold, now: now.addingTimeInterval(10))
    #expect(untouched.changed == false)
}

@Test func pidReuseDoesNotCountAsTheSameProcess() {
    let watched = WatchedPid(pid: 42, start: "10.000000")
    #expect(pidStillMatches(watched, snapshot: ProcessSnapshot(alive: true, start: "10.000000", path: "/bin/sleep")))
    #expect(!pidStillMatches(watched, snapshot: ProcessSnapshot(alive: true, start: "99.000000", path: "/bin/other")))
    #expect(!pidStillMatches(watched, snapshot: ProcessSnapshot(alive: false, start: "10.000000", path: "")))
    #expect(!pidStillMatches(watched, snapshot: nil))
}

@Test func settleStateMachine() {
    let start = date(2026, 11, 4, 14, 0)
    var tracker = SettleTracker()
    let quiet = FileProbe(readable: true, exists: true, size: 10, mtime: 1)
    #expect(tracker.step(probe: quiet, now: start, settleSeconds: 30) == .keep)
    #expect(tracker.step(probe: quiet, now: start.addingTimeInterval(30), settleSeconds: 30) == .settled)

    tracker = SettleTracker()
    #expect(tracker.step(probe: quiet, now: start, settleSeconds: 30) == .keep)
    var grown = quiet
    grown.size = 20
    grown.mtime = 2
    #expect(tracker.step(probe: grown, now: start.addingTimeInterval(10), settleSeconds: 30) == .keep)
    #expect(tracker.step(probe: grown, now: start.addingTimeInterval(40), settleSeconds: 30) == .settled)

    tracker = SettleTracker()
    #expect(tracker.step(probe: quiet, now: start, settleSeconds: 30) == .keep)
    var vnode = quiet
    vnode.eventTick = 1
    #expect(tracker.step(probe: vnode, now: start.addingTimeInterval(5), settleSeconds: 30) == .keep)
    #expect(tracker.phase == .watching)

    tracker = SettleTracker()
    #expect(tracker.step(probe: quiet, now: start, settleSeconds: 30) == .keep)
    #expect(tracker.step(probe: .missing, now: start.addingTimeInterval(5), settleSeconds: 30) == .keep)
    let renamed = quiet
    #expect(tracker.step(probe: renamed, now: start.addingTimeInterval(12), settleSeconds: 30) == .keep)

    tracker = SettleTracker()
    #expect(tracker.step(probe: quiet, now: start, settleSeconds: 30) == .keep)
    #expect(tracker.step(probe: .missing, now: start.addingTimeInterval(1), settleSeconds: 30) == .keep)
    #expect(tracker.step(probe: .missing, now: start.addingTimeInterval(12), settleSeconds: 30) == .disappeared)

    tracker = SettleTracker()
    var partial = quiet
    partial.partialExists = true
    partial.partialSize = 4
    #expect(tracker.step(probe: partial, now: start, settleSeconds: 30) == .keep)
    #expect(tracker.step(probe: partial, now: start.addingTimeInterval(30), settleSeconds: 30) == .keep)
    partial.partialExists = false
    #expect(tracker.step(probe: partial, now: start.addingTimeInterval(30), settleSeconds: 30) == .settled)

    tracker = SettleTracker()
    #expect(tracker.step(probe: FileProbe(readable: false, exists: true), now: start, settleSeconds: 30) == .unreadable)
}

@Test func restartTable() {
    let now = date(2026, 11, 4, 14, 0)
    let live = makeHold(owner: "cli", reason: "job", display: false, expiry: now.addingTimeInterval(60))
    #expect(restartDecision(hold: live, now: now, processAlive: { _ in true }, appRunning: true, file: nil) == .keep)

    var expired = live
    expired.hardExpiresAt = now.addingTimeInterval(-1)
    #expect(restartDecision(hold: expired, now: now, processAlive: { _ in true }, appRunning: true, file: nil) == .drop)

    var leased = live
    leased.lease = Lease(required: true, seconds: 60, expiresAt: now.addingTimeInterval(-1))
    leased.liveness = [.heartbeat]
    #expect(restartDecision(hold: leased, now: now, processAlive: { _ in true }, appRunning: true, file: nil) == .drop)

    var pid = live
    pid.liveness = [.pid]
    pid.watchPid = 42
    pid.watchPidStart = "1.000000"
    #expect(restartDecision(hold: pid, now: now, processAlive: { _ in false }, appRunning: true, file: nil) == .drop)
    #expect(restartDecision(hold: pid, now: now, processAlive: { _ in true }, appRunning: true, file: nil) == .keep)

    var until = live
    until.mode = .until(until: now.addingTimeInterval(-5), rolledToNextDay: false)
    until.hardExpiresAt = nil
    #expect(restartDecision(hold: until, now: now, processAlive: { _ in true }, appRunning: true, file: nil) == .drop)

    var app = live
    app.mode = .whileApp(bundleId: "com.google.Chrome", appName: "Google Chrome", running: true)
    app.liveness = [.app]
    #expect(restartDecision(hold: app, now: now, processAlive: { _ in true }, appRunning: false, file: nil) == .drop)

    var file = live
    file.mode = .whileFile(path: "/tmp/video.dmg", settleSeconds: 30, phase: .watching, lastChangeAt: now.addingTimeInterval(-60))
    file.liveness = [.file]
    let quiet = FileRestartFact(missing: false, quietForFullWindow: true, unreadable: false)
    let missing = FileRestartFact(missing: true, quietForFullWindow: false, unreadable: false)
    let unreadable = FileRestartFact(missing: false, quietForFullWindow: false, unreadable: true)
    #expect(restartDecision(hold: file, now: now, processAlive: { _ in true }, appRunning: true, file: quiet) == .drop)
    #expect(restartDecision(hold: file, now: now, processAlive: { _ in true }, appRunning: true, file: missing) == .waiting)
    #expect(restartDecision(hold: file, now: now, processAlive: { _ in true }, appRunning: true, file: unreadable) == .degraded)

    var menu = live
    menu.interactive = true
    menu.mode = .indefinite
    menu.hardExpiresAt = nil
    menu.liveness = []
    #expect(restartDecision(hold: menu, now: now, processAlive: { _ in true }, appRunning: true, file: nil) == .keep)
}

@Test func mcpReleaseRule() {
    let hold = makeHold(owner: "cursor", reason: "tests", display: false, expiry: date(2026, 11, 4, 16, 0), creatorPid: 10)
    #expect(mcpReleaseDecision(hold: hold, callerPid: 10, owner: nil) == .allowed)
    #expect(mcpReleaseDecision(hold: hold, callerPid: 10, owner: "cursor") == .allowed)
    #expect(mcpReleaseDecision(hold: hold, callerPid: 99, owner: "cursor") == .allowed)
    #expect(mcpReleaseDecision(hold: hold, callerPid: 99, owner: nil) == .ownerMismatch)
    #expect(mcpReleaseDecision(hold: hold, callerPid: 99, owner: "cli") == .ownerMismatch)
    #expect(mcpReleaseDecision(hold: hold, callerPid: 10, owner: "cli") == .ownerMismatch)
    #expect(mcpReleaseDecision(hold: nil, callerPid: 10, owner: "cursor") == .notFound)
}

@Test func stateFileRoundTripPermissionsAndCorruption() throws {
    let directory = URL(fileURLWithPath: "/tmp/awake-state-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try StateStore(directory: directory)
    #expect(posixModeBits(directory.path) == 0o700)
    let now = date(2026, 11, 4, 14, 0)
    let hold = makeHold(owner: "cli", reason: "rendering", display: false, expiry: now.addingTimeInterval(3600))
    try store.save([hold], timeZone: zone)
    #expect(posixModeBits(store.fileURL.path) == 0o600)
    let loaded = store.load(now: now)
    #expect(loaded.count == 1)
    #expect(loaded[0].id == hold.id)
    #expect(loaded[0].reason == "rendering")
    if case .duration(let seconds, _) = loaded[0].mode {
        #expect(seconds == 3600)
    } else {
        Issue.record("mode was not duration")
    }

    try Data("not json".utf8).write(to: store.fileURL)
    let empty = store.load(now: now)
    #expect(empty.isEmpty)
    let broken = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    #expect(broken.contains { $0.lastPathComponent.hasPrefix("state.json.broken-") })
}

@Test func engineHoldsAssertionsUntilReleaseOrExpiry() throws {
    let backend = InMemoryPowerAssertionBackend()
    let processes = FakeProcesses()
    let now = date(2026, 11, 4, 14, 0)
    let manual = clock(at: now)
    let engine = try HoldEngine(
        backend: backend,
        processes: processes,
        files: ScriptedFiles(),
        apps: FakeApps(),
        store: nil,
        clock: manual,
        identity: DaemonIdentity(pid: 7, version: "0.0.0", startedAt: now, socketPath: "/tmp/awake.sock")
    )
    let peer = PeerCredential(uid: 1, pid: 8, processPath: "/usr/local/bin/awake", processStart: "1.000000")
    let created = try engine.create(
        CreateCommand(owner: "cli", reason: "rendering", mode: .duration(seconds: 1800)),
        peer: peer
    )
    #expect(created.hold.clamped == false)
    #expect(engine.status().effective.keepingSystemAwake)
    #expect(!engine.status().effective.keepingDisplayAwake)
    #expect(backend.userActivityCount == 0)
    #expect(backend.snapshot().count == 1)

    let shown = try engine.create(
        CreateCommand(owner: "cursor", reason: "demo", display: true, mode: .duration(seconds: 600)),
        peer: peer
    )
    #expect(backend.userActivityCount == 1)
    #expect(engine.status().effective.keepingDisplayAwake)
    #expect(engine.status().assertions.preventUserIdleDisplaySleep.active)

    let released = try engine.release(.id(shown.hold.id))
    #expect(released == [shown.hold.id])
    #expect(!engine.status().effective.keepingDisplayAwake)
    #expect(engine.status().effective.keepingSystemAwake)
    #expect(engine.status().assertions.preventUserIdleSystemSleep.active)
    #expect(!backend.userActivityHeld)

    _ = try engine.release(.owner("cli"))
    #expect(!engine.status().effective.keepingSystemAwake)
    #expect(backend.snapshot().isEmpty)

    let again = try engine.create(
        CreateCommand(owner: "cli", reason: "short", mode: .duration(seconds: 30)),
        peer: peer
    )
    manual.advance(10)
    manual.setWall(manual.time.wall.addingTimeInterval(-3600))
    manual.time.monotonic += 30
    let events = try engine.tick()
    #expect(events.contains { $0.id == again.hold.id && $0.state == .expired })
    #expect(engine.status().holds.isEmpty)
}

@Test func engineClampsLeasesPidsAndRefusesADeadAssertion() throws {
    let backend = InMemoryPowerAssertionBackend()
    let processes = FakeProcesses()
    processes.processes[42] = ProcessSnapshot(alive: true, start: "5.000000", path: "/bin/sleep")
    let now = date(2026, 11, 4, 14, 0)
    let manual = clock(at: now)
    let engine = try makeEngine(backend: backend, processes: processes, clock: manual)
    let peer = PeerCredential(uid: 1, pid: 9, processPath: "/tmp/awake-mcp", processStart: "2.000000")

    let clamped = try engine.create(
        CreateCommand(owner: "cli", reason: "overnight", mode: .duration(seconds: 48 * 3600)),
        peer: peer
    )
    #expect(clamped.hold.clamped)
    #expect(clamped.warnings.contains("clamped to 12h"))
    let applied = clamped.hold.hardExpiresAt!.timeIntervalSince(now)
    #expect(abs(applied - TimeInterval(Policy.absoluteMaxSeconds)) < 1)

    let leased = try engine.create(
        CreateCommand(owner: "cli", reason: "heartbeat", mode: .duration(seconds: 3600), leaseSeconds: 60, watchPid: 42),
        peer: peer
    )
    let hard = leased.hold.hardExpiresAt
    manual.advance(30)
    let renewed = try engine.heartbeat(id: leased.hold.id)
    #expect(renewed.hardExpiresAt == hard)
    #expect(renewed.lease.expiresAt == manual.time.wall.addingTimeInterval(60))
    manual.advance(61)
    let missed = try engine.tick()
    #expect(missed.contains { $0.id == leased.hold.id && $0.detail == "heartbeat missed" })
    #expect(processes.processes[42]?.alive == true)

    let watched = try engine.create(
        CreateCommand(owner: "cli", reason: "ffmpeg", mode: .whilePid(42)),
        peer: peer
    )
    processes.processes[42] = ProcessSnapshot(alive: true, start: "8.000000", path: "/bin/other")
    let reused = try engine.tick()
    #expect(reused.contains { $0.id == watched.hold.id && $0.state == .released })

    #expect(throws: AwakeFailure.self) {
        try engine.create(CreateCommand(owner: "cli", reason: "init", mode: .whilePid(1)), peer: peer)
    }

    _ = try engine.release(.all)
    backend.failCreates = true
    let failed = #expect(throws: AwakeFailure.self) {
        try engine.create(CreateCommand(owner: "cli", reason: "nope", mode: .duration(seconds: 60)), peer: peer)
    }
    #expect(failed?.code == "assertion_failed")
    #expect(engine.status().effective.keepingSystemAwake == false)
    #expect(engine.status().holds.isEmpty)
}

@Test func assertionTimedOutByPowerdDoesNotWedgeTheEngine() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(2026, 11, 17, 9, 6, 20))
    let engine = try makeEngine(backend: backend, clock: manual)
    let peer = PeerCredential(uid: 1, pid: 4, processPath: "/bin/awake", processStart: "1.000000")
    _ = try engine.create(CreateCommand(owner: "cli", reason: "short", mode: .duration(seconds: 180)), peer: peer)
    let stale = try #require(engine.status().assertions.preventUserIdleSystemSleep.id)

    // powerd's own timeout releases the assertion at the hard expiry,
    // before the daemon's next tick sees the hold expire.
    manual.advance(180)
    backend.drop(id: stale)
    #expect(engine.status().assertions.preventUserIdleSystemSleep.active == false)
    _ = try engine.tick()
    #expect(engine.status().holds.isEmpty)
    #expect(engine.status().assertions.preventUserIdleSystemSleep.active == false)

    manual.advance(26 * 3600)
    let outcome = try engine.create(
        CreateCommand(owner: "will", reason: "away", mode: .until(date: manual.time.wall.addingTimeInterval(6 * 3600), rolledToNextDay: false)),
        peer: peer
    )
    #expect(outcome.hold.state == .active)
    let status = engine.status()
    #expect(status.assertions.preventUserIdleSystemSleep.active == true)
    #expect(status.assertions.preventUserIdleSystemSleep.id != stale)
    #expect(status.effective.keepingSystemAwake == true)
    #expect(backend.snapshot().count == 1)
}

@Test func endUserActivityForgetsAnIDPowerdAlreadyReleased() throws {
    let backend = InMemoryPowerAssertionBackend()
    try backend.declareUserActivity()
    let stale = try #require(backend.userActivityAssertionID)
    backend.drop(id: stale)
    try backend.endUserActivity()
    #expect(!backend.userActivityHeld)
    #expect(backend.userActivityAssertionID == nil)
    #expect(!backend.isHeld(id: stale))
}

@Test func declareUserActivityReplacesAnIDPowerdAlreadyReleased() throws {
    let backend = InMemoryPowerAssertionBackend()
    try backend.declareUserActivity()
    let stale = try #require(backend.userActivityAssertionID)
    backend.drop(id: stale)
    try backend.declareUserActivity()
    let refreshed = try #require(backend.userActivityAssertionID)
    #expect(refreshed != stale)
    #expect(backend.isHeld(id: refreshed))
    try backend.endUserActivity()
    #expect(!backend.isHeld(id: refreshed))
    #expect(backend.userActivityAssertionID == nil)
}

@Test func userActivityBadArgumentIsForgottenAndOtherReleaseErrorsAreNot() {
    #expect(classifyUserActivityEnd(listed: true, releaseCode: 0) == .forget)
    #expect(classifyUserActivityEnd(listed: false, releaseCode: 0xe00002c2) == .forget)
    #expect(classifyUserActivityEnd(listed: true, releaseCode: 0xe00002c2) == .forget)
    #expect(
        classifyUserActivityEnd(listed: true, releaseCode: 0xe00002c1)
            == .fail("release user activity returned 0xe00002c1")
    )
}

@Test func endUserActivityStillThrowsWhenTheReleaseErrorIsNotStale() throws {
    let backend = InMemoryPowerAssertionBackend()
    try backend.declareUserActivity()
    let kept = try #require(backend.userActivityAssertionID)
    backend.userActivityReleaseCode = 0xe00002c1
    let error = #expect(throws: AssertionBackendError.self) {
        try backend.endUserActivity()
    }
    #expect(error?.message == "release user activity returned 0xe00002c1")
    #expect(backend.userActivityHeld)
    #expect(backend.userActivityAssertionID == kept)
}

/// Issue #32: powerd can still list a user-activity ID that `IOPMAssertionRelease`
/// rejects with `kIOReturnBadArgument` (`0xe00002c2`). Forgetting that ID must
/// not fail the hold that is already keeping the system awake.
@Test func noDisplayCreateSucceedsWhenListedUserActivityReleaseIsBadArgument() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(2026, 11, 29, 1, 26))
    let engine = try makeEngine(backend: backend, clock: manual)
    let peer = PeerCredential(uid: 1, pid: 4, processPath: "/bin/awake", processStart: "1.000000")
    let overnight = try engine.create(
        CreateCommand(owner: "cli", reason: "Overnight coding agents", mode: .duration(seconds: 12 * 3600)),
        peer: peer
    )
    _ = try engine.create(
        CreateCommand(owner: "cli", reason: "panel", display: true, mode: .duration(seconds: 30)),
        peer: peer
    )
    let activityID = try #require(backend.userActivityAssertionID)
    #expect(backend.isHeld(id: activityID))
    backend.userActivityReleaseCode = 0xe00002c2

    manual.advance(31)
    _ = try engine.tick()

    let created = try engine.create(
        CreateCommand(owner: "cli", reason: "Lineament Grok T3", display: false, mode: .duration(seconds: 12 * 3600)),
        peer: peer
    )
    #expect(created.hold.reason == "Lineament Grok T3")
    #expect(created.warnings.isEmpty)
    #expect(!backend.userActivityHeld)
    #expect(backend.userActivityAssertionID == nil)
    let after = engine.status()
    #expect(after.holds.map(\.id).contains(overnight.hold.id))
    #expect(after.assertions.preventUserIdleSystemSleep.active)
    #expect(after.effective.keepingSystemAwake)
    #expect(!after.effective.keepingDisplayAwake)
    #expect(after.holds.map(\.reason).sorted() == ["Lineament Grok T3", "Overnight coding agents"])
}

/// Issue #32: `IOPMAssertionDeclareUserActivity` is a one-shot. powerd releases
/// that ID on its own timer and then returns `kIOReturnBadArgument` (`0xe00002c2`).
/// The daemon still remembered it, so the next `awake on --no-display` failed
/// while the system assertion stayed healthy.
@Test func noDisplayCreateSucceedsWhenUserActivityIDIsAlreadyGone() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(2026, 11, 29, 1, 26))
    let engine = try makeEngine(backend: backend, clock: manual)
    let peer = PeerCredential(uid: 1, pid: 4, processPath: "/bin/awake", processStart: "1.000000")
    let overnight = try engine.create(
        CreateCommand(owner: "cli", reason: "Overnight coding agents", mode: .duration(seconds: 12 * 3600)),
        peer: peer
    )
    let systemID = try #require(engine.status().assertions.preventUserIdleSystemSleep.id)

    _ = try engine.create(
        CreateCommand(owner: "cli", reason: "panel", display: true, mode: .duration(seconds: 30)),
        peer: peer
    )
    let activityID = try #require(backend.userActivityAssertionID)
    #expect(backend.isHeld(id: activityID))
    backend.drop(id: activityID)
    #expect(!backend.isHeld(id: activityID))
    #expect(backend.userActivityHeld)

    manual.advance(31)
    // The display hold ends here. Releasing the stale user-activity ID used
    // to throw, and the daemon logs that and keeps serving, so the next
    // `awake on` failed the same way.
    _ = try engine.tick()

    let status = engine.status()
    #expect(status.holds.map(\.id) == [overnight.hold.id])
    #expect(status.assertions.preventUserIdleSystemSleep.active)
    #expect(status.assertions.preventUserIdleSystemSleep.id == systemID)
    #expect(!status.effective.keepingDisplayAwake)

    let created = try engine.create(
        CreateCommand(owner: "cli", reason: "Lineament Grok T3", display: false, mode: .duration(seconds: 12 * 3600)),
        peer: peer
    )
    #expect(created.hold.reason == "Lineament Grok T3")
    #expect(created.warnings.isEmpty)
    #expect(!backend.userActivityHeld)
    #expect(backend.userActivityAssertionID == nil)
    let after = engine.status()
    #expect(after.assertions.preventUserIdleSystemSleep.active)
    #expect(after.effective.keepingSystemAwake)
    #expect(!after.effective.keepingDisplayAwake)
    #expect(after.holds.map(\.reason).sorted() == ["Lineament Grok T3", "Overnight coding agents"])
}

@Test func assertionDroppedUnderAnActiveHoldIsRecreatedOnTick() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clockAtDefault()
    let engine = try makeEngine(backend: backend, clock: manual)
    let peer = PeerCredential(uid: 1, pid: 4, processPath: "/bin/awake", processStart: "1.000000")
    _ = try engine.create(CreateCommand(owner: "cli", reason: "long", mode: .duration(seconds: 3600)), peer: peer)
    let dropped = try #require(engine.status().assertions.preventUserIdleSystemSleep.id)
    backend.drop(id: dropped)
    #expect(engine.status().effective.keepingSystemAwake == false)

    manual.advance(1)
    _ = try engine.tick()
    let status = engine.status()
    #expect(status.effective.keepingSystemAwake == true)
    #expect(status.assertions.preventUserIdleSystemSleep.id != dropped)
    #expect(backend.snapshot().count == 1)
    #expect(backend.snapshot().first?.timeout == 3599)
}

@Test func degradedHoldStillExpires() throws {
    let files = ScriptedFiles()
    files.result = FileProbe(readable: true, exists: true)
    let manual = clockAtDefault()
    let engine = try makeEngine(files: files, clock: manual)
    let peer = PeerCredential(uid: 1, pid: 4, processPath: "/bin/awake", processStart: "1.000000")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("awake-degraded-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let created = try engine.create(
        CreateCommand(owner: "cli", reason: "download", mode: .whileFile(path: folder.path, settleSeconds: 30)),
        peer: peer
    )
    let hard = try #require(created.hold.hardExpiresAt)
    files.result = FileProbe(readable: false, exists: true)
    manual.advance(1)
    _ = try engine.tick()
    #expect(engine.status().holds.first?.state == .degraded)

    manual.advance(hard.timeIntervalSince(manual.time.wall))
    let events = try engine.tick()
    #expect(events.contains { $0.id == created.hold.id && $0.state == .expired })
    #expect(engine.status().holds.isEmpty)
}

@Test func engineReleasesOnlyTheNamedOwner() throws {
    let engine = try makeEngine()
    let peer = PeerCredential(uid: 1, pid: 4, processPath: "/bin/awake", processStart: "1.000000")
    _ = try engine.create(CreateCommand(owner: "cli", reason: "one", mode: .duration(seconds: 60)), peer: peer)
    _ = try engine.create(CreateCommand(owner: "cursor", reason: "two", mode: .duration(seconds: 60)), peer: peer)
    let released = try engine.release(.owner("cli"))
    #expect(released.count == 1)
    #expect(engine.status().holds.map(\.owner) == ["cursor"])
    let none = try engine.release(.owner("cli"))
    #expect(none.isEmpty)
    #expect(throws: AwakeFailure.self) {
        try engine.release(.id(UUID()))
    }
}

@Test func timeoutThatDoesNotStickIsRecreated() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(2026, 11, 4, 14, 0))
    let engine = try makeEngine(backend: backend, clock: manual)
    let peer = PeerCredential(uid: 1, pid: 4, processPath: "/bin/awake", processStart: "1.000000")
    _ = try engine.create(CreateCommand(owner: "cli", reason: "long", mode: .duration(seconds: 7200)), peer: peer)
    let first = engine.status().assertions.preventUserIdleSystemSleep.id
    backend.timeoutUpdatesStick = false
    _ = try engine.create(CreateCommand(owner: "cli", reason: "short", mode: .duration(seconds: 60)), peer: peer)
    let second = engine.status().assertions.preventUserIdleSystemSleep.id
    #expect(first != nil)
    #expect(second != nil)
    #expect(first != second)
    #expect(backend.snapshot().filter { $0.kind == .preventUserIdleSystemSleep }.count == 1)
}

@Test func statusJSONMatchesTheDocument() throws {
    let engine = try makeEngine()
    let peer = PeerCredential(uid: 1, pid: 4, processPath: "/bin/awake", processStart: "1.000000")
    _ = try engine.create(
        CreateCommand(owner: "cli", reason: "rendering", display: true, mode: .duration(seconds: 120)),
        peer: peer
    )
    let data = try encodeStatus(engine.status(), timeZone: zone)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["ok"] as? Bool == true)
    #expect(object["version"] as? Int == 1)
    let assertions = try #require(object["assertions"] as? [String: Any])
    let system = try #require(assertions["preventUserIdleSystemSleep"] as? [String: Any])
    let display = try #require(assertions["preventUserIdleDisplaySleep"] as? [String: Any])
    #expect(system["active"] as? Bool == true)
    #expect(display["active"] as? Bool == true)
    let effective = try #require(object["effective"] as? [String: Any])
    #expect(effective["keepingSystemAwake"] as? Bool == true)
    #expect(effective["keepingDisplayAwake"] as? Bool == true)
    #expect(effective["holdCount"] as? Int == 1)
    let daemon = try #require(object["daemon"] as? [String: Any])
    #expect(daemon["launchAgent"] as? String == "not_registered")
    let decoded = try decodeStatus(data)
    #expect(decoded.holds.count == 1)
    #expect(decoded.holds[0].reason == "rendering")
}

@Test func userActivityEndsWithTheLastDisplayHold() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(2026, 11, 4, 14, 0))
    let engine = try makeEngine(backend: backend, clock: manual)
    let peer = PeerCredential(uid: 1, pid: 8, processPath: "/usr/local/bin/awake", processStart: "1.000000")
    let first = try engine.create(
        CreateCommand(owner: "cli", reason: "demo", display: true, mode: .duration(seconds: 600)),
        peer: peer
    )
    let second = try engine.create(
        CreateCommand(owner: "cursor", reason: "also", display: true, mode: .duration(seconds: 600)),
        peer: peer
    )
    #expect(backend.userActivityHeld)
    _ = try engine.release(.id(first.hold.id))
    #expect(backend.userActivityHeld)
    #expect(engine.status().effective.keepingDisplayAwake)
    _ = try engine.release(.id(second.hold.id))
    #expect(!backend.userActivityHeld)
    #expect(!engine.status().effective.keepingDisplayAwake)

    let expiring = try engine.create(
        CreateCommand(owner: "cli", reason: "brief", display: true, mode: .duration(seconds: 30)),
        peer: peer
    )
    #expect(backend.userActivityHeld)
    manual.advance(31)
    let events = try engine.tick()
    #expect(events.contains { $0.id == expiring.hold.id && $0.state == .expired })
    #expect(!backend.userActivityHeld)
    #expect(backend.snapshot().isEmpty)
}

@Test func pathsRefuseRootHomeAndUnresolvedRelatives() throws {
    #expect(throws: AwakeFailure.self) { try resolveWatchPath("/") }
    #expect(throws: AwakeFailure.self) { try resolveWatchPath("") }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    #expect(throws: AwakeFailure.self) { try resolveWatchPath(home) }
    #expect(throws: AwakeFailure.self) { try resolveWatchPath("no-such-awake-dir/file", cwd: "/tmp") }
    let missing = "/tmp/awake-missing-\(UUID().uuidString)"
    let resolved = try resolveWatchPath(missing)
    #expect(resolved.exists == false)
    let name = URL(fileURLWithPath: missing).lastPathComponent
    let parent = try #require(canonicalPath("/tmp"))
    #expect(resolved.path == (parent == "/" ? "/\(name)" : "\(parent)/\(name)"))
    let companions = downloadCompanions(for: "/tmp/report.pdf")
    #expect(companions.partialPaths.contains("/tmp/report.pdf.crdownload"))
    let fromPartial = downloadCompanions(for: "/tmp/report.pdf.crdownload")
    #expect(fromPartial.finalPath == "/tmp/report.pdf")
}

@Test func appResolutionRefusesMissingAndAmbiguousNames() throws {
    let listing = FakeApps()
    listing.known = ["com.google.Chrome"]
    let missing = #expect(throws: AwakeFailure.self) {
        try resolveApp(query: "com.google.Chrome", listing: listing)
    }
    #expect(missing?.code == "app_not_running")

    listing.apps = [ListedApp(bundleIdentifier: "com.google.Chrome", localizedName: "Google Chrome")]
    let resolved = try resolveApp(query: "com.google.Chrome", listing: listing)
    #expect(resolved.bundleId == "com.google.Chrome")
    #expect(resolved.appName == "Google Chrome")
    let byName = try resolveApp(query: "google chrome", listing: listing)
    #expect(byName.bundleId == "com.google.Chrome")

    listing.apps.append(ListedApp(bundleIdentifier: "com.other.Chrome", localizedName: "Google Chrome"))
    let ambiguous = #expect(throws: AwakeFailure.self) {
        try resolveApp(query: "Google Chrome", listing: listing)
    }
    #expect(ambiguous?.code == "app_ambiguous")
}

@Test func waitingFileStillTakesTheSystemAssertion() throws {
    let backend = InMemoryPowerAssertionBackend()
    let files = ScriptedFiles()
    files.result = .missing
    let manual = clock(at: date(2026, 11, 4, 14, 0))
    let engine = try HoldEngine(
        backend: backend,
        processes: FakeProcesses(),
        files: files,
        apps: FakeApps(),
        store: nil,
        clock: manual,
        identity: DaemonIdentity(pid: 7, version: "0.0.0", startedAt: manual.time.wall, socketPath: "/tmp/awake.sock")
    )
    let peer = PeerCredential(uid: 1, pid: 4, processPath: "/bin/awake", processStart: "1.000000")
    let missing = "/tmp/awake-missing-\(UUID().uuidString)"
    let outcome = try engine.create(
        CreateCommand(owner: "cli", reason: "download", mode: .whileFile(path: missing, settleSeconds: 5)),
        peer: peer
    )
    #expect(outcome.hold.state == .waiting)
    #expect(engine.status().effective.keepingSystemAwake)
    #expect(!engine.status().effective.keepingDisplayAwake)
}

@Test func validationRejectsBadOwnersAndReasons() throws {
    #expect(throws: AwakeFailure.self) { try validateOwner("") }
    #expect(throws: AwakeFailure.self) { try validateOwner("has space") }
    let owner = try validateOwner("cursor")
    #expect(owner == "cursor")
    #expect(throws: AwakeFailure.self) { try validateReason("  ") }
    #expect(throws: AwakeFailure.self) { try validateReason(String(repeating: "a", count: 201)) }
}

private func makeEngine(
    backend: InMemoryPowerAssertionBackend = InMemoryPowerAssertionBackend(),
    processes: FakeProcesses = FakeProcesses(),
    files: ScriptedFiles = ScriptedFiles(),
    clock: ManualClock? = nil
) throws -> HoldEngine {
    let manual = clock ?? clockAtDefault()
    return try HoldEngine(
        backend: backend,
        processes: processes,
        files: files,
        apps: FakeApps(),
        store: nil,
        clock: manual,
        identity: DaemonIdentity(pid: 7, version: "0.0.0", startedAt: manual.time.wall, socketPath: "/tmp/awake.sock")
    )
}

private func makeHold(
    owner: String,
    reason: String,
    display: Bool,
    expiry: Date?,
    interactive: Bool = false,
    mode: HoldMode? = nil,
    creatorPid: Int32 = 1
) -> Hold {
    let resolved: HoldMode
    if let mode {
        resolved = mode
    } else if let expiry {
        resolved = .duration(seconds: Int(expiry.timeIntervalSince(date(2026, 11, 4, 14, 0))), until: expiry)
    } else {
        resolved = .indefinite
    }
    return Hold(
        id: UUID(),
        owner: owner,
        reason: reason,
        state: .active,
        interactive: interactive,
        mode: resolved,
        display: display,
        createdAt: date(2026, 11, 4, 14, 0),
        hardExpiresAt: expiry,
        lease: .none,
        liveness: expiry == nil ? [] : [.hardTTL],
        watchPid: nil,
        watchPidStart: nil,
        creatorPid: creatorPid,
        creatorPidStart: "1.000000",
        creatorProcess: "awake",
        clamped: false
    )
}

private final class FakeProcesses: ProcessTable, @unchecked Sendable {
    var processes: [Int32: ProcessSnapshot] = [:]
    func process(pid: Int32) -> ProcessSnapshot? { processes[pid] }
}

private final class ScriptedFiles: FileProber, @unchecked Sendable {
    var result = FileProbe.missing
    func probe(path: String) -> FileProbe { result }
}

private final class FakeApps: AppListing, @unchecked Sendable {
    var apps: [ListedApp] = []
    var known: Set<String> = []
    func runningApplications() -> [ListedApp] { apps }
    func systemKnowsBundleIdentifier(_ bundleIdentifier: String) -> Bool { known.contains(bundleIdentifier) }
}
