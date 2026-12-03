import AwakeCore
import Foundation

public struct MenuRow: Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var reason: String
    public var end: String

    public init(id: UUID, title: String, reason: String, end: String) {
        self.id = id
        self.title = title
        self.reason = reason
        self.end = end
    }
}

public struct MenuPresentation: Equatable, Sendable {
    public var idleLine: String?
    public var rows: [MenuRow]
    public var displayLine: String?
    public var footer: String?
    public var tooltip: String?
    public var iconIsActive: Bool

    public init(idleLine: String?, rows: [MenuRow], displayLine: String?, footer: String?, tooltip: String?, iconIsActive: Bool) {
        self.idleLine = idleLine
        self.rows = rows
        self.displayLine = displayLine
        self.footer = footer
        self.tooltip = tooltip
        self.iconIsActive = iconIsActive
    }
}

public enum MenuCopy {
    public static let idle = "Nothing is holding this Mac awake."
    public static let display = "Display staying on"
    public static let turnAllOff = "Turn all off"
    public static let daemonDown = "awake serve is not running"

    public static func indefiniteUpFor(hours: Int) -> String {
        "Indefinitely has been up for \(hours) hours"
    }
}

/// One Other-holds row: owner, creator process, reason, and `menuEnd`.
public func otherHoldLine(_ row: MenuRow) -> String {
    "\(row.title) — \(row.reason) — \(row.end)"
}

public enum MenuStart: Equatable, Sendable {
    case indefinite
    case duration(String)
    case until(String)
}

/// Quitting the menu bar app is not a release. The daemon keeps the assertions.
public let menuReleasesHoldsOnQuit = false

/// Whether a status poll proves the daemon answered. Only a connect-level
/// `daemon_unavailable` means "not running"; any other answer, even an
/// error, came from a live daemon.
public func daemonRunning(afterPollError error: Error?) -> Bool {
    guard let error else { return true }
    guard let failure = error as? AwakeFailure else { return true }
    return failure.code != "daemon_unavailable"
}

public func menuRows(for holds: [Hold], now: Date, timeZone: TimeZone) -> [MenuRow] {
    holds.map { hold in
        MenuRow(
            id: hold.id,
            title: "\(hold.owner) · \(hold.creatorProcess)",
            reason: hold.reason,
            end: menuEnd(hold, now: now, timeZone: timeZone)
        )
    }
}

public func presentMenu(_ status: StatusDocument, now: Date, timeZone: TimeZone) -> MenuPresentation {
    let rows = menuRows(for: status.holds, now: now, timeZone: timeZone)
    let tooltip: String?
    if rows.count == 1, let row = rows.first {
        tooltip = "\(status.holds[0].owner) — \(row.reason) — \(row.end)"
    } else {
        tooltip = nil
    }
    return MenuPresentation(
        idleLine: rows.isEmpty ? MenuCopy.idle : nil,
        rows: rows,
        displayLine: status.effective.keepingDisplayAwake ? MenuCopy.display : nil,
        footer: rows.count > 1 ? "\(rows.count) holds" : nil,
        tooltip: tooltip,
        iconIsActive: !rows.isEmpty
    )
}

public func menuEnd(_ hold: Hold, now: Date, timeZone: TimeZone) -> String {
    switch hold.mode {
    case .indefinite:
        return "until you turn it off"
    case .duration(_, let until):
        return formatRemaining(until.timeIntervalSince(now))
    case .until(let until, _):
        return "until \(clockString(until, timeZone: timeZone))"
    case .whileApp(_, let name, _):
        return "until \(name) quits"
    case .whileFile(let path, _, let phase, _):
        let name = URL(fileURLWithPath: path).lastPathComponent
        if phase == .waiting {
            return "waiting for \(name)"
        }
        return "until \(name) stops changing"
    case .whilePid(let pid, _, _):
        return "until pid \(pid) ends"
    }
}

public func makeMenuHold(
    reason: String,
    start: MenuStart,
    display: Bool,
    owner: String,
    now: Date,
    timeZone: TimeZone
) throws -> CreateCommand {
    let cleanOwner = try validateOwner(owner)
    let cleanReason = try validateReason(reason)
    let mode: ModeInput
    switch start {
    case .indefinite:
        mode = .indefinite
    case .duration(let text):
        mode = .duration(seconds: try parseDuration(text))
    case .until(let text):
        let parsed = try parseUntil(text, now: now, timeZone: timeZone)
        mode = .until(date: parsed.date, rolledToNextDay: parsed.rolledToNextDay)
    }
    return CreateCommand(
        owner: cleanOwner,
        reason: cleanReason,
        interactive: true,
        display: display,
        mode: mode
    )
}

func formatRemaining(_ interval: TimeInterval) -> String {
    let seconds = max(0, Int(interval.rounded()))
    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60
    if hours > 0 && minutes > 0 { return "\(hours)h \(minutes)m" }
    if hours > 0 { return "\(hours)h" }
    if minutes > 0 { return "\(minutes)m" }
    return "\(seconds)s"
}

func clockString(_ date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
}
