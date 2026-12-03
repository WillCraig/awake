#if os(macOS)
import AppKit
import AwakeApp
import AwakeAssertions
import AwakeCore
import AwakeDaemon
import os

private let sessionLogger = Logger(subsystem: "pro.willc.awake", category: "menu-session")

/// Holds an activity assertion and blocks automatic termination for the whole
/// session. The power assertions belong to this process, so an App Nap or a
/// reaped accessory app would drop them mid-session.
final class ProcessSessionKeepAlive: SessionKeepAlive, @unchecked Sendable {
    private let lock = NSLock()
    private var activity: NSObjectProtocol?
    private var terminationReason: String?

    func begin(reason: String) {
        lock.lock()
        defer { lock.unlock() }
        guard activity == nil else { return }
        let info = ProcessInfo.processInfo
        activity = info.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
        info.disableAutomaticTermination(reason)
        terminationReason = reason
    }

    func end() {
        lock.lock()
        defer { lock.unlock() }
        guard let token = activity else { return }
        let info = ProcessInfo.processInfo
        info.endActivity(token)
        if let reason = terminationReason {
            info.enableAutomaticTermination(reason)
        }
        activity = nil
        terminationReason = nil
    }
}

/// A menu session is an interactive hold on the daemon when the socket
/// accepts it. The assertion ID stays in that process, so quitting the menu
/// leaves the hold up for `awake status` and `awake off`. Closing the menu
/// panel still does not end anything. When the daemon cannot be reached, the
/// status item's `MenuSessionController` holds the assertion in this process
/// instead, and quit ends that local session. This does not call
/// `SMAppService.register()`. Kickstart runs only for an already-enabled agent.
@main
enum AwakeMenuMain {
    static func main() {
        // Process entry is the main thread, which owns the status item.
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            app.delegate = AwakeMenuDelegate.shared
            app.run()
        }
    }
}

@MainActor
final class AwakeMenuDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let shared = AwakeMenuDelegate()
    static let displayDefaultsKey = MenuPreferences.keepDisplayAwakeKey

    private let launchOptions: MenuLaunchOptions
    private let preferences: MenuPreferences
    private let controller: MenuSessionController
    private let prober = WatchedFileProber()
    private let socketPath: String
    /// Set when the daemon, not this process, owns the menu session.
    private var daemonHold: Hold?
    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private var otherHolds: [MenuRow] = []
    private var daemonRunning = true
    private var lastError: String?
    private var menuOpen = false
    private var pulses = 0
    private var settingsWindow: NSWindow?
    private var settingsCheckbox: NSButton?

    private override init() {
        let environment = ProcessInfo.processInfo.environment
        launchOptions = MenuLaunchOptions.parse(
            arguments: Array(CommandLine.arguments.dropFirst()),
            environment: environment
        )
        preferences = MenuPreferences(suiteName: launchOptions.defaultsSuite)
        if launchOptions.resetPreferences {
            preferences.reset()
        }
        controller = MenuSessionController(
            backend: IOKitPowerAssertionBackend(),
            clock: SystemClock(),
            keepDisplayAwake: preferences.keepDisplayAwake,
            keepAlive: ProcessSessionKeepAlive(),
            log: { level, message in
                switch level {
                case .info:
                    sessionLogger.info("\(message, privacy: .public)")
                case .error:
                    sessionLogger.error("\(message, privacy: .public)")
                }
            }
        )
        socketPath = launchOptions.resolvedLocations(environment: environment).socketPath
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.setAccessibilityIdentifier("awake.statusItem")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        applyIcon()
        timer = Timer.scheduledTimer(
            timeInterval: launchOptions.pollInterval,
            target: self,
            selector: #selector(pulse),
            userInfo: nil,
            repeats: true
        )
        pollOtherHolds()
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        if menuQuitAction(daemonOwnsAssertion: daemonHold != nil) == .endLocalSession {
            try? controller.end()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        rebuild(menu)
        pollOtherHolds()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
    }

    @objc private func pulse() {
        let kind = controller.session?.kind
        let appRunning: Bool
        let file: FileProbe?
        if case .whileApp(let bundleId, let name) = kind {
            appRunning = workspaceIsRunning(bundleId: bundleId, name: name)
            file = nil
        } else if case .whileFile(let path, _) = kind {
            appRunning = true
            file = prober.probe(path: path)
        } else {
            appRunning = true
            file = nil
        }
        let ended: SessionEndReason?
        do {
            ended = try controller.tick(appRunning: appRunning, file: file)
        } catch {
            ended = nil
            sessionLogger.error("session tick failed: \(String(describing: error), privacy: .public)")
        }
        if ended != nil, daemonHold == nil {
            lastError = nil
        }
        applyIcon()
        if menuOpen, let menu = statusItem?.menu {
            if visibleSession() == nil, ended != nil {
                rebuild(menu)
            } else if let session = visibleSession() {
                let now = Date()
                if let header = menu.item(withTag: 1) {
                    header.title = sessionStatusTitle(session, now: now, timeZone: .current)
                }
                if let line = indefiniteLongSessionLine(session, now: now) {
                    if let notice = menu.item(withTag: 2) {
                        notice.title = line
                    } else {
                        rebuild(menu)
                    }
                }
            }
        }
        pulses += 1
        if pulses % launchOptions.pollEveryPulses == 0 {
            pollOtherHolds()
        }
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        guard let token = sender.representedObject as? MenuToken else { return }
        switch token.action {
        case .end:
            endVisibleSession()
        case .turnAllOff:
            turnAllOff()
        case .releaseHold(let id):
            releaseHold(id)
        case .display:
            toggleDisplay()
        case .settings:
            showSettings()
        case .about:
            NSApp.activate()
            NSApp.orderFrontStandardAboutPanel(nil)
        case .quit:
            NSApp.terminate(nil)
        case .whileFile:
            chooseFile()
        case .start(let request):
            begin(request)
        case .ignore:
            break
        }
        applyIcon()
    }

    @objc private func settingsDisplayChanged(_ sender: NSButton) {
        do {
            try applyDisplayPreference(sender.state == .on)
            lastError = nil
        } catch {
            sender.state = controller.keepDisplayAwake ? .on : .off
            lastError = describe(error)
            NSSound.beep()
        }
        applyIcon()
    }

    private func begin(_ request: SessionRequest) {
        do {
            let placed = try startMenuHold(
                request: request,
                display: controller.keepDisplayAwake,
                now: Date(),
                timeZone: .current,
                transport: transport()
            )
            switch placed {
            case .daemon(let hold):
                if controller.session != nil {
                    try? controller.end()
                }
                daemonHold = hold
            case .local:
                daemonHold = nil
                try controller.start(request)
            }
            lastError = nil
        } catch {
            lastError = describe(error)
            NSSound.beep()
        }
    }

    private func endVisibleSession() {
        do {
            let stop = try stopMenuSession(daemonHoldID: daemonHold?.id, transport: transport())
            switch stop {
            case .releasedDaemon:
                daemonHold = nil
            case .endLocal:
                try controller.end()
            }
            lastError = nil
        } catch {
            lastError = describe(error)
            NSSound.beep()
        }
    }

    private func toggleDisplay() {
        do {
            try applyDisplayPreference(!controller.keepDisplayAwake)
            lastError = nil
        } catch {
            lastError = describe(error)
            NSSound.beep()
        }
    }

    private func applyDisplayPreference(_ enabled: Bool) throws {
        if let hold = daemonHold {
            daemonHold = try transport().setDisplay(id: hold.id, enabled: enabled)
        }
        try controller.setKeepDisplayAwake(enabled)
        preferences.keepDisplayAwake = controller.keepDisplayAwake
        settingsCheckbox?.state = controller.keepDisplayAwake ? .on : .off
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch"
        NSApp.activate()
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        begin(.whileFile(path: path, settleSeconds: Policy.defaultSettleSeconds))
    }

    private func submitOtherTime(until: Bool, hours: Int, minutes: Int) -> Bool {
        if until {
            begin(.until(hour: hours, minute: minutes))
        } else {
            begin(.duration(hours: hours, minutes: minutes))
        }
        applyIcon()
        return lastError == nil
    }

    private func showSettings() {
        NSApp.activate()
        if settingsWindow == nil {
            settingsWindow = makeSettingsWindow()
        }
        settingsCheckbox?.state = controller.keepDisplayAwake ? .on : .off
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func makeSettingsWindow() -> NSWindow {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 150))
        let checkbox = NSButton(
            checkboxWithTitle: "Keep display awake",
            target: self,
            action: #selector(settingsDisplayChanged(_:))
        )
        checkbox.frame = NSRect(x: 20, y: 108, width: 340, height: 24)
        checkbox.state = controller.keepDisplayAwake ? .on : .off
        checkbox.setAccessibilityIdentifier("awake.settings.keepDisplayAwake")
        let note = NSTextField(wrappingLabelWithString: "A session holds a power assertion until you end it, the timer runs out, or the app or download you picked finishes. Closing the lid can still sleep this Mac.")
        note.frame = NSRect(x: 18, y: 16, width: 344, height: 84)
        content.addSubview(checkbox)
        content.addSubview(note)
        settingsCheckbox = checkbox
        let window = NSWindow(
            contentRect: content.frame,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.setAccessibilityIdentifier("awake.settings.window")
        if launchOptions.disableAnimations {
            window.animationBehavior = .none
        }
        window.contentView = content
        window.isReleasedWhenClosed = false
        return window
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        if let lastError {
            let item = NSMenuItem(title: lastError, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        let session = visibleSession()
        let model = SessionMenuModel(
            session: session,
            now: Date(),
            timeZone: .current,
            keepDisplayAwake: controller.keepDisplayAwake,
            runningApps: currentApps(),
            otherHolds: otherHolds,
            daemonRunning: daemonRunning
        )
        for entry in sessionMenu(model) {
            menu.addItem(makeItem(entry))
        }
        if let session {
            let base = lastError == nil ? 0 : 1
            menu.item(at: base)?.tag = 1
            let now = Date()
            if let line = indefiniteLongSessionLine(session, now: now),
               let notice = menu.item(withTitle: line) {
                notice.tag = 2
            }
        }
    }

    private func makeItem(_ entry: SessionMenuEntry) -> NSMenuItem {
        switch entry {
        case .header(let title):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        case .separator:
            return .separator()
        case .otherTime:
            let item = NSMenuItem()
            let form = OtherTimeForm(frame: .zero)
            form.onContinue = { [weak self] until, hours, minutes in
                self?.submitOtherTime(until: until, hours: hours, minutes: minutes) ?? false
            }
            item.view = form
            return item
        case .command(let command):
            let item = NSMenuItem(title: command.title, action: #selector(runCommand(_:)), keyEquivalent: command.shortcut?.key ?? "")
            item.identifier = NSUserInterfaceItemIdentifier("awake.menu.\(command.id)")
            item.target = self
            item.isEnabled = command.enabled
            item.state = command.checked ? .on : .off
            if command.shortcut?.command == true {
                item.keyEquivalentModifierMask = .command
            }
            item.representedObject = token(for: command)
            if !command.enabled {
                item.action = nil
            }
            return item
        case .submenu(let title, let children):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            submenu.autoenablesItems = false
            for child in children {
                submenu.addItem(makeItem(child))
            }
            item.submenu = submenu
            return item
        }
    }

    private func token(for command: SessionMenuCommand) -> MenuToken {
        switch command.id {
        case "end":
            return MenuToken(.end)
        case "turn-all-off":
            return MenuToken(.turnAllOff)
        case "display":
            return MenuToken(.display)
        case "settings":
            return MenuToken(.settings)
        case "about":
            return MenuToken(.about)
        case "quit":
            return MenuToken(.quit)
        case "while-file":
            return MenuToken(.whileFile)
        default:
            if let request = command.request {
                return MenuToken(.start(request))
            }
            if let daemonRequest = menuDaemonRequest(for: command.id), case .release(.id(let id)) = daemonRequest {
                return MenuToken(.releaseHold(id))
            }
            return MenuToken(.ignore)
        }
    }

    private func turnAllOff() {
        try? controller.end()
        daemonHold = nil
        otherHolds = []
        lastError = nil
        dispatch(.release(.all))
    }

    private func releaseHold(_ id: UUID) {
        otherHolds.removeAll { $0.id == id }
        dispatch(.release(.id(id)))
    }

    private func dispatch(_ request: ClientRequest) {
        let path = socketPath
        DispatchQueue.global(qos: .utility).async {
            let outcome: DaemonRequestOutcome
            do {
                _ = try awakeTransact(try encodeRequest(request), socketPath: path)
                outcome = .ok
            } catch {
                outcome = daemonRequestOutcome(error)
            }
            Task { @MainActor in
                AwakeMenuDelegate.shared.finishDaemon(outcome)
            }
        }
    }

    private func finishDaemon(_ outcome: DaemonRequestOutcome) {
        switch outcome {
        case .ok:
            lastError = nil
        case .daemonDown:
            daemonRunning = false
        case .failed(let message):
            lastError = message
            NSSound.beep()
        }
        applyIcon()
        pollOtherHolds()
        if menuOpen, let menu = statusItem?.menu {
            rebuild(menu)
        }
    }

    private func applyIcon() {
        guard let statusItem else { return }
        let active = sessionMenuIconIsActive(session: visibleSession(), otherHoldCount: otherHolds.count)
        let symbol = menuBarSymbol(active: active)
        let description = active ? "Awake" : "Awake is idle"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        statusItem.button?.image = image
        if let session = visibleSession() {
            statusItem.button?.toolTip = sessionStatusTitle(session, now: Date(), timeZone: .current)
        } else if !daemonRunning {
            statusItem.button?.toolTip = MenuCopy.daemonDown
        } else if otherHolds.isEmpty {
            statusItem.button?.toolTip = "Awake"
        } else {
            statusItem.button?.toolTip = otherHolds.map(otherHoldLine).joined(separator: "\n")
        }
    }

    private func currentApps() -> [ListedApp] {
        NSWorkspace.shared.runningApplications.map {
            ListedApp(bundleIdentifier: $0.bundleIdentifier, localizedName: $0.localizedName ?? "")
        }
    }

    private func workspaceIsRunning(bundleId: String?, name: String) -> Bool {
        let apps = NSWorkspace.shared.runningApplications
        if let bundleId {
            return apps.contains { $0.bundleIdentifier == bundleId }
        }
        return apps.contains { ($0.localizedName ?? "").compare(name, options: [.caseInsensitive]) == .orderedSame }
    }

    private func visibleSession() -> MenuSession? {
        if let daemonHold {
            return menuSession(from: daemonHold)
        }
        return controller.session
    }

    private func transport() -> SocketMenuHoldTransport {
        SocketMenuHoldTransport(socketPath: socketPath)
    }

    private func pollOtherHolds() {
        let path = socketPath
        DispatchQueue.global(qos: .utility).async {
            let polled = fetchDaemonHolds(socketPath: path)
            Task { @MainActor in
                AwakeMenuDelegate.shared.applyPolled(polled)
            }
        }
    }

    private func applyPolled(_ polled: PolledHolds) {
        let previousID = daemonHold?.id
        let previousDisplay = daemonHold?.display
        let rows: [MenuRow]
        if let holds = polled.holds {
            if let current = daemonHold {
                if let updated = holds.first(where: { $0.id == current.id && $0.keepsAssertion }) {
                    daemonHold = updated
                } else {
                    daemonHold = nil
                }
            }
            if daemonHold == nil, controller.session == nil, let adopted = adoptedMenuHold(in: holds) {
                daemonHold = adopted
            }
            if daemonHold != nil, controller.session != nil {
                try? controller.end()
            }
            if let hold = daemonHold, controller.session == nil, hold.display != controller.keepDisplayAwake {
                try? controller.setKeepDisplayAwake(hold.display)
                preferences.keepDisplayAwake = controller.keepDisplayAwake
                settingsCheckbox?.state = controller.keepDisplayAwake ? .on : .off
            }
            let sessionID = daemonHold?.id
            rows = menuRows(for: holds.filter { $0.id != sessionID }, now: Date(), timeZone: .current)
        } else {
            // A connect failure means the daemon process, and its assertions, are gone.
            // Any other poll error is not a status document, so the session stays put.
            if !polled.daemonRunning {
                daemonHold = nil
            }
            rows = []
        }
        let changed = rows != otherHolds || polled.daemonRunning != daemonRunning || daemonHold?.id != previousID || daemonHold?.display != previousDisplay
        otherHolds = rows
        daemonRunning = polled.daemonRunning
        applyIcon()
        if changed, menuOpen, let menu = statusItem?.menu {
            rebuild(menu)
        }
    }

    private func installMainMenu() {
        let appMenu = NSMenu()
        let quit = NSMenuItem(title: "Quit Awake", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.addItem(quit)
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        let main = NSMenu()
        main.addItem(appItem)
        NSApp.mainMenu = main
    }

    private func describe(_ error: Error) -> String {
        if let failure = error as? AwakeFailure {
            return failure.message
        }
        return error.localizedDescription
    }
}

/// Crosses from the socket queue to the main actor. `Error` is not Sendable.
private enum DaemonRequestOutcome: Sendable {
    case ok
    case daemonDown
    case failed(String)
}

private final class MenuToken: NSObject {
    enum Action {
        case end
        case turnAllOff
        case releaseHold(UUID)
        case display
        case settings
        case about
        case quit
        case whileFile
        case start(SessionRequest)
        case ignore
    }

    let action: Action

    init(_ action: Action) {
        self.action = action
    }
}

/// File-level so this calls `daemonRunning(afterPollError:)`. Inside the
/// menu class that name is the stored flag, and the `AwakeApp` enum hides
/// the module.
private func daemonRequestOutcome(_ error: Error) -> DaemonRequestOutcome {
    guard daemonRunning(afterPollError: error) else { return .daemonDown }
    let message = (error as? AwakeFailure)?.message ?? error.localizedDescription
    return .failed(message)
}

private struct PolledHolds: Sendable {
    /// Nil when the status read failed. An empty array is a live daemon with no holds.
    var holds: [Hold]?
    var daemonRunning: Bool
}

/// Talks to the daemon socket. `awakeTransactOrKickstart` starts an already
/// enabled LaunchAgent and does not call `SMAppService.register()`.
private struct SocketMenuHoldTransport: MenuHoldTransport, Sendable {
    var socketPath: String

    func create(_ command: CreateCommand) throws -> Hold {
        let data = try awakeTransactOrKickstart(try encodeRequest(.create(command)), socketPath: socketPath)
        return try decodeCreate(data).hold
    }

    func release(_ selector: ReleaseSelector) throws {
        let data = try awakeTransactOrKickstart(try encodeRequest(.release(selector)), socketPath: socketPath)
        _ = try decodeRelease(data)
    }

    func setDisplay(id: UUID, enabled: Bool) throws -> Hold {
        let data = try awakeTransactOrKickstart(
            try encodeRequest(.setDisplay(id: id, enabled: enabled)),
            socketPath: socketPath
        )
        return try decodeHoldResponse(data)
    }

    func currentHolds() throws -> [Hold] {
        let data = try awakeTransactOrKickstart(try encodeRequest(.status), socketPath: socketPath)
        return try decodeStatus(data).holds
    }
}

private func fetchDaemonHolds(socketPath: String) -> PolledHolds {
    do {
        let data = try awakeTransact(try encodeRequest(.status), socketPath: socketPath)
        let status = try decodeStatus(data)
        return PolledHolds(holds: status.holds, daemonRunning: true)
    } catch {
        return PolledHolds(holds: nil, daemonRunning: daemonRunning(afterPollError: error))
    }
}
#else
import Foundation

@main
struct AwakeMenuMain {
    static func main() {
        FileHandle.standardError.write(Data("Awake menu bar is macOS-only\n".utf8))
        exit(1)
    }
}
#endif
