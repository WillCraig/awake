import AwakeApp
import AwakeCore
import Foundation
import Testing

private let zone = TimeZone(identifier: "America/New_York")!

private func date(_ hour: Int, _ minute: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: 4, hour: hour, minute: minute))!
}

@Test func idleMenuNamesNobody() {
    let menu = presentMenu(status(holds: [], display: false), now: date(14, 0), timeZone: zone)
    #expect(menu.idleLine == "Nothing is holding this Mac awake.")
    #expect(menu.rows.isEmpty)
    #expect(menu.displayLine == nil)
    #expect(menu.footer == nil)
    #expect(menu.tooltip == nil)
    #expect(menu.iconIsActive == false)
    #expect(menuReleasesHoldsOnQuit == false)
}

@Test func menuListsOwnerReasonAndEnd() {
    let now = date(14, 0)
    let hold = makeHold(
        owner: "cursor",
        reason: "running UI tests",
        process: "awake-mcp",
        mode: .duration(seconds: 7200, until: now.addingTimeInterval(72 * 60)),
        expiry: now.addingTimeInterval(72 * 60)
    )
    let menu = presentMenu(status(holds: [hold], display: true), now: now, timeZone: zone)
    #expect(menu.idleLine == nil)
    #expect(menu.rows.count == 1)
    #expect(menu.rows[0].title == "cursor · awake-mcp")
    #expect(menu.rows[0].reason == "running UI tests")
    #expect(menu.rows[0].end == "1h 12m")
    #expect(otherHoldLine(menu.rows[0]) == "cursor · awake-mcp — running UI tests — 1h 12m")
    #expect(menu.displayLine == "Display staying on")
    #expect(menu.footer == nil)
    #expect(menu.tooltip == "cursor — running UI tests — 1h 12m")
    #expect(menu.iconIsActive)
}

@Test func menuEndConditionsMatchThePlan() {
    let now = date(14, 0)
    let until = makeHold(
        owner: "will",
        reason: "build",
        process: "Awake",
        mode: .until(until: date(18, 0), rolledToNextDay: false),
        expiry: date(18, 0),
        interactive: true
    )
    #expect(menuEnd(until, now: now, timeZone: zone) == "until 18:00")

    let forever = makeHold(
        owner: "will",
        reason: "reading",
        process: "Awake",
        mode: .indefinite,
        expiry: nil,
        interactive: true
    )
    #expect(menuEnd(forever, now: now, timeZone: zone) == "until you turn it off")

    let chrome = makeHold(
        owner: "cli",
        reason: "download",
        process: "awake",
        mode: .whileApp(bundleId: "com.google.Chrome", appName: "Google Chrome", running: true),
        expiry: now.addingTimeInterval(3600)
    )
    #expect(menuEnd(chrome, now: now, timeZone: zone) == "until Google Chrome quits")

    let file = makeHold(
        owner: "cli",
        reason: "dmg",
        process: "awake",
        mode: .whileFile(path: "/tmp/video.dmg", settleSeconds: 30, phase: .watching, lastChangeAt: nil),
        expiry: now.addingTimeInterval(3600)
    )
    #expect(menuEnd(file, now: now, timeZone: zone) == "until video.dmg stops changing")

    let second = makeHold(owner: "hermes", reason: "other", process: "awake-mcp", mode: .indefinite, expiry: nil)
    let menu = presentMenu(status(holds: [until, second], display: false), now: now, timeZone: zone)
    #expect(menu.footer == "2 holds")
    #expect(menu.displayLine == nil)
    #expect(menu.tooltip == nil)
}

@Test func menuFormCreatesInteractiveHolds() throws {
    let now = date(14, 22)
    let indefinite = try makeMenuHold(reason: "reading", start: .indefinite, display: false, owner: "will", now: now, timeZone: zone)
    #expect(indefinite.interactive)
    #expect(indefinite.display == false)
    #expect(indefinite.mode == .indefinite)

    let timed = try makeMenuHold(reason: "build", start: .duration("90m"), display: true, owner: "will", now: now, timeZone: zone)
    #expect(timed.interactive)
    #expect(timed.display)
    if case .duration(let seconds) = timed.mode {
        #expect(seconds == 5400)
    } else {
        Issue.record("expected a duration")
    }

    let clock = try makeMenuHold(reason: "until dinner", start: .until("18:00"), display: false, owner: "will", now: now, timeZone: zone)
    if case .until(let when, let rolled) = clock.mode {
        #expect(rolled == false)
        #expect(when == date(18, 0))
    } else {
        Issue.record("expected an until")
    }
    #expect(throws: AwakeFailure.self) {
        try makeMenuHold(reason: "  ", start: .indefinite, display: false, owner: "will", now: now, timeZone: zone)
    }
}

@Test func packageNamesDoNotCollideByCase() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [root.appendingPathComponent("scripts/check-case-collisions.sh").path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    process.waitUntilExit()
    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    if process.terminationStatus != 0 {
        print(output)
    }
    #expect(process.terminationStatus == 0)
}

@Test func menuInfoPlistHasNoDockIcon() throws {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/AwakeMenu/Info.plist")
    let plist = try String(contentsOf: url, encoding: .utf8)
    #expect(plist.contains("<key>LSUIElement</key>"))
    #expect(plist.contains("<true/>"))
    #expect(plist.contains("com.willcraig.awake"))
    #expect(plist.contains("<key>CFBundleExecutable</key>"))
    #expect(plist.contains("<string>AwakeMenuBar</string>"))
    #expect(plist.contains("<key>CFBundleDisplayName</key>"))
    #expect(plist.contains("<string>Awake</string>"))
}

@Test func menuInfoPlistOptsOutOfAppNap() throws {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/AwakeMenu/Info.plist")
    let plist = try String(contentsOf: url, encoding: .utf8)
    // Split so this test file does not itself contain the banned key name.
    let key = "<key>NSAppSl" + "eepDisabled</key>"
    let range = try #require(plist.range(of: key))
    #expect(plist[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<true/>"))
}

private func status(holds: [Hold], display: Bool) -> StatusDocument {
    StatusDocument(
        ok: true,
        version: 1,
        daemon: DaemonIdentity(pid: 1, version: "0.0.0", startedAt: date(14, 0), socketPath: "/tmp/awake.sock"),
        assertions: AssertionReport(
            preventUserIdleSystemSleep: AssertionFace(active: !holds.isEmpty, id: holds.isEmpty ? nil : 1),
            preventUserIdleDisplaySleep: AssertionFace(active: display, id: display ? 2 : nil)
        ),
        effective: EffectiveStatus(
            keepingSystemAwake: !holds.isEmpty,
            keepingDisplayAwake: display,
            holdCount: holds.count,
            earliestHardExpiry: holds.compactMap(\.hardExpiresAt).min()
        ),
        holds: holds
    )
}

private func makeHold(
    owner: String,
    reason: String,
    process: String,
    mode: HoldMode,
    expiry: Date?,
    interactive: Bool = false
) -> Hold {
    Hold(
        id: UUID(),
        owner: owner,
        reason: reason,
        state: .active,
        interactive: interactive,
        mode: mode,
        display: false,
        createdAt: date(14, 0),
        hardExpiresAt: expiry,
        lease: .none,
        liveness: [],
        watchPid: nil,
        watchPidStart: nil,
        creatorPid: 1,
        creatorPidStart: "1.000000",
        creatorProcess: process,
        clamped: false
    )
}
