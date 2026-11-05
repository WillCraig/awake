import Foundation

public enum HoldState: String, Codable, Sendable, Equatable {
    case active
    case waiting
    case degraded
    case released
    case expired
}

public enum Liveness: String, Codable, Sendable, Equatable, Hashable {
    case hardTTL = "hard_ttl"
    case pid
    case heartbeat
    case app
    case file
}

public struct Lease: Equatable, Sendable {
    public var required: Bool
    public var seconds: Int
    public var expiresAt: Date?

    public init(required: Bool, seconds: Int, expiresAt: Date?) {
        self.required = required
        self.seconds = seconds
        self.expiresAt = expiresAt
    }

    public static let none = Lease(required: false, seconds: 0, expiresAt: nil)
}

public enum FilePhase: String, Codable, Sendable, Equatable {
    case waiting
    case watching
    case settling
}

public enum HoldMode: Equatable, Sendable {
    case indefinite
    case duration(seconds: Int, until: Date)
    case until(until: Date, rolledToNextDay: Bool)
    case whilePid(pid: Int32, pidAlive: Bool, processStart: String)
    case whileApp(bundleId: String?, appName: String, running: Bool)
    case whileFile(path: String, settleSeconds: Int, phase: FilePhase, lastChangeAt: Date?)

    public var requestedEnd: Date? {
        switch self {
        case .indefinite, .whilePid, .whileApp, .whileFile:
            return nil
        case .duration(_, let until), .until(let until, _):
            return until
        }
    }

    public var settleSeconds: Int? {
        if case .whileFile(_, let settle, _, _) = self { return settle }
        return nil
    }
}

public struct Hold: Equatable, Sendable {
    public var id: UUID
    public var owner: String
    public var reason: String
    public var state: HoldState
    public var interactive: Bool
    public var mode: HoldMode
    public var display: Bool
    public var createdAt: Date
    public var hardExpiresAt: Date?
    public var lease: Lease
    public var liveness: Set<Liveness>
    public var watchPid: Int32?
    public var watchPidStart: String?
    public var creatorPid: Int32
    public var creatorPidStart: String
    public var creatorProcess: String
    public var clamped: Bool

    public init(
        id: UUID,
        owner: String,
        reason: String,
        state: HoldState,
        interactive: Bool,
        mode: HoldMode,
        display: Bool,
        createdAt: Date,
        hardExpiresAt: Date?,
        lease: Lease,
        liveness: Set<Liveness>,
        watchPid: Int32?,
        watchPidStart: String?,
        creatorPid: Int32,
        creatorPidStart: String,
        creatorProcess: String,
        clamped: Bool
    ) {
        self.id = id
        self.owner = owner
        self.reason = reason
        self.state = state
        self.interactive = interactive
        self.mode = mode
        self.display = display
        self.createdAt = createdAt
        self.hardExpiresAt = hardExpiresAt
        self.lease = lease
        self.liveness = liveness
        self.watchPid = watchPid
        self.watchPidStart = watchPidStart
        self.creatorPid = creatorPid
        self.creatorPidStart = creatorPidStart
        self.creatorProcess = creatorProcess
        self.clamped = clamped
    }

    public var keepsAssertion: Bool {
        state == .active || state == .waiting
    }
}

extension Hold: Codable {
    enum CodingKeys: String, CodingKey {
        case id, owner, reason, state, interactive, mode, display, createdAt, hardExpiresAt
        case lease, liveness, watchPid, watchPidStart, creatorPid, creatorPidStart, creatorProcess, clamped
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id.uuidString, forKey: .id)
        try container.encode(owner, forKey: .owner)
        try container.encode(reason, forKey: .reason)
        try container.encode(state, forKey: .state)
        try container.encode(interactive, forKey: .interactive)
        try container.encode(HoldModeBox(mode), forKey: .mode)
        try container.encode(display, forKey: .display)
        try container.encode(ISOOffset.format(createdAt, timeZone: encoderTimeZone(encoder)), forKey: .createdAt)
        if let hardExpiresAt {
            try container.encode(ISOOffset.format(hardExpiresAt, timeZone: encoderTimeZone(encoder)), forKey: .hardExpiresAt)
        } else {
            try container.encodeNil(forKey: .hardExpiresAt)
        }
        try container.encode(LeaseBox(lease), forKey: .lease)
        let ordered = Liveness.stableOrder.filter { liveness.contains($0) }.map(\.rawValue)
        try container.encode(ordered, forKey: .liveness)
        if let watchPid {
            try container.encode(watchPid, forKey: .watchPid)
        } else {
            try container.encodeNil(forKey: .watchPid)
        }
        if let watchPidStart {
            try container.encode(watchPidStart, forKey: .watchPidStart)
        } else {
            try container.encodeNil(forKey: .watchPidStart)
        }
        try container.encode(creatorPid, forKey: .creatorPid)
        try container.encode(creatorPidStart, forKey: .creatorPidStart)
        try container.encode(creatorProcess, forKey: .creatorProcess)
        try container.encode(clamped, forKey: .clamped)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let idString = try container.decode(String.self, forKey: .id)
        guard let id = UUID(uuidString: idString) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "id is not a UUID")
        }
        self.id = id
        owner = try container.decode(String.self, forKey: .owner)
        reason = try container.decode(String.self, forKey: .reason)
        state = try container.decode(HoldState.self, forKey: .state)
        interactive = try container.decode(Bool.self, forKey: .interactive)
        mode = try container.decode(HoldModeBox.self, forKey: .mode).mode
        display = try container.decode(Bool.self, forKey: .display)
        createdAt = try decodeDate(container, .createdAt)
        hardExpiresAt = try decodeOptionalDate(container, .hardExpiresAt)
        lease = try container.decode(LeaseBox.self, forKey: .lease).lease
        let names = try container.decode([String].self, forKey: .liveness)
        liveness = Set(try names.map { name in
            guard let value = Liveness(rawValue: name) else {
                throw DecodingError.dataCorruptedError(forKey: .liveness, in: container, debugDescription: name)
            }
            return value
        })
        watchPid = try container.decodeIfPresent(Int32.self, forKey: .watchPid)
        watchPidStart = try container.decodeIfPresent(String.self, forKey: .watchPidStart)
        creatorPid = try container.decode(Int32.self, forKey: .creatorPid)
        creatorPidStart = try container.decode(String.self, forKey: .creatorPidStart)
        creatorProcess = try container.decode(String.self, forKey: .creatorProcess)
        clamped = try container.decode(Bool.self, forKey: .clamped)
    }
}

extension Liveness {
    static let stableOrder: [Liveness] = [.hardTTL, .pid, .heartbeat, .app, .file]
}

private struct LeaseBox: Codable {
    var required: Bool
    var seconds: Int
    var expiresAt: Date?

    init(_ lease: Lease) {
        required = lease.required
        seconds = lease.seconds
        expiresAt = lease.expiresAt
    }

    var lease: Lease {
        Lease(required: required, seconds: seconds, expiresAt: expiresAt)
    }

    enum CodingKeys: String, CodingKey {
        case required, seconds, expiresAt
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(required, forKey: .required)
        try container.encode(seconds, forKey: .seconds)
        if let expiresAt {
            try container.encode(ISOOffset.format(expiresAt, timeZone: encoderTimeZone(encoder)), forKey: .expiresAt)
        } else {
            try container.encodeNil(forKey: .expiresAt)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        required = try container.decode(Bool.self, forKey: .required)
        seconds = try container.decode(Int.self, forKey: .seconds)
        if try container.decodeNil(forKey: .expiresAt) {
            expiresAt = nil
        } else {
            let string = try container.decode(String.self, forKey: .expiresAt)
            guard let date = ISOOffset.parse(string) else {
                throw DecodingError.dataCorruptedError(forKey: .expiresAt, in: container, debugDescription: string)
            }
            expiresAt = date
        }
    }
}

private struct HoldModeBox: Codable {
    var mode: HoldMode

    init(_ mode: HoldMode) { self.mode = mode }

    enum CodingKeys: String, CodingKey {
        case type, seconds, until, rolledToNextDay, pid, pidAlive, processStart
        case bundleId, appName, running, path, settleSeconds, phase, lastChangeAt
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let zone = encoderTimeZone(encoder)
        switch mode {
        case .indefinite:
            try container.encode("indefinite", forKey: .type)
        case .duration(let seconds, let until):
            try container.encode("duration", forKey: .type)
            try container.encode(seconds, forKey: .seconds)
            try container.encode(ISOOffset.format(until, timeZone: zone), forKey: .until)
        case .until(let until, let rolled):
            try container.encode("until", forKey: .type)
            try container.encode(ISOOffset.format(until, timeZone: zone), forKey: .until)
            try container.encode(rolled, forKey: .rolledToNextDay)
        case .whilePid(let pid, let alive, let start):
            try container.encode("while_pid", forKey: .type)
            try container.encode(pid, forKey: .pid)
            try container.encode(alive, forKey: .pidAlive)
            try container.encode(start, forKey: .processStart)
        case .whileApp(let bundleId, let appName, let running):
            try container.encode("while_app", forKey: .type)
            if let bundleId {
                try container.encode(bundleId, forKey: .bundleId)
            } else {
                try container.encodeNil(forKey: .bundleId)
            }
            try container.encode(appName, forKey: .appName)
            try container.encode(running, forKey: .running)
        case .whileFile(let path, let settle, let phase, let lastChange):
            try container.encode("while_file", forKey: .type)
            try container.encode(path, forKey: .path)
            try container.encode(settle, forKey: .settleSeconds)
            try container.encode(phase, forKey: .phase)
            if let lastChange {
                try container.encode(ISOOffset.format(lastChange, timeZone: zone), forKey: .lastChangeAt)
            } else {
                try container.encodeNil(forKey: .lastChangeAt)
            }
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "indefinite":
            mode = .indefinite
        case "duration":
            let seconds = try container.decode(Int.self, forKey: .seconds)
            let until = try decodeDate(container, .until)
            mode = .duration(seconds: seconds, until: until)
        case "until":
            let until = try decodeDate(container, .until)
            let rolled = try container.decode(Bool.self, forKey: .rolledToNextDay)
            mode = .until(until: until, rolledToNextDay: rolled)
        case "while_pid":
            mode = .whilePid(
                pid: try container.decode(Int32.self, forKey: .pid),
                pidAlive: try container.decode(Bool.self, forKey: .pidAlive),
                processStart: try container.decode(String.self, forKey: .processStart)
            )
        case "while_app":
            mode = .whileApp(
                bundleId: try container.decodeIfPresent(String.self, forKey: .bundleId),
                appName: try container.decode(String.self, forKey: .appName),
                running: try container.decode(Bool.self, forKey: .running)
            )
        case "while_file":
            mode = .whileFile(
                path: try container.decode(String.self, forKey: .path),
                settleSeconds: try container.decode(Int.self, forKey: .settleSeconds),
                phase: try container.decode(FilePhase.self, forKey: .phase),
                lastChangeAt: try decodeOptionalDate(container, .lastChangeAt)
            )
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: type)
        }
    }
}

private func decodeDate<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) throws -> Date {
    let string = try container.decode(String.self, forKey: key)
    guard let date = ISOOffset.parse(string) else {
        throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: string)
    }
    return date
}

private func decodeOptionalDate<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) throws -> Date? {
    if try container.decodeNil(forKey: key) { return nil }
    if !container.contains(key) { return nil }
    return try decodeDate(container, key)
}
