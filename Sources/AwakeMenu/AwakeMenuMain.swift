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

/// The status item keeps `MenuSessionController` for the process lifetime.
/// Closing the menu does not end the session. The previous menu only sent a
/// socket request and never retained an assertion ID, so with `awake serve`
/// not running every item left the Mac free to idle-sleep.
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
    static let displayDefaultsKey = "keepDisplayAwake"

    private let controller: MenuSessionController
    private let prober = WatchedFileProber()
    private let socketPath: String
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
        let stored = UserDefaults.standard.object(forKey: Self.displayDefaultsKey) as? Bool
        controller = MenuSessionController(
            backend: IOKitPowerAssertionBackend(),
            clock: SystemClock(),
            keepDisplayAwake: stored ?? true,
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
        socketPath = resolveLocations(socketFlag: nil, environment: ProcessInfo.processInfo.environment).socketPath
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        applyIcon()
        timer = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(pulse), userInfo: nil, repeats: true)
        pollOtherHolds()
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        try? controller.end()
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        rebuild(menu)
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
        if ended != nil {
            lastError = nil
        }
        applyIcon()
        if menuOpen, let menu = statusItem?.menu {
            if controller.session == nil, ended != nil {
                rebuild(menu)
            } else if let session = controller.session, let header = menu.item(withTag: 1) {
                header.title = sessionStatusTitle(session, now: Date(), timeZone: .current)
            }
        }
        pulses += 1
        if pulses % 2 == 0 {
            pollOtherHolds()
        }
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        guard let token = sender.representedObject as? MenuToken else { return }
        switch token.action {
        case .end:
            try? controller.end()
            lastError = nil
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
            try controller.setKeepDisplayAwake(sender.state == .on)
            UserDefaults.standard.set(controller.keepDisplayAwake, forKey: Self.displayDefaultsKey)
            lastError = nil
        } catch {
            sender.state = controller.keepDisplayAwake ? .on : .off
            lastError = describe(error)
            NSSound.beep()
        }
        applyIcon()
    }

    private func applyOtherHolds(_ rows: [MenuRow], daemonRunning: Bool) {
        let changed = rows != otherHolds || daemonRunning != self.daemonRunning
        otherHolds = rows
        self.daemonRunning = daemonRunning
        applyIcon()
        if changed, menuOpen, let menu = statusItem?.menu {
            rebuild(menu)
        }
    }

    private func begin(_ request: SessionRequest) {
        do {
            try controller.start(request)
            lastError = nil
        } catch {
            lastError = describe(error)
            NSSound.beep()
        }
    }

    private func toggleDisplay() {
        do {
            try controller.setKeepDisplayAwake(!controller.keepDisplayAwake)
            UserDefaults.standard.set(controller.keepDisplayAwake, forKey: Self.displayDefaultsKey)
            settingsCheckbox?.state = controller.keepDisplayAwake ? .on : .off
            lastError = nil
        } catch {
            lastError = describe(error)
            NSSound.beep()
        }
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
        do {
            if until {
                try controller.start(.until(hour: hours, minute: minutes))
            } else {
                try controller.start(.duration(hours: hours, minutes: minutes))
            }
            lastError = nil
            applyIcon()
            return true
        } catch {
            lastError = describe(error)
            return false
        }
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
        let model = SessionMenuModel(
            session: controller.session,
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
        if controller.session != nil {
            menu.item(at: lastError == nil ? 0 : 1)?.tag = 1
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
        let active = sessionMenuIconIsActive(session: controller.session, otherHoldCount: otherHolds.count)
        let symbol = menuBarSymbol(active: active)
        let description = active ? "Awake" : "Awake is idle"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        statusItem.button?.image = image
        if let session = controller.session {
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

    private func pollOtherHolds() {
        let path = socketPath
        DispatchQueue.global(qos: .utility).async {
            let polled = fetchOtherHolds(socketPath: path)
            Task { @MainActor in
                AwakeMenuDelegate.shared.applyOtherHolds(polled.rows, daemonRunning: polled.daemonRunning)
            }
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

private func fetchOtherHolds(socketPath: String) -> (rows: [MenuRow], daemonRunning: Bool) {
    do {
        let data = try awakeTransact(try encodeRequest(.status), socketPath: socketPath)
        let status = try decodeStatus(data)
        return (presentMenu(status, now: Date(), timeZone: .current).rows, true)
    } catch {
        return ([], daemonRunning(afterPollError: error))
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
