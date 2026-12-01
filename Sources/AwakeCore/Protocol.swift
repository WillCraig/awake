import Foundation

public struct ErrorBody: Codable, Equatable, Sendable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

struct WireMode: Codable {
    var type: String
    var seconds: Int?
    var until: String?
    var rolledToNextDay: Bool?
    var pid: Int32?
    var app: String?
    var path: String?
    var settleSeconds: Int?
}

struct RequestBody: Codable {
    var version: Int
    var op: String
    var owner: String?
    var reason: String?
    var interactive: Bool?
    var display: Bool?
    var mode: WireMode?
    var hardMaxSeconds: Int?
    var leaseSeconds: Int?
    var watchPid: Int32?
    var id: String?
    var all: Bool?
    var releaseOwner: String?
}

extension CreateCommand {
    func requestBody() -> RequestBody {
        RequestBody(
            version: Policy.version,
            op: "create",
            owner: owner,
            reason: reason,
            interactive: interactive,
            display: display,
            mode: mode.wire,
            hardMaxSeconds: hardMaxSeconds,
            leaseSeconds: leaseSeconds,
            watchPid: watchPid,
            id: nil,
            all: nil,
            releaseOwner: nil
        )
    }
}

extension ModeInput {
    var wire: WireMode {
        switch self {
        case .indefinite:
            return WireMode(type: "indefinite", seconds: nil, until: nil, rolledToNextDay: nil, pid: nil, app: nil, path: nil, settleSeconds: nil)
        case .duration(let seconds):
            return WireMode(type: "duration", seconds: seconds, until: nil, rolledToNextDay: nil, pid: nil, app: nil, path: nil, settleSeconds: nil)
        case .until(let date, let rolled):
            return WireMode(
                type: "until",
                seconds: nil,
                until: ISOOffset.format(date, timeZone: .current),
                rolledToNextDay: rolled,
                pid: nil,
                app: nil,
                path: nil,
                settleSeconds: nil
            )
        case .whilePid(let pid):
            return WireMode(type: "while_pid", seconds: nil, until: nil, rolledToNextDay: nil, pid: pid, app: nil, path: nil, settleSeconds: nil)
        case .whileApp(let app):
            return WireMode(type: "while_app", seconds: nil, until: nil, rolledToNextDay: nil, pid: nil, app: app, path: nil, settleSeconds: nil)
        case .whileFile(let path, let settle):
            return WireMode(type: "while_file", seconds: nil, until: nil, rolledToNextDay: nil, pid: nil, app: nil, path: path, settleSeconds: settle)
        }
    }
}

public enum ClientRequest: Equatable, Sendable {
    case create(CreateCommand)
    case release(ReleaseSelector)
    case heartbeat(UUID)
    case status
    case setDisplay(id: UUID, enabled: Bool)
}

public func encodeRequest(_ request: ClientRequest, timeZone: TimeZone = .current) throws -> Data {
    let body: RequestBody
    switch request {
    case .create(let command):
        var encoded = command.requestBody()
        if case .until(let date, let rolled) = command.mode {
            encoded.mode?.until = ISOOffset.format(date, timeZone: timeZone)
            encoded.mode?.rolledToNextDay = rolled
        }
        body = encoded
    case .release(let selector):
        switch selector {
        case .all:
            body = RequestBody(version: Policy.version, op: "release", owner: nil, reason: nil, interactive: nil, display: nil, mode: nil, hardMaxSeconds: nil, leaseSeconds: nil, watchPid: nil, id: nil, all: true, releaseOwner: nil)
        case .id(let id):
            body = RequestBody(version: Policy.version, op: "release", owner: nil, reason: nil, interactive: nil, display: nil, mode: nil, hardMaxSeconds: nil, leaseSeconds: nil, watchPid: nil, id: id.uuidString, all: false, releaseOwner: nil)
        case .owner(let owner):
            body = RequestBody(version: Policy.version, op: "release", owner: nil, reason: nil, interactive: nil, display: nil, mode: nil, hardMaxSeconds: nil, leaseSeconds: nil, watchPid: nil, id: nil, all: false, releaseOwner: owner)
        }
    case .heartbeat(let id):
        body = RequestBody(version: Policy.version, op: "heartbeat", owner: nil, reason: nil, interactive: nil, display: nil, mode: nil, hardMaxSeconds: nil, leaseSeconds: nil, watchPid: nil, id: id.uuidString, all: nil, releaseOwner: nil)
    case .status:
        body = RequestBody(version: Policy.version, op: "status", owner: nil, reason: nil, interactive: nil, display: nil, mode: nil, hardMaxSeconds: nil, leaseSeconds: nil, watchPid: nil, id: nil, all: nil, releaseOwner: nil)
    case .setDisplay(let id, let enabled):
        body = RequestBody(version: Policy.version, op: "display", owner: nil, reason: nil, interactive: nil, display: enabled, mode: nil, hardMaxSeconds: nil, leaseSeconds: nil, watchPid: nil, id: id.uuidString, all: nil, releaseOwner: nil)
    }
    return try makeEncoder(timeZone: timeZone).encode(body)
}

public func decodeRequest(_ data: Data) throws -> ClientRequest {
    let body: RequestBody
    do {
        body = try makeDecoder().decode(RequestBody.self, from: data)
    } catch {
        throw AwakeFailure.usage("malformed request")
    }
    if body.version != Policy.version {
        throw AwakeFailure.usage("unsupported protocol version \(body.version)")
    }
    switch body.op {
    case "create":
        guard let owner = body.owner, let reason = body.reason, let mode = body.mode else {
            throw AwakeFailure.usage("create is missing owner, reason, or mode")
        }
        return .create(CreateCommand(
            owner: owner,
            reason: reason,
            interactive: body.interactive ?? false,
            display: body.display ?? false,
            mode: try mode.input(),
            hardMaxSeconds: body.hardMaxSeconds,
            leaseSeconds: body.leaseSeconds,
            watchPid: body.watchPid
        ))
    case "release":
        if body.all == true {
            return .release(.all)
        }
        if let id = body.id {
            guard let uuid = UUID(uuidString: id) else {
                throw AwakeFailure.usage("hold id is not a UUID")
            }
            return .release(.id(uuid))
        }
        if let owner = body.releaseOwner ?? body.owner {
            return .release(.owner(owner))
        }
        throw AwakeFailure.usage("release needs an id, an owner, or --all")
    case "heartbeat":
        guard let id = body.id, let uuid = UUID(uuidString: id) else {
            throw AwakeFailure.usage("heartbeat needs a hold id")
        }
        return .heartbeat(uuid)
    case "status":
        return .status
    case "display":
        guard let id = body.id, let uuid = UUID(uuidString: id), let enabled = body.display else {
            throw AwakeFailure.usage("display needs a hold id")
        }
        return .setDisplay(id: uuid, enabled: enabled)
    default:
        throw AwakeFailure.usage("unknown op \(body.op)")
    }
}

extension WireMode {
    func input() throws -> ModeInput {
        switch type {
        case "indefinite":
            return .indefinite
        case "duration":
            guard let seconds else { throw AwakeFailure.usage("duration is missing seconds") }
            return .duration(seconds: seconds)
        case "until":
            guard let until, let date = ISOOffset.parse(until) else {
                throw AwakeFailure.usage("until is missing a time")
            }
            return .until(date: date, rolledToNextDay: rolledToNextDay ?? false)
        case "while_pid":
            guard let pid else { throw AwakeFailure.usage("while_pid is missing a pid") }
            return .whilePid(pid)
        case "while_app":
            guard let app else { throw AwakeFailure.usage("while_app is missing an app") }
            return .whileApp(app)
        case "while_file":
            guard let path else { throw AwakeFailure.usage("while_file is missing a path") }
            return .whileFile(path: path, settleSeconds: settleSeconds ?? Policy.defaultSettleSeconds)
        default:
            throw AwakeFailure.usage("unknown mode \(type)")
        }
    }
}

struct CreateResponse: Codable {
    var ok: Bool
    var version: Int
    var hold: Hold
    var warnings: [String]
}

struct ReleaseResponse: Codable {
    var ok: Bool
    var version: Int
    var released: [String]
}

struct HoldResponse: Codable {
    var ok: Bool
    var version: Int
    var hold: Hold
}

struct ErrorDocument: Codable {
    var ok: Bool
    var version: Int
    var error: ErrorBody
}

public func encodeCreate(_ outcome: CreateOutcome, timeZone: TimeZone) throws -> Data {
    try makeEncoder(timeZone: timeZone).encode(
        CreateResponse(ok: true, version: Policy.version, hold: outcome.hold, warnings: outcome.warnings)
    )
}

public func encodeRelease(_ ids: [UUID], timeZone: TimeZone) throws -> Data {
    try makeEncoder(timeZone: timeZone).encode(
        ReleaseResponse(ok: true, version: Policy.version, released: ids.map(\.uuidString))
    )
}

public func encodeHold(_ hold: Hold, timeZone: TimeZone) throws -> Data {
    try makeEncoder(timeZone: timeZone).encode(
        HoldResponse(ok: true, version: Policy.version, hold: hold)
    )
}

public func encodeStatus(_ status: StatusDocument, timeZone: TimeZone) throws -> Data {
    try makeEncoder(timeZone: timeZone).encode(status)
}

public func encodeFailure(_ failure: AwakeFailure, timeZone: TimeZone) throws -> Data {
    try makeEncoder(timeZone: timeZone).encode(
        ErrorDocument(ok: false, version: Policy.version, error: ErrorBody(code: failure.code, message: failure.message))
    )
}

public func decodeFailure(_ data: Data) -> AwakeFailure? {
    guard let document = try? makeDecoder().decode(ErrorDocument.self, from: data), document.ok == false else {
        return nil
    }
    let exit: Int32
    switch document.error.code {
    case "usage": exit = 1
    case "daemon_unavailable": exit = 2
    case "hold_not_found": exit = 3
    case "assertion_failed": exit = 5
    default: exit = 4
    }
    return AwakeFailure(code: document.error.code, message: document.error.message, exitCode: exit)
}

public func decodeCreate(_ data: Data) throws -> CreateOutcome {
    if let failure = decodeFailure(data) { throw failure }
    let response = try makeDecoder().decode(CreateResponse.self, from: data)
    return CreateOutcome(hold: response.hold, warnings: response.warnings)
}

public func decodeRelease(_ data: Data) throws -> [UUID] {
    if let failure = decodeFailure(data) { throw failure }
    let response = try makeDecoder().decode(ReleaseResponse.self, from: data)
    return try response.released.map { string in
        guard let id = UUID(uuidString: string) else {
            throw AwakeFailure.usage("bad hold id in response")
        }
        return id
    }
}

public func decodeHoldResponse(_ data: Data) throws -> Hold {
    if let failure = decodeFailure(data) { throw failure }
    return try makeDecoder().decode(HoldResponse.self, from: data).hold
}

public func decodeStatus(_ data: Data) throws -> StatusDocument {
    if let failure = decodeFailure(data) { throw failure }
    return try makeDecoder().decode(StatusDocument.self, from: data)
}

extension DaemonIdentity: Codable {
    enum CodingKeys: String, CodingKey {
        case pid, version, startedAt, socketPath, launchAgent
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(pid, forKey: .pid)
        try container.encode(version, forKey: .version)
        try container.encode(ISOOffset.format(startedAt, timeZone: encoderTimeZone(encoder)), forKey: .startedAt)
        try container.encode(socketPath, forKey: .socketPath)
        try container.encode(launchAgent, forKey: .launchAgent)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pid = try container.decode(Int32.self, forKey: .pid)
        version = try container.decode(String.self, forKey: .version)
        let started = try container.decode(String.self, forKey: .startedAt)
        guard let date = ISOOffset.parse(started) else {
            throw DecodingError.dataCorruptedError(forKey: .startedAt, in: container, debugDescription: started)
        }
        startedAt = date
        socketPath = try container.decode(String.self, forKey: .socketPath)
        launchAgent = try container.decode(String.self, forKey: .launchAgent)
    }
}

extension AssertionFace: Codable {
    enum CodingKeys: String, CodingKey { case active, id }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(active, forKey: .active)
        if let id {
            try container.encode(id, forKey: .id)
        } else {
            try container.encodeNil(forKey: .id)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        active = try container.decode(Bool.self, forKey: .active)
        id = try container.decodeIfPresent(UInt32.self, forKey: .id)
    }
}

extension EffectiveStatus: Codable {
    enum CodingKeys: String, CodingKey {
        case keepingSystemAwake, keepingDisplayAwake, holdCount, earliestHardExpiry
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(keepingSystemAwake, forKey: .keepingSystemAwake)
        try container.encode(keepingDisplayAwake, forKey: .keepingDisplayAwake)
        try container.encode(holdCount, forKey: .holdCount)
        if let earliestHardExpiry {
            try container.encode(ISOOffset.format(earliestHardExpiry, timeZone: encoderTimeZone(encoder)), forKey: .earliestHardExpiry)
        } else {
            try container.encodeNil(forKey: .earliestHardExpiry)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        keepingSystemAwake = try container.decode(Bool.self, forKey: .keepingSystemAwake)
        keepingDisplayAwake = try container.decode(Bool.self, forKey: .keepingDisplayAwake)
        holdCount = try container.decode(Int.self, forKey: .holdCount)
        if try container.decodeNil(forKey: .earliestHardExpiry) {
            earliestHardExpiry = nil
        } else {
            let string = try container.decode(String.self, forKey: .earliestHardExpiry)
            guard let date = ISOOffset.parse(string) else {
                throw DecodingError.dataCorruptedError(forKey: .earliestHardExpiry, in: container, debugDescription: string)
            }
            earliestHardExpiry = date
        }
    }
}
