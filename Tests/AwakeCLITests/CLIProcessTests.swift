import AwakeTestSupport
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Test func awakeMCPAnswersInitializeAndListsTools() throws {
    let binary = try builtProduct(named: "awake", sourceFile: #filePath)
    let session = try CLIChild(binary: binary, arguments: ["mcp"], environment: ProcessInfo.processInfo.environment)
    defer { session.close() }
    let initialized = try session.request(id: 1, method: "initialize", params: [
        "protocolVersion": "2025-11-25",
        "capabilities": [String: Any](),
        "clientInfo": ["name": "awake-cli", "version": "0.0.0"],
    ])
    #expect(initialized["result"] != nil)
    try session.notify(method: "notifications/initialized")
    let listed = try session.request(id: 2, method: "tools/list", params: nil)
    let tools = ((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
    let names = tools.compactMap { $0["name"] as? String }
    #expect(names.sorted() == ["create_hold", "get_status", "release_hold", "renew_hold"])
    session.close()
    #expect(session.process.terminationStatus == 0)
}

@Test func awakeMCPAnswersAClosedPipe() throws {
    let initLine = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"pipe","version":"0.0.0"}}}"#
    let listLine = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
    for name in ["awake", "awake-mcp"] {
        let binary = try builtProduct(named: name, sourceFile: #filePath)
        let arguments = name == "awake" ? ["mcp"] : []
        let session = try CLIChild(binary: binary, arguments: arguments, environment: ProcessInfo.processInfo.environment)
        let output = try session.sendAndClose(lines: [initLine, listLine])
        let responses = output.split(separator: "\n").compactMap { line -> [String: Any]? in
            guard let data = line.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        let initialize = responses.first { ($0["id"] as? Int) == 1 || ($0["id"] as? NSNumber)?.intValue == 1 }
        let listed = responses.first { ($0["id"] as? Int) == 2 || ($0["id"] as? NSNumber)?.intValue == 2 }
        let tools = ((listed?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        let names = tools.compactMap { $0["name"] as? String }
        #expect(initialize?["result"] != nil)
        #expect(names.sorted() == ["create_hold", "get_status", "release_hold", "renew_hold"])
        #expect(session.process.terminationStatus == 0)
    }
}

@Test func setupCLIUsesHomeAndLeavesOtherDirectoriesAlone() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("awake-cli-home-\(UUID().uuidString)", isDirectory: true)
    let other = FileManager.default.temporaryDirectory.appendingPathComponent("awake-cli-other-\(UUID().uuidString)", isDirectory: true)
    let canary = FileManager.default.temporaryDirectory.appendingPathComponent("awake-cli-canary-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try Data("keep\n".utf8).write(to: canary)
    defer {
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.removeItem(at: other)
        try? FileManager.default.removeItem(at: canary)
    }
    let realHome = FileManager.default.homeDirectoryForCurrentUser
    let realCursor = realHome.appendingPathComponent(".cursor/mcp.json")
    let realSkill = realHome.appendingPathComponent(".cursor/skills/awake/SKILL.md")
    let realExisted = FileManager.default.fileExists(atPath: realCursor.path)
    let realBefore = realExisted ? try Data(contentsOf: realCursor) : nil
    let skillExisted = FileManager.default.fileExists(atPath: realSkill.path)
    let skillBefore = skillExisted ? try Data(contentsOf: realSkill) : nil

    let binary = try builtProduct(named: "awake", sourceFile: #filePath)
    var environment = ProcessInfo.processInfo.environment
    environment["HOME"] = home.path
    let dryRun = try CLIChild(
        binary: binary,
        arguments: ["setup", "--dry-run", "--client", "cursor"],
        environment: environment
    )
    let dryOutput = try dryRun.readToEnd()
    #expect(dryOutput.contains(home.path + "/.cursor/mcp.json"))
    #expect(dryOutput.contains(home.path + "/.cursor/skills/awake/SKILL.md"))
    #expect(!dryOutput.contains(realHome.path + "/.cursor"))
    #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor/mcp.json").path))
    #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor/skills/awake/SKILL.md").path))
    #expect(dryRun.process.terminationStatus == 0)

    environment["HOME"] = other.path
    let explicit = try CLIChild(
        binary: binary,
        arguments: ["setup", "--dry-run", "--home", home.path, "--client", "codex"],
        environment: environment
    )
    let explicitOutput = try explicit.readToEnd()
    #expect(explicitOutput.contains(home.path + "/.codex/config.toml"))
    #expect(!explicitOutput.contains(other.path))
    #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/config.toml").path))
    #expect(!FileManager.default.fileExists(atPath: other.appendingPathComponent(".codex").path))
    #expect(try Data(contentsOf: canary) == Data("keep\n".utf8))
    #expect(FileManager.default.fileExists(atPath: realCursor.path) == realExisted)
    if let realBefore {
        #expect(try Data(contentsOf: realCursor) == realBefore)
    }
    #expect(FileManager.default.fileExists(atPath: realSkill.path) == skillExisted)
    if let skillBefore {
        #expect(try Data(contentsOf: realSkill) == skillBefore)
    }
}

// Issue #22: `awake serve` (and `awake-daemon`) exited with status 0 within
// a second of binding the socket when launched with no terminal. Spawning via
// Process with stdin at /dev/null is the same non-interactive shape as
// `nohup awake serve &` or a LaunchAgent: there is no TTY and nobody holds a
// pipe open. The daemon must still be serving a second later, must take and
// report a hold, and must leave no stale socket behind on SIGTERM.
@Test func detachedServeStaysRunningAndStopsCleanly() throws {
    let client = try builtProduct(named: "awake", sourceFile: #filePath)
    for (name, arguments) in [("awake", ["serve"]), ("awake-daemon", [String]())] {
        let binary = try builtProduct(named: name, sourceFile: #filePath)
        let locations = makeIsolatedLocations()
        let environment = childEnvironment(locations: locations)

        let server = Process()
        server.executableURL = binary
        server.arguments = arguments
        server.environment = environment
        server.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        let serverError = Pipe()
        server.standardOutput = Pipe()
        server.standardError = serverError
        Thread.detachNewThread {
            _ = serverError.fileHandleForReading.readDataToEndOfFile()
        }
        try server.run()
        do {
            #expect(waitUntil(timeout: 5) {
                FileManager.default.fileExists(atPath: locations.socketPath)
            }, "\(name) never bound its socket")
            // Past the old instant-exit window.
            Thread.sleep(forTimeInterval: 1.2)
            #expect(server.isRunning, "\(name) exited right after binding its socket")

            let on = try runOnce(client, ["on", "--reason", "detached-serve-test", "--for", "10m"], environment: environment)
            #expect(on.status == 0, "\(name): awake on failed: \(on.output)")
            #expect(on.output.contains("id "), "\(name): unexpected awake on output: \(on.output)")

            let status = try runOnce(client, ["status"], environment: environment)
            #expect(status.status == 0, "\(name): awake status failed: \(status.output)")
            #expect(status.output.contains("detached-serve-test"), "\(name): hold missing from status: \(status.output)")

            _ = try runOnce(client, ["off", "--all"], environment: environment)

            kill(server.processIdentifier, SIGTERM)
            #expect(waitUntil(timeout: 5) { !server.isRunning }, "\(name) ignored SIGTERM")
            if !server.isRunning {
                server.waitUntilExit()
                #expect(server.terminationStatus == 0, "\(name) did not exit cleanly on SIGTERM")
            }
            #expect(!FileManager.default.fileExists(atPath: locations.socketPath), "\(name) left a stale socket behind")
        }
        if server.isRunning {
            kill(server.processIdentifier, SIGKILL)
            server.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: locations.directory)
    }
}

/// Issue #26: powerd releases a timed assertion itself at its timeout, and the
/// daemon then kept the dead ID and failed every later `awake on`.
@Test func daemonTakesANewHoldAfterPowerdTimesOutTheLastOne() throws {
    let client = try builtProduct(named: "awake", sourceFile: #filePath)
    let binary = try builtProduct(named: "awake-daemon", sourceFile: #filePath)
    let locations = makeIsolatedLocations()
    let environment = childEnvironment(locations: locations)
    defer { try? FileManager.default.removeItem(at: locations.directory) }

    let server = Process()
    server.executableURL = binary
    server.environment = environment
    server.standardInput = FileHandle(forReadingAtPath: "/dev/null")
    let serverError = Pipe()
    server.standardOutput = Pipe()
    server.standardError = serverError
    Thread.detachNewThread {
        _ = serverError.fileHandleForReading.readDataToEndOfFile()
    }
    try server.run()
    defer {
        if server.isRunning {
            kill(server.processIdentifier, SIGTERM)
            if !waitUntil(timeout: 5, { !server.isRunning }) {
                kill(server.processIdentifier, SIGKILL)
            }
            server.waitUntilExit()
        }
    }
    #expect(waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: locations.socketPath) })

    let short = try runOnce(client, ["on", "--reason", "times-out", "--for", "2s"], environment: environment)
    #expect(short.status == 0, "first awake on failed: \(short.output)")
    #expect(waitUntil(timeout: 10, interval: 0.5) {
        guard let status = try? runOnce(client, ["status", "--json"], environment: environment) else { return false }
        return !status.output.contains("times-out")
    }, "the 2s hold never expired")

    let next = try runOnce(client, ["on", "--reason", "after-timeout", "--for", "1m", "--json"], environment: environment)
    #expect(next.status == 0, "awake on after a timed-out hold failed: \(next.output)")

    let status = try runOnce(client, ["status", "--json"], environment: environment)
    let object = try #require(JSONSerialization.jsonObject(with: Data(status.output.utf8)) as? [String: Any])
    let effective = try #require(object["effective"] as? [String: Any])
    #expect(effective["keepingSystemAwake"] as? Bool == true, "status: \(status.output)")
    let holds = try #require(object["holds"] as? [[String: Any]])
    #expect(holds.map { $0["state"] as? String } == ["active"], "status: \(status.output)")

    _ = try runOnce(client, ["off", "--all"], environment: environment)
}

@Test func cliExitCodesWhenDaemonIsDown() throws {
    let client = try builtProduct(named: "awake", sourceFile: #filePath)
    let locations = makeIsolatedLocations()
    let environment = childEnvironment(locations: locations)
    let someID = UUID().uuidString

    for args in [
        ["status"],
        ["on", "--for", "1m", "--reason", "daemon-down"],
        ["off", "--all"],
        ["heartbeat", "--id", someID],
    ] {
        let result = try runSplit(client, args, environment: environment)
        #expect(result.status == 2, "args \(args) exited \(result.status): \(result.stderr)")
    }

    let jsonResult = try runSplit(client, ["status", "--json"], environment: environment)
    #expect(jsonResult.status == 2)
    let doc = try #require(try JSONSerialization.jsonObject(with: Data(jsonResult.stdout.utf8)) as? [String: Any])
    #expect(doc["ok"] as? Bool == false)
    let error = try #require(doc["error"] as? [String: Any])
    #expect(error["code"] as? String == "daemon_unavailable")
    #expect(jsonResult.stderr.contains("awake:"))
}

@Test func cliExitCodeOneForUsageErrors() throws {
    let client = try builtProduct(named: "awake", sourceFile: #filePath)
    let locations = makeIsolatedLocations()
    let environment = childEnvironment(locations: locations)

    let cases: [[String]] = [
        ["on", "--reason", "missing-mode"],
        ["on", "--indefinite", "--for", "1m", "--reason", "two-modes"],
        ["on", "--for", "10", "--reason", "bare-number"],
        ["on", "--until", "2020-01-01T00:00:00Z", "--reason", "past-iso"],
        ["on", "--while-pid", "1", "--reason", "init-pid"],
        ["off", "--id", "not-a-uuid"],
        ["off", "--all", "--owner", "cli"],
        ["heartbeat", "--id", "not-a-uuid"],
        ["setup", "--dry-run", "--client", "not-a-real-client"],
    ]
    for args in cases {
        let result = try runSplit(client, args, environment: environment)
        #expect(result.status == 1, "args \(args) exited \(result.status), want 1; stderr: \(result.stderr)")
    }
}

@Test func cliExitCodeThreeForMissingHold() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let client = try builtProduct(named: "awake", sourceFile: #filePath)
    let environment = childEnvironment(locations: daemon.locations)
    let missing = UUID().uuidString

    let offMissing = try runSplit(client, ["off", "--id", missing], environment: environment)
    #expect(offMissing.status == 3, "stderr: \(offMissing.stderr)")

    let heartbeatMissing = try runSplit(client, ["heartbeat", "--id", missing, "--json"], environment: environment)
    #expect(heartbeatMissing.status == 3, "stderr: \(heartbeatMissing.stderr)")
    let doc = try #require(try JSONSerialization.jsonObject(with: Data(heartbeatMissing.stdout.utf8)) as? [String: Any])
    #expect(doc["ok"] as? Bool == false)
    let error = try #require(doc["error"] as? [String: Any])
    #expect(error["code"] as? String == "hold_not_found")
}

@Test func cliExitCodeFourForPolicyRefusal() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let client = try builtProduct(named: "awake", sourceFile: #filePath)
    let environment = childEnvironment(locations: daemon.locations)
    let homePath = FileManager.default.homeDirectoryForCurrentUser.path

    let cases: [[String]] = [
        ["on", "--while-file", "/", "--reason", "root-dir"],
        ["on", "--while-file", homePath, "--reason", "home-dir"],
        ["on", "--while-pid", "99999999", "--reason", "dead-pid"],
        ["on", "--for", "1m", "--owner", "has space", "--reason", "bad-owner"],
        ["on", "--for", "1m", "--reason", "   "],
        ["on", "--while-file", "/tmp/awake-nonexistent-\(UUID().uuidString)", "--settle", "1s", "--reason", "short-settle"],
    ]
    for args in cases {
        let result = try runSplit(client, args + ["--json"], environment: environment)
        #expect(result.status == 4, "args \(args) exited \(result.status), want 4; stderr: \(result.stderr)")
        let doc = try #require(try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        #expect(doc["ok"] as? Bool == false)
    }
}

@Test func cliEndToEndCommandsAndOwners() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let client = try builtProduct(named: "awake", sourceFile: #filePath)
    let baseEnv = childEnvironment(locations: daemon.locations)

    let version = try runSplit(client, ["--version"], environment: baseEnv)
    #expect(version.status == 0)
    // The binary reports the git-derived stamp (scripts/version.ts) or
    // the clearly marked placeholder on an unstamped clean checkout.
    let versionToken = version.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").last.map(String.init) ?? ""
    let parts = versionToken.split(separator: ".", omittingEmptySubsequences: false)
    let isThreePart = parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    #expect(versionToken == "0.0.0-unstamped" || isThreePart, "--version reported \(version.stdout)")

    let emptyStatus = try runSplit(client, ["status"], environment: baseEnv)
    #expect(emptyStatus.status == 0)
    #expect(emptyStatus.stdout.contains("holding this Mac awake"))

    // Create a leased display hold under owner alpha.
    let alpha = try runSplit(
        client,
        ["on", "--for", "1h", "--display", "--owner", "alpha", "--lease", "--reason", "render-alpha", "--json"],
        environment: baseEnv
    )
    #expect(alpha.status == 0, "stderr: \(alpha.stderr)")
    let alphaDoc = try #require(try JSONSerialization.jsonObject(with: Data(alpha.stdout.utf8)) as? [String: Any])
    let alphaHold = try #require(alphaDoc["hold"] as? [String: Any])
    let alphaID = try #require(alphaHold["id"] as? String)
    let alphaLease = try #require(alphaHold["lease"] as? [String: Any])
    #expect(alphaLease["required"] as? Bool == true)
    #expect(alphaLease["seconds"] as? Int == 60)

    // Renew lease via heartbeat.
    let renewed = try runSplit(client, ["heartbeat", "--id", alphaID], environment: baseEnv)
    #expect(renewed.status == 0, "stderr: \(renewed.stderr)")
    #expect(renewed.stdout.contains("renewed \(alphaID)"))

    // Create an indefinite hold under AWAKE_OWNER=beta (defaults to 2h hard max).
    var betaEnv = baseEnv
    betaEnv["AWAKE_OWNER"] = "beta"
    let beta = try runSplit(client, ["on", "--indefinite", "--reason", "job-beta", "--json"], environment: betaEnv)
    #expect(beta.status == 0, "stderr: \(beta.stderr)")

    // Create a while-file hold under owner gamma.
    let watchedFile = daemon.locations.directory.appendingPathComponent("download.bin")
    try Data("partial".utf8).write(to: watchedFile)
    let gamma = try runSplit(
        client,
        ["on", "--while-file", watchedFile.path, "--settle", "5s", "--owner", "gamma", "--reason", "watch-gamma", "--json"],
        environment: baseEnv
    )
    #expect(gamma.status == 0, "stderr: \(gamma.stderr)")
    let gammaDoc = try #require(try JSONSerialization.jsonObject(with: Data(gamma.stdout.utf8)) as? [String: Any])
    let gammaID = try #require((gammaDoc["hold"] as? [String: Any])?["id"] as? String)

    // Verify status --json shows all three holds and display staying on.
    let statusJSON = try runSplit(client, ["status", "--json"], environment: baseEnv)
    #expect(statusJSON.status == 0)
    let statusDoc = try #require(try JSONSerialization.jsonObject(with: Data(statusJSON.stdout.utf8)) as? [String: Any])
    let effective = try #require(statusDoc["effective"] as? [String: Any])
    #expect(effective["keepingSystemAwake"] as? Bool == true)
    #expect(effective["keepingDisplayAwake"] as? Bool == true)
    #expect(effective["holdCount"] as? Int == 3)

    // Release gamma by --id.
    let offGamma = try runSplit(client, ["off", "--id", gammaID], environment: baseEnv)
    #expect(offGamma.status == 0)
    #expect(offGamma.stdout.contains("released \(gammaID)"))

    // Release beta using default owner from AWAKE_OWNER=beta.
    let offBeta = try runSplit(client, ["off"], environment: betaEnv)
    #expect(offBeta.status == 0)

    // Alpha remains; release all clears it.
    let midStatus = try runSplit(client, ["status", "--json"], environment: baseEnv)
    let midDoc = try #require(try JSONSerialization.jsonObject(with: Data(midStatus.stdout.utf8)) as? [String: Any])
    let midHolds = try #require(midDoc["holds"] as? [[String: Any]])
    #expect(midHolds.map { $0["owner"] as? String } == ["alpha"])

    let offAll = try runSplit(client, ["off", "--all"], environment: baseEnv)
    #expect(offAll.status == 0)

    let finalStatus = try runSplit(client, ["status", "--json"], environment: baseEnv)
    let finalDoc = try #require(try JSONSerialization.jsonObject(with: Data(finalStatus.stdout.utf8)) as? [String: Any])
    let finalEffective = try #require(finalDoc["effective"] as? [String: Any])
    #expect(finalEffective["holdCount"] as? Int == 0)
    #expect(finalEffective["keepingSystemAwake"] as? Bool == false)
    #expect(finalEffective["keepingDisplayAwake"] as? Bool == false)
}

private func runSplit(
    _ binary: URL,
    _ arguments: [String],
    environment: [String: String]
) throws -> (status: Int32, stdout: String, stderr: String) {
    let process = Process()
    process.executableURL = binary
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    try process.run()
    let errBox = DataBox()
    let group = DispatchGroup()
    group.enter()
    Thread.detachNewThread {
        errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    group.wait()
    process.waitUntilExit()
    return (
        process.terminationStatus,
        String(data: outData, encoding: .utf8) ?? "",
        String(data: errBox.data, encoding: .utf8) ?? ""
    )
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}

private func runOnce(
    _ binary: URL,
    _ arguments: [String],
    environment: [String: String]
) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = binary
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
    let combined = Pipe()
    process.standardOutput = combined
    process.standardError = combined
    try process.run()
    process.waitUntilExit()
    let data = combined.fileHandleForReading.readDataToEndOfFile()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

private final class CLIChild {
    let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private var buffer = Data()
    private var closed = false

    init(binary: URL, arguments: [String], environment: [String: String]) throws {
        process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = environment
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        input = stdinPipe.fileHandleForWriting
        output = stdoutPipe.fileHandleForReading
        Thread.detachNewThread {
            _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        }
        try process.run()
    }

    func request(id: Int, method: String, params: Any?) throws -> [String: Any] {
        var body: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { body["params"] = params }
        try send(body)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let line = try readLine(timeout: 5)
            let object = try JSONSerialization.jsonObject(with: line) as? [String: Any]
            if let object, object["id"] as? Int == id || object["id"] as? NSNumber == NSNumber(value: id) {
                return object
            }
        }
        throw CLIFailure("no response for id \(id)")
    }

    func notify(method: String) throws {
        try send(["jsonrpc": "2.0", "method": method])
    }

    func sendAndClose(lines: [String]) throws -> String {
        var data = Data()
        for line in lines {
            data.append(Data(line.utf8))
            data.append(10)
        }
        try input.write(contentsOf: data)
        return try readToEnd()
    }

    func readToEnd() throws -> String {
        close()
        let data = output.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    func close() {
        if closed { return }
        closed = true
        try? input.close()
        if process.isRunning {
            process.waitUntilExit()
        }
    }

    private func send(_ object: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(10)
        try input.write(contentsOf: data)
    }

    private func readLine(timeout: TimeInterval) throws -> Data {
        let deadline = Date().addingTimeInterval(timeout)
        let fd = output.fileDescriptor
        var scratch = [UInt8](repeating: 0, count: 4096)
        while !buffer.contains(10) {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { throw CLIFailure("timed out waiting for awake mcp") }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let millis = max(1, Int32(min(remaining * 1000, 60_000)))
            let ready = poll(&pfd, 1, millis)
            if ready == 0 {
                throw CLIFailure("timed out waiting for awake mcp")
            }
            if ready < 0 {
                if errno == EINTR { continue }
                throw CLIFailure("poll failed on awake mcp stdout")
            }
            let n = scratch.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(fd, base, raw.count)
            }
            if n == 0 { throw CLIFailure("awake mcp closed stdout") }
            if n < 0 {
                if errno == EINTR { continue }
                throw CLIFailure("read failed on awake mcp stdout")
            }
            buffer.append(scratch, count: n)
        }
        guard let newline = buffer.firstIndex(of: 10) else {
            throw CLIFailure("missing newline")
        }
        let line = buffer.prefix(upTo: newline)
        buffer.removeSubrange(...newline)
        return Data(line)
    }
}

private struct CLIFailure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}
