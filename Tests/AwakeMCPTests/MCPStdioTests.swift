import AwakeCore
import AwakeDaemon
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Test func mcpStdioChangesAssertionsAndDiesWithTheHold() throws {
    let directory = "/tmp/awake-mcp-\(UUID().uuidString)"
    let socket = directory + "/awake.sock"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    var environment = ProcessInfo.processInfo.environment
    environment["AWAKE_STATE_DIR"] = directory
    environment["AWAKE_SOCKET"] = socket

    let server = try AwakeServer(locations: AwakeLocations(directory: URL(fileURLWithPath: directory), socketPath: socket))
    try server.startForTests()
    defer { server.stopForTests() }

    let other = try decodeCreate(try retry {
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
    var gone = false
    for _ in 0..<20 {
        let status = try decodeStatus(try awakeTransact(try encodeRequest(.status), socketPath: socket))
        if !status.holds.contains(where: { $0.reason == "m3" }) {
            gone = true
            break
        }
        Thread.sleep(forTimeInterval: 0.25)
    }
    #expect(gone)
    let remaining = try decodeStatus(try awakeTransact(try encodeRequest(.status), socketPath: socket))
    #expect(remaining.holds.contains { $0.id == other.hold.id })
}

private let AwakeMCPToolNames = ["create_hold", "release_hold", "renew_hold", "get_status"]

private final class MCPChild {
    let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private var buffer = Data()

    init(environment: [String: String]) throws {
        let binary = try product("awake-mcp")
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
        while !buffer.contains(10) {
            if Date() > deadline {
                throw AwakeFailure.usage("timed out waiting for awake-mcp")
            }
            let chunk = output.availableData
            if chunk.isEmpty {
                throw AwakeFailure.usage("awake-mcp closed stdout")
            }
            buffer.append(chunk)
        }
        guard let newline = buffer.firstIndex(of: 10) else {
            throw AwakeFailure.usage("missing newline")
        }
        let line = buffer.prefix(upTo: newline)
        buffer.removeSubrange(...newline)
        return Data(line)
    }
}

private func product(_ name: String) throws -> URL {
    let runner = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let candidates = [
        runner.appendingPathComponent(name),
        runner.deletingLastPathComponent().appendingPathComponent(name),
    ]
    if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
        return found
    }
    throw AwakeFailure.usage("could not find \(name) next to \(runner.path)")
}

private func toolText(_ response: [String: Any]) -> String {
    let result = response["result"] as? [String: Any]
    let content = result?["content"] as? [[String: Any]]
    return content?.first?["text"] as? String ?? ""
}

private func retry<T>(_ body: () throws -> T) throws -> T {
    var last: Error?
    for _ in 0..<50 {
        do { return try body() } catch {
            last = error
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
    throw last ?? AwakeFailure.daemonUnavailable("timed out waiting for awake serve")
}
