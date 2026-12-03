import AwakeCore
import Foundation

public enum LaunchAgentState: String, Sendable, Equatable {
    case notRegistered = "not_registered"
    case requiresApproval = "requires_approval"
    case enabled = "enabled"
    case notFound = "not_found"
}

public protocol LaunchAgentController: Sendable {
    func currentStatus() -> LaunchAgentState
    func register() throws
    func unregister() throws
}

/// Used by tests and by `awake serve` when no controller is injected.
/// `register()` here does not talk to launchd or SMAppService.
public struct UnavailableLaunchAgentController: LaunchAgentController {
    public init() {}

    public func currentStatus() -> LaunchAgentState { .notRegistered }

    public func register() throws {
        throw AwakeFailure.usage("awake install registers a LaunchAgent on macOS only")
    }

    public func unregister() throws {
        throw AwakeFailure.usage("awake uninstall removes a LaunchAgent on macOS only")
    }
}

public enum LaunchAgentContract {
    public static let fileName = "com.willcraig.awake.daemon.plist"
    public static let label = "com.willcraig.awake.daemon"
    /// Path passed as `BundleProgram`, relative to the `.app` bundle.
    /// `SMAppService` resolves it. A relative `ProgramArguments` path makes
    /// launchd fail with `EX_CONFIG` (78) and the daemon never starts.
    public static let program = "Contents/MacOS/awake-daemon"
}

/// Kickstart only after the user has approved the agent. `requires_approval` is not a reason to start it.
public func shouldKickstartDaemon(_ status: LaunchAgentState) -> Bool {
    status == .enabled
}

/// Only kickstart the LaunchAgent when the caller is targeting the default
/// LaunchAgent socket and has not disabled kickstart via `AWAKE_NO_KICKSTART=1`.
/// Isolated test or smoke sockets cannot be brought up by the installed agent.
public func shouldKickstartSocket(
    _ socketPath: String,
    defaultSocketPath: String = defaultSupportDirectory().appendingPathComponent("awake.sock").path,
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> Bool {
    if environment["AWAKE_NO_KICKSTART"] == "1" {
        return false
    }
    let target = realpathWatchPath(socketPath)
    let standard = realpathWatchPath(defaultSocketPath)
    return target == standard
}

public protocol DaemonKickstarting: Sendable {
    func kickstart() throws
}

public struct NoopDaemonKickstarter: DaemonKickstarting {
    public init() {}
    public func kickstart() throws {}
}

public func peerIsAllowed(peerUID: UInt32, daemonUID: UInt32) -> Bool {
    peerUID == daemonUID
}
