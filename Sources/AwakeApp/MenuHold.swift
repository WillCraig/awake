import AwakeCore
import Foundation

/// Owner of a session the menu placed on the daemon. `awake off --owner menu`
/// and `awake off --all` release it. A bare `awake off` still means the
/// default owner, which is `cli` unless `AWAKE_OWNER` is set.
public let menuHoldOwner = "menu"

public enum MenuHoldLocation: Equatable, Sendable {
    /// The daemon process holds the assertion. Quitting the menu leaves it up.
    case daemon(Hold)
    /// This process holds the assertion because the daemon could not be reached.
    case local
}

public enum MenuQuitAction: Equatable, Sendable {
    case leaveDaemonHold
    case endLocalSession
}

public enum MenuSessionStop: Equatable, Sendable {
    case releasedDaemon
    case endLocal
}

public protocol MenuHoldTransport: Sendable {
    func create(_ command: CreateCommand) throws -> Hold
    func release(_ selector: ReleaseSelector) throws
    func setDisplay(id: UUID, enabled: Bool) throws -> Hold
    func currentHolds() throws -> [Hold]
}

/// Timed menu sessions use the interval the person picked, up to 24 hours.
/// Longer than that is a usage error; Indefinitely is the uncapped choice.
public func menuDurationSeconds(_ seconds: Int) throws -> Int {
    if seconds <= 0 {
        throw AwakeFailure.usage("duration must be greater than 0")
    }
    if seconds > 24 * 60 * 60 {
        throw AwakeFailure.usage("duration cannot be longer than 24h; choose Indefinitely")
    }
    return seconds
}

public func menuHoldCommand(
    request: SessionRequest,
    display: Bool,
    now: Date,
    timeZone: TimeZone
) throws -> CreateCommand {
    let mode: ModeInput
    let reason: String
    switch request {
    case .indefinite:
        mode = .indefinite
        reason = "menu: indefinitely"
    case .minutes(let minutes):
        let seconds = try menuDurationSeconds(minutes * 60)
        mode = .duration(seconds: seconds)
        reason = "menu: \(formatRemaining(TimeInterval(seconds)))"
    case .hours(let hours):
        let seconds = try menuDurationSeconds(hours * 3600)
        mode = .duration(seconds: seconds)
        reason = "menu: \(formatRemaining(TimeInterval(seconds)))"
    case .duration(let hours, let minutes):
        if hours < 0 || minutes < 0 {
            throw AwakeFailure.usage("duration must be greater than 0")
        }
        let seconds = try menuDurationSeconds(hours * 3600 + minutes * 60)
        mode = .duration(seconds: seconds)
        reason = "menu: \(formatRemaining(TimeInterval(seconds)))"
    case .until(let hour, let minute):
        let text = String(format: "%d:%02d", hour, minute)
        let parsed = try parseUntil(text, now: now, timeZone: timeZone)
        mode = .until(date: parsed.date, rolledToNextDay: parsed.rolledToNextDay)
        reason = "menu: until \(clockString(parsed.date, timeZone: timeZone))"
    case .whileApp(let bundleId, let name):
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw AwakeFailure.usage("app name is empty")
        }
        mode = .whileApp(bundleId ?? trimmed)
        reason = "menu: until \(trimmed) quits"
    case .whileFile(let path, let settle):
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw AwakeFailure.usage("path is empty")
        }
        mode = .whileFile(path: trimmed, settleSeconds: settle)
        let name = URL(fileURLWithPath: trimmed).lastPathComponent
        reason = "menu: \(name)"
    }
    return CreateCommand(
        owner: try validateOwner(menuHoldOwner),
        reason: try validateReason(reason),
        interactive: true,
        display: display,
        mode: mode
    )
}

/// The menu's own hold, if the daemon still has one that is keeping an assertion.
public func adoptedMenuHold(in holds: [Hold]) -> Hold? {
    holds.first { $0.owner == menuHoldOwner && $0.keepsAssertion }
}

public func menuSession(from hold: Hold) -> MenuSession {
    let kind: SessionKind
    let phase: MenuSession.Phase
    switch hold.mode {
    case .indefinite:
        kind = .indefinite
        phase = .active
    case .duration(let seconds, let until):
        kind = .duration(seconds: seconds, until: until)
        phase = .active
    case .until(let date, _):
        kind = .until(date: date)
        phase = .active
    case .whileApp(let bundleId, let name, _):
        kind = .whileApp(bundleId: bundleId, name: name)
        phase = .active
    case .whileFile(let path, let settle, let filePhase, _):
        kind = .whileFile(path: path, settleSeconds: settle)
        phase = filePhase == .waiting ? .waitingForFile : .active
    case .whilePid(let pid, _, _):
        kind = .whileApp(bundleId: nil, name: "pid \(pid)")
        phase = .active
    }
    return MenuSession(
        kind: kind,
        startedAt: hold.createdAt,
        endsAt: hold.hardExpiresAt ?? hold.mode.requestedEnd,
        display: hold.display,
        phase: phase
    )
}

public func locateMenuHold(
    command: CreateCommand,
    transport: any MenuHoldTransport
) throws -> MenuHoldLocation {
    do {
        return .daemon(try transport.create(command))
    } catch let failure as AwakeFailure where failure.code == "daemon_unavailable" {
        return .local
    }
}

/// Places this request, then releases any older menu-owned hold.
/// A daemon that cannot be reached leaves the location `.local` so the menu
/// process can hold the Mac itself. Any other refusal is returned to the person
/// and the previous menu hold stays up.
public func startMenuHold(
    request: SessionRequest,
    display: Bool,
    now: Date,
    timeZone: TimeZone,
    transport: any MenuHoldTransport
) throws -> MenuHoldLocation {
    let command = try menuHoldCommand(request: request, display: display, now: now, timeZone: timeZone)
    let placed = try locateMenuHold(command: command, transport: transport)
    guard case .daemon(let created) = placed else { return placed }
    if let holds = try? transport.currentHolds() {
        for hold in holds where hold.owner == menuHoldOwner && hold.id != created.id {
            try? transport.release(.id(hold.id))
        }
    }
    return .daemon(created)
}

public func stopMenuSession(
    daemonHoldID: UUID?,
    transport: any MenuHoldTransport
) throws -> MenuSessionStop {
    if let daemonHoldID {
        try transport.release(.id(daemonHoldID))
        return .releasedDaemon
    }
    return .endLocal
}

/// Quit ends a session only when this process created the assertion.
/// A daemon hold stays in `awake status` until `awake off` or the hold's own end.
public func menuQuitAction(daemonOwnsAssertion: Bool) -> MenuQuitAction {
    if daemonOwnsAssertion {
        return .leaveDaemonHold
    }
    return .endLocalSession
}
