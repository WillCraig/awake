import Foundation
import XCTest

final class AwakeMenuUITests: XCTestCase {
    private var appURL: URL!
    private var tempDir: URL!
    private var stateDir: URL!
    private var socketPath: String!
    private var defaultsSuite: String!
    private var daemonProcess: Process?
    private var launchedApp: XCUIApplication?

    override func setUpWithError() throws {
        continueAfterFailure = false
        appURL = try resolveTargetAppURL()

        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        // Keep the Unix socket path short (macOS sun_path limit is 104 bytes).
        tempDir = URL(fileURLWithPath: "/tmp/awake-ui-\(suffix)", isDirectory: true)
        stateDir = tempDir.appendingPathComponent("state", isDirectory: true)
        socketPath = tempDir.appendingPathComponent("awake.sock").path
        defaultsSuite = "com.willcraig.awake.uitest.\(suffix)"
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let app = launchedApp, app.state != .notRunning {
            app.terminate()
            _ = app.wait(for: .notRunning, timeout: 5)
        }
        launchedApp = nil

        if daemonProcess != nil {
            _ = try? runBundledCLI(["off", "--all"])
            stopDaemon()
        }

        if let suite = defaultsSuite {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }

        if let dir = tempDir, dir.path.hasPrefix("/tmp/awake-ui-") {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func testLaunchAndMenuOpens() throws {
        let app = launchAwakeApp(resetPreferences: true)
        openMenu(in: app)

        XCTAssertTrue(
            app.menuItems["Start New Session:"].waitForExistence(timeout: 5),
            "Expected idle session header in menu"
        )
        XCTAssertTrue(app.menuItems["Indefinitely"].exists, "Expected Indefinitely menu item")
        XCTAssertTrue(settingsMenuItem(in: app).exists, "Expected Settings menu item")
        let quit = app.menuItems["awake.menu.quit"]
        XCTAssertTrue(quit.exists, "Expected Quit Awake menu item")

        quit.click()
        XCTAssertTrue(
            app.wait(for: .notRunning, timeout: 10),
            "Awake should terminate cleanly when Quit Awake is clicked"
        )
    }

    func testStartIndefinitelyAndEndSession() throws {
        try startIsolatedDaemon()
        let app = launchAwakeApp(resetPreferences: true)

        openMenu(in: app)
        let indefinitely = app.menuItems["Indefinitely"]
        XCTAssertTrue(indefinitely.waitForExistence(timeout: 5))
        indefinitely.click()

        waitForCondition(description: "daemon hold count reaches 1 after starting Indefinitely") {
            self.daemonHoldCount() == 1
        }

        openMenu(in: app)
        let endSession = app.menuItems["End Session"]
        XCTAssertTrue(endSession.waitForExistence(timeout: 5), "Expected End Session while hold is active")
        endSession.click()

        waitForCondition(description: "daemon hold count drops to 0 after End Session") {
            self.daemonHoldCount() == 0
        }

        openMenu(in: app)
        XCTAssertTrue(
            app.menuItems["Indefinitely"].waitForExistence(timeout: 5),
            "Expected Indefinitely to reappear after ending session"
        )
        app.typeKey(.escape, modifierFlags: [])
    }

    func testHoldsListAndTurnAllOff() throws {
        try startIsolatedDaemon()

        let created = try runBundledCLI([
            "on", "--for", "60s",
            "--owner", "ui-test",
            "--reason", "ui-test-hold",
            "--no-display",
        ])
        XCTAssertEqual(created.status, 0, "Failed to create external CLI hold: \(created.stderr)")
        waitForCondition(description: "external CLI hold appears on isolated daemon") {
            self.daemonHoldCount() == 1
        }

        let app = launchAwakeApp(resetPreferences: true)

        openMenu(in: app)
        let indefinitely = app.menuItems["Indefinitely"]
        XCTAssertTrue(indefinitely.waitForExistence(timeout: 5))
        indefinitely.click()

        waitForCondition(description: "daemon reports both external hold and menu session") {
            self.daemonHoldCount() == 2
        }

        let externalHoldPredicate = NSPredicate(format: "title CONTAINS[c] %@", "ui-test")
        waitForCondition(timeout: 10, interval: 0.25, description: "Other holds list shows ui-test hold") {
            self.openMenu(in: app)
            let holdItem = app.menuItems.matching(externalHoldPredicate).firstMatch
            if holdItem.waitForExistence(timeout: 1.5) {
                return true
            }
            app.typeKey(.escape, modifierFlags: [])
            return false
        }

        XCTAssertTrue(
            app.menuItems["Other holds"].exists,
            "Expected Other holds header when an external hold is active"
        )

        // Support both Turn all off (when present) and End Session + off --all on main.
        let turnAllOff = app.menuItems["Turn all off"]
        if turnAllOff.exists && turnAllOff.isEnabled {
            turnAllOff.click()
            waitForCondition(description: "Turn all off clears all daemon holds") {
                self.daemonHoldCount() == 0
            }
        } else {
            let endSession = app.menuItems["End Session"]
            XCTAssertTrue(endSession.waitForExistence(timeout: 5), "Expected End Session in menu")
            endSession.click()
            waitForCondition(description: "End Session releases menu hold while keeping external hold") {
                self.daemonHoldCount() == 1
            }
            let off = try runBundledCLI(["off", "--all"])
            XCTAssertEqual(off.status, 0, "off --all failed: \(off.stderr)")
            waitForCondition(description: "off --all clears remaining external hold") {
                self.daemonHoldCount() == 0
            }
        }

        waitForCondition(timeout: 10, interval: 0.25, description: "Other holds disappears once holds are cleared") {
            self.openMenu(in: app)
            let holdItem = app.menuItems.matching(externalHoldPredicate).firstMatch
            let cleared = !holdItem.exists && app.menuItems["Indefinitely"].exists
            app.typeKey(.escape, modifierFlags: [])
            return cleared
        }
    }

    func testPreferencesDefaultAndPersistenceAcrossRelaunch() throws {
        let firstLaunch = launchAwakeApp(resetPreferences: true)
        openSettings(in: firstLaunch)

        let checkbox = keepDisplayCheckbox(in: firstLaunch)
        XCTAssertTrue(checkbox.waitForExistence(timeout: 5), "Expected Keep display awake checkbox")
        XCTAssertEqual(checkbox.value as? Int, 1, "Keep display awake should default to enabled on first run")

        checkbox.click()
        waitForPredicate("value == 0", on: checkbox, description: "Keep display awake becomes unchecked")

        openMenu(in: firstLaunch)
        let quit = firstLaunch.menuItems["awake.menu.quit"]
        XCTAssertTrue(quit.waitForExistence(timeout: 5))
        quit.click()
        XCTAssertTrue(firstLaunch.wait(for: .notRunning, timeout: 10))
        launchedApp = nil

        let secondLaunch = launchAwakeApp(resetPreferences: false)
        openSettings(in: secondLaunch)

        let persistedCheckbox = keepDisplayCheckbox(in: secondLaunch)
        XCTAssertTrue(persistedCheckbox.waitForExistence(timeout: 5))
        XCTAssertEqual(
            persistedCheckbox.value as? Int,
            0,
            "Keep display awake preference should persist as unchecked across relaunch"
        )

        persistedCheckbox.click()
        waitForPredicate("value == 1", on: persistedCheckbox, description: "Keep display awake re-checks")
    }

    // MARK: - Helpers

    private func resolveTargetAppURL() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        let envCandidates = [env["AWAKE_UI_TEST_APP"], env["TEST_RUNNER_AWAKE_UI_TEST_APP"]]
        for candidate in envCandidates.compactMap({ $0 }) where !candidate.isEmpty {
            let url = URL(fileURLWithPath: candidate, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/MacOS/AwakeMenuBar").path) {
                return url
            }
        }

        // Fallback when running directly from Xcode: locate <repo>/.build/ui-test/Awake.app.
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent(".build/ui-test/Awake.app", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("Contents/MacOS/AwakeMenuBar").path) {
                return candidate
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path {
                break
            }
            dir = parent
        }

        throw NSError(
            domain: "AwakeMenuUITests",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Could not find Awake.app for UI testing. Run scripts/test-ui.sh or set AWAKE_UI_TEST_APP to a built Awake.app bundle.",
            ]
        )
    }

    private func launchAwakeApp(resetPreferences: Bool) -> XCUIApplication {
        let app = XCUIApplication(url: appURL)
        let socket: String = socketPath
        let state: String = stateDir.path
        let suite: String = defaultsSuite
        var args: [String] = [
            "--socket", socket,
            "--state-dir", state,
            "--defaults-suite", suite,
            "--disable-animations",
            "--uitesting",
        ]
        if resetPreferences {
            args.append("--reset-preferences")
        }
        app.launchArguments = args
        app.launchEnvironment = [
            "AWAKE_SOCKET": socket,
            "AWAKE_STATE_DIR": state,
            "AWAKE_DEFAULTS_SUITE": suite,
            "AWAKE_NO_KICKSTART": "1",
        ]
        app.launch()
        launchedApp = app
        _ = statusItem(in: app)
        return app
    }

    @discardableResult
    private func statusItem(in app: XCUIApplication) -> XCUIElement {
        let identified = app.statusItems["awake.statusItem"]
        let fallback = app.statusItems.firstMatch
        waitForCondition(timeout: 10, interval: 0.1, description: "Awake status item appears in the menu bar") {
            identified.exists || fallback.exists
        }
        return identified.exists ? identified : fallback
    }

    private func openMenu(in app: XCUIApplication) {
        statusItem(in: app).click()
    }

    private func settingsMenuItem(in app: XCUIApplication) -> XCUIElement {
        let byTitle = app.menuItems["Settings\u{2026}"]
        if byTitle.exists {
            return byTitle
        }
        return app.menuItems["awake.menu.settings"]
    }

    private func openSettings(in app: XCUIApplication) {
        openMenu(in: app)
        let settings = settingsMenuItem(in: app)
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "Expected Settings menu item")
        settings.click()

        let window = settingsWindow(in: app)
        XCTAssertTrue(window.waitForExistence(timeout: 5), "Expected Settings window to open")
    }

    private func settingsWindow(in app: XCUIApplication) -> XCUIElement {
        let identified = app.windows["awake.settings.window"]
        if identified.exists {
            return identified
        }
        return app.windows["Settings"]
    }

    private func keepDisplayCheckbox(in app: XCUIApplication) -> XCUIElement {
        let window = settingsWindow(in: app)
        let identified = window.checkBoxes["awake.settings.keepDisplayAwake"]
        if identified.exists {
            return identified
        }
        return window.checkBoxes["Keep display awake"]
    }

    private func startIsolatedDaemon() throws {
        let daemonURL = appURL.appendingPathComponent("Contents/MacOS/awake-daemon")
        XCTAssertTrue(
            FileManager.default.isExecutableFile(atPath: daemonURL.path),
            "Missing bundled awake-daemon at \(daemonURL.path)"
        )
        let process = Process()
        process.executableURL = daemonURL
        process.environment = isolatedEnvironment()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        daemonProcess = process

        waitForCondition(timeout: 10, interval: 0.05, description: "isolated awake-daemon binds \(socketPath!)") {
            guard process.isRunning else { return false }
            return FileManager.default.fileExists(atPath: self.socketPath) && self.daemonHoldCount() != nil
        }
    }

    private func stopDaemon() {
        guard let process = daemonProcess else { return }
        daemonProcess = nil
        if process.isRunning {
            process.terminate()
            let exited = waitUntilStopped(process, timeout: 5)
            if !exited && process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
    }

    private func waitUntilStopped(_ process: Process, timeout: TimeInterval) -> Bool {
        if !process.isRunning {
            return true
        }
        let expectation = XCTestExpectation(description: "daemon process stops")
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler {
            if !process.isRunning {
                timer.cancel()
                expectation.fulfill()
            }
        }
        timer.resume()
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        timer.cancel()
        return result == .completed
    }

    private func isolatedEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["AWAKE_SOCKET"] = socketPath
        env["AWAKE_STATE_DIR"] = stateDir.path
        env["AWAKE_NO_KICKSTART"] = "1"
        env["AWAKE_OWNER"] = "ui-test"
        return env
    }

    private func runBundledCLI(_ arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let cliURL = appURL.appendingPathComponent("Contents/MacOS/awake")
        let process = Process()
        process.executableURL = cliURL
        process.arguments = arguments
        process.environment = isolatedEnvironment()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(decoding: outData, as: UTF8.self),
            String(decoding: errData, as: UTF8.self)
        )
    }

    private func daemonHoldCount() -> Int? {
        guard let result = try? runBundledCLI(["status", "--json"]), result.status == 0 else {
            return nil
        }
        guard
            let data = result.stdout.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let effective = json["effective"] as? [String: Any],
            let count = effective["holdCount"] as? Int
        else {
            return nil
        }
        return count
    }

    private func waitForPredicate(_ format: String, on element: XCUIElement, timeout: TimeInterval = 5, description: String) {
        let predicate = NSPredicate(format: format)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        XCTAssertEqual(result, .completed, "Timed out waiting for: \(description)")
    }

    private func waitForCondition(
        timeout: TimeInterval = 10,
        interval: TimeInterval = 0.05,
        description: String,
        condition: @escaping () -> Bool
    ) {
        if condition() {
            return
        }
        let expectation = XCTestExpectation(description: description)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler {
            if condition() {
                timer.cancel()
                expectation.fulfill()
            }
        }
        timer.resume()
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        timer.cancel()
        XCTAssertEqual(result, .completed, "Timed out waiting for: \(description)")
    }
}
