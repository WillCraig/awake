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

/// Owns the power-assertion IDs for one menu session.
///
/// The IDs have to live here, on an object the status item keeps for the
/// process lifetime. A session stored on the menu view is released when the
/// menu closes, which is why choosing an item used to do nothing useful:
/// the menu process never held an assertion at all, and anything it created
/// inside the menu would die with that view.
public final class MenuSessionController: @unchecked Sendable {
    private let lock = NSLock()
    private let backend: any PowerAssertionBackend
    private let clock: any AwakeClock
    private var userActivity = false
    private var fileTracker: SettleTracker?

    public private(set) var session: MenuSession?
    public private(set) var keepDisplayAwake: Bool
    public private(set) var systemAssertionID: UInt32?
    public private(set) var displayAssertionID: UInt32?

    public init(backend: any PowerAssertionBackend, clock: any AwakeClock, keepDisplayAwake: Bool = true) {
        self.backend = backend
        self.clock = clock
        self.keepDisplayAwake = keepDisplayAwake
    }

    deinit {
        let taken = takeAssertions()
        releaseTaken(taken)
    }

    public func start(_ request: SessionRequest) throws {
        try locked {
            let now = clock.now()
            let resolved = try resolve(request, now: now)
            let text = assertionDetails(kind: resolved.kind, zone: now.timeZone)
            let created = try createAssertions(details: text, expires: resolved.ends, now: now.wall)
            let previous = (systemAssertionID, displayAssertionID)
            systemAssertionID = created.system
            displayAssertionID = created.display
            if created.display != nil {
                if !userActivity {
                    try? backend.declareUserActivity()
                    userActivity = true
                }
            } else if userActivity {
                try? backend.endUserActivity()
                userActivity = false
            }
            releaseIDs(system: previous.0, display: previous.1)
            fileTracker = SettleTracker()
            session = MenuSession(
                kind: resolved.kind,
                startedAt: now.wall,
                endsAt: resolved.ends,
                display: created.display != nil,
                phase: .active
            )
        }
    }

    public func end() throws {
        try locked {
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
                return
            }
            guard session != nil, displayAssertionID == nil else {
                keepDisplayAwake = true
                return
            }
            let now = clock.now()
            let text = assertionDetails(kind: session?.kind ?? .indefinite, zone: now.timeZone)
            let id: UInt32
            do {
                id = try backend.create(
                    kind: .preventUserIdleDisplaySleep,
                    details: text,
                    timeout: assertionTimeout(until: session?.endsAt, now: now.wall)
                )
            } catch {
                throw AwakeFailure.assertionFailed("could not create the power assertion")
            }
            displayAssertionID = id
            session?.display = true
            keepDisplayAwake = true
            if !userActivity {
                try? backend.declareUserActivity()
                userActivity = true
            }
        }
    }

    public func tick(appRunning: Bool, file: FileProbe?) throws -> SessionEndReason? {
        try locked {
            guard let current = session else { return nil }
            let now = clock.now()
            if let ends = current.endsAt, ends <= now.wall {
                releaseTaken(takeAssertions())
                return .expired
            }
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

    private func createAssertions(details: String, expires: Date?, now: Date) throws -> (system: UInt32, display: UInt32?) {
        let timeout = assertionTimeout(until: expires, now: now)
        let system: UInt32
        do {
            system = try backend.create(kind: .preventUserIdleSystemSleep, details: details, timeout: timeout)
        } catch {
            throw AwakeFailure.assertionFailed("could not create the power assertion")
        }
        guard keepDisplayAwake else { return (system, nil) }
        do {
            let display = try backend.create(kind: .preventUserIdleDisplaySleep, details: details, timeout: timeout)
            return (system, display)
        } catch {
            try? backend.release(id: system)
            throw AwakeFailure.assertionFailed("could not create the power assertion")
        }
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

    private func assertionTimeout(until date: Date?, now: Date) -> TimeInterval? {
        guard let date else { return nil }
        return max(1, date.timeIntervalSince(now))
    }

    private func takeAssertions() -> (UInt32?, UInt32?, Bool) {
        let taken = (systemAssertionID, displayAssertionID, userActivity)
        systemAssertionID = nil
        displayAssertionID = nil
        userActivity = false
        session = nil
        fileTracker = nil
        return taken
    }

    private func releaseTaken(_ taken: (UInt32?, UInt32?, Bool)) {
        if taken.2 {
            try? backend.endUserActivity()
        }
        releaseIDs(system: taken.0, display: taken.1)
    }

    private func releaseIDs(system: UInt32?, display: UInt32?) {
        if let display {
            try? backend.release(id: display)
        }
        if let system {
            try? backend.release(id: system)
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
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
