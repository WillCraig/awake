import AwakeCore
import AwakeDaemon
import Foundation
import MCP
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public func runAwakeMCP() async throws {
    var buffer = Data()
    while true {
        let chunk = readStdinChunk()
        if let chunk {
            buffer.append(chunk)
        }
        try await writeResponses(forCompleteLinesIn: &buffer, includeTrailing: chunk == nil)
        if chunk == nil {
            break
        }
    }
}

/// Blocking read. Nil means EOF. Empty data means the read was interrupted
/// and the caller should try again. A non-blocking read can observe EOF
/// before bytes that are already queued, which drops a piped request.
private func readStdinChunk() -> Data? {
    var bytes = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = bytes.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return read(STDIN_FILENO, base, raw.count)
        }
        if count > 0 {
            return Data(bytes.prefix(count))
        }
        if count == 0 {
            return nil
        }
        if errno == EINTR {
            continue
        }
        return nil
    }
}

private func writeResponses(forCompleteLinesIn buffer: inout Data, includeTrailing: Bool) async throws {
    while let newline = buffer.firstIndex(of: 10) {
        let line = Data(buffer.prefix(upTo: newline))
        buffer.removeSubrange(...newline)
        try await writeResponseLine(line)
    }
    if includeTrailing && !buffer.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) && !buffer.isEmpty {
        let line = buffer
        buffer.removeAll()
        try await writeResponseLine(line)
    }
}

private func writeResponseLine(_ line: Data) async throws {
    guard let response = try await responseLine(for: line) else { return }
    var output = response
    if output.last != 10 {
        output.append(10)
    }
    try FileHandle.standardOutput.write(contentsOf: output)
}

private func responseLine(for line: Data) async throws -> Data? {
    let trimmed = line.filter { $0 != 32 && $0 != 9 && $0 != 13 }
    if trimmed.isEmpty { return nil }
    let object: [String: Any]
    do {
        object = try JSONSerialization.jsonObject(with: line) as? [String: Any] ?? [:]
    } catch {
        return nil
    }
    guard let method = object["method"] as? String else { return nil }
    guard let id = object["id"] else { return nil }
    let params = object["params"]
    switch method {
    case Initialize.name:
        let version = requestedProtocolVersion(params)
        let negotiated = supportedProtocolVersions.contains(version) ? version : Version.latest
        return try envelope(id: id, result: Initialize.Result(
            protocolVersion: negotiated,
            capabilities: .init(tools: .init(listChanged: false)),
            serverInfo: .init(name: "awake", version: Policy.productVersion),
            instructions: "Hold this Mac awake for a bounded reason, then release the hold. Do not leave a hold behind."
        ))
    case "ping":
        return try envelope(id: id, result: EmptyMCPResult())
    case ListTools.name:
        return try envelope(id: id, result: ListTools.Result(tools: awakeMCPTools()))
    case CallTool.name:
        guard let paramsDict = params as? [String: Any],
              JSONSerialization.isValidJSONObject(paramsDict),
              let paramsData = try? JSONSerialization.data(withJSONObject: paramsDict),
              let decoded = try? JSONDecoder().decode(CallTool.Parameters.self, from: paramsData)
        else {
            return try errorEnvelope(id: id, code: -32602, message: "invalid tools/call params")
        }
        return try envelope(id: id, result: await callAwakeTool(decoded))
    default:
        return try errorEnvelope(id: id, code: -32601, message: "unknown method \(method)")
    }
}

private struct EmptyMCPResult: Encodable {}

private let supportedProtocolVersions: Set<String> = [
    "2025-11-25",
    "2025-06-18",
    "2025-03-26",
    "2024-11-05",
]

private func requestedProtocolVersion(_ params: Any?) -> String {
    let dictionary = params as? [String: Any]
    return dictionary?["protocolVersion"] as? String ?? Version.latest
}

private func envelope(id: Any, result: some Encodable) throws -> Data {
    let encoded = try JSONEncoder.awakeMCP.encode(result)
    let resultObject = try JSONSerialization.jsonObject(with: encoded)
    return try JSONSerialization.data(withJSONObject: [
        "jsonrpc": "2.0",
        "id": id,
        "result": resultObject,
    ])
}

private func errorEnvelope(id: Any, code: Int = -32601, message: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "jsonrpc": "2.0",
        "id": id,
        "error": ["code": code, "message": message],
    ])
}

private extension JSONEncoder {
    static let awakeMCP: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}

func awakeMCPTools() -> [Tool] {
    [
        Tool(
            name: "create_hold",
            description: "Hold this Mac awake. Release it with release_hold when the work is done. The default hard max is 2 hours. Anything above 12 hours is clamped.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "owner": .object(["type": "string"]),
                    "reason": .object(["type": "string"]),
                    "mode": .object([
                        "type": "string",
                        "enum": .array(["indefinite", "duration", "until", "while_pid", "while_app", "while_file"].map { .string($0) }),
                    ]),
                    "duration": .object(["type": "string"]),
                    "until": .object(["type": "string"]),
                    "pid": .object(["type": "integer"]),
                    "app": .object(["type": "string"]),
                    "path": .object(["type": "string"]),
                    "settle": .object(["type": "string"]),
                    "display": .object(["type": "boolean"]),
                    "hard_max": .object(["type": "string"]),
                    "lease": .object(["type": "string"]),
                    "detach": .object(["type": "boolean"]),
                ]),
                "required": .array([.string("owner"), .string("reason"), .string("mode")]),
            ])
        ),
        Tool(
            name: "release_hold",
            description: "Release one hold by id or owner. There is no all argument. An id is released only when this process created it, or when owner matches the hold.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "id": .object(["type": "string"]),
                    "owner": .object(["type": "string"]),
                ]),
            ])
        ),
        Tool(
            name: "renew_hold",
            description: "Refresh a hold's heartbeat lease. If the hold has no lease, the hold is returned unchanged.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "id": .object(["type": "string"]),
                ]),
                "required": .array([.string("id")]),
            ])
        ),
        Tool(
            name: "get_status",
            description: "Show who is holding this Mac awake.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([:]),
            ])
        ),
    ]
}

func callAwakeTool(_ params: CallTool.Parameters) async -> CallTool.Result {
    do {
        let data = try performTool(name: params.name, arguments: params.arguments ?? [:])
        return toolResult(data, isError: false)
    } catch let failure as AwakeFailure {
        let reported = failure.code == "daemon_unavailable" ? daemonUnavailableForAgent() : failure
        let data = (try? encodeFailure(reported, timeZone: .current)) ?? Data("{\"ok\":false}".utf8)
        return toolResult(data, isError: true)
    } catch {
        let failure = AwakeFailure.usage(String(describing: error))
        let data = (try? encodeFailure(failure, timeZone: .current)) ?? Data()
        return toolResult(data, isError: true)
    }
}

func performTool(name: String, arguments: [String: Value]) throws -> Data {
    let socket = resolveLocations(socketFlag: nil, environment: ProcessInfo.processInfo.environment).socketPath
    switch name {
    case "create_hold":
        let input = try createInput(arguments)
        let command = try makeCreateCommand(
            input,
            callerPid: Int32(ProcessInfo.processInfo.processIdentifier),
            now: Date(),
            timeZone: .current
        )
        return try transact(.create(command), socket: socket)
    case "release_hold":
        if arguments["all"] != nil {
            throw AwakeFailure.usage("release_hold has no all argument")
        }
        let statusData = try transact(.status, socket: socket)
        let status = try decodeStatus(statusData)
        let id = arguments["id"]?.stringValue.flatMap(UUID.init(uuidString:))
        if arguments["id"] != nil && id == nil {
            throw AwakeFailure.usage("hold id is not a UUID")
        }
        let owner = arguments["owner"]?.stringValue
        let ids = try planMCPRelease(
            holds: status.holds,
            callerPid: Int32(ProcessInfo.processInfo.processIdentifier),
            id: id,
            owner: owner,
            rejectsAll: false
        )
        for holdID in ids {
            _ = try transact(.release(.id(holdID)), socket: socket)
        }
        return try encodeRelease(ids, timeZone: .current)
    case "renew_hold":
        guard let idString = arguments["id"]?.stringValue, let id = UUID(uuidString: idString) else {
            throw AwakeFailure.usage("renew_hold needs a hold id")
        }
        return try transact(.heartbeat(id), socket: socket)
    case "get_status":
        return try transact(.status, socket: socket)
    default:
        throw AwakeFailure.usage("unknown tool \(name)")
    }
}

private func transact(_ request: ClientRequest, socket: String) throws -> Data {
    do {
        return try awakeTransactOrKickstart(try encodeRequest(request), socketPath: socket)
    } catch let failure as AwakeFailure where failure.code == "daemon_unavailable" {
        throw daemonUnavailableForAgent()
    }
}

private func createInput(_ arguments: [String: Value]) throws -> CreateHoldInput {
    guard let owner = arguments["owner"]?.stringValue, let reason = arguments["reason"]?.stringValue, let mode = arguments["mode"]?.stringValue else {
        throw AwakeFailure.usage("create_hold needs owner, reason, and mode")
    }
    let pid = arguments["pid"].flatMap { Int($0, strict: false) }
    return CreateHoldInput(
        owner: owner,
        reason: reason,
        mode: mode,
        duration: arguments["duration"]?.stringValue,
        until: arguments["until"]?.stringValue,
        pid: pid,
        app: arguments["app"]?.stringValue,
        path: arguments["path"]?.stringValue,
        settle: arguments["settle"]?.stringValue,
        display: arguments["display"]?.boolValue ?? false,
        hardMax: arguments["hard_max"]?.stringValue,
        lease: arguments["lease"]?.stringValue,
        detach: arguments["detach"]?.boolValue ?? false
    )
}

private func toolResult(_ data: Data, isError: Bool) -> CallTool.Result {
    let value = try? JSONDecoder().decode(Value.self, from: data)
    let text = String(data: data, encoding: .utf8) ?? ""
    return CallTool.Result(
        content: [.text(text: text, annotations: nil, _meta: nil)],
        structuredContent: value,
        isError: isError
    )
}
