import Foundation

public struct FileProbe: Equatable, Sendable {
    public var readable: Bool
    public var exists: Bool
    public var isDirectory: Bool
    public var size: Int64
    public var mtime: TimeInterval
    public var partialExists: Bool
    public var partialSize: Int64
    public var partialMtime: TimeInterval
    public var eventTick: UInt64

    public init(
        readable: Bool,
        exists: Bool,
        isDirectory: Bool = false,
        size: Int64 = 0,
        mtime: TimeInterval = 0,
        partialExists: Bool = false,
        partialSize: Int64 = 0,
        partialMtime: TimeInterval = 0,
        eventTick: UInt64 = 0
    ) {
        self.readable = readable
        self.exists = exists
        self.isDirectory = isDirectory
        self.size = size
        self.mtime = mtime
        self.partialExists = partialExists
        self.partialSize = partialSize
        self.partialMtime = partialMtime
        self.eventTick = eventTick
    }

    public static let missing = FileProbe(readable: true, exists: false)
}

public protocol FileProber: Sendable {
    func probe(path: String) -> FileProbe
}

public enum SettleStep: Equatable, Sendable {
    case keep
    case settled
    case disappeared
    case unreadable
}

public struct SettleTracker: Equatable, Sendable {
    public var phase: FilePhase
    public var quietSince: Date?
    public var missingSince: Date?
    public var lastChangeAt: Date?
    public var initialized: Bool
    public var lastExists: Bool
    public var lastSize: Int64
    public var lastMtime: TimeInterval
    public var lastPartial: Bool
    public var lastPartialSize: Int64
    public var lastPartialMtime: TimeInterval
    public var lastEventTick: UInt64

    public init() {
        phase = .waiting
        quietSince = nil
        missingSince = nil
        lastChangeAt = nil
        initialized = false
        lastExists = false
        lastSize = 0
        lastMtime = 0
        lastPartial = false
        lastPartialSize = 0
        lastPartialMtime = 0
        lastEventTick = 0
    }

    public mutating func step(probe: FileProbe, now: Date, settleSeconds: Int) -> SettleStep {
        if !probe.readable {
            phase = .watching
            return .unreadable
        }

        if !initialized {
            remember(probe)
            initialized = true
            if !probe.exists && !probe.partialExists {
                phase = .waiting
                missingSince = now
                return .keep
            }
            quietSince = now
            phase = .settling
            return .keep
        }

        if !probe.exists && !probe.partialExists {
            phase = .waiting
            quietSince = nil
            if missingSince == nil {
                missingSince = now
            }
            remember(probe)
            if let missingSince, now.timeIntervalSince(missingSince) >= TimeInterval(Policy.disappearGraceSeconds) {
                return .disappeared
            }
            return .keep
        }

        missingSince = nil
        let partialCleared = lastPartial && !probe.partialExists && probe.exists
            && probe.size == lastSize && probe.mtime == lastMtime
        if changed(probe) {
            let quietFor = quietSince.map { now.timeIntervalSince($0) } ?? 0
            remember(probe)
            if partialCleared && quietFor >= TimeInterval(settleSeconds) {
                phase = .settling
                return .settled
            }
            lastChangeAt = now
            quietSince = now
            phase = .watching
            return .keep
        }

        if quietSince == nil {
            quietSince = now
        }
        phase = .settling
        if let quietSince, now.timeIntervalSince(quietSince) >= TimeInterval(settleSeconds), probe.exists, !probe.partialExists {
            return .settled
        }
        return .keep
    }

    private mutating func remember(_ probe: FileProbe) {
        lastExists = probe.exists
        lastSize = probe.size
        lastMtime = probe.mtime
        lastPartial = probe.partialExists
        lastPartialSize = probe.partialSize
        lastPartialMtime = probe.partialMtime
        lastEventTick = probe.eventTick
    }

    private func changed(_ probe: FileProbe) -> Bool {
        if probe.eventTick != lastEventTick { return true }
        if probe.exists != lastExists { return true }
        if probe.partialExists != lastPartial { return true }
        if probe.exists && (probe.size != lastSize || probe.mtime != lastMtime) { return true }
        if probe.partialExists && (probe.partialSize != lastPartialSize || probe.partialMtime != lastPartialMtime) { return true }
        return false
    }
}

public func downloadCompanions(for path: String) -> (finalPath: String, partialPaths: [String]) {
    for suffix in Policy.partialSuffixes where path.hasSuffix(suffix) {
        return (String(path.dropLast(suffix.count)), [path])
    }
    return (path, Policy.partialSuffixes.map { path + $0 })
}
