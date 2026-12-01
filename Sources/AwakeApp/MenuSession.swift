import AwakeCore
import Foundation

/// What the menu asked to start. Timed menu sessions are the interval the
/// person picked. They are not clamped to the CLI's 2 hour default.
public enum SessionRequest: Equatable, Sendable {
    case indefinite
    case minutes(Int)
    case hours(Int)
    case duration(hours: Int, minutes: Int)
    case until(hour: Int, minute: Int)
    case whileApp(bundleId: String?, name: String)
    case whileFile(path: String, settleSeconds: Int)
}

public enum SessionKind: Equatable, Sendable {
    case indefinite
    case duration(seconds: Int, until: Date)
    case until(date: Date)
    case whileApp(bundleId: String?, name: String)
    case whileFile(path: String, settleSeconds: Int)
}

public enum SessionEndReason: Equatable, Sendable {
    case ended
    case expired
    case appQuit
    case fileSettled
    case fileDisappeared
    case fileUnreadable
}

public struct MenuSession: Equatable, Sendable {
    public var kind: SessionKind
    public var startedAt: Date
    public var endsAt: Date?
    public var display: Bool
    public var phase: Phase

    public enum Phase: Equatable, Sendable {
        case active
        case waitingForFile
    }

    public init(kind: SessionKind, startedAt: Date, endsAt: Date?, display: Bool, phase: Phase) {
        self.kind = kind
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.display = display
        self.phase = phase
    }
}

public enum SessionLogLevel: Sendable, Equatable {
    case info
    case error
}

public typealias SessionLog = @Sendable (SessionLogLevel, String) -> Void

/// Keeps the menu process itself from being napped or reaped while a session
/// runs. The assertions die with the process, so holding them is not enough.
/// The real implementation lives in the menu target; tests use a recorder.
public protocol SessionKeepAlive: Sendable {
    /// Idempotent: a second `begin` while one is active changes nothing.
    func begin(reason: String)
    func end()
}

public struct NoSessionKeepAlive: SessionKeepAlive {
    public init() {}
    public func begin(reason: String) {}
    public func end() {}
}

/// Owns the power-assertion IDs for one menu session.
///
/// The IDs have to live here, on an object the status item keeps for the
/// process lifetime. A session stored on the menu view is released when the
/// menu closes, which is why choosing an item used to do nothing useful:
/// the menu process never held an assertion at all, and anything it created
/// inside the menu would die with that view.
///
/// Assertions carry no IOKit timeout. A one-shot `TimeoutActionRelease` is
/// never renewed and powerd can drop the assertion early, so the controller
/// ends the session itself at a monotonic deadline and, on every `tick`,
/// recreates any assertion powerd dropped.
public final class MenuSessionController: @unchecked Sendable {
    private let lock = NSLock()
    private let backend: any PowerAssertionBackend
    private let clock: any AwakeClock
    private let keepAlive: any SessionKeepAlive
    private let log: SessionLog
    private var userActivity = false
    private var fileTracker: SettleTracker?
    private var monotonicDeadline: TimeInterval?
    private var heldDetails = ""

    public private(set) var session: MenuSession?
    public private(set) var keepDisplayAwake: Bool
    public private(set) var systemAssertionID: UInt32?
    public private(set) var systemSleepAssertionID: UInt32?
    public private(set) var displayAssertionID: UInt32?

    public init(
        backend: any PowerAssertionBackend,
        clock: any AwakeClock,
        keepDisplayAwake: Bool = true,
        keepAlive: any SessionKeepAlive = NoSessionKeepAlive(),
        log: @escaping SessionLog = { _, _ in }
    ) {
        self.backend = backend
        self.clock = clock
        self.keepDisplayAwake = keepDisplayAwake
        self.keepAlive = keepAlive
        self.log = log
    }

    deinit {
        releaseTaken(takeAssertions())
    }

    public func start(_ request: SessionRequest) throws {
        try locked {
            let now = clock.now()
            let resolved = try resolve(request, now: now)
            let text = assertionDetails(kind: resolved.kind, zone: now.timeZone)
            let created = try createAssertions(details: text)
            let previous = takeIDs()
            systemAssertionID = created.system
            systemSleepAssertionID = created.systemSleep
            displayAssertionID = created.display
            heldDetails = text
            if created.display != nil {
                if !userActivity {
                    try? backend.declareUserActivity()
                    userActivity = true
                }
            } else if userActivity {
                try? backend.endUserActivity()
                userActivity = false
            }
            releaseIDs(previous)
            keepAlive.begin(reason: "Awake menu session")
            monotonicDeadline = resolved.ends.map { now.monotonic + $0.timeIntervalSince(now.wall) }
            fileTracker = SettleTracker()
            session = MenuSession(
                kind: resolved.kind,
                startedAt: now.wall,
                endsAt: resolved.ends,
                display: created.display != nil,
                phase: .active
            )
            log(.info, "session started: \(text)")
        }
    }

    public func end() throws {
        try locked {
            if session != nil {
                log(.info, "session ended by request")
            }
            releaseTaken(takeAssertions())
        }
    }

    public func setKeepDisplayAwake(_ enabled: Bool) throws {
        try locked {
            if !enabled {
                keepDisplayAwake = false
                if let display = displayAssertionID {
                    try? backend.release(id: display)
                    displayAssertionID = nil
                }
                session?.display = false
                if userActivity {
                    try? backend.endUserActivity()
                    userActivity = false
                }
                guard session != nil, systemSleepAssertionID == nil else { return }
                do {
                    systemSleepAssertionID = try backend.create(
                        kind: .preventSystemSleep,
                        details: heldDetails,
                        timeout: nil
                    )
                } catch {
                    log(.error, "could not create the system sleep assertion: \(error)")
                    throw AwakeFailure.assertionFailed("could not create the power assertion")
                }
                return
            }
            guard session != nil, displayAssertionID == nil else {
                keepDisplayAwake = true
                return
            }
            let id: UInt32
            do {
                id = try backend.create(kind: .preventUserIdleDisplaySleep, details: heldDetails, timeout: nil)
            } catch {
                throw AwakeFailure.assertionFailed("could not create the power assertion")
            }
            displayAssertionID = id
            session?.display = true
            keepDisplayAwake = true
            if let systemSleep = systemSleepAssertionID {
                try? backend.release(id: systemSleep)
                systemSleepAssertionID = nil
            }
            if !userActivity {
                try? backend.declareUserActivity()
                userActivity = true
            }
        }
    }

    /// Ends the session at its monotonic deadline, then checks that every
    /// assertion is still registered with powerd and recreates any that were
    /// dropped. A recreate failure is thrown after the session rules run, so
    /// it never masks an end reason, and the next tick retries.
    public func tick(appRunning: Bool, file: FileProbe?) throws -> SessionEndReason? {
        try locked {
            guard let current = session else { return nil }
            let now = clock.now()
            if let deadline = monotonicDeadline, now.monotonic >= deadline {
                log(.info, "session expired at its monotonic deadline")
                releaseTaken(takeAssertions())
                return .expired
            }
            if let deadline = monotonicDeadline {
                let expected = now.wall.addingTimeInterval(deadline - now.monotonic)
                if let ends = current.endsAt, abs(ends.timeIntervalSince(expected)) > 1 {
                    session?.endsAt = expected
                }
            }
            let repairFailed = repairAssertions()
            let reason = try evaluate(current, now: now, appRunning: appRunning, file: file)
            if reason == nil, repairFailed {
                throw AwakeFailure.assertionFailed("could not recreate the power assertion")
            }
            return reason
        }
    }

    private func evaluate(
        _ current: MenuSession,
        now: AwakeTime,
        appRunning: Bool,
        file: FileProbe?
    ) throws -> SessionEndReason? {
        switch current.kind {
        case .indefinite, .duration, .until:
            return nil
        case .whileApp:
            if !appRunning {
                releaseTaken(takeAssertions())
                return .appQuit
            }
            return nil
        case .whileFile(_, let settle):
            guard let file else { return nil }
            var tracker = fileTracker ?? SettleTracker()
            let step = tracker.step(probe: file, now: now.wall, settleSeconds: settle)
            fileTracker = tracker
            session?.phase = tracker.phase == .waiting ? .waitingForFile : .active
            switch step {
            case .keep:
                return nil
            case .settled:
                releaseTaken(takeAssertions())
                return .fileSettled
            case .disappeared:
                releaseTaken(takeAssertions())
                return .fileDisappeared
            case .unreadable:
                releaseTaken(takeAssertions())
                return .fileUnreadable
            }
        }
    }

    /// Returns true when a dropped assertion could not be recreated.
    private func repairAssertions() -> Bool {
        var failed = false
        systemAssertionID = verified(
            .preventUserIdleSystemSleep, id: systemAssertionID, wanted: true, failed: &failed
        )
        systemSleepAssertionID = verified(
            .preventSystemSleep, id: systemSleepAssertionID, wanted: !keepDisplayAwake, failed: &failed
        )
        let displayWanted = keepDisplayAwake
        displayAssertionID = verified(
            .preventUserIdleDisplaySleep, id: displayAssertionID, wanted: displayWanted, failed: &failed
        )
        session?.display = displayAssertionID != nil
        return failed
    }

    private func verified(_ kind: AssertionKind, id: UInt32?, wanted: Bool, failed: inout Bool) -> UInt32? {
        guard wanted else { return id }
        if let id, backend.isHeld(id: id) {
            return id
        }
        if let id {
            log(.error, "powerd dropped \(kind.rawValue) assertion \(id); recreating")
        } else {
            log(.error, "\(kind.rawValue) assertion is missing; recreating")
        }
        do {
            let replacement = try backend.create(kind: kind, details: heldDetails, timeout: nil)
            log(.info, "recreated \(kind.rawValue) assertion as \(replacement)")
            return replacement
        } catch {
            log(.error, "could not recreate \(kind.rawValue) assertion: \(error)")
            failed = true
            return nil
        }
    }

    private func resolve(_ request: SessionRequest, now: AwakeTime) throws -> (kind: SessionKind, ends: Date?) {
        switch request {
        case .indefinite:
            return (.indefinite, nil)
        case .minutes(let minutes):
            return try durationKind(seconds: minutes * 60, now: now)
        case .hours(let hours):
            return try durationKind(seconds: hours * 3600, now: now)
        case .duration(let hours, let minutes):
            if hours < 0 || minutes < 0 {
                throw AwakeFailure.usage("duration must be greater than 0")
            }
            return try durationKind(seconds: hours * 3600 + minutes * 60, now: now)
        case .until(let hour, let minute):
            let parsed = try parseUntil(String(format: "%d:%02d", hour, minute), now: now.wall, timeZone: now.timeZone)
            return (.until(date: parsed.date), parsed.date)
        case .whileApp(let bundleId, let name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                throw AwakeFailure.usage("app name is empty")
            }
            return (.whileApp(bundleId: bundleId, name: trimmed), nil)
        case .whileFile(let path, let settle):
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                throw AwakeFailure.usage("path is empty")
            }
            let settle = try validateSettle(settle)
            return (.whileFile(path: trimmed, settleSeconds: settle), nil)
        }
    }

    private func durationKind(seconds: Int, now: AwakeTime) throws -> (kind: SessionKind, ends: Date?) {
        if seconds <= 0 {
            throw AwakeFailure.usage("duration must be greater than 0")
        }
        if seconds > 24 * 60 * 60 {
            throw AwakeFailure.usage("duration cannot be longer than 24h; choose Indefinitely")
        }
        let ends = now.wall.addingTimeInterval(TimeInterval(seconds))
        return (.duration(seconds: seconds, until: ends), ends)
    }

    private func createAssertions(details: String) throws -> (system: UInt32, systemSleep: UInt32?, display: UInt32?) {
        var made: [UInt32] = []
        func make(_ kind: AssertionKind) throws -> UInt32 {
            do {
                let id = try backend.create(kind: kind, details: details, timeout: nil)
                made.append(id)
                return id
            } catch {
                for id in made.reversed() {
                    try? backend.release(id: id)
                }
                log(.error, "could not create \(kind.rawValue) assertion: \(error)")
                throw AwakeFailure.assertionFailed("could not create the power assertion")
            }
        }
        let system = try make(.preventUserIdleSystemSleep)
        if keepDisplayAwake {
            return (system, nil, try make(.preventUserIdleDisplaySleep))
        }
        return (system, try make(.preventSystemSleep), nil)
    }

    private func assertionDetails(kind: SessionKind, zone: TimeZone) -> String {
        let text: String
        switch kind {
        case .indefinite:
            text = "menu: indefinitely"
        case .duration(let seconds, _):
            text = "menu: \(formatRemaining(TimeInterval(seconds)))"
        case .until(let date):
            text = "menu: until \(clockString(date, timeZone: zone))"
        case .whileApp(_, let name):
            text = "menu: until \(name) quits"
        case .whileFile(let path, _):
            text = "menu: \(URL(fileURLWithPath: path).lastPathComponent)"
        }
        if text.count <= Policy.detailsLimit {
            return text
        }
        return String(text.prefix(Policy.detailsLimit - 3)) + "..."
    }

    private struct HeldIDs {
        var system: UInt32?
        var systemSleep: UInt32?
        var display: UInt32?
    }

    private func takeIDs() -> HeldIDs {
        HeldIDs(system: systemAssertionID, systemSleep: systemSleepAssertionID, display: displayAssertionID)
    }

    private func takeAssertions() -> (HeldIDs, Bool, Bool) {
        let taken = (takeIDs(), userActivity, session != nil)
        systemAssertionID = nil
        systemSleepAssertionID = nil
        displayAssertionID = nil
        userActivity = false
        session = nil
        fileTracker = nil
        monotonicDeadline = nil
        return taken
    }

    private func releaseTaken(_ taken: (HeldIDs, Bool, Bool)) {
        if taken.1 {
            try? backend.endUserActivity()
        }
        releaseIDs(taken.0)
        if taken.2 {
            keepAlive.end()
        }
    }

    private func releaseIDs(_ ids: HeldIDs) {
        if let display = ids.display {
            try? backend.release(id: display)
        }
        if let systemSleep = ids.systemSleep {
            try? backend.release(id: systemSleep)
        }
        if let system = ids.system {
            try? backend.release(id: system)
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

/// A second menu header once an indefinite session has been up for 12 hours.
/// The session keeps running. End Session and Quit are still how it stops.
public func indefiniteLongSessionLine(_ session: MenuSession, now: Date) -> String? {
    guard case .indefinite = session.kind else { return nil }
    let elapsed = now.timeIntervalSince(session.startedAt)
    guard elapsed >= TimeInterval(Policy.absoluteMaxSeconds) else { return nil }
    let hours = Int(elapsed / 3600)
    return MenuCopy.indefiniteUpFor(hours: hours)
}

public func sessionStatusTitle(_ session: MenuSession, now: Date, timeZone: TimeZone) -> String {
    switch session.kind {
    case .indefinite:
        return "Indefinitely"
    case .duration:
        guard let ends = session.endsAt else { return "Indefinitely" }
        return formatRemaining(ends.timeIntervalSince(now)) + " remaining"
    case .until(let date):
        return "Until \(clockString(date, timeZone: timeZone))"
    case .whileApp(_, let name):
        return "Until \(name) quits"
    case .whileFile(let path, _):
        let name = URL(fileURLWithPath: path).lastPathComponent
        if session.phase == .waitingForFile {
            return "Waiting for \(name)"
        }
        return "Until \(name) stops changing"
    }
}
