import Foundation

public enum AssertionKind: String, Sendable, Equatable, Hashable {
    case preventUserIdleSystemSleep
    case preventUserIdleDisplaySleep
    /// Stronger than `preventUserIdleSystemSleep` while the display is allowed
    /// to sleep. Only the menu session takes it.
    case preventSystemSleep
}

public struct AssertionBackendError: Error, Equatable, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}

public protocol PowerAssertionBackend: Sendable {
    func create(kind: AssertionKind, details: String, timeout: TimeInterval?) throws -> UInt32
    func setDetails(id: UInt32, details: String) throws
    func setTimeout(id: UInt32, seconds: TimeInterval) throws
    func reportedTimeout(id: UInt32) -> TimeInterval?
    func release(id: UInt32) throws
    /// Whether the assertion is still registered with powerd. powerd can drop
    /// an assertion (timeout, sleep/wake churn) without telling the holder.
    func isHeld(id: UInt32) -> Bool
    func declareUserActivity() throws
    /// Drops the one-shot display wake from `declareUserActivity`.
    /// A `UserIsActive` assertion otherwise keeps the panel up after every hold is gone.
    ///
    /// powerd releases that assertion when its timer fires, then answers
    /// `kIOReturnBadArgument` (`0xe00002c2`) for the old ID. Ending an ID powerd
    /// no longer lists forgets it and returns. A release that itself returns
    /// `kIOReturnBadArgument` is the same outcome: the ID is gone, even when
    /// copying its properties still succeeds. It must not fail the caller.
    func endUserActivity() throws
}

/// `kIOReturnSuccess`.
private let ioReturnSuccess: UInt32 = 0
/// `kIOReturnBadArgument`. powerd returns this for an assertion ID it has already released.
private let ioReturnBadArgument: UInt32 = 0xe00002c2

public enum UserActivityEnd: Equatable, Sendable {
    case forget
    case fail(String)
}

/// Decides whether ending a user-activity assertion failed the caller.
/// A missing ID, a successful release, and `kIOReturnBadArgument` all forget
/// the ID. Any other release code is a real failure.
public func classifyUserActivityEnd(listed: Bool, releaseCode: UInt32) -> UserActivityEnd {
    if !listed || releaseCode == ioReturnSuccess || releaseCode == ioReturnBadArgument {
        return .forget
    }
    return .fail(String(format: "release user activity returned 0x%08x", releaseCode))
}

public final class InMemoryPowerAssertionBackend: PowerAssertionBackend, @unchecked Sendable {
    public struct Record: Equatable, Sendable {
        public var kind: AssertionKind
        public var details: String
        public var timeout: TimeInterval?
    }

    private let lock = NSLock()
    private var records: [UInt32: Record] = [:]
    private var reportedTimeouts: [UInt32: TimeInterval] = [:]
    private var nextID: UInt32 = 1
    public var failCreates = false
    public var timeoutUpdatesStick = true
    public private(set) var userActivityCount = 0
    public private(set) var userActivityHeld = false
    /// IOReturn from releasing a user-activity ID that `isHeld` still reports.
    /// `0` releases cleanly. `0xe00002c2` is `kIOReturnBadArgument`, which powerd
    /// returns after it has already dropped the one-shot.
    public var userActivityReleaseCode: UInt32 = 0

    private struct UserActivity {
        var id: UInt32
        var listed: Bool
    }

    private var userActivity: UserActivity?

    /// The ID from the last `declareUserActivity`, including one powerd has
    /// already dropped. Nil when this backend does not remember one.
    public var userActivityAssertionID: UInt32? {
        lock.lock()
        defer { lock.unlock() }
        return userActivity?.id
    }

    public init() {}

    public func snapshot() -> [Record] {
        lock.lock()
        defer { lock.unlock() }
        return records.values.sorted { $0.kind.rawValue < $1.kind.rawValue }
    }

    public func create(kind: AssertionKind, details: String, timeout: TimeInterval?) throws -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        if failCreates {
            throw AssertionBackendError("create failed")
        }
        let id = nextID
        nextID += 1
        records[id] = Record(kind: kind, details: details, timeout: timeout)
        if let timeout {
            reportedTimeouts[id] = timeout
        }
        return id
    }

    public func setDetails(id: UInt32, details: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard var record = records[id] else {
            throw AssertionBackendError("missing assertion")
        }
        record.details = details
        records[id] = record
    }

    public func setTimeout(id: UInt32, seconds: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        guard var record = records[id] else {
            throw AssertionBackendError("missing assertion")
        }
        record.timeout = seconds
        records[id] = record
        if timeoutUpdatesStick {
            reportedTimeouts[id] = seconds
        }
    }

    public func reportedTimeout(id: UInt32) -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return reportedTimeouts[id]
    }

    /// Throws for an unknown ID, as powerd does with `kIOReturnBadArgument`
    /// once an assertion has timed out.
    public func release(id: UInt32) throws {
        lock.lock()
        defer { lock.unlock() }
        guard records[id] != nil else {
            throw AssertionBackendError("missing assertion")
        }
        records[id] = nil
        reportedTimeouts[id] = nil
    }

    public func isHeld(id: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if records[id] != nil { return true }
        return userActivity?.id == id && userActivity?.listed == true
    }

    /// Simulates powerd dropping an assertion behind the holder's back.
    public func drop(id: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        records[id] = nil
        reportedTimeouts[id] = nil
        if userActivity?.id == id {
            userActivity?.listed = false
        }
    }

    public func declareUserActivity() throws {
        lock.lock()
        defer { lock.unlock() }
        if userActivity?.listed != true {
            let id = nextID
            nextID += 1
            userActivity = UserActivity(id: id, listed: true)
        }
        userActivityCount += 1
        userActivityHeld = true
    }

    public func endUserActivity() throws {
        lock.lock()
        defer { lock.unlock() }
        guard userActivityHeld else { return }
        if userActivity?.listed == true {
            switch classifyUserActivityEnd(listed: true, releaseCode: userActivityReleaseCode) {
            case .forget:
                break
            case .fail(let message):
                throw AssertionBackendError(message)
            }
        }
        userActivity = nil
        userActivityHeld = false
    }
}

struct LiveSlot: Equatable {
    var id: UInt32
    var details: String
    var expiresAt: Date?
}

struct LiveAssertions: Equatable {
    var system: LiveSlot?
    var display: LiveSlot?
    var systemSleep: LiveSlot?

    func slot(_ kind: AssertionKind) -> LiveSlot? {
        switch kind {
        case .preventUserIdleSystemSleep:
            return system
        case .preventUserIdleDisplaySleep:
            return display
        case .preventSystemSleep:
            return systemSleep
        }
    }

    mutating func set(_ kind: AssertionKind, _ slot: LiveSlot?) {
        switch kind {
        case .preventUserIdleSystemSleep:
            system = slot
        case .preventUserIdleDisplaySleep:
            display = slot
        case .preventSystemSleep:
            systemSleep = slot
        }
    }
}

struct AssertionSync {
    var live: LiveAssertions
    var backend: any PowerAssertionBackend

    mutating func apply(desired: DesiredAssertions, now: Date) throws {
        try apply(.preventUserIdleSystemSleep, desired: desired.system, now: now)
        try apply(.preventUserIdleDisplaySleep, desired: desired.display, now: now)
    }

    func isHeld(_ kind: AssertionKind) -> Bool {
        guard let slot = live.slot(kind) else { return false }
        return backend.isHeld(id: slot.id)
    }

    /// powerd releases a timed assertion on its own and then rejects that ID
    /// in every call, so a remembered slot powerd no longer lists is gone.
    var hasDroppedSlot: Bool {
        [AssertionKind.preventUserIdleSystemSleep, .preventUserIdleDisplaySleep].contains { kind in
            live.slot(kind) != nil && !isHeld(kind)
        }
    }

    private mutating func apply(_ kind: AssertionKind, desired: DesiredSlot?, now: Date) throws {
        if live.slot(kind) != nil, !isHeld(kind) {
            live.set(kind, nil)
        }
        guard let desired else {
            if let slot = live.slot(kind) {
                try backend.release(id: slot.id)
                live.set(kind, nil)
            }
            return
        }
        guard let slot = live.slot(kind) else {
            let timeout = timeoutSeconds(until: desired.expiresAt, now: now)
            let id = try backend.create(kind: kind, details: desired.details, timeout: timeout)
            live.set(kind, LiveSlot(id: id, details: desired.details, expiresAt: desired.expiresAt))
            return
        }

        var current = slot
        if current.details != desired.details {
            try backend.setDetails(id: current.id, details: desired.details)
            current.details = desired.details
        }
        if current.expiresAt != desired.expiresAt {
            if let expires = desired.expiresAt, current.expiresAt != nil {
                let seconds = timeoutSeconds(until: expires, now: now) ?? 1
                try backend.setTimeout(id: current.id, seconds: seconds)
                if !timeoutMatches(backend.reportedTimeout(id: current.id), seconds) {
                    try backend.release(id: current.id)
                    live.set(kind, nil)
                    let id = try backend.create(kind: kind, details: desired.details, timeout: seconds)
                    current = LiveSlot(id: id, details: desired.details, expiresAt: expires)
                } else {
                    current.expiresAt = expires
                }
            } else {
                try backend.release(id: current.id)
                live.set(kind, nil)
                let timeout = timeoutSeconds(until: desired.expiresAt, now: now)
                let id = try backend.create(kind: kind, details: desired.details, timeout: timeout)
                current = LiveSlot(id: id, details: desired.details, expiresAt: desired.expiresAt)
            }
        }
        live.set(kind, current)
    }
}

func timeoutSeconds(until date: Date?, now: Date) -> TimeInterval? {
    guard let date else { return nil }
    return max(1, date.timeIntervalSince(now))
}

func timeoutMatches(_ reported: TimeInterval?, _ expected: TimeInterval) -> Bool {
    guard let reported else { return false }
    return abs(reported - expected) < 1.5
}
