import AwakeCore
import AwakeDaemon
import AwakeTestSupport
import Foundation
import Testing

private let installedDaemon = "/Applications/Awake.app/Contents/MacOS/awake-daemon"
private let installedBundle = "/Applications/Awake.app"

@Test func installedDaemonOpensItsAppBundleForTheFirstHold() {
    let bundle = menuBarBundleToOpen(executablePath: installedDaemon, holdsBefore: 0, interactive: false)
    #expect(bundle?.path == installedBundle)
}

@Test func swiftBuildDaemonDoesNotOpenTheMenu() {
    let paths = [
        "/tmp/awake/.build/debug/awake-daemon",
        "/tmp/awake/.build/x86_64-unknown-linux-gnu/debug/awake-daemon",
        "/tmp/awake/.build/arm64-apple-macosx/debug/awake-daemon",
        "awake-daemon",
        "",
        "/Applications/Awake.app/awake-daemon",
    ]
    for path in paths {
        #expect(menuBarBundleToOpen(executablePath: path, holdsBefore: 0, interactive: false) == nil)
    }
}

@Test func aLaterOrInteractiveHoldDoesNotOpenTheMenu() {
    #expect(menuBarBundleToOpen(executablePath: installedDaemon, holdsBefore: 1, interactive: false) == nil)
    #expect(menuBarBundleToOpen(executablePath: installedDaemon, holdsBefore: 0, interactive: true) == nil)
    let home = "/Users/will/Applications/Awake.app/Contents/MacOS/awake-daemon"
    #expect(menuBarBundleToOpen(executablePath: home, holdsBefore: 0, interactive: false)?.path == "/Users/will/Applications/Awake.app")
    let dotted = "/Applications/Awake.app/Contents/MacOS/../MacOS/awake-daemon"
    #expect(menuBarBundleToOpen(executablePath: dotted, holdsBefore: 0, interactive: false)?.path == installedBundle)
}

@Test func openingTheMenuIsNotALoginItem() throws {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/AwakeDaemon/MenuBarLaunch.swift")
    let text = try String(contentsOf: url, encoding: .utf8)
    #expect(!text.contains("SMApp" + "Service"))
    #expect(!text.contains(".register("))
    #expect(text.contains("openApplication"))
    #expect(text.contains("IdleMenuBarLauncher"))
}

@Test func firstNonInteractiveHoldOpensTheMenuOnce() throws {
    let launcher = RecordingMenuBarLauncher()
    let (server, locations) = try runningServer(executablePath: installedDaemon, launcher: launcher)
    defer {
        server.stopForTests()
        try? FileManager.default.removeItem(at: locations.directory)
    }
    let socket = locations.socketPath
    _ = try retrying {
        try awakeTransact(try encodeRequest(.create(hold("rendering"))), socketPath: socket)
    }
    #expect(launcher.paths() == [installedBundle])

    _ = try awakeTransact(try encodeRequest(.create(hold("second"))), socketPath: socket)
    #expect(launcher.paths() == [installedBundle])

    _ = try awakeTransact(try encodeRequest(.release(.all)), socketPath: socket)
    _ = try awakeTransact(try encodeRequest(.create(hold("again"))), socketPath: socket)
    #expect(launcher.paths() == [installedBundle, installedBundle])
}

@Test func swiftBuildServerDoesNotOpenTheMenu() throws {
    let launcher = RecordingMenuBarLauncher()
    let (server, locations) = try runningServer(
        executablePath: "/tmp/awake/.build/debug/awake-daemon",
        launcher: launcher
    )
    defer {
        server.stopForTests()
        try? FileManager.default.removeItem(at: locations.directory)
    }
    _ = try retrying {
        try awakeTransact(try encodeRequest(.create(hold("rendering"))), socketPath: locations.socketPath)
    }
    #expect(launcher.paths().isEmpty)
}

@Test func anInteractiveHoldDoesNotOpenTheMenu() throws {
    let launcher = RecordingMenuBarLauncher()
    let (server, locations) = try runningServer(executablePath: installedDaemon, launcher: launcher)
    defer {
        server.stopForTests()
        try? FileManager.default.removeItem(at: locations.directory)
    }
    var command = hold("menu")
    command.interactive = true
    _ = try retrying {
        try awakeTransact(try encodeRequest(.create(command)), socketPath: locations.socketPath)
    }
    #expect(launcher.paths().isEmpty)
}

private func hold(_ reason: String) -> CreateCommand {
    CreateCommand(owner: "cli", reason: reason, mode: .duration(seconds: 60))
}

private func runningServer(
    executablePath: String,
    launcher: RecordingMenuBarLauncher
) throws -> (AwakeServer, AwakeLocations) {
    let locations = makeIsolatedLocations()
    do {
        let server = try AwakeServer(
            locations: locations,
            backend: InMemoryPowerAssertionBackend(),
            menuLauncher: launcher,
            executablePath: executablePath
        )
        try server.startForTests()
        return (server, locations)
    } catch {
        try? FileManager.default.removeItem(at: locations.directory)
        throw error
    }
}

private final class RecordingMenuBarLauncher: MenuBarLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [String] = []

    func openMenuBar(at bundleURL: URL) {
        lock.lock()
        opened.append(bundleURL.path)
        lock.unlock()
    }

    func paths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }
}
