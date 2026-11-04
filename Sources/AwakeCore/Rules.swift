import Foundation

public struct ClampResult: Equatable, Sendable {
    public var hardExpiresAt: Date?
    public var monotonicDeadline: TimeInterval?
    public var clamped: Bool
    public var appliedSeconds: Int?

    public init(hardExpiresAt: Date?, monotonicDeadline: TimeInterval?, clamped: Bool, appliedSeconds: Int?) {
        self.hardExpiresAt = hardExpiresAt
        self.monotonicDeadline = monotonicDeadline
        self.clamped = clamped
        self.appliedSeconds = appliedSeconds
    }
}

public func clampExpiry(
    now: AwakeTime,
    interactive: Bool,
    requestedEnd: Date?,
    hardMaxSeconds: Int?
) throws -> ClampResult {
    if interactive {
        if let requestedEnd {
            let interval = requestedEnd.timeIntervalSince(now.wall)
            return ClampResult(
                hardExpiresAt: requestedEnd,
                monotonicDeadline: now.monotonic + interval,
                clamped: false,
                appliedSeconds: Int(interval.rounded())
            )
        }
        return ClampResult(hardExpiresAt: nil, monotonicDeadline: nil, clamped: false, appliedSeconds: nil)
    }

    if let hardMaxSeconds, hardMaxSeconds <= 0 {
        throw AwakeFailure.policy("cap of zero")
    }

    let absolute = Policy.absoluteMaxSeconds
    var ceiling = absolute
    var clamped = false
    if let hardMaxSeconds {
        if hardMaxSeconds > absolute {
            clamped = true
        }
        ceiling = min(hardMaxSeconds, absolute)
    }

    let appliedDate: Date
    let applied: Int
    if let requestedEnd {
        let requested = requestedEnd.timeIntervalSince(now.wall)
        if requested <= 0 {
            throw AwakeFailure.usage("end is not in the future")
        }
        if requested > TimeInterval(ceiling) {
            applied = ceiling
            appliedDate = now.wall.addingTimeInterval(TimeInterval(ceiling))
            clamped = true
        } else {
            // Keep the caller's instant. Rebuilding it from a rounded
            // second-count lands on the previous second when `now` has a fraction.
            applied = max(1, Int(requested.rounded()))
            appliedDate = requestedEnd
        }
    } else if hardMaxSeconds == nil {
        applied = Policy.defaultHardMaxSeconds
        appliedDate = now.wall.addingTimeInterval(TimeInterval(applied))
    } else {
        applied = ceiling
        appliedDate = now.wall.addingTimeInterval(TimeInterval(applied))
    }

    return ClampResult(
        hardExpiresAt: appliedDate,
        monotonicDeadline: now.monotonic + appliedDate.timeIntervalSince(now.wall),
        clamped: clamped,
        appliedSeconds: applied
    )
}

public struct DesiredSlot: Equatable, Sendable {
    public var details: String
    public var expiresAt: Date?

    public init(details: String, expiresAt: Date?) {
        self.details = details
        self.expiresAt = expiresAt
    }
}

public struct DesiredAssertions: Equatable, Sendable {
    public var system: DesiredSlot?
    public var display: DesiredSlot?

    public init(system: DesiredSlot?, display: DesiredSlot?) {
        self.system = system
        self.display = display
    }
}

public func mergeAssertions(holds: [Hold]) -> DesiredAssertions {
    let keeping = holds.filter(\.keepsAssertion)
    guard !keeping.isEmpty else {
        return DesiredAssertions(system: nil, display: nil)
    }
    let systemHolds = keeping
    let displayHolds = keeping.filter(\.display)
    return DesiredAssertions(
        system: DesiredSlot(details: assertionDetails(systemHolds), expiresAt: earliestExpiry(systemHolds)),
        display: displayHolds.isEmpty ? nil : DesiredSlot(details: assertionDetails(displayHolds), expiresAt: earliestExpiry(displayHolds))
    )
}

public func assertionDetails(_ holds: [Hold]) -> String {
    let joined = holds.map { "\($0.owner): \($0.reason)" }.joined(separator: ", ")
    if joined.count <= Policy.detailsLimit {
        return joined
    }
    let prefix = joined.prefix(Policy.detailsLimit - 3)
    return String(prefix) + "..."
}

func earliestExpiry(_ holds: [Hold]) -> Date? {
    if holds.contains(where: { $0.hardExpiresAt == nil }) {
        return nil
    }
    return holds.compactMap(\.hardExpiresAt).min()
}

public struct RenewResult: Equatable, Sendable {
    public var lease: Lease
    public var changed: Bool

    public init(lease: Lease, changed: Bool) {
        self.lease = lease
        self.changed = changed
    }
}

public func renewLease(hold: Hold, now: Date) -> RenewResult {
    guard hold.lease.required else {
        return RenewResult(lease: hold.lease, changed: false)
    }
    var expires = now.addingTimeInterval(TimeInterval(hold.lease.seconds))
    if let hard = hold.hardExpiresAt, expires > hard {
        expires = hard
    }
    var lease = hold.lease
    lease.expiresAt = expires
    return RenewResult(lease: lease, changed: true)
}

public enum ReleaseSelector: Equatable, Sendable {
    case id(UUID)
    case owner(String)
    case all
}

public func selectHolds(_ holds: [Hold], selector: ReleaseSelector) throws -> [Hold] {
    switch selector {
    case .id(let id):
        let matches = holds.filter { $0.id == id }
        if matches.isEmpty {
            throw AwakeFailure.holdNotFound("no hold \(id.uuidString)")
        }
        return matches
    case .owner(let owner):
        return holds.filter { $0.owner == owner }
    case .all:
        return holds
    }
}

public enum MCPReleaseDecision: Equatable, Sendable {
    case allowed
    case ownerMismatch
    case notFound
}

public func mcpReleaseDecision(hold: Hold?, callerPid: Int32, owner: String?) -> MCPReleaseDecision {
    guard let hold else { return .notFound }
    if let owner, owner != hold.owner {
        return .ownerMismatch
    }
    if callerPid == hold.creatorPid {
        return .allowed
    }
    if let owner, owner == hold.owner {
        return .allowed
    }
    return .ownerMismatch
}

public struct WatchedPid: Equatable, Sendable {
    public var pid: Int32
    public var start: String

    public init(pid: Int32, start: String) {
        self.pid = pid
        self.start = start
    }
}

public func watchedPids(of hold: Hold) -> [WatchedPid] {
    var found: [WatchedPid] = []
    if case .whilePid(let pid, _, let start) = hold.mode {
        found.append(WatchedPid(pid: pid, start: start))
    }
    if let pid = hold.watchPid, let start = hold.watchPidStart {
        if !found.contains(where: { $0.pid == pid && $0.start == start }) {
            found.append(WatchedPid(pid: pid, start: start))
        }
    }
    return found
}

public func pidStillMatches(_ watched: WatchedPid, snapshot: ProcessSnapshot?) -> Bool {
    guard let snapshot, snapshot.alive else { return false }
    return snapshot.start == watched.start
}

public enum RestartDecision: Equatable, Sendable {
    case drop
    case keep
    case waiting
    case degraded
}

public struct FileRestartFact: Equatable, Sendable {
    public var missing: Bool
    public var quietForFullWindow: Bool
    public var unreadable: Bool

    public init(missing: Bool, quietForFullWindow: Bool, unreadable: Bool) {
        self.missing = missing
        self.quietForFullWindow = quietForFullWindow
        self.unreadable = unreadable
    }
}

public func restartDecision(
    hold: Hold,
    now: Date,
    processAlive: (WatchedPid) -> Bool,
    appRunning: Bool,
    file: FileRestartFact?
) -> RestartDecision {
    if let hard = hold.hardExpiresAt, hard <= now {
        return .drop
    }
    if hold.lease.required, let leaseEnd = hold.lease.expiresAt, leaseEnd <= now {
        return .drop
    }
    if hold.liveness.contains(.pid) || hold.mode.isWhilePid {
        for watched in watchedPids(of: hold) where !processAlive(watched) {
            return .drop
        }
    }
    if let end = hold.mode.requestedEnd, end <= now {
        return .drop
    }
    if hold.mode.isWhileApp, !appRunning {
        return .drop
    }
    if hold.mode.isWhileFile, let file {
        if file.unreadable { return .degraded }
        if file.quietForFullWindow { return .drop }
        if file.missing { return .waiting }
    }
    if hold.interactive, case .indefinite = hold.mode {
        return .keep
    }
    return .keep
}

extension HoldMode {
    var isWhilePid: Bool {
        if case .whilePid = self { return true }
        return false
    }

    var isWhileApp: Bool {
        if case .whileApp = self { return true }
        return false
    }

    var isWhileFile: Bool {
        if case .whileFile = self { return true }
        return false
    }
}

public func fileQuietForFullWindow(hold: Hold, now: Date, probe: FileProbe) -> Bool {
    guard case .whileFile(_, let settle, _, let lastChange) = hold.mode, let lastChange else {
        return false
    }
    guard probe.readable, probe.exists, !probe.partialExists else { return false }
    guard now.timeIntervalSince(lastChange) >= TimeInterval(settle) else { return false }
    return probe.mtime <= lastChange.timeIntervalSince1970 + 0.001
}
