import AwakeCore
import AwakeDaemon
import Foundation

/// A private socket and state directory for one test. Paths are passed into
/// the server and any child process. Nothing here calls `setenv`.
public func makeIsolatedLocations() -> AwakeLocations {
    // `/tmp` keeps the socket under the 104-byte `sun_path` limit. A user
    // temporary directory on macOS is often longer than that.
    let directory = "/tmp/awake-\(UUID().uuidString)"
    return AwakeLocations(
        directory: URL(fileURLWithPath: directory, isDirectory: true),
        socketPath: directory + "/awake.sock"
    )
}

public func childEnvironment(
    locations: AwakeLocations,
    base: [String: String] = ProcessInfo.processInfo.environment
) -> [String: String] {
    var environment = base
    environment.removeValue(forKey: "AWAKE_STATE_DIR")
    environment.removeValue(forKey: "AWAKE_SOCKET")
    environment.removeValue(forKey: "AWAKE_OWNER")
    environment["AWAKE_STATE_DIR"] = locations.directory.path
    environment["AWAKE_SOCKET"] = locations.socketPath
    environment["AWAKE_NO_KICKSTART"] = "1"
    return environment
}

public final class IsolatedDaemon {
    public let locations: AwakeLocations
    public let server: AwakeServer
    private var stopped = false

    public init(peers: (any PeerAuthenticating)? = nil) throws {
        let locations = makeIsolatedLocations()
        self.locations = locations
        do {
            let server = try AwakeServer(
                locations: locations,
                backend: InMemoryPowerAssertionBackend(),
                peers: peers
            )
            try server.startForTests()
            self.server = server
        } catch {
            try? FileManager.default.removeItem(at: locations.directory)
            throw error
        }
    }

    public func stop() {
        if stopped { return }
        stopped = true
        server.stopForTests()
    }

    public func cleanup() {
        stop()
        try? FileManager.default.removeItem(at: locations.directory)
    }
}

@discardableResult
public func waitUntil(
    timeout: TimeInterval,
    interval: TimeInterval = 0.05,
    _ body: () throws -> Bool
) rethrows -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if try body() { return true }
        if Date() >= deadline { return false }
        let pause = min(interval, max(0, deadline.timeIntervalSinceNow))
        if pause > 0 {
            Thread.sleep(forTimeInterval: pause)
        }
    }
}

public func retrying<T>(
    attempts: Int = 50,
    interval: TimeInterval = 0.02,
    _ body: () throws -> T
) throws -> T {
    var last: Error?
    for _ in 0..<attempts {
        do { return try body() } catch {
            last = error
            Thread.sleep(forTimeInterval: interval)
        }
    }
    throw last ?? AwakeFailure.daemonUnavailable("timed out waiting for awake serve")
}

public func productDirectory(fromBundlePath path: String) -> String? {
    var current = URL(fileURLWithPath: path)
    while current.path != "/" {
        if current.lastPathComponent.hasSuffix(".xctest") {
            return current.deletingLastPathComponent().path
        }
        let parent = current.deletingLastPathComponent()
        if parent.path == current.path { return nil }
        current = parent
    }
    return nil
}

public func buildProductFallbacks(name: String, start: URL) -> [String] {
    var paths: [String] = []
    var current = start.deletingLastPathComponent()
    while current.path != "/" {
        paths.append(current.appendingPathComponent(".build/debug/\(name)").path)
        paths.append(current.appendingPathComponent(".build/out/Products/Debug/\(name)").path)
        // Local builds use --scratch-path build/swiftpm (Apple job lock
        // rule); CI uses the default .build. Search both layouts.
        paths.append(current.appendingPathComponent("build/swiftpm/debug/\(name)").path)
        paths.append(current.appendingPathComponent("build/swiftpm/out/Products/Debug/\(name)").path)
        let build = current.appendingPathComponent(".build")
        if let children = try? FileManager.default.contentsOfDirectory(at: build, includingPropertiesForKeys: nil) {
            for child in children {
                paths.append(child.appendingPathComponent("debug/\(name)").path)
            }
        }
        let parent = current.deletingLastPathComponent()
        if parent.path == current.path { break }
        current = parent
    }
    return paths
}

public func builtProduct(named name: String, sourceFile: String = #filePath) throws -> URL {
    var checked: [String] = []
    func consider(_ path: String) -> URL? {
        checked.append(path)
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    if name == "awake-mcp", let override = ProcessInfo.processInfo.environment["AWAKE_MCP_BIN"], !override.isEmpty {
        if let found = consider(override) { return found }
    }
    let runner = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    if let found = consider(runner.appendingPathComponent(name).path) { return found }
    for bundle in Bundle.allBundles {
        guard let directory = productDirectory(fromBundlePath: bundle.bundlePath) else { continue }
        if let found = consider(URL(fileURLWithPath: directory).appendingPathComponent(name).path) {
            return found
        }
    }
    for path in buildProductFallbacks(name: name, start: URL(fileURLWithPath: sourceFile)) {
        if let found = consider(path) { return found }
    }
    let looked = checked.isEmpty ? "(no candidates)" : checked.joined(separator: "\n")
    throw AwakeFailure.usage("could not find \(name). Checked:\n\(looked)")
}
