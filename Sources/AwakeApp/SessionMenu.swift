import AwakeCore
import Foundation

public struct SessionMenuShortcut: Equatable, Sendable {
    public var key: String
    public var command: Bool

    public init(key: String, command: Bool) {
        self.key = key
        self.command = command
    }
}

public struct SessionMenuCommand: Equatable, Sendable {
    public var id: String
    public var title: String
    public var shortcut: SessionMenuShortcut?
    public var enabled: Bool
    public var checked: Bool
    public var request: SessionRequest?

    public init(
        id: String,
        title: String,
        shortcut: SessionMenuShortcut? = nil,
        enabled: Bool = true,
        checked: Bool = false,
        request: SessionRequest? = nil
    ) {
        self.id = id
        self.title = title
        self.shortcut = shortcut
        self.enabled = enabled
        self.checked = checked
        self.request = request
    }
}

public enum SessionMenuEntry: Equatable, Sendable {
    case header(String)
    case separator
    case command(SessionMenuCommand)
    case submenu(title: String, entries: [SessionMenuEntry])
    case otherTime
}

public struct SessionMenuModel: Equatable, Sendable {
    public var session: MenuSession?
    public var now: Date
    public var timeZone: TimeZone
    public var keepDisplayAwake: Bool
    public var runningApps: [ListedApp]
    public var otherHolds: [MenuRow]
    /// False when the last status poll found no daemon on the socket. The
    /// menu's own session does not need the daemon, but CLI holds do, and a
    /// dead daemon otherwise looks exactly like "no other holds".
    public var daemonRunning: Bool

    public init(
        session: MenuSession?,
        now: Date,
        timeZone: TimeZone,
        keepDisplayAwake: Bool,
        runningApps: [ListedApp],
        otherHolds: [MenuRow],
        daemonRunning: Bool = true
    ) {
        self.session = session
        self.now = now
        self.timeZone = timeZone
        self.keepDisplayAwake = keepDisplayAwake
        self.runningApps = runningApps
        self.otherHolds = otherHolds
        self.daemonRunning = daemonRunning
    }
}

/// Daemon request for a menu command, if that command talks to `awake serve`.
/// End Session is absent: it only ends the menu process's assertions.
public func menuDaemonRequest(for commandID: String) -> ClientRequest? {
    if commandID == "turn-all-off" {
        return .release(.all)
    }
    let prefix = "hold."
    guard commandID.hasPrefix(prefix) else { return nil }
    let raw = String(commandID.dropFirst(prefix.count))
    guard let id = UUID(uuidString: raw) else { return nil }
    return .release(.id(id))
}

public func sessionMenu(_ model: SessionMenuModel) -> [SessionMenuEntry] {
    var entries: [SessionMenuEntry] = []
    if let session = model.session {
        entries.append(.header(sessionStatusTitle(session, now: model.now, timeZone: model.timeZone)))
        if let line = indefiniteLongSessionLine(session, now: model.now) {
            entries.append(.header(line))
        }
        if session.display {
            entries.append(.header(MenuCopy.display))
        }
        entries.append(.command(SessionMenuCommand(
            id: "end",
            title: "End Session",
            shortcut: SessionMenuShortcut(key: "e", command: true)
        )))
        entries.append(turnAllOffEntry())
    } else {
        entries.append(.header("Start New Session:"))
        entries.append(.command(SessionMenuCommand(
            id: "indefinite",
            title: "Indefinitely",
            shortcut: SessionMenuShortcut(key: "i", command: true),
            request: .indefinite
        )))
        entries.append(.submenu(title: "Minutes", entries: minuteEntries))
        entries.append(.submenu(title: "Hours", entries: hourEntries))
        entries.append(.submenu(title: "Other Time/Until", entries: [.otherTime]))
        entries.append(.submenu(title: "While App is Running", entries: appEntries(model.runningApps)))
        entries.append(.command(SessionMenuCommand(
            id: "while-file",
            title: "While File is Downloading…",
            shortcut: SessionMenuShortcut(key: "f", command: true)
        )))
    }
    entries.append(.separator)
    entries.append(.submenu(title: "Quick Settings", entries: quickSettings(model.keepDisplayAwake)))
    entries.append(.command(SessionMenuCommand(
        id: "settings",
        title: "Settings…",
        shortcut: SessionMenuShortcut(key: ",", command: true)
    )))
    entries.append(.command(SessionMenuCommand(id: "about", title: "About Awake")))
    entries.append(.command(SessionMenuCommand(
        id: "quit",
        title: "Quit Awake",
        shortcut: SessionMenuShortcut(key: "q", command: true)
    )))
    if !model.otherHolds.isEmpty {
        entries.append(.separator)
        entries.append(.header("Other holds"))
        if model.session == nil {
            entries.append(turnAllOffEntry())
        }
        for row in model.otherHolds {
            entries.append(.command(SessionMenuCommand(
                id: "hold.\(row.id.uuidString)",
                title: otherHoldLine(row)
            )))
        }
    }
    if !model.daemonRunning {
        entries.append(.separator)
        entries.append(.header(MenuCopy.daemonDown))
    }
    return entries
}

public func sessionMenuIconIsActive(session: MenuSession?, otherHoldCount: Int) -> Bool {
    session != nil || otherHoldCount > 0
}

public func menuBarSymbol(active: Bool) -> String {
    active ? "cup.and.saucer.fill" : "cup.and.saucer"
}

private func turnAllOffEntry() -> SessionMenuEntry {
    .command(SessionMenuCommand(id: "turn-all-off", title: MenuCopy.turnAllOff))
}

private let minuteEntries: [SessionMenuEntry] = [5, 10, 15, 30, 45].map { minutes in
    .command(SessionMenuCommand(
        id: "minutes.\(minutes)",
        title: "\(minutes) Minutes",
        request: .minutes(minutes)
    ))
}

private let hourEntries: [SessionMenuEntry] = [1, 2, 3, 5, 8].map { hours in
    let title = hours == 1 ? "1 Hour" : "\(hours) Hours"
    return .command(SessionMenuCommand(id: "hours.\(hours)", title: title, request: .hours(hours)))
}

private func quickSettings(_ keepDisplayAwake: Bool) -> [SessionMenuEntry] {
    [
        .command(SessionMenuCommand(
            id: "display",
            title: "Keep Display Awake",
            checked: keepDisplayAwake
        )),
        .command(SessionMenuCommand(
            id: "lid",
            title: "Closing the lid can still sleep this Mac",
            enabled: false
        )),
    ]
}

private func appEntries(_ apps: [ListedApp]) -> [SessionMenuEntry] {
    let visible = apps.compactMap { app -> ListedApp? in
        let name = app.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || app.bundleIdentifier == Policy.bundleIdentifier {
            return nil
        }
        return ListedApp(bundleIdentifier: app.bundleIdentifier, localizedName: name)
    }.sorted {
        $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending
    }
    if visible.isEmpty {
        return [.command(SessionMenuCommand(id: "apps.empty", title: "No apps are running", enabled: false))]
    }
    return visible.map { app in
        let id = "app." + (app.bundleIdentifier ?? app.localizedName)
        return .command(SessionMenuCommand(
            id: id,
            title: app.localizedName,
            request: .whileApp(bundleId: app.bundleIdentifier, name: app.localizedName)
        ))
    }
}
