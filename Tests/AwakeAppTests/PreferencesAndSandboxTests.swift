import AwakeApp
import AwakeCore
import Foundation
import Testing

private let zone = TimeZone(identifier: "America/New_York")!

private func testDate(_ hour: Int, _ minute: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: 4, hour: hour, minute: minute))!
}

private func repoRoot(from filePath: String = #filePath) -> URL {
    URL(fileURLWithPath: filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

@Test func preferencesDefaultToKeepingDisplayAwakeOnFirstRun() {
    let suite = "com.willcraig.awake.test.\(UUID().uuidString)"
    let prefs = MenuPreferences(suiteName: suite)
    defer { prefs.reset() }
    prefs.reset()

    #expect(prefs.suiteName == suite)
    #expect(prefs.keepDisplayAwake == true)
    #expect(MenuPreferences.defaultKeepDisplayAwake == true)
}

@Test func preferencesPersistAcrossInstancesAndResetToDefault() {
    let suite = "com.willcraig.awake.test.\(UUID().uuidString)"
    let first = MenuPreferences(suiteName: suite)
    defer { first.reset() }
    first.reset()

    first.keepDisplayAwake = false
    let second = MenuPreferences(suiteName: suite)
    #expect(second.keepDisplayAwake == false)

    second.keepDisplayAwake = true
    let third = MenuPreferences(suiteName: suite)
    #expect(third.keepDisplayAwake == true)

    third.keepDisplayAwake = false
    third.reset()
    let fresh = MenuPreferences(suiteName: suite)
    #expect(fresh.keepDisplayAwake == true)
}

@Test func preferencesRecoverFromCorruptNonBoolValue() throws {
    let suite = "com.willcraig.awake.test.\(UUID().uuidString)"
    let raw = try #require(UserDefaults(suiteName: suite))
    defer { raw.removePersistentDomain(forName: suite) }

    raw.set("not-a-bool", forKey: MenuPreferences.keepDisplayAwakeKey)
    let prefs = MenuPreferences(defaults: raw, suiteName: suite)
    #expect(prefs.keepDisplayAwake == true)
}

@Test func launchOptionsParseIsolatedStateAndAnimationFlags() {
    let options = MenuLaunchOptions.parse(
        arguments: [
            "--socket", "/tmp/awake-ui/custom.sock",
            "--state-dir", "/tmp/awake-ui/state",
            "--defaults-suite", "com.willcraig.awake.uitest.1",
            "--reset-preferences",
            "--uitesting",
        ],
        environment: ["AWAKE_DEFAULTS_SUITE": "ignored-by-flag"]
    )
    #expect(options.socketPath == "/tmp/awake-ui/custom.sock")
    #expect(options.stateDirectory == "/tmp/awake-ui/state")
    #expect(options.defaultsSuite == "com.willcraig.awake.uitest.1")
    #expect(options.resetPreferences == true)
    #expect(options.uiTesting == true)
    #expect(options.disableAnimations == true)
    #expect(options.pollInterval == 0.25)
    #expect(options.pollEveryPulses == 1)

    let locations = options.resolvedLocations(environment: [:])
    #expect(locations.directory.path == "/tmp/awake-ui/state")
    #expect(locations.socketPath == "/tmp/awake-ui/custom.sock")

    let envOnly = MenuLaunchOptions.parse(
        arguments: ["--disable-animations"],
        environment: ["AWAKE_DEFAULTS_SUITE": "com.willcraig.awake.env"]
    )
    #expect(envOnly.defaultsSuite == "com.willcraig.awake.env")
    #expect(envOnly.disableAnimations == true)
    #expect(envOnly.uiTesting == false)
    #expect(envOnly.pollInterval == 1.0)
    #expect(envOnly.pollEveryPulses == 2)

    let stateOnly = MenuLaunchOptions.parse(arguments: ["--state-dir", "/tmp/awake-only-state"], environment: [:])
    let derived = stateOnly.resolvedLocations(environment: [:])
    #expect(derived.directory.path == "/tmp/awake-only-state")
    #expect(derived.socketPath == "/tmp/awake-only-state/awake.sock")
}

@Test func entitlementsPlistIsValidAndUnsandboxed() throws {
    let url = repoRoot().appendingPathComponent("packaging/Awake.entitlements")
    let data = try Data(contentsOf: url)
    let decoded = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    let root = try #require(decoded as? [String: Any])
    #expect(root["com.apple.security.app-sandbox"] == nil)
    #expect(root.isEmpty)
}

@Test func menuInfoPlistMatchesProductAndBundleContract() throws {
    let url = repoRoot().appendingPathComponent("Sources/AwakeMenu/Info.plist")
    let data = try Data(contentsOf: url)
    let decoded = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    let root = try #require(decoded as? [String: Any])

    #expect(root["CFBundleIdentifier"] as? String == Policy.bundleIdentifier)
    #expect(root["CFBundleIdentifier"] as? String == AwakeApp.bundleIdentifier)
    #expect(root["CFBundleName"] as? String == "Awake")
    #expect(root["CFBundleDisplayName"] as? String == "Awake")
    #expect(root["CFBundleExecutable"] as? String == "AwakeMenuBar")
    #expect(root["CFBundlePackageType"] as? String == "APPL")
    // Checked-in plists carry only obviously-fake placeholders; the built
    // bundle is stamped with the git-derived version and build number at
    // build/release time (scripts/version.ts, AGENTS.md). Never hand-bump.
    #expect(root["CFBundleShortVersionString"] as? String == "0.0.0")
    #expect(root["CFBundleVersion"] as? String == "0")
    #expect(root["CFBundleInfoDictionaryVersion"] as? String == "6.0")
    #expect(root["LSMinimumSystemVersion"] as? String == "14.0")
    #expect(root["LSUIElement"] as? Bool == true)
    let appNapKey = "NSAppSl" + "eepDisabled"
    #expect(root[appNapKey] as? Bool == true)
}

@Test func productVersionComesFromTheGitDerivedStamp() throws {
    // A fresh clone compiles against the tracked placeholder; CI stamps
    // the real version with `bun scripts/version.ts --write-swift` before
    // building. Either state is valid here; any other hardcoded string
    // fails. The Bun --check is strict about which state a build reports.
    let majorMinor = try versionMajorMinor()
    if Policy.productVersion == "0.0.0-unstamped" {
        #expect(Policy.buildNumber == "0")
    } else {
        #expect(Policy.productVersion.hasPrefix("\(majorMinor)."), "productVersion \(Policy.productVersion) must start with MAJOR_MINOR \(majorMinor)")
        #expect(isThreePartVersion(Policy.productVersion), "productVersion \(Policy.productVersion) must be MAJOR.MINOR.PATCH")
        #expect(Policy.buildNumber != "0" && Policy.buildNumber.allSatisfy(\.isNumber), "buildNumber \(Policy.buildNumber) must be a stamped count")
    }
}

private func versionMajorMinor() throws -> String {
    let text = try String(contentsOf: repoRoot().appendingPathComponent("VERSION"), encoding: .utf8)
    for line in text.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("MAJOR_MINOR=") {
            return String(trimmed.dropFirst("MAJOR_MINOR=".count))
        }
    }
    Issue.record("VERSION is missing MAJOR_MINOR")
    return "0.0"
}

private func isThreePartVersion(_ version: String) -> Bool {
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
}

@Test func menuBarHoldsIndefinitelyAndTurnAllOffFlow() throws {
    let now = testDate(14, 0)
    let manual = ManualClock(AwakeTime(wall: now, monotonic: 10_000, timeZone: zone))
    let backend = InMemoryPowerAssertionBackend()
    let engine = try HoldEngine(
        backend: backend,
        processes: NullProcesses(),
        files: NullFiles(),
        apps: NullApps(),
        store: nil,
        clock: manual,
        identity: DaemonIdentity(pid: 7, version: Policy.productVersion, startedAt: now, socketPath: "/tmp/awake.sock")
    )
    let menuPeer = PeerCredential(uid: 1, pid: 10, processPath: "/tmp/Awake.app/Contents/MacOS/AwakeMenuBar", processStart: "1.000000")
    let cliPeer = PeerCredential(uid: 1, pid: 11, processPath: "/tmp/Awake.app/Contents/MacOS/awake", processStart: "2.000000")
    let transport = DirectEngineTransport(engine: engine, peer: menuPeer)

    let idlePresentation = presentMenu(engine.status(), now: now, timeZone: zone)
    #expect(idlePresentation.idleLine == MenuCopy.idle)
    #expect(!idlePresentation.iconIsActive)
    #expect(MenuCopy.turnAllOff == "Turn all off")

    let started = try startMenuHold(request: .indefinite, display: true, now: now, timeZone: zone, transport: transport)
    guard case .daemon(let menuHold) = started else {
        Issue.record("expected daemon hold for Indefinitely")
        return
    }
    #expect(menuHold.owner == menuHoldOwner)
    #expect(menuHold.hardExpiresAt == nil)
    #expect(menuHold.interactive)

    let cliHold = try engine.create(
        CreateCommand(owner: "cli", reason: "build", display: false, mode: .duration(seconds: 1800)),
        peer: cliPeer
    ).hold

    let activeStatus = engine.status()
    let adopted = try #require(adoptedMenuHold(in: activeStatus.holds))
    let otherRows = menuRows(for: activeStatus.holds.filter { $0.id != adopted.id }, now: now, timeZone: zone)
    let activeMenu = sessionMenu(SessionMenuModel(
        session: menuSession(from: adopted),
        now: now,
        timeZone: zone,
        keepDisplayAwake: true,
        runningApps: [],
        otherHolds: otherRows
    ))
    let flatTitles = flattenTitles(activeMenu)
    #expect(flatTitles.contains("Indefinitely"))
    #expect(flatTitles.contains("End Session"))
    #expect(flatTitles.contains("Other holds"))
    #expect(flatTitles.contains { $0.hasPrefix("cli · awake") })

    let presentation = presentMenu(activeStatus, now: now, timeZone: zone)
    #expect(presentation.rows.count == 2)
    #expect(presentation.footer == "2 holds")
    #expect(presentation.iconIsActive)

    // Turning all off clears both the interactive menu hold and the CLI hold.
    let cleared = try engine.release(.all)
    #expect(Set(cleared) == Set([menuHold.id, cliHold.id]))
    #expect(engine.status().holds.isEmpty)
    #expect(!engine.status().effective.keepingSystemAwake)
    #expect(!engine.status().effective.keepingDisplayAwake)
    #expect(backend.snapshot().isEmpty)

    let after = presentMenu(engine.status(), now: now, timeZone: zone)
    #expect(after.idleLine == MenuCopy.idle)
    #expect(!after.iconIsActive)
}

private func flattenTitles(_ entries: [SessionMenuEntry]) -> [String] {
    var result: [String] = []
    for entry in entries {
        switch entry {
        case .header(let title):
            result.append(title)
        case .command(let cmd):
            result.append(cmd.title)
        case .submenu(let title, let children):
            result.append(title)
            result.append(contentsOf: flattenTitles(children))
        case .separator, .otherTime:
            break
        }
    }
    return result
}

private final class DirectEngineTransport: MenuHoldTransport, @unchecked Sendable {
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

private final class NullProcesses: ProcessTable, @unchecked Sendable {
    func process(pid: Int32) -> ProcessSnapshot? { nil }
}

private final class NullFiles: FileProber, @unchecked Sendable {
    func probe(path: String) -> FileProbe { .missing }
}

private final class NullApps: AppListing, @unchecked Sendable {
    func runningApplications() -> [ListedApp] { [] }
    func systemKnowsBundleIdentifier(_ bundleIdentifier: String) -> Bool { false }
}
