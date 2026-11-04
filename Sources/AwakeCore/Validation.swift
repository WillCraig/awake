import Foundation

public func validateOwner(_ raw: String) throws -> String {
    let owner = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let pattern = #"^[A-Za-z0-9._@:-]{1,64}$"#
    if owner.range(of: pattern, options: .regularExpression) == nil {
        throw AwakeFailure.policy("owner must be 1–64 characters from [A-Za-z0-9._@:-]")
    }
    return owner
}

public func validateReason(_ raw: String) throws -> String {
    let reason = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if reason.isEmpty {
        throw AwakeFailure.policy("reason is empty")
    }
    if reason.count > 200 {
        throw AwakeFailure.policy("reason is longer than 200 characters")
    }
    if reason.unicodeScalars.contains(where: { $0.value < 32 }) {
        throw AwakeFailure.policy("reason must be plain text")
    }
    return reason
}

public func validateSettle(_ seconds: Int) throws -> Int {
    if seconds < Policy.minSettleSeconds || seconds > Policy.maxSettleSeconds {
        throw AwakeFailure.policy("settle must be between \(Policy.minSettleSeconds)s and \(Policy.maxSettleSeconds)s")
    }
    return seconds
}

public func validateWatchPid(_ pid: Int32) throws {
    if pid <= 0 || pid == 1 {
        throw AwakeFailure.usage("refusing to watch pid \(pid)")
    }
}

public struct ResolvedApp: Equatable, Sendable {
    public var bundleId: String?
    public var appName: String

    public init(bundleId: String?, appName: String) {
        self.bundleId = bundleId
        self.appName = appName
    }
}

public struct ListedApp: Equatable, Sendable {
    public var bundleIdentifier: String?
    public var localizedName: String

    public init(bundleIdentifier: String?, localizedName: String) {
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
    }
}

public protocol AppListing: Sendable {
    func runningApplications() -> [ListedApp]
    func systemKnowsBundleIdentifier(_ bundleIdentifier: String) -> Bool
}

public func resolveApp(query: String, listing: any AppListing) throws -> ResolvedApp {
    let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty {
        throw AwakeFailure.policy("app name is empty", code: "app_not_running")
    }
    if name.contains("."), listing.systemKnowsBundleIdentifier(name) {
        let matches = listing.runningApplications().filter { $0.bundleIdentifier == name }
        guard let match = matches.first else {
            throw AwakeFailure.policy("\(name) is not running", code: "app_not_running")
        }
        let label = match.localizedName.isEmpty ? name : match.localizedName
        return ResolvedApp(bundleId: name, appName: label)
    }

    let matches = listing.runningApplications().filter {
        $0.localizedName.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
    if matches.isEmpty {
        throw AwakeFailure.policy("\(name) is not running", code: "app_not_running")
    }
    let identities = Set(matches.map { $0.bundleIdentifier ?? $0.localizedName })
    if identities.count > 1 {
        throw AwakeFailure.policy("\(name) matches more than one running app", code: "app_ambiguous")
    }
    let match = matches[0]
    return ResolvedApp(bundleId: match.bundleIdentifier, appName: match.localizedName)
}

public struct ProcessSnapshot: Equatable, Sendable {
    public var alive: Bool
    public var start: String
    public var path: String

    public init(alive: Bool, start: String, path: String) {
        self.alive = alive
        self.start = start
        self.path = path
    }
}

public protocol ProcessTable: Sendable {
    func process(pid: Int32) -> ProcessSnapshot?
}

public func lookupRequiredPid(_ pid: Int32, table: any ProcessTable) throws -> ProcessSnapshot {
    try validateWatchPid(pid)
    guard let snapshot = table.process(pid: pid), snapshot.alive else {
        throw AwakeFailure.policy("pid \(pid) is not running", code: "pid_not_running")
    }
    return snapshot
}
