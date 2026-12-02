import AwakeCore
import AwakeDaemon
import AwakeTestSupport
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Test func mcpStdioChangesAssertionsAndDiesWithTheHold() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let socket = daemon.locations.socketPath
    let environment = childEnvironment(locations: daemon.locations)

    let other = try decodeCreate(try retrying {
        try awakeTransact(
            try encodeRequest(.create(CreateCommand(owner: "cli", reason: "someone else", mode: .duration(seconds: 600)))),
            socketPath: socket
        )
    })

    let session = try MCPChild(environment: environment)
    defer { session.close() }
    let initialized = try session.request(id: 1, method: "initialize", params: [
        "protocolVersion": "2025-11-25",
        "capabilities": [String: Any](),
        "clientInfo": ["name": "awake-test", "version": "0.0.0"],
    ])
    #expect(initialized["result"] != nil)
    try session.notify(method: "notifications/initialized")

    let listed = try session.request(id: 2, method: "tools/list", params: nil)
    let tools = ((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
    let names = tools.compactMap { $0["name"] as? String }
    #expect(names.sorted() == AwakeMCPToolNames.sorted())
    let releaseTool = tools.first { $0["name"] as? String == "release_hold" }
    let schema = releaseTool?["inputSchema"] as? [String: Any]
    let properties = schema?["properties"] as? [String: Any]
    #expect(properties?["all"] == nil)

    let refused = try session.request(id: 3, method: "tools/call", params: [
        "name": "release_hold",
        "arguments": ["id": other.hold.id.uuidString],
    ])
    let refusedText = toolText(refused)
    #expect((refused["result"] as? [String: Any])?["isError"] as? Bool == true)
    #expect(refusedText.contains("owner_mismatch"))

    let created = try session.request(id: 4, method: "tools/call", params: [
        "name": "create_hold",
        "arguments": [
            "owner": "cursor",
            "reason": "m3",
            "mode": "duration",
            "duration": "2m",
        ],
    ])
    #expect((created["result"] as? [String: Any])?["isError"] as? Bool != true)
    let createdJSON = try JSONSerialization.jsonObject(with: Data(toolText(created).utf8)) as? [String: Any]
    let hold = createdJSON?["hold"] as? [String: Any]
    let holdID = hold?["id"] as? String
    #expect(holdID != nil)

    let live = try decodeStatus(try awakeTransact(try encodeRequest(.status), socketPath: socket))
    #expect(live.effective.keepingSystemAwake)
    #expect(live.holds.contains { $0.reason == "m3" })

    session.terminate()
    let gone = try waitUntil(timeout: 10) {
        let status = try decodeStatus(try awakeTransact(try encodeRequest(.status), socketPath: socket))
        return !status.holds.contains(where: { $0.reason == "m3" })
    }
    #expect(gone)
    let remaining = try decodeStatus(try awakeTransact(try encodeRequest(.status), socketPath: socket))
    #expect(remaining.holds.contains { $0.id == other.hold.id })
}

@Test func mcpEndToEndAllFourToolsAndDetach() throws {
    let daemon = try IsolatedDaemon()
    defer { daemon.cleanup() }
    let socket = daemon.locations.socketPath
    let environment = childEnvironment(locations: daemon.locations)

    let session = try MCPChild(environment: environment)
    defer { session.close() }

    let initialized = try session.request(id: 1, method: "initialize", params: [
        "protocolVersion": "2024-11-05",
        "capabilities": [String: Any](),
        "clientInfo": ["name": "awake-e2e", "version": "0.0.0"],
    ])
    let initResult = try #require(initialized["result"] as? [String: Any])
    #expect(initResult["protocolVersion"] as? String == "2024-11-05")
    try session.notify(method: "notifications/initialized")

    let pong = try session.request(id: 2, method: "ping", params: nil)
    #expect(pong["result"] as? [String: Any] != nil)

    let emptyStatus = try session.request(id: 3, method: "tools/call", params: [
        "name": "get_status",
        "arguments": [String: Any](),
    ])
    let emptyPayload = try toolJSON(emptyStatus)
    #expect((emptyPayload["effective"] as? [String: Any])?["holdCount"] as? Int == 0)

    // Create a leased display hold and verify get_status reflects both assertions.
    let created = try session.request(id: 4, method: "tools/call", params: [
        "name": "create_hold",
        "arguments": [
            "owner": "agent-a",
            "reason": "e2e-leased",
            "mode": "duration",
            "duration": "5m",
            "lease": "30s",
            "display": true,
            "detach": false,
        ],
    ])
    #expect((created["result"] as? [String: Any])?["isError"] as? Bool != true)
    let createdPayload = try toolJSON(created)
    let holdID = try #require((createdPayload["hold"] as? [String: Any])?["id"] as? String)

    let liveStatus = try session.request(id: 5, method: "tools/call", params: [
        "name": "get_status",
        "arguments": [String: Any](),
    ])
    let livePayload = try toolJSON(liveStatus)
    let liveEffective = try #require(livePayload["effective"] as? [String: Any])
    #expect(liveEffective["keepingSystemAwake"] as? Bool == true)
    #expect(liveEffective["keepingDisplayAwake"] as? Bool == true)

    // Renew lease via renew_hold.
    let renewed = try session.request(id: 6, method: "tools/call", params: [
        "name": "renew_hold",
        "arguments": ["id": holdID],
    ])
    #expect((renewed["result"] as? [String: Any])?["isError"] as? Bool != true)
    let renewedPayload = try toolJSON(renewed)
    #expect((renewedPayload["hold"] as? [String: Any])?["id"] as? String == holdID)

    // Reject release_hold with all: true.
    let rejectAll = try session.request(id: 7, method: "tools/call", params: [
        "name": "release_hold",
        "arguments": ["all": true],
    ])
    #expect((rejectAll["result"] as? [String: Any])?["isError"] as? Bool == true)
    #expect(toolText(rejectAll).contains("no all argument"))

    // Release own hold by id (without owner).
    let released = try session.request(id: 8, method: "tools/call", params: [
        "name": "release_hold",
        "arguments": ["id": holdID],
    ])
    #expect((released["result"] as? [String: Any])?["isError"] as? Bool != true)
    let releasedPayload = try toolJSON(released)
    #expect((releasedPayload["released"] as? [String])?.contains(holdID) == true)

    // Release by owner leaves other owners untouched.
    _ = try session.request(id: 9, method: "tools/call", params: [
        "name": "create_hold",
        "arguments": ["owner": "agent-a", "reason": "by-owner-1", "mode": "duration", "duration": "2m"],
    ])
    _ = try session.request(id: 10, method: "tools/call", params: [
        "name": "create_hold",
        "arguments": ["owner": "agent-b", "reason": "detached-clamped", "mode": "duration", "duration": "48h", "detach": true],
    ])
    let releaseOwner = try session.request(id: 11, method: "tools/call", params: [
        "name": "release_hold",
        "arguments": ["owner": "agent-a"],
    ])
    #expect((releaseOwner["result"] as? [String: Any])?["isError"] as? Bool != true)

    // Close MCP cleanly; detached hold must survive and have been clamped to 12h.
    session.close()
    #expect(session.process.terminationStatus == 0)

    let afterExit = try decodeStatus(try awakeTransact(try encodeRequest(.status), socketPath: socket))
    #expect(afterExit.holds.count == 1)
    #expect(afterExit.holds[0].owner == "agent-b")
    #expect(afterExit.holds[0].reason == "detached-clamped")
    #expect(afterExit.holds[0].clamped == true)
}

@Test func mcpHandlesDaemonDownAndMalformedRequestsWithoutCrashing() throws {
    let locations = makeIsolatedLocations()
    let environment = childEnvironment(locations: locations)

    let session = try MCPChild(environment: environment)
    defer { session.close() }

    // Handshake and tools/list must succeed even when the daemon is not running.
    let initialized = try session.request(id: 1, method: "initialize", params: [
        "protocolVersion": "1999-01-01",
        "capabilities": [String: Any](),
        "clientInfo": ["name": "awake-down-test", "version": "0.0.0"],
    ])
    #expect(initialized["result"] != nil)
    try session.notify(method: "notifications/initialized")

    let listed = try session.request(id: 2, method: "tools/list", params: nil)
    let tools = ((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
    #expect(tools.count == 4)

    // Daemon-down tool calls return isError: true with daemon_unavailable.
    let downStatus = try session.request(id: 3, method: "tools/call", params: [
        "name": "get_status",
        "arguments": [String: Any](),
    ])
    #expect((downStatus["result"] as? [String: Any])?["isError"] as? Bool == true)
    #expect(toolText(downStatus).contains("daemon_unavailable"))

    // Malformed JSON line must not crash the server.
    try session.sendRawLine("{not valid json")

    // Invalid tools/call params (missing name, scalar params) return JSON-RPC -32602 instead of crashing.
    let missingName = try session.request(id: 4, method: "tools/call", params: [String: Any]())
    let missingErr = try #require(missingName["error"] as? [String: Any])
    #expect(missingErr["code"] as? Int == -32602)

    let scalarParams = try session.request(id: 5, method: "tools/call", params: "bad-params")
    let scalarErr = try #require(scalarParams["error"] as? [String: Any])
    #expect(scalarErr["code"] as? Int == -32602)

    // Unknown tool returns isError: true; unknown method returns JSON-RPC -32601.
    let unknownTool = try session.request(id: 6, method: "tools/call", params: [
        "name": "no_such_tool",
        "arguments": [String: Any](),
    ])
    #expect((unknownTool["result"] as? [String: Any])?["isError"] as? Bool == true)

    let unknownMethod = try session.request(id: 7, method: "no/such/method", params: nil)
    let methodErr = try #require(unknownMethod["error"] as? [String: Any])
    #expect(methodErr["code"] as? Int == -32601)

    // Server is still alive and answers ping cleanly, then exits 0 on EOF.
    let alive = try session.request(id: 8, method: "ping", params: nil)
    #expect(alive["result"] as? [String: Any] != nil)
    session.close()
    #expect(session.process.terminationStatus == 0)
}

private let AwakeMCPToolNames = ["create_hold", "release_hold", "renew_hold", "get_status"]

private final class MCPChild {
    let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private var buffer = Data()

    init(environment: [String: String]) throws {
        let binary = try builtProduct(named: "awake-mcp", sourceFile: #filePath)
        process = Process()
        process.executableURL = binary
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
        if let params {
            body["params"] = params
        }
        try send(body)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let line = try readLine(timeout: 5)
            let object = try JSONSerialization.jsonObject(with: line) as? [String: Any]
            if let object, object["id"] as? Int == id || object["id"] as? NSNumber == NSNumber(value: id) {
                return object
            }
        }
        throw AwakeFailure.usage("no response for id \(id)")
    }

    func notify(method: String) throws {
        try send(["jsonrpc": "2.0", "method": method])
    }

    func sendRawLine(_ line: String) throws {
        var data = Data(line.utf8)
        data.append(10)
        try input.write(contentsOf: data)
    }

    func terminate() {
        if process.isRunning {
            #if canImport(Darwin)
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
            #elseif canImport(Glibc)
            _ = Glibc.kill(process.processIdentifier, SIGKILL)
            #endif
        }
        close()
    }

    func close() {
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
            if remaining <= 0 {
                throw AwakeFailure.usage("timed out waiting for awake-mcp")
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let millis = max(1, Int32(min(remaining * 1000, 60_000)))
            let ready = poll(&pfd, 1, millis)
            if ready == 0 {
                throw AwakeFailure.usage("timed out waiting for awake-mcp")
            }
            if ready < 0 {
                if errno == EINTR { continue }
                throw AwakeFailure.usage("poll failed on awake-mcp stdout")
            }
            let n = scratch.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(fd, base, raw.count)
            }
            if n == 0 {
                throw AwakeFailure.usage("awake-mcp closed stdout")
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw AwakeFailure.usage("read failed on awake-mcp stdout")
            }
            buffer.append(scratch, count: n)
        }
        guard let newline = buffer.firstIndex(of: 10) else {
            throw AwakeFailure.usage("missing newline")
        }
        let line = buffer.prefix(upTo: newline)
        buffer.removeSubrange(...newline)
        return Data(line)
    }
}

private func toolText(_ response: [String: Any]) -> String {
    let result = response["result"] as? [String: Any]
    let content = result?["content"] as? [[String: Any]]
    return content?.first?["text"] as? String ?? ""
}

private func toolJSON(_ response: [String: Any]) throws -> [String: Any] {
    let text = toolText(response)
    return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}
