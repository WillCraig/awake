import Foundation

public struct PeerCredential: Equatable, Sendable {
    public var uid: UInt32
    public var pid: Int32
    public var processPath: String
    public var processStart: String

    public init(uid: UInt32, pid: Int32, processPath: String, processStart: String) {
        self.uid = uid
        self.pid = pid
        self.processPath = processPath
        self.processStart = processStart
    }
}

public enum ModeInput: Equatable, Sendable {
    case indefinite
    case duration(seconds: Int)
    case until(date: Date, rolledToNextDay: Bool)
    case whilePid(Int32)
    case whileApp(String)
    case whileFile(path: String, settleSeconds: Int)
}

public struct CreateCommand: Equatable, Sendable {
    public var owner: String
    public var reason: String
    public var interactive: Bool
    public var display: Bool
    public var mode: ModeInput
    public var hardMaxSeconds: Int?
    public var leaseSeconds: Int?
    public var watchPid: Int32?

    public init(
        owner: String,
        reason: String,
        interactive: Bool = false,
        display: Bool = false,
        mode: ModeInput,
        hardMaxSeconds: Int? = nil,
        leaseSeconds: Int? = nil,
        watchPid: Int32? = nil
    ) {
        self.owner = owner
        self.reason = reason
        self.interactive = interactive
        self.display = display
        self.mode = mode
        self.hardMaxSeconds = hardMaxSeconds
        self.leaseSeconds = leaseSeconds
        self.watchPid = watchPid
    }
}

public struct CreateOutcome: Equatable, Sendable {
    public var hold: Hold
    public var warnings: [String]

    public init(hold: Hold, warnings: [String]) {
        self.hold = hold
        self.warnings = warnings
    }
}

public struct TickEvent: Equatable, Sendable {
    public var id: UUID
    public var state: HoldState
    public var detail: String

    public init(id: UUID, state: HoldState, detail: String) {
        self.id = id
        self.state = state
        self.detail = detail
    }
}

public struct DaemonIdentity: Equatable, Sendable {
    public var pid: Int32
    public var version: String
    public var startedAt: Date
    public var socketPath: String
    public var launchAgent: String

    public init(pid: Int32, version: String, startedAt: Date, socketPath: String, launchAgent: String = "not_registered") {
        self.pid = pid
        self.version = version
        self.startedAt = startedAt
        self.socketPath = socketPath
        self.launchAgent = launchAgent
    }
}

public struct AssertionFace: Equatable, Sendable {
    public var active: Bool
    public var id: UInt32?

    public init(active: Bool, id: UInt32?) {
        self.active = active
        self.id = id
    }
}

public struct AssertionReport: Codable, Equatable, Sendable {
    public var preventUserIdleSystemSleep: AssertionFace
    public var preventUserIdleDisplaySleep: AssertionFace

    public init(preventUserIdleSystemSleep: AssertionFace, preventUserIdleDisplaySleep: AssertionFace) {
        self.preventUserIdleSystemSleep = preventUserIdleSystemSleep
        self.preventUserIdleDisplaySleep = preventUserIdleDisplaySleep
    }
}

public struct EffectiveStatus: Equatable, Sendable {
    public var keepingSystemAwake: Bool
    public var keepingDisplayAwake: Bool
    public var holdCount: Int
    public var earliestHardExpiry: Date?

    public init(keepingSystemAwake: Bool, keepingDisplayAwake: Bool, holdCount: Int, earliestHardExpiry: Date?) {
        self.keepingSystemAwake = keepingSystemAwake
        self.keepingDisplayAwake = keepingDisplayAwake
        self.holdCount = holdCount
        self.earliestHardExpiry = earliestHardExpiry
    }
}

public struct StatusDocument: Codable, Equatable, Sendable {
    public var ok: Bool
    public var version: Int
    public var daemon: DaemonIdentity
    public var assertions: AssertionReport
    public var effective: EffectiveStatus
    public var holds: [Hold]

    public init(ok: Bool, version: Int, daemon: DaemonIdentity, assertions: AssertionReport, effective: EffectiveStatus, holds: [Hold]) {
        self.ok = ok
        self.version = version
        self.daemon = daemon
        self.assertions = assertions
        self.effective = effective
        self.holds = holds
    }
}

private func describe(_ error: any Error) -> String {
    (error as? AssertionBackendError)?.message ?? String(describing: error)
}

public final class HoldEngine: @unchecked Sendable {
    private let lock = NSLock()
    private let backend: any PowerAssertionBackend
    private let processes: any ProcessTable
    private let files: any FileProber
    private let apps: any AppListing
    private let store: StateStore?
    private let clock: any AwakeClock
    private var holds: [Hold] = []
    private var trackers: [UUID: SettleTracker] = [:]
    private var monotonicDeadline: [UUID: TimeInterval] = [:]
    private var syncState: AssertionSync
    private var userActivityHeld = false
    private let identity: DaemonIdentity
    public var newID: @Sendable () -> UUID = { UUID() }

    public init(
        backend: any PowerAssertionBackend,
        processes: any ProcessTable,
        files: any FileProber,
        apps: any AppListing,
        store: StateStore?,
        clock: any AwakeClock,
        identity: DaemonIdentity
    ) throws {
        self.backend = backend
        self.processes = processes
        self.files = files
        self.apps = apps
        self.store = store
        self.clock = clock
        self.identity = identity
        syncState = AssertionSync(live: LiveAssertions(), backend: backend)
        let now = clock.now()
        if let store {
            holds = store.load(now: now.wall)
        }
        restore(now: now)
        try syncAssertions(now: now.wall)
        try persist(now)
    }

    public func create(_ command: CreateCommand, peer: PeerCredential) throws -> CreateOutcome {
        try locked { try createLocked(command, peer: peer) }
    }

    public func release(_ selector: ReleaseSelector) throws -> [UUID] {
        try locked { try releaseLocked(selector) }
    }

    public func setDisplay(id: UUID, enabled: Bool) throws -> Hold {
        try locked { try setDisplayLocked(id: id, enabled: enabled) }
    }

    public func heartbeat(id: UUID) throws -> Hold {
        try locked { try heartbeatLocked(id) }
    }

    @discardableResult
    public func tick() throws -> [TickEvent] {
        try locked { try tickLocked() }
    }

    public func watchedProcessIDs() -> [Int32] {
        lock.lock()
        defer { lock.unlock() }
        var ids = Set<Int32>()
        for hold in holds where hold.keepsAssertion {
            for watched in watchedPids(of: hold) {
                ids.insert(watched.pid)
            }
        }
        return ids.sorted()
    }

    public func activeFilePaths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return holds.compactMap { hold in
            guard hold.keepsAssertion, case .whileFile(let path, _, _, _) = hold.mode else { return nil }
            return path
        }
    }

    public func status() -> StatusDocument {
        lock.lock()
        defer { lock.unlock() }
        return statusLocked(now: clock.now())
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func createLocked(_ command: CreateCommand, peer: PeerCredential) throws -> CreateOutcome {
        let now = clock.now()
        let owner = try validateOwner(command.owner)
        let reason = try validateReason(command.reason)
        if let watch = command.watchPid {
            try validateWatchPid(watch)
        }

        let built = try buildMode(command, now: now)
        let clamp = try clampExpiry(
            now: now,
            interactive: command.interactive,
            requestedEnd: built.requestedEnd,
            hardMaxSeconds: command.hardMaxSeconds
        )
        let mode = try finalizeMode(built.mode, clamp: clamp)
        var liveness = Set<Liveness>()
        if clamp.hardExpiresAt != nil {
            liveness.insert(.hardTTL)
        }
        if case .whilePid = mode { liveness.insert(.pid) }
        if case .whileApp = mode { liveness.insert(.app) }
        if case .whileFile = mode { liveness.insert(.file) }

        var watchPid = command.watchPid
        var watchStart: String?
        if let watchPid {
            let snapshot = try lookupRequiredPid(watchPid, table: processes)
            watchStart = snapshot.start
            liveness.insert(.pid)
        } else if case .whilePid(let pid, _, let start) = mode {
            watchPid = pid
            watchStart = start
        }

        let lease = try makeLease(seconds: command.leaseSeconds, hardExpiresAt: clamp.hardExpiresAt, now: now.wall)
        if lease.required {
            liveness.insert(.heartbeat)
        }

        var state: HoldState = .active
        if case .whileFile = mode, case .waiting = built.filePhase {
            state = .waiting
        }
        let hold = Hold(
            id: newID(),
            owner: owner,
            reason: reason,
            state: state,
            interactive: command.interactive,
            mode: mode,
            display: command.display,
            createdAt: now.wall,
            hardExpiresAt: clamp.hardExpiresAt,
            lease: lease,
            liveness: liveness,
            watchPid: watchPid,
            watchPidStart: watchStart,
            creatorPid: peer.pid,
            creatorPidStart: peer.processStart,
            creatorProcess: processName(from: peer.processPath),
            clamped: clamp.clamped
        )
        if let deadline = clamp.monotonicDeadline {
            monotonicDeadline[hold.id] = deadline
        }
        if let tracker = built.tracker {
            trackers[hold.id] = tracker
        }
        holds.append(hold)

        var warnings: [String] = []
        if clamp.clamped {
            warnings.append("clamped to 12h")
        }
        if built.rolledToNextDay {
            warnings.append("until rolled to the next day")
        }

        do {
            try syncAssertions(now: now.wall)
        } catch {
            holds.removeAll { $0.id == hold.id }
            trackers[hold.id] = nil
            monotonicDeadline[hold.id] = nil
            try? syncAssertions(now: now.wall)
            try? persist(now)
            throw AwakeFailure.assertionFailed("could not create the power assertion (\(describe(error)))")
        }
        if command.display {
            do {
                try backend.declareUserActivity()
                userActivityHeld = true
            } catch {
                warnings.append("could not turn the display on")
            }
        }
        try persist(now)
        let stored = holds.first { $0.id == hold.id } ?? hold
        return CreateOutcome(hold: stored, warnings: warnings)
    }

    private func releaseLocked(_ selector: ReleaseSelector) throws -> [UUID] {
        let now = clock.now()
        let matches = try selectHolds(holds, selector: selector)
        let ids = matches.map(\.id)
        holds.removeAll { ids.contains($0.id) }
        for id in ids {
            trackers[id] = nil
            monotonicDeadline[id] = nil
        }
        try syncAssertions(now: now.wall)
        try persist(now)
        return ids
    }

    private func setDisplayLocked(id: UUID, enabled: Bool) throws -> Hold {
        let now = clock.now()
        guard let index = holds.firstIndex(where: { $0.id == id }) else {
            throw AwakeFailure.holdNotFound("no hold \(id.uuidString)")
        }
        let previous = holds[index].display
        if previous == enabled {
            return holds[index]
        }
        holds[index].display = enabled
        do {
            try syncAssertions(now: now.wall)
        } catch {
            holds[index].display = previous
            try? syncAssertions(now: now.wall)
            throw AwakeFailure.assertionFailed("could not update the power assertion (\(describe(error)))")
        }
        if enabled {
            do {
                try backend.declareUserActivity()
                userActivityHeld = true
            } catch {
                // The display assertion is the hold. The one-shot wake is best-effort.
            }
        }
        try persist(now)
        return holds[index]
    }

    private func heartbeatLocked(_ id: UUID) throws -> Hold {
        let now = clock.now()
        guard let index = holds.firstIndex(where: { $0.id == id }) else {
            throw AwakeFailure.holdNotFound("no hold \(id.uuidString)")
        }
        let renewed = renewLease(hold: holds[index], now: now.wall)
        holds[index].lease = renewed.lease
        if renewed.changed {
            try persist(now)
        }
        return holds[index]
    }

    private func tickLocked() throws -> [TickEvent] {
        let now = clock.now()
        let before = holds
        var events: [TickEvent] = []
        var index = 0
        while index < holds.count {
            if !holds[index].keepsAssertion {
                if holds[index].state == .degraded, let event = expireIfDue(index: index, now: now) {
                    events.append(event)
                }
                index += 1
                continue
            }
            if let event = try advance(index: index, now: now) {
                events.append(event)
            }
            index += 1
        }
        let removed = holds.filter { $0.state == .released || $0.state == .expired }.map(\.id)
        holds.removeAll { $0.state == .released || $0.state == .expired }
        for id in removed {
            trackers[id] = nil
            monotonicDeadline[id] = nil
        }
        if holds != before {
            try syncAssertions(now: now.wall)
            try persist(now)
        } else if syncState.hasDroppedSlot {
            try syncAssertions(now: now.wall)
        }
        return events
    }

    private func expireIfDue(index: Int, now: AwakeTime) -> TickEvent? {
        var hold = holds[index]
        if let deadline = monotonicDeadline[hold.id], now.monotonic >= deadline {
            return finish(&hold, index: index, state: .expired, detail: "hard expiry")
        }
        if let hard = hold.hardExpiresAt, hard <= now.wall {
            return finish(&hold, index: index, state: .expired, detail: "hard expiry")
        }
        if hold.lease.required, let leaseEnd = hold.lease.expiresAt, leaseEnd <= now.wall {
            return finish(&hold, index: index, state: .expired, detail: "heartbeat missed")
        }
        return nil
    }

    private func advance(index: Int, now: AwakeTime) throws -> TickEvent? {
        if let event = expireIfDue(index: index, now: now) {
            return event
        }
        var hold = holds[index]
        if hold.liveness.contains(.pid) || hold.mode.isWhilePid {
            for watched in watchedPids(of: hold) where !pidStillMatches(watched, snapshot: processes.process(pid: watched.pid)) {
                return finish(&hold, index: index, state: .released, detail: "pid \(watched.pid) ended")
            }
        }
        if case .whileApp(let bundle, let name, _) = hold.mode {
            let running = appStillRunning(bundleId: bundle, name: name)
            hold.mode = .whileApp(bundleId: bundle, appName: name, running: running)
            holds[index] = hold
            if !running {
                return finish(&hold, index: index, state: .released, detail: "\(name) quit")
            }
        }
        if case .whileFile(let path, let settle, _, _) = hold.mode {
            var tracker = trackers[hold.id] ?? SettleTracker()
            let step = tracker.step(probe: files.probe(path: path), now: now.wall, settleSeconds: settle)
            trackers[hold.id] = tracker
            hold.mode = .whileFile(path: path, settleSeconds: settle, phase: tracker.phase, lastChangeAt: tracker.lastChangeAt)
            if tracker.phase == .waiting {
                hold.state = .waiting
            } else if hold.state == .waiting {
                hold.state = .active
            }
            holds[index] = hold
            switch step {
            case .settled:
                return finish(&hold, index: index, state: .released, detail: "file settled")
            case .disappeared:
                return finish(&hold, index: index, state: .released, detail: "path_disappeared")
            case .unreadable:
                hold.state = .degraded
                holds[index] = hold
                return TickEvent(id: hold.id, state: .degraded, detail: "file_unreadable")
            case .keep:
                return nil
            }
        }
        return nil
    }

    private func finish(_ hold: inout Hold, index: Int, state: HoldState, detail: String) -> TickEvent {
        hold.state = state
        holds[index] = hold
        return TickEvent(id: hold.id, state: state, detail: detail)
    }

    private func appStillRunning(bundleId: String?, name: String) -> Bool {
        let apps = apps.runningApplications()
        if let bundleId {
            return apps.contains { $0.bundleIdentifier == bundleId }
        }
        return apps.contains { $0.localizedName.compare(name, options: [.caseInsensitive]) == .orderedSame }
    }

    private struct BuiltMode {
        var mode: HoldMode
        var requestedEnd: Date?
        var rolledToNextDay: Bool
        var filePhase: FilePhase?
        var tracker: SettleTracker?
    }

    private func buildMode(_ command: CreateCommand, now: AwakeTime) throws -> BuiltMode {
        switch command.mode {
        case .indefinite:
            return BuiltMode(mode: .indefinite, requestedEnd: nil, rolledToNextDay: false, filePhase: nil, tracker: nil)
        case .duration(let seconds):
            if seconds <= 0 {
                throw AwakeFailure.usage("duration must be greater than 0")
            }
            let end = now.wall.addingTimeInterval(TimeInterval(seconds))
            return BuiltMode(
                mode: .duration(seconds: seconds, until: end),
                requestedEnd: end,
                rolledToNextDay: false,
                filePhase: nil,
                tracker: nil
            )
        case .until(let date, let rolled):
            return BuiltMode(
                mode: .until(until: date, rolledToNextDay: rolled),
                requestedEnd: date,
                rolledToNextDay: rolled,
                filePhase: nil,
                tracker: nil
            )
        case .whilePid(let pid):
            let snapshot = try lookupRequiredPid(pid, table: processes)
            return BuiltMode(
                mode: .whilePid(pid: pid, pidAlive: true, processStart: snapshot.start),
                requestedEnd: nil,
                rolledToNextDay: false,
                filePhase: nil,
                tracker: nil
            )
        case .whileApp(let query):
            let resolved = try resolveApp(query: query, listing: apps)
            return BuiltMode(
                mode: .whileApp(bundleId: resolved.bundleId, appName: resolved.appName, running: true),
                requestedEnd: nil,
                rolledToNextDay: false,
                filePhase: nil,
                tracker: nil
            )
        case .whileFile(let path, let settle):
            let settle = try validateSettle(settle)
            let resolved = try resolveWatchPath(path)
            let phase: FilePhase = resolved.exists ? .watching : .waiting
            var tracker = SettleTracker()
            _ = tracker.step(probe: files.probe(path: resolved.path), now: now.wall, settleSeconds: settle)
            let mode = HoldMode.whileFile(
                path: resolved.path,
                settleSeconds: settle,
                phase: tracker.phase,
                lastChangeAt: tracker.lastChangeAt
            )
            return BuiltMode(mode: mode, requestedEnd: nil, rolledToNextDay: false, filePhase: phase, tracker: tracker)
        }
    }

    private func finalizeMode(_ mode: HoldMode, clamp: ClampResult) throws -> HoldMode {
        guard let applied = clamp.hardExpiresAt, let seconds = clamp.appliedSeconds else {
            return mode
        }
        switch mode {
        case .duration:
            return .duration(seconds: seconds, until: applied)
        case .until(_, let rolled):
            return .until(until: applied, rolledToNextDay: rolled)
        default:
            return mode
        }
    }

    private func makeLease(seconds: Int?, hardExpiresAt: Date?, now: Date) throws -> Lease {
        guard let seconds else { return .none }
        if seconds <= 0 {
            throw AwakeFailure.policy("lease must be greater than 0")
        }
        var expires = now.addingTimeInterval(TimeInterval(seconds))
        if let hardExpiresAt, expires > hardExpiresAt {
            expires = hardExpiresAt
        }
        return Lease(required: true, seconds: seconds, expiresAt: expires)
    }

    private func restore(now: AwakeTime) {
        var kept: [Hold] = []
        for var hold in holds {
            let fact: FileRestartFact?
            if case .whileFile(let path, _, _, _) = hold.mode {
                let probe = files.probe(path: path)
                fact = FileRestartFact(
                    missing: probe.readable && !probe.exists && !probe.partialExists,
                    quietForFullWindow: fileQuietForFullWindow(hold: hold, now: now.wall, probe: probe),
                    unreadable: !probe.readable
                )
            } else {
                fact = nil
            }
            let appRunning: Bool
            if case .whileApp(let bundle, let name, _) = hold.mode {
                appRunning = appStillRunning(bundleId: bundle, name: name)
            } else {
                appRunning = true
            }
            let decision = restartDecision(
                hold: hold,
                now: now.wall,
                processAlive: { pidStillMatches($0, snapshot: processes.process(pid: $0.pid)) },
                appRunning: appRunning,
                file: fact
            )
            switch decision {
            case .drop:
                continue
            case .degraded:
                hold.state = .degraded
            case .waiting:
                hold.state = .waiting
                if case .whileFile(let path, let settle, _, let last) = hold.mode {
                    hold.mode = .whileFile(path: path, settleSeconds: settle, phase: .waiting, lastChangeAt: last)
                }
            case .keep:
                if hold.state == .waiting, case .whileFile(let path, _, _, _) = hold.mode, files.probe(path: path).exists {
                    hold.state = .active
                }
            }
            if let hard = hold.hardExpiresAt {
                let remaining = max(0, hard.timeIntervalSince(now.wall))
                monotonicDeadline[hold.id] = now.monotonic + remaining
            }
            kept.append(hold)
        }
        holds = kept
    }

    private func syncAssertions(now: Date) throws {
        let desired = mergeAssertions(holds: holds)
        try syncState.apply(desired: desired, now: now)
        if desired.display == nil, userActivityHeld {
            try backend.endUserActivity()
            userActivityHeld = false
        }
    }

    private func persist(_ now: AwakeTime) throws {
        try store?.save(holds, timeZone: now.timeZone)
    }

    private func statusLocked(now: AwakeTime) -> StatusDocument {
        let keeping = holds.filter(\.keepsAssertion)
        let systemHeld = syncState.isHeld(.preventUserIdleSystemSleep)
        let displayHeld = syncState.isHeld(.preventUserIdleDisplaySleep)
        return StatusDocument(
            ok: true,
            version: Policy.version,
            daemon: identity,
            assertions: AssertionReport(
                preventUserIdleSystemSleep: AssertionFace(active: systemHeld, id: systemHeld ? syncState.live.system?.id : nil),
                preventUserIdleDisplaySleep: AssertionFace(active: displayHeld, id: displayHeld ? syncState.live.display?.id : nil)
            ),
            effective: EffectiveStatus(
                keepingSystemAwake: systemHeld && !keeping.isEmpty,
                keepingDisplayAwake: displayHeld,
                holdCount: holds.count,
                earliestHardExpiry: keeping.compactMap(\.hardExpiresAt).min()
            ),
            holds: holds
        )
    }
}
