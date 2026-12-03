import ArgumentParser
import AwakeCore
import AwakeDaemon
import AwakeMCP
import Foundation

@main
struct AwakeMain {
    static func main() async {
        await Awake.main(normalizeLeaseArguments(Array(CommandLine.arguments.dropFirst())))
    }
}

struct Awake: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "awake",
        abstract: "Keep this Mac from idle-sleeping.",
        version: Policy.productVersion,
        subcommands: [On.self, Off.self, Status.self, Heartbeat.self, Serve.self, MCPCommand.self, Install.self, Uninstall.self, Setup.self]
    )
}

struct GlobalOptions: ParsableArguments {
    @Flag(name: .long, help: "Print the JSON document on stdout.")
    var json = false

    @Option(name: .long, help: "Unix socket path. Overrides AWAKE_SOCKET.")
    var socket: String?
}

struct On: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "on",
        abstract: "Take a named hold."
    )

    @OptionGroup var global: GlobalOptions

    @Option(name: .long, help: "Why this Mac should stay awake. Required.")
    var reason: String

    @Flag(name: .long, help: "No end besides release. CLI holds are still capped at 12 hours and default to 2.")
    var indefinite = false

    @Option(name: .customLong("for"), help: "Duration such as 2h, 90m, 1h30m, or 45s.")
    var duration: String?

    @Option(name: .long, help: "Local clock time HH:MM, or an ISO-8601 datetime.")
    var until: String?

    @Option(name: .customLong("while-pid"), help: "Release when this pid exits or is reused.")
    var whilePid: Int?

    @Option(name: .customLong("while-app"), help: "Release when this app quits. A bundle id is unambiguous.")
    var whileApp: String?

    @Option(name: .customLong("while-file"), help: "Release after this file or small directory stays quiet.")
    var whileFile: String?

    @Option(name: .long, help: "Quiet window for --while-file. Default 30s.")
    var settle: String?

    @Flag(name: .customLong("display"), inversion: .prefixedNo, help: "Also keep the display from idle-dimming.")
    var display = false

    @Option(name: .long, help: "Label shown with the hold. Default $AWAKE_OWNER or cli.")
    var owner: String?

    @Option(name: .customLong("hard-max"), help: "Asked ceiling, still clamped to 12 hours.")
    var hardMax: String?

    @Option(name: .long, help: "Heartbeat lease. With no duration, 60s is used.")
    var lease: String?

    @Option(name: .customLong("watch-pid"), help: "Also release when this pid exits.")
    var watchPid: Int?

    func run() throws {
        do {
            let command = try makeCreateCommand()
            let locations = currentLocations(socketFlag: global.socket)
            let response = try transactResilient(try encodeRequest(.create(command)), socketPath: locations.socketPath)
            let outcome = try decodeCreate(response)
            emit(try encodeCreate(outcome, timeZone: .current), json: global.json, text: renderCreate(outcome))
        } catch let failure as AwakeFailure {
            giveUp(failure, json: global.json)
        }
    }

    private func makeCreateCommand() throws -> CreateCommand {
        let chosen = [indefinite, duration != nil, until != nil, whilePid != nil, whileApp != nil, whileFile != nil].filter { $0 }
        if chosen.count != 1 {
            throw AwakeFailure.usage("choose exactly one of --indefinite, --for, --until, --while-pid, --while-app, --while-file")
        }
        let mode: ModeInput
        if indefinite {
            mode = .indefinite
        } else if let duration {
            mode = .duration(seconds: try parseDuration(duration))
        } else if let until {
            let parsed = try parseUntil(until, now: Date(), timeZone: .current)
            mode = .until(date: parsed.date, rolledToNextDay: parsed.rolledToNextDay)
        } else if let whilePid {
            guard let pid = Int32(exactly: whilePid) else {
                throw AwakeFailure.usage("pid is out of range")
            }
            try validateWatchPid(pid)
            mode = .whilePid(pid)
        } else if let whileApp {
            mode = .whileApp(whileApp)
        } else if let whileFile {
            let settleSeconds = try parseDuration(settle ?? "30s")
            mode = .whileFile(path: whileFile, settleSeconds: settleSeconds)
        } else {
            throw AwakeFailure.usage("choose a mode")
        }
        let environment = ProcessInfo.processInfo.environment
        let owner = try validateOwner(owner ?? environment["AWAKE_OWNER"] ?? "cli")
        let reason = try validateReason(reason)
        return CreateCommand(
            owner: owner,
            reason: reason,
            display: display,
            mode: mode,
            hardMaxSeconds: try hardMax.map(parseDuration),
            leaseSeconds: try lease.map(parseDuration),
            watchPid: try watchPid.map { value in
                guard let pid = Int32(exactly: value) else {
                    throw AwakeFailure.usage("pid is out of range")
                }
                try validateWatchPid(pid)
                return pid
            }
        )
    }
}

struct Off: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "off",
        abstract: "Release holds. With no selector, release the default owner's holds."
    )

    @OptionGroup var global: GlobalOptions

    @Option(name: .long, help: "Release one hold.")
    var id: String?

    @Option(name: .long, help: "Release holds with this owner.")
    var owner: String?

    @Flag(name: .long, help: "Release every hold.")
    var all = false

    func run() throws {
        do {
            let selector = try makeSelector()
            let locations = currentLocations(socketFlag: global.socket)
            let response = try transactResilient(try encodeRequest(.release(selector)), socketPath: locations.socketPath)
            let ids = try decodeRelease(response)
            let text = ids.isEmpty ? "released none\n" : ids.map { "released \($0.uuidString)" }.joined(separator: "\n") + "\n"
            emit(response, json: global.json, text: text)
        } catch let failure as AwakeFailure {
            giveUp(failure, json: global.json)
        }
    }

    private func makeSelector() throws -> ReleaseSelector {
        let count = [id != nil, owner != nil, all].filter { $0 }.count
        if count > 1 {
            throw AwakeFailure.usage("pass only one of --id, --owner, or --all")
        }
        if all { return .all }
        if let id {
            guard let uuid = UUID(uuidString: id) else {
                throw AwakeFailure.usage("hold id is not a UUID")
            }
            return .id(uuid)
        }
        if let owner {
            return .owner(try validateOwner(owner))
        }
        let environment = ProcessInfo.processInfo.environment
        return .owner(try validateOwner(environment["AWAKE_OWNER"] ?? "cli"))
    }
}

struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show live holds and assertions."
    )

    @OptionGroup var global: GlobalOptions

    func run() throws {
        do {
            let locations = currentLocations(socketFlag: global.socket)
            let response = try transactResilient(try encodeRequest(.status), socketPath: locations.socketPath)
            let status = try decodeStatus(response)
            emit(response, json: global.json, text: renderStatus(status, now: Date()))
        } catch let failure as AwakeFailure {
            giveUp(failure, json: global.json)
        }
    }
}

struct Heartbeat: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "heartbeat",
        abstract: "Renew a hold's heartbeat lease."
    )

    @OptionGroup var global: GlobalOptions

    @Option(name: .long, help: "Hold to renew.")
    var id: String

    func run() throws {
        do {
            guard let uuid = UUID(uuidString: id) else {
                throw AwakeFailure.usage("hold id is not a UUID")
            }
            let locations = currentLocations(socketFlag: global.socket)
            let response = try transactResilient(try encodeRequest(.heartbeat(uuid)), socketPath: locations.socketPath)
            let hold = try decodeHoldResponse(response)
            emit(response, json: global.json, text: "renewed \(hold.id.uuidString)\n")
        } catch let failure as AwakeFailure {
            giveUp(failure, json: global.json)
        }
    }
}

struct Serve: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve",
        abstract: "Run the foreground daemon. Does not register a login item."
    )

    @OptionGroup var global: GlobalOptions

    func run() throws {
        let locations = currentLocations(socketFlag: global.socket)
        do {
            let server = try AwakeServer(locations: locations, launchAgent: makeLaunchAgentController())
            FileHandle.standardError.write(Data("awake serve listening on \(locations.socketPath)\n".utf8))
            FileHandle.standardError.write(Data("pid \(ProcessInfo.processInfo.processIdentifier)\n".utf8))
            try server.run()
        } catch let failure as AwakeFailure {
            giveUp(failure, json: false)
        }
    }
}

struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the stdio MCP server. awake-mcp is the same server."
    )

    func run() async throws {
        try await runAwakeMCP()
    }
}

struct Setup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "setup",
        abstract: "Add the awake MCP server to installed agent clients."
    )

    @Flag(name: .long, help: "Print the changes and write nothing.")
    var dryRun = false

    @Option(name: .long, help: "Client to configure: claude-desktop, claude-code, cursor, codex, hermes, openclaw. Repeat for more than one. Default: clients detected on this Mac.")
    var client: [String] = []

    @Option(name: .long, help: "Home directory to configure. Defaults to $HOME when that is an absolute existing directory.")
    var home: String?

    @Flag(name: .long, help: "Remove the awake MCP entry and the installed skill.")
    var uninstall = false

    func run() throws {
        do {
            let text = try runAgentSetup(
                home: try resolvedSetupHome(explicit: home),
                clientNames: client,
                dryRun: dryRun,
                uninstall: uninstall,
                command: defaultMCPCommand(),
                skill: try loadBundledSkill(),
                probeApplications: true
            )
            FileHandle.standardOutput.write(Data(text.utf8))
        } catch let failure as AwakeFailure {
            giveUp(failure, json: false)
        }
    }
}

struct Install: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Register the LaunchAgent. macOS may ask you to approve a login item."
    )

    func run() throws {
        do {
            try makeLaunchAgentController().register()
            let message = "registered \(LaunchAgentContract.label)\nmacOS may ask you to approve the background item.\n"
            FileHandle.standardOutput.write(Data(message.utf8))
        } catch let failure as AwakeFailure {
            giveUp(failure, json: false)
        } catch {
            giveUp(AwakeFailure(code: "usage", message: String(describing: error), exitCode: 1), json: false)
        }
    }
}

struct Uninstall: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "uninstall",
        abstract: "Unregister the LaunchAgent."
    )

    func run() throws {
        do {
            try makeLaunchAgentController().unregister()
            FileHandle.standardOutput.write(Data("unregistered \(LaunchAgentContract.label)\n".utf8))
        } catch let failure as AwakeFailure {
            giveUp(failure, json: false)
        } catch {
            giveUp(AwakeFailure(code: "usage", message: String(describing: error), exitCode: 1), json: false)
        }
    }
}

func transactResilient(_ request: Data, socketPath: String) throws -> Data {
    try awakeTransactOrKickstart(request, socketPath: socketPath)
}

func normalizeLeaseArguments(_ arguments: [String]) -> [String] {
    var output: [String] = []
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        output.append(argument)
        if argument == "--lease" {
            let next = index + 1 < arguments.count ? arguments[index + 1] : nil
            if next == nil || next?.hasPrefix("-") == true {
                output.append("60s")
            }
        }
        index += 1
    }
    return output
}

func currentLocations(socketFlag: String?) -> AwakeLocations {
    resolveLocations(socketFlag: socketFlag, environment: ProcessInfo.processInfo.environment)
}

func emit(_ data: Data, json: Bool, text: String) {
    if json {
        FileHandle.standardOutput.write(data)
        if data.last != 10 {
            FileHandle.standardOutput.write(Data([10]))
        }
    } else {
        FileHandle.standardOutput.write(Data(text.utf8))
    }
}

func giveUp(_ failure: AwakeFailure, json: Bool) -> Never {
    if json, let data = try? encodeFailure(failure, timeZone: .current) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([10]))
    }
    FileHandle.standardError.write(Data("awake: \(failure.message)\n".utf8))
    exit(failure.exitCode)
}

func renderCreate(_ outcome: CreateOutcome) -> String {
    let hold = outcome.hold
    var lines = [
        "id \(hold.id.uuidString)",
        "\(hold.owner) · \(hold.creatorProcess) — \(hold.reason)",
        endDescription(hold, now: Date()),
    ]
    if hold.display {
        lines.append("display staying on")
    }
    for warning in outcome.warnings {
        lines.append("warning: \(warning)")
    }
    return lines.joined(separator: "\n") + "\n"
}

/// Empty human status. This is the daemon's hold list. A menu session is
/// another process and is not part of this sentence. JSON status is unchanged.
let statusDaemonListEmpty = "Nothing in the daemon list is holding this Mac awake."

func renderStatus(_ status: StatusDocument, now: Date) -> String {
    if status.holds.isEmpty {
        return statusDaemonListEmpty + "\n"
    }
    var lines = [
        status.effective.keepingSystemAwake ? "system awake" : "system can idle-sleep",
        status.effective.keepingDisplayAwake ? "display staying on" : "display can dim",
        "holds \(status.holds.count)",
    ]
    if let expiry = status.effective.earliestHardExpiry {
        lines.append("earliest hard expiry \(ISOOffset.format(expiry, timeZone: .current))")
    }
    for hold in status.holds {
        lines.append("\(hold.id.uuidString)  \(hold.owner) · \(hold.creatorProcess) — \(hold.reason) — \(endDescription(hold, now: now))")
    }
    return lines.joined(separator: "\n") + "\n"
}

func endDescription(_ hold: Hold, now: Date) -> String {
    switch hold.mode {
    case .whileApp(_, let name, _):
        return "until \(name) quits"
    case .whileFile(let path, _, let phase, _):
        let name = URL(fileURLWithPath: path).lastPathComponent
        if phase == .waiting { return "waiting for \(name)" }
        return "until \(name) stops changing"
    case .whilePid(let pid, _, _):
        return "until pid \(pid) ends"
    case .indefinite where hold.hardExpiresAt == nil:
        return "until you turn it off"
    default:
        break
    }
    if let hard = hold.hardExpiresAt {
        return "\(remaining(until: hard, now: now)) (\(ISOOffset.format(hard, timeZone: .current)))"
    }
    return hold.state.rawValue
}

func remaining(until date: Date, now: Date) -> String {
    let seconds = max(0, Int(date.timeIntervalSince(now)))
    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60
    if hours > 0 && minutes > 0 { return "\(hours)h \(minutes)m" }
    if hours > 0 { return "\(hours)h" }
    if minutes > 0 { return "\(minutes)m" }
    return "\(seconds)s"
}
