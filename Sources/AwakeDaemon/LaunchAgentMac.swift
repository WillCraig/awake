import Foundation

#if os(macOS)
import AwakeCore
import Darwin
import ServiceManagement

public struct ServiceManagementLaunchAgentController: LaunchAgentController {
    public init() {}

    public func currentStatus() -> LaunchAgentState {
        switch SMAppService.agent(plistName: LaunchAgentContract.fileName).status {
        case .notRegistered:
            return .notRegistered
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .notRegistered
        }
    }

    public func register() throws {
        try SMAppService.agent(plistName: LaunchAgentContract.fileName).register()
    }

    public func unregister() throws {
        try SMAppService.agent(plistName: LaunchAgentContract.fileName).unregister()
    }
}

public struct LaunchctlDaemonKickstarter: DaemonKickstarting {
    public init() {}

    public func kickstart() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "gui/\(getuid())/\(LaunchAgentContract.label)"]
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw AwakeFailure.daemonUnavailable("could not start \(LaunchAgentContract.label)")
        }
    }
}

public func makeLaunchAgentController() -> any LaunchAgentController {
    ServiceManagementLaunchAgentController()
}

public func makeDaemonKickstarter() -> any DaemonKickstarting {
    LaunchctlDaemonKickstarter()
}
#else
public func makeLaunchAgentController() -> any LaunchAgentController {
    UnavailableLaunchAgentController()
}

public func makeDaemonKickstarter() -> any DaemonKickstarting {
    NoopDaemonKickstarter()
}
#endif
