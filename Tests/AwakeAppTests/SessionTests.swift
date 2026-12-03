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

private func systemRecord(_ backend: InMemoryPowerAssertionBackend) -> InMemoryPowerAssertionBackend.Record? {
    backend.snapshot().first { $0.kind == .preventUserIdleSystemSleep }
}

private func displayRecord(_ backend: InMemoryPowerAssertionBackend) -> InMemoryPowerAssertionBackend.Record? {
    backend.snapshot().first { $0.kind == .preventUserIdleDisplaySleep }
}

@Test func controllerKeepsTheAssertionAfterTheMenuCloses() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    let controller = MenuSessionController(backend: backend, clock: manual)
    try controller.start(.indefinite)

    let system = try #require(controller.systemAssertionID)
    let display = try #require(controller.displayAssertionID)
    #expect(controller.keepDisplayAwake)
    #expect(backend.userActivityHeld)
    #expect(systemRecord(backend)?.timeout == nil)
    #expect(systemRecord(backend)?.details.contains("menu:") == true)
    #expect(displayRecord(backend) != nil)

    // Closing the menu is not ending the session. The controller, not the
    // menu view, owns the assertion IDs.
    closeTheMenu()
    manual.advance(30)
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    #expect(controller.session != nil)
    #expect(controller.systemAssertionID == system)
    #expect(controller.displayAssertionID == display)
    #expect(backend.snapshot().count == 2)
}

@Test func discardingTheControllerReleasesTheAssertion() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    do {
        let temporary = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: true)
        try temporary.start(.indefinite)
        #expect(backend.snapshot().count == 2)
        #expect(backend.userActivityHeld)
    }
    #expect(backend.snapshot().isEmpty)
    #expect(!backend.userActivityHeld)
}

@Test func durationIsHeldUntilItExpiresAndNotBefore() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    let controller = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: false)
    try controller.start(.minutes(1))

    #expect(systemRecord(backend)?.timeout == nil)
    #expect(displayRecord(backend) == nil)
    #expect(backend.userActivityCount == 0)
    #expect(controller.session?.endsAt == date(14, 1))

    manual.advance(59)
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    #expect(controller.systemAssertionID != nil)
    #expect(sessionStatusTitle(try #require(controller.session), now: manual.time.wall, timeZone: zone) == "1s remaining")

    manual.advance(1)
    #expect(try controller.tick(appRunning: true, file: nil) == .expired)
    #expect(controller.session == nil)
    #expect(backend.snapshot().isEmpty)
}

@Test func hoursAndCustomDurationsUseTheFullInterval() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    let controller = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: false)
    try controller.start(.hours(2))
    #expect(systemRecord(backend)?.timeout == nil)
    #expect(controller.session?.endsAt == date(16, 0))
    #expect(sessionStatusTitle(try #require(controller.session), now: manual.time.wall, timeZone: zone) == "2h remaining")

    try controller.start(.duration(hours: 1, minutes: 30))
    #expect(backend.snapshot().filter { $0.kind == .preventUserIdleSystemSleep }.count == 1)
    #expect(systemRecord(backend)?.timeout == nil)
    #expect(controller.session?.endsAt == date(15, 30))

    #expect(throws: AwakeFailure.self) {
        try controller.start(.duration(hours: 0, minutes: 0))
    }
    #expect(controller.session != nil)
    #expect(throws: AwakeFailure.self) {
        try controller.start(.duration(hours: 25, minutes: 0))
    }
    #expect(controller.session?.endsAt == date(15, 30))
}

@Test func untilRollsToTomorrow() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(18, 30))
    let controller = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: false)
    try controller.start(.until(hour: 8, minute: 0))
    let ends = try #require(controller.session?.endsAt)
    #expect(ends == date(8, 0, day: 5))
    #expect(systemRecord(backend)?.timeout == nil)
    #expect(sessionStatusTitle(try #require(controller.session), now: manual.time.wall, timeZone: zone) == "Until 08:00")
}

@Test func displayToggleDoesNotDropTheSystemAssertion() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    let controller = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: false)
    try controller.start(.indefinite)
    let system = try #require(controller.systemAssertionID)
    #expect(controller.displayAssertionID == nil)

    #expect(controller.systemSleepAssertionID != nil)

    try controller.setKeepDisplayAwake(true)
    #expect(controller.systemAssertionID == system)
    #expect(controller.displayAssertionID != nil)
    #expect(controller.systemSleepAssertionID == nil)
    #expect(controller.session?.display == true)
    #expect(backend.userActivityHeld)

    try controller.setKeepDisplayAwake(false)
    #expect(controller.systemAssertionID == system)
    #expect(controller.displayAssertionID == nil)
    #expect(controller.systemSleepAssertionID != nil)
    #expect(!backend.userActivityHeld)
    #expect(systemRecord(backend) != nil)
}

@Test func failedCreateLeavesNoAssertionAndNoSession() throws {
    let backend = InMemoryPowerAssertionBackend()
    backend.failCreates = true
    let controller = MenuSessionController(backend: backend, clock: clock(at: date(14, 0)), keepDisplayAwake: false)
    #expect(throws: AwakeFailure.self) {
        try controller.start(.indefinite)
    }
    #expect(controller.session == nil)
    #expect(backend.snapshot().isEmpty)
}

@Test func failedDisplayCreateRollsBackTheSystemAssertion() throws {
    let backend = SelectiveBackend()
    backend.failKinds = [.preventUserIdleDisplaySleep]
    let controller = MenuSessionController(backend: backend, clock: clock(at: date(14, 0)), keepDisplayAwake: true)
    #expect(throws: AwakeFailure.self) {
        try controller.start(.hours(1))
    }
    #expect(controller.session == nil)
    #expect(backend.inner.snapshot().isEmpty)
    #expect(!backend.inner.userActivityHeld)
}

@Test func endSessionReleasesBothAssertions() throws {
    let backend = InMemoryPowerAssertionBackend()
    let controller = MenuSessionController(backend: backend, clock: clock(at: date(14, 0)))
    try controller.start(.indefinite)
    try controller.end()
    #expect(controller.session == nil)
    #expect(controller.systemAssertionID == nil)
    #expect(controller.displayAssertionID == nil)
    #expect(backend.snapshot().isEmpty)
    #expect(!backend.userActivityHeld)
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    try controller.end()
}

@Test func whileAppReleasesWhenTheAppQuits() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    let controller = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: false)
    try controller.start(.whileApp(bundleId: "com.apple.Safari", name: "Safari"))
    #expect(systemRecord(backend)?.timeout == nil)
    #expect(sessionStatusTitle(try #require(controller.session), now: manual.time.wall, timeZone: zone) == "Until Safari quits")
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    #expect(controller.systemAssertionID != nil)
    #expect(try controller.tick(appRunning: false, file: nil) == .appQuit)
    #expect(controller.session == nil)
    #expect(backend.snapshot().isEmpty)
}

@Test func whileFileHoldsUntilTheDownloadSettles() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    let controller = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: false)
    let path = "/tmp/video.dmg"
    try controller.start(.whileFile(path: path, settleSeconds: 30))
    #expect(controller.systemAssertionID != nil)

    let growing = FileProbe(readable: true, exists: true, size: 100, mtime: 10)
    #expect(try controller.tick(appRunning: true, file: growing) == nil)
    #expect(sessionStatusTitle(try #require(controller.session), now: manual.time.wall, timeZone: zone) == "Until video.dmg stops changing")

    manual.advance(20)
    let grew = FileProbe(readable: true, exists: true, size: 180, mtime: 20)
    #expect(try controller.tick(appRunning: true, file: grew) == nil)
    manual.advance(20)
    #expect(try controller.tick(appRunning: true, file: grew) == nil)
    manual.advance(10)
    #expect(try controller.tick(appRunning: true, file: grew) == .fileSettled)
    #expect(backend.snapshot().isEmpty)
}

@Test func missingDownloadStaysAwakeThenLetsGo() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    let controller = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: false)
    try controller.start(.whileFile(path: "/tmp/report.pdf", settleSeconds: 30))
    #expect(try controller.tick(appRunning: true, file: .missing) == nil)
    #expect(controller.session != nil)
    #expect(sessionStatusTitle(try #require(controller.session), now: manual.time.wall, timeZone: zone) == "Waiting for report.pdf")
    manual.advance(TimeInterval(Policy.disappearGraceSeconds))
    #expect(try controller.tick(appRunning: true, file: .missing) == .fileDisappeared)
    #expect(backend.snapshot().isEmpty)
}

@Test func unreadableFileReleasesInsteadOfHoldingBlind() throws {
    let backend = InMemoryPowerAssertionBackend()
    let controller = MenuSessionController(backend: backend, clock: clock(at: date(14, 0)), keepDisplayAwake: false)
    try controller.start(.whileFile(path: "/tmp/secret.dmg", settleSeconds: 30))
    let unread = FileProbe(readable: false, exists: true)
    #expect(try controller.tick(appRunning: true, file: unread) == .fileUnreadable)
    #expect(controller.session == nil)
    #expect(backend.snapshot().isEmpty)
}

@Test func idleMenuMatchesTheSessionList() throws {
    let model = SessionMenuModel(
        session: nil,
        now: date(14, 0),
        timeZone: zone,
        keepDisplayAwake: true,
        runningApps: [
            ListedApp(bundleIdentifier: "com.apple.Safari", localizedName: "Safari"),
            ListedApp(bundleIdentifier: "com.willcraig.awake", localizedName: "Awake"),
            ListedApp(bundleIdentifier: "com.example.Blank", localizedName: "  "),
            ListedApp(bundleIdentifier: nil, localizedName: "Notes"),
        ],
        otherHolds: []
    )
    let menu = sessionMenu(model)
    #expect(topTitles(menu) == [
        "Start New Session:",
        "Indefinitely",
        "Minutes",
        "Hours",
        "Other Time/Until",
        "While App is Running",
        "While File is Downloading…",
        "Quick Settings",
        "Settings…",
        "About Awake",
        "Quit Awake",
    ])
    let indefinite = try #require(command(menu, id: "indefinite"))
    #expect(indefinite.shortcut == SessionMenuShortcut(key: "i", command: true))
    #expect(indefinite.request == .indefinite)

    #expect(submenuTitles(menu, "Minutes") == ["5 Minutes", "10 Minutes", "15 Minutes", "30 Minutes", "45 Minutes"])
    #expect(command(menu, id: "minutes.5")?.request == .minutes(5))
    #expect(submenuTitles(menu, "Hours") == ["1 Hour", "2 Hours", "3 Hours", "5 Hours", "8 Hours"])
    #expect(command(menu, id: "hours.8")?.request == .hours(8))
    #expect(submenu(menu, "Other Time/Until") == [.otherTime])

    #expect(submenuTitles(menu, "While App is Running") == ["Notes", "Safari"])
    #expect(command(menu, id: "app.com.apple.Safari")?.request == .whileApp(bundleId: "com.apple.Safari", name: "Safari"))
    #expect(command(menu, id: "while-file")?.shortcut == SessionMenuShortcut(key: "f", command: true))
    #expect(command(menu, id: "settings")?.shortcut == SessionMenuShortcut(key: ",", command: true))
    #expect(command(menu, id: "quit")?.shortcut == SessionMenuShortcut(key: "q", command: true))

    let display = try #require(command(menu, id: "display"))
    #expect(display.title == "Keep Display Awake")
    #expect(display.checked)
    let lid = try #require(command(menu, id: "lid"))
    #expect(lid.enabled == false)
    #expect(lid.title == "Closing the lid can still sleep this Mac")
    #expect(!sessionMenuIconIsActive(session: nil, otherHoldCount: 0))
    #expect(menuBarSymbol(active: false) == "cup.and.saucer")
    #expect(menuBarSymbol(active: true) == "cup.and.saucer.fill")
}

@Test func indefiniteSessionSaysWhenItHasBeenUpForTwelveHours() throws {
    let started = date(2, 0)
    let session = MenuSession(
        kind: .indefinite,
        startedAt: started,
        endsAt: nil,
        display: true,
        phase: .active
    )
    let justShort = started.addingTimeInterval(TimeInterval(Policy.absoluteMaxSeconds) - 1)
    let early = sessionMenu(menuModel(session: session, now: justShort))
    #expect(topTitles(early).first == "Indefinitely")
    #expect(indefiniteLongSessionLine(session, now: justShort) == nil)
    #expect(!topTitles(early).contains { $0.hasPrefix("Indefinitely has been up") })

    let atTwelve = started.addingTimeInterval(TimeInterval(Policy.absoluteMaxSeconds))
    let due = sessionMenu(menuModel(session: session, now: atTwelve))
    #expect(Array(topTitles(due).prefix(4)) == [
        "Indefinitely",
        "Indefinitely has been up for 12 hours",
        "Display staying on",
        "End Session",
    ])
    #expect(command(due, id: "end") != nil)
    #expect(indefiniteLongSessionLine(session, now: atTwelve) == "Indefinitely has been up for 12 hours")

    let later = started.addingTimeInterval(TimeInterval(13 * 60 * 60))
    #expect(indefiniteLongSessionLine(session, now: later) == "Indefinitely has been up for 13 hours")
    var displayOff = session
    displayOff.display = false
    let quiet = topTitles(sessionMenu(menuModel(session: displayOff, now: later)))
    #expect(quiet.contains("Indefinitely has been up for 13 hours"))
    #expect(!quiet.contains("Display staying on"))

    let beforeStart = started.addingTimeInterval(-60)
    #expect(indefiniteLongSessionLine(session, now: beforeStart) == nil)

    let day = started.addingTimeInterval(TimeInterval(24 * 60 * 60))
    let timed = MenuSession(
        kind: .duration(seconds: 24 * 60 * 60, until: day),
        startedAt: started,
        endsAt: day,
        display: false,
        phase: .active
    )
    #expect(indefiniteLongSessionLine(timed, now: atTwelve) == nil)
    let watching = MenuSession(
        kind: .whileApp(bundleId: nil, name: "Safari"),
        startedAt: started,
        endsAt: nil,
        display: false,
        phase: .active
    )
    #expect(indefiniteLongSessionLine(watching, now: later) == nil)
}

@Test func indefiniteSessionKeepsRunningAfterTwelveHours() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(2, 0))
    let controller = MenuSessionController(backend: backend, clock: manual)
    try controller.start(.indefinite)
    manual.advance(TimeInterval(Policy.absoluteMaxSeconds))
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    let session = try #require(controller.session)
    #expect(session.kind == .indefinite)
    #expect(indefiniteLongSessionLine(session, now: manual.time.wall) == "Indefinitely has been up for 12 hours")
    #expect(controller.systemAssertionID != nil)
}

@Test func activeSessionReplacesTheStartList() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    let controller = MenuSessionController(backend: backend, clock: manual)
    try controller.start(.minutes(90))
    let session = try #require(controller.session)
    let holdID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    let row = MenuRow(id: holdID, title: "cursor · awake-mcp", reason: "running UI tests", end: "1h 12m")
    let model = SessionMenuModel(
        session: session,
        now: manual.time.wall,
        timeZone: zone,
        keepDisplayAwake: true,
        runningApps: [],
        otherHolds: [row]
    )
    let menu = sessionMenu(model)
    #expect(topTitles(menu).first == "1h 30m remaining")
    #expect(topTitles(menu).contains("Display staying on"))
    #expect(command(menu, id: "end")?.title == "End Session")
    #expect(command(menu, id: "end")?.shortcut == SessionMenuShortcut(key: "e", command: true))
    #expect(menuDaemonRequest(for: "end") == nil)
    #expect(command(menu, id: "turn-all-off")?.title == MenuCopy.turnAllOff)
    #expect(menuDaemonRequest(for: "turn-all-off") == .release(.all))
    #expect(topTitles(menu).filter { $0 == MenuCopy.turnAllOff }.count == 1)
    #expect(command(menu, id: "indefinite") == nil)
    #expect(!topTitles(menu).contains("Start New Session:"))
    #expect(topTitles(menu).contains("Other holds"))
    let holdCommand = try #require(command(menu, id: "hold.\(holdID.uuidString)"))
    #expect(holdCommand.title == "cursor · awake-mcp — running UI tests — 1h 12m")
    #expect(holdCommand.enabled)
    #expect(menuDaemonRequest(for: holdCommand.id) == .release(.id(holdID)))
    #expect(sessionMenuIconIsActive(session: session, otherHoldCount: 0))
    #expect(sessionMenuIconIsActive(session: nil, otherHoldCount: 1))
}

@Test func emptyAppListSaysSo() {
    let model = SessionMenuModel(
        session: nil,
        now: date(14, 0),
        timeZone: zone,
        keepDisplayAwake: false,
        runningApps: [],
        otherHolds: []
    )
    let menu = sessionMenu(model)
    #expect(submenuTitles(menu, "While App is Running") == ["No apps are running"])
    #expect(command(menu, id: "display")?.checked == false)
}

// Issue #22: a dead daemon used to be indistinguishable from "no other
// holds", because the poll swallowed its error and reported an empty list.
@Test func deadDaemonIsNamedInTheMenu() {
    let down = SessionMenuModel(
        session: nil,
        now: date(14, 0),
        timeZone: zone,
        keepDisplayAwake: false,
        runningApps: [],
        otherHolds: [],
        daemonRunning: false
    )
    #expect(topTitles(sessionMenu(down)).contains("awake serve is not running"))

    let up = SessionMenuModel(
        session: nil,
        now: date(14, 0),
        timeZone: zone,
        keepDisplayAwake: false,
        runningApps: [],
        otherHolds: []
    )
    #expect(up.daemonRunning)
    #expect(!topTitles(sessionMenu(up)).contains("awake serve is not running"))
}

@Test func daemonHoldsShowReasonEndAndAPerHoldRelease() throws {
    let holdID = UUID(uuidString: "BBBBBBBB-CCCC-DDDD-EEEE-FFFFFFFFFFFF")!
    let model = SessionMenuModel(
        session: nil,
        now: date(14, 0),
        timeZone: zone,
        keepDisplayAwake: false,
        runningApps: [],
        otherHolds: [
            MenuRow(id: holdID, title: "cli · awake", reason: "rendering", end: "until 18:00"),
        ]
    )
    let menu = sessionMenu(model)
    #expect(topTitles(menu).contains("Other holds"))
    #expect(command(menu, id: "turn-all-off")?.title == "Turn all off")
    #expect(topTitles(menu).filter { $0 == "Turn all off" }.count == 1)
    let row = try #require(command(menu, id: "hold.\(holdID.uuidString)"))
    #expect(row.title == "cli · awake — rendering — until 18:00")
    #expect(row.enabled)
    #expect(menuDaemonRequest(for: row.id) == .release(.id(holdID)))
    #expect(menuDaemonRequest(for: "hold.not-a-uuid") == nil)
}

@Test func turnAllOffStaysWithTheSessionWhenTheDaemonIsDown() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = clock(at: date(14, 0))
    let controller = MenuSessionController(backend: backend, clock: manual)
    try controller.start(.indefinite)
    let session = try #require(controller.session)
    let down = SessionMenuModel(
        session: session,
        now: manual.time.wall,
        timeZone: zone,
        keepDisplayAwake: false,
        runningApps: [],
        otherHolds: [],
        daemonRunning: false
    )
    let menu = sessionMenu(down)
    #expect(command(menu, id: "end")?.title == "End Session")
    #expect(command(menu, id: "turn-all-off")?.enabled == true)
    #expect(topTitles(menu).contains("awake serve is not running"))
    #expect(!topTitles(menu).contains("Other holds"))
}

@Test func idleMenuHasNoTurnAllOff() {
    let model = SessionMenuModel(
        session: nil,
        now: date(14, 0),
        timeZone: zone,
        keepDisplayAwake: false,
        runningApps: [],
        otherHolds: []
    )
    #expect(command(sessionMenu(model), id: "turn-all-off") == nil)
}

@Test func onlyAnUnavailableDaemonCountsAsDown() {
    #expect(daemonRunning(afterPollError: nil))
    #expect(!daemonRunning(afterPollError: AwakeFailure.daemonUnavailable("awake serve is not running")))
    #expect(daemonRunning(afterPollError: AwakeFailure.usage("malformed request")))
}

@Test func testSourcesNeverTouchSleepTools() throws {
    let tests = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let files = try FileManager.default.subpathsOfDirectory(atPath: tests.path).filter { $0.hasSuffix(".swift") }
    // Split so this file does not itself contain the tool names it forbids.
    let banned = [
        "pm" + "set",
        "caff" + "einate",
        "IOPM" + "AssertionCreate",
        "kIOPM" + "Assert",
        "Sleep" + "Disabled",
    ]
    for relative in files {
        let text = try String(contentsOf: tests.appendingPathComponent(relative), encoding: .utf8)
        for word in banned {
            #expect(!text.contains(word), "\(relative) mentions \(word)")
        }
    }
}

private func closeTheMenu() {}

private final class SelectiveBackend: PowerAssertionBackend, @unchecked Sendable {
    let inner = InMemoryPowerAssertionBackend()
    var failKinds: Set<AssertionKind> = []

    func create(kind: AssertionKind, details: String, timeout: TimeInterval?) throws -> UInt32 {
        if failKinds.contains(kind) {
            throw AssertionBackendError("create failed")
        }
        return try inner.create(kind: kind, details: details, timeout: timeout)
    }

    func setDetails(id: UInt32, details: String) throws {
        try inner.setDetails(id: id, details: details)
    }

    func setTimeout(id: UInt32, seconds: TimeInterval) throws {
        try inner.setTimeout(id: id, seconds: seconds)
    }

    func reportedTimeout(id: UInt32) -> TimeInterval? {
        inner.reportedTimeout(id: id)
    }

    func release(id: UInt32) throws {
        try inner.release(id: id)
    }

    func isHeld(id: UInt32) -> Bool {
        inner.isHeld(id: id)
    }

    func declareUserActivity() throws {
        try inner.declareUserActivity()
    }

    func endUserActivity() throws {
        try inner.endUserActivity()
    }
}

private func menuModel(session: MenuSession, now: Date, display: Bool = true) -> SessionMenuModel {
    SessionMenuModel(
        session: session,
        now: now,
        timeZone: zone,
        keepDisplayAwake: display,
        runningApps: [],
        otherHoldTitles: []
    )
}

private func topTitles(_ entries: [SessionMenuEntry]) -> [String] {
    entries.compactMap { entry in
        switch entry {
        case .header(let title):
            return title
        case .separator, .otherTime:
            return nil
        case .command(let command):
            return command.title
        case .submenu(let title, _):
            return title
        }
    }
}

private func submenu(_ entries: [SessionMenuEntry], _ title: String) -> [SessionMenuEntry]? {
    for entry in entries {
        switch entry {
        case .submenu(let name, let children) where name == title:
            return children
        case .submenu(_, let children):
            if let found = submenu(children, title) {
                return found
            }
        case .header, .separator, .command, .otherTime:
            break
        }
    }
    return nil
}

private func submenuTitles(_ entries: [SessionMenuEntry], _ title: String) -> [String] {
    guard let children = submenu(entries, title) else { return [] }
    return children.compactMap { entry in
        if case .command(let command) = entry { return command.title }
        return nil
    }
}

private func command(_ entries: [SessionMenuEntry], id: String) -> SessionMenuCommand? {
    for entry in entries {
        switch entry {
        case .command(let command) where command.id == id:
            return command
        case .submenu(_, let children):
            if let found = command(children, id: id) {
                return found
            }
        case .header, .separator, .command, .otherTime:
            break
        }
    }
    return nil
}
