import AwakeCore
import Foundation

public struct CreateHoldInput: Equatable, Sendable {
    public var owner: String
    public var reason: String
    public var mode: String
    public var duration: String?
    public var until: String?
    public var pid: Int?
    public var app: String?
    public var path: String?
    public var settle: String?
    public var display: Bool
    public var hardMax: String?
    public var lease: String?
    public var detach: Bool

    public init(
        owner: String,
        reason: String,
        mode: String,
        duration: String? = nil,
        until: String? = nil,
        pid: Int? = nil,
        app: String? = nil,
        path: String? = nil,
        settle: String? = nil,
        display: Bool = false,
        hardMax: String? = nil,
        lease: String? = nil,
        detach: Bool = false
    ) {
        self.owner = owner
        self.reason = reason
        self.mode = mode
        self.duration = duration
        self.until = until
        self.pid = pid
        self.app = app
        self.path = path
        self.settle = settle
        self.display = display
        self.hardMax = hardMax
        self.lease = lease
        self.detach = detach
    }
}

public func makeCreateCommand(
    _ input: CreateHoldInput,
    callerPid: Int32,
    now: Date,
    timeZone: TimeZone
) throws -> CreateCommand {
    let mode: ModeInput
    switch input.mode {
    case "indefinite":
        mode = .indefinite
    case "duration":
        guard let duration = input.duration else {
            throw AwakeFailure.usage("duration is required when mode is duration")
        }
        mode = .duration(seconds: try parseDuration(duration))
    case "until":
        guard let until = input.until else {
            throw AwakeFailure.usage("until is required when mode is until")
        }
        let parsed = try parseUntil(until, now: now, timeZone: timeZone)
        mode = .until(date: parsed.date, rolledToNextDay: parsed.rolledToNextDay)
    case "while_pid":
        guard let pid = input.pid, let narrowed = Int32(exactly: pid) else {
            throw AwakeFailure.usage("pid is required when mode is while_pid")
        }
        mode = .whilePid(narrowed)
    case "while_app":
        guard let app = input.app else {
            throw AwakeFailure.usage("app is required when mode is while_app")
        }
        mode = .whileApp(app)
    case "while_file":
        guard let path = input.path else {
            throw AwakeFailure.usage("path is required when mode is while_file")
        }
        let settle = try parseDuration(input.settle ?? "30s")
        mode = .whileFile(path: path, settleSeconds: settle)
    default:
        throw AwakeFailure.usage("unknown mode \(input.mode)")
    }

    var watchPid: Int32?
    if !input.detach {
        watchPid = callerPid
    }
    return CreateCommand(
        owner: try validateOwner(input.owner),
        reason: try validateReason(input.reason),
        interactive: false,
        display: input.display,
        mode: mode,
        hardMaxSeconds: try input.hardMax.map(parseDuration),
        leaseSeconds: try input.lease.map(parseDuration),
        watchPid: watchPid
    )
}

public func planMCPRelease(
    holds: [Hold],
    callerPid: Int32,
    id: UUID?,
    owner: String?,
    rejectsAll: Bool
) throws -> [UUID] {
    if rejectsAll {
        throw AwakeFailure.usage("release_hold has no all argument")
    }
    guard id != nil || owner != nil else {
        throw AwakeFailure.usage("release_hold needs an id or an owner")
    }
    if let id {
        guard let hold = holds.first(where: { $0.id == id }) else {
            throw AwakeFailure.holdNotFound("no hold \(id.uuidString)")
        }
        switch mcpReleaseDecision(hold: hold, callerPid: callerPid, owner: owner) {
        case .allowed:
            return [hold.id]
        case .ownerMismatch:
            throw AwakeFailure(code: "owner_mismatch", message: "owner does not match this hold", exitCode: 4)
        case .notFound:
            throw AwakeFailure.holdNotFound("no hold \(id.uuidString)")
        }
    }
    let name = owner ?? ""
    return holds.filter { $0.owner == name }.map(\.id)
}

public func daemonUnavailableForAgent() -> AwakeFailure {
    AwakeFailure.daemonUnavailable("awake serve is not running. Ask Will to run awake serve or open Awake.")
}
