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
