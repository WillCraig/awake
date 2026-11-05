import AwakeCore
import AwakeDaemon
import Foundation

@main
struct AwakeDaemonMain {
    static func main() {
        do {
            let locations = resolveLocations(socketFlag: nil, environment: ProcessInfo.processInfo.environment)
            let server = try AwakeServer(locations: locations, launchAgent: makeLaunchAgentController())
            FileHandle.standardError.write(Data("awake-daemon listening on \(locations.socketPath)\n".utf8))
            try server.run()
        } catch let failure as AwakeFailure {
            FileHandle.standardError.write(Data("awake-daemon: \(failure.message)\n".utf8))
            exit(failure.exitCode)
        } catch {
            FileHandle.standardError.write(Data("awake-daemon: \(error)\n".utf8))
            exit(1)
        }
    }
}
