import AwakeCore
import AwakeDaemon
import Foundation
import MCP

public func runAwakeMCP() async throws {
    let server = Server(
        name: "awake",
        version: Policy.productVersion,
        instructions: "Hold this Mac awake for a bounded reason, then release the hold. Do not leave a hold behind.",
        capabilities: .init(tools: .init(listChanged: false))
    )
    await server.withMethodHandler(ListTools.self) { _ in
        ListTools.Result(tools: awakeMCPTools())
    }
    await server.withMethodHandler(CallTool.self) { params in
        await callAwakeTool(params)
    }
    let transport = StdioTransport()
    try await server.start(transport: transport)
    await server.waitUntilCompleted()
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
