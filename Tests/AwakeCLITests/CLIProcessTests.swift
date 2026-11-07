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
    let realCursor = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cursor/mcp.json")
    let realExisted = FileManager.default.fileExists(atPath: realCursor.path)
    let realBefore = realExisted ? try Data(contentsOf: realCursor) : nil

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
    #expect(!dryOutput.contains(FileManager.default.homeDirectoryForCurrentUser.path + "/.cursor"))
    #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor/mcp.json").path))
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
        while !buffer.contains(10) {
            if Date() > deadline { throw CLIFailure("timed out waiting for awake mcp") }
            let chunk = output.availableData
            if chunk.isEmpty { throw CLIFailure("awake mcp closed stdout") }
            buffer.append(chunk)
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
