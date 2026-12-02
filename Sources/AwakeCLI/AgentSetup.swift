import AwakeCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum AgentClient: String, CaseIterable {
    case claudeDesktop = "claude-desktop"
    case claudeCode = "claude-code"
    case cursor
    case codex
    case hermes
    case openclaw

    var configRelativePath: String {
        switch self {
        case .claudeDesktop:
            return "Library/Application Support/Claude/claude_desktop_config.json"
        case .claudeCode:
            return ".claude.json"
        case .cursor:
            return ".cursor/mcp.json"
        case .codex:
            return ".codex/config.toml"
        case .hermes:
            return ".hermes/config.yaml"
        case .openclaw:
            return ".openclaw/openclaw.json"
        }
    }

    var skillRelativePath: String {
        switch self {
        case .claudeDesktop:
            return "Library/Application Support/Claude/skills/awake/SKILL.md"
        case .claudeCode:
            return ".claude/skills/awake/SKILL.md"
        case .cursor:
            return ".cursor/skills/awake/SKILL.md"
        case .codex:
            return ".codex/skills/awake/SKILL.md"
        case .hermes:
            return ".hermes/skills/awake/SKILL.md"
        case .openclaw:
            return ".openclaw/skills/awake/SKILL.md"
        }
    }

    func isInstalled(home: URL, probeApplications: Bool) -> Bool {
        switch self {
        case .claudeDesktop:
            return fileExists(home, "Library/Application Support/Claude")
                || (probeApplications && fileExists("/Applications/Claude.app"))
        case .claudeCode:
            return fileExists(home, ".claude") || fileExists(home, ".claude.json")
                || (probeApplications && executableOnPath("claude"))
        case .cursor:
            return fileExists(home, ".cursor")
                || (probeApplications && fileExists("/Applications/Cursor.app"))
        case .codex:
            return fileExists(home, ".codex")
                || (probeApplications && executableOnPath("codex"))
        case .hermes:
            return fileExists(home, ".hermes")
                || (probeApplications && executableOnPath("hermes"))
        case .openclaw:
            return fileExists(home, ".openclaw")
                || (probeApplications && executableOnPath("openclaw"))
        }
    }
}

func resolveExecutablePath(
    argv0: String = CommandLine.arguments[0],
    currentDirectory: String = FileManager.default.currentDirectoryPath,
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> String {
    if argv0.contains("/") {
        if argv0.hasPrefix("/") {
            return URL(fileURLWithPath: argv0).standardizedFileURL.path
        }
        return URL(fileURLWithPath: currentDirectory)
            .appendingPathComponent(argv0)
            .standardizedFileURL.path
    }
    if let pathEnv = environment["PATH"], !pathEnv.isEmpty {
        for directory in pathEnv.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory))
                .appendingPathComponent(argv0)
                .standardizedFileURL.path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
    }
    return Bundle.main.executableURL?.path ?? argv0
}

private func isInsideAppBundle(_ path: String) -> Bool {
    path.contains(".app/Contents/MacOS/")
}

func defaultMCPCommand(
    argv0: String = CommandLine.arguments[0],
    currentDirectory: String = FileManager.default.currentDirectoryPath,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    applicationsBinary: String = "/Applications/Awake.app/Contents/MacOS/awake",
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
) -> String {
    let raw = resolveExecutablePath(argv0: argv0, currentDirectory: currentDirectory, environment: environment)
    if isInsideAppBundle(raw), isExecutable(raw) {
        return raw
    }
    if let resolved = canonicalPath(raw), isInsideAppBundle(resolved), isExecutable(resolved) {
        return resolved
    }
    if isExecutable(applicationsBinary) {
        return applicationsBinary
    }
    if let resolved = canonicalPath(raw), isExecutable(resolved) {
        return resolved
    }
    return raw
}

func loadBundledSkill(
    argv0: String = CommandLine.arguments[0],
    currentDirectory: String = FileManager.default.currentDirectoryPath,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    applicationsSkillPath: String = "/Applications/Awake.app/Contents/Resources/skills/awake/SKILL.md"
) throws -> String {
    let raw = resolveExecutablePath(argv0: argv0, currentDirectory: currentDirectory, environment: environment)
    var executableURLs = [URL(fileURLWithPath: raw)]
    if let resolved = canonicalPath(raw), resolved != raw {
        executableURLs.append(URL(fileURLWithPath: resolved))
    }
    var candidates = executableURLs.map { executable in
        executable
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/skills/awake/SKILL.md")
    }
    candidates.append(URL(fileURLWithPath: currentDirectory).appendingPathComponent("skills/awake/SKILL.md"))
    candidates.append(URL(fileURLWithPath: applicationsSkillPath))
    for url in candidates {
        if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
            return text
        }
    }
    throw AwakeFailure.usage("could not find skills/awake/SKILL.md next to the app or in the current directory")
}

func runAgentSetup(
    home: URL,
    clientNames: [String],
    dryRun: Bool,
    uninstall: Bool,
    command: String,
    skill: String,
    probeApplications: Bool
) throws -> String {
    let selected: [AgentClient]
    if clientNames.isEmpty {
        selected = AgentClient.allCases.filter { $0.isInstalled(home: home, probeApplications: probeApplications) }
        if selected.isEmpty {
            return "No supported agent clients detected. Pass --client with claude-desktop, claude-code, cursor, codex, hermes, or openclaw.\n"
        }
    } else {
        selected = try clientNames.map { name in
            guard let client = AgentClient(rawValue: name) else {
                throw AwakeFailure.usage("unknown client \(name). Use claude-desktop, claude-code, cursor, codex, hermes, or openclaw.")
            }
            return client
        }
    }

    var report = ""
    for client in selected {
        let configURL = resolve(home, client.configRelativePath)
        let before = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let after = try renderConfig(client: client, current: before, command: command, uninstall: uninstall)
        report += try applyFile(url: configURL, before: before, after: after, dryRun: dryRun)
        let skillURL = resolve(home, client.skillRelativePath)
        let skillBefore = (try? String(contentsOf: skillURL, encoding: .utf8)) ?? ""
        let skillAfter = uninstall ? "" : skill
        report += try applyFile(url: skillURL, before: skillBefore, after: skillAfter, dryRun: dryRun)
    }
    return report
}

private func renderConfig(client: AgentClient, current: String, command: String, uninstall: Bool) throws -> String {
    switch client {
    case .claudeDesktop, .claudeCode, .cursor:
        return try renderMCPServersJSON(current: current, command: command, uninstall: uninstall)
    case .openclaw:
        return try renderOpenClaw(current: current, command: command, uninstall: uninstall)
    case .codex:
        return renderCodex(current: current, command: command, uninstall: uninstall)
    case .hermes:
        return renderHermes(current: current, command: command, uninstall: uninstall)
    }
}

private func mcpEntry(_ command: String) -> [String: Any] {
    ["command": command, "args": ["mcp"]]
}

private func renderMCPServersJSON(current: String, command: String, uninstall: Bool) throws -> String {
    var root = try jsonObject(current)
    if uninstall {
        guard deleteNested(&root, path: ["mcpServers", "awake"]) else { return current }
    } else {
        setNested(&root, path: ["mcpServers", "awake"], value: mcpEntry(command))
    }
    return encodeJSON(root)
}

private func renderOpenClaw(current: String, command: String, uninstall: Bool) throws -> String {
    var root = try jsonObject(current)
    if uninstall {
        guard deleteNested(&root, path: ["mcp", "servers", "awake"]) else { return current }
    } else {
        setNested(&root, path: ["mcp", "servers", "awake"], value: mcpEntry(command))
    }
    return encodeJSON(root)
}

private func jsonObject(_ text: String) throws -> [String: Any] {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return [:] }
    let data = Data(try json5ToJSON(text).utf8)
    let object = try JSONSerialization.jsonObject(with: data)
    guard let dictionary = object as? [String: Any] else {
        throw AwakeFailure.usage("agent config is not a JSON object")
    }
    return dictionary
}

private func encodeJSON(_ object: [String: Any]) -> String {
    if object.isEmpty { return "" }
    let data = try? JSONSerialization.data(
        withJSONObject: object,
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    guard let data, var text = String(data: data, encoding: .utf8) else { return "{}\n" }
    if !text.hasSuffix("\n") { text += "\n" }
    return text
}

private func setNested(_ object: inout [String: Any], path: [String], value: Any) {
    guard let key = path.first else { return }
    if path.count == 1 {
        object[key] = value
        return
    }
    var child = object[key] as? [String: Any] ?? [:]
    setNested(&child, path: Array(path.dropFirst()), value: value)
    object[key] = child
}

private func deleteNested(_ object: inout [String: Any], path: [String]) -> Bool {
    guard let key = path.first else { return false }
    if path.count == 1 {
        return object.removeValue(forKey: key) != nil
    }
    guard var child = object[key] as? [String: Any] else { return false }
    guard deleteNested(&child, path: Array(path.dropFirst())) else { return false }
    if child.isEmpty {
        object.removeValue(forKey: key)
    } else {
        object[key] = child
    }
    return true
}

func resolvedSetupHome(explicit: String?) throws -> URL {
    if let explicit {
        return try existingAbsoluteDirectory(explicit, label: "--home")
    }
    if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty {
        if home.hasPrefix("/"), directoryExists(home) {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
    }
    return FileManager.default.homeDirectoryForCurrentUser
}

private func existingAbsoluteDirectory(_ path: String, label: String) throws -> URL {
    if !path.hasPrefix("/") {
        throw AwakeFailure.usage("\(label) must be an absolute path")
    }
    if !directoryExists(path) {
        throw AwakeFailure.usage("\(label) is not an existing directory")
    }
    return URL(fileURLWithPath: path, isDirectory: true)
}

private func directoryExists(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
}

func renderCodex(current: String, command: String, uninstall: Bool) -> String {
    let header = "[mcp_servers.awake]"
    let body = [
        header,
        "command = \"\(tomlQuote(command))\"",
        "args = [\"mcp\"]",
    ]
    var lines = splitKeepingNewline(current)
    if let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == header }) {
        var end = start + 1
        while end < lines.count {
            let trimmed = lines[end].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                break
            }
            end += 1
        }
        if uninstall {
            lines.removeSubrange(start..<end)
        } else {
            lines.replaceSubrange(start..<end, with: body)
        }
    } else if uninstall {
        return current
    } else {
        if let last = lines.last, !last.isEmpty {
            lines.append("")
        }
        lines.append(contentsOf: body)
    }
    if lines.isEmpty { return "" }
    return lines.joined(separator: "\n") + "\n"
}

private func tomlQuote(_ command: String) -> String {
    command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
}

func renderHermes(current: String, command: String, uninstall: Bool) -> String {
    var lines = splitKeepingNewline(current)
    let awake = [
        "  awake:",
        "    command: \"\(yamlQuote(command))\"",
        "    args:",
        "      - mcp",
    ]
    if let start = lines.firstIndex(where: { isYAMLRootKey($0) && $0.hasPrefix("mcp_servers:") }) {
        let end = lines[(start + 1)...].firstIndex(where: isYAMLRootKey) ?? lines.endIndex
        var block = Array(lines[(start + 1)..<end])
        if uninstall && yamlChildIndex(block, name: "awake") == nil {
            return current
        }
        block = replaceYAMLChild(block, name: "awake", with: uninstall ? [] : awake)
        lines.replaceSubrange((start + 1)..<end, with: block)
    } else if uninstall {
        return current
    } else {
        if let last = lines.last, !last.isEmpty {
            lines.append("")
        }
        lines.append("mcp_servers:")
        lines.append(contentsOf: awake)
    }
    return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
}

private func yamlQuote(_ command: String) -> String {
    command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
}

private func isYAMLRootKey(_ line: String) -> Bool {
    guard let first = line.first, first != " ", first != "\t", first != "#" else { return false }
    return line.contains(":")
}

private func yamlChildIndex(_ block: [String], name: String) -> Int? {
    let needle = "\(name):"
    return block.firstIndex { line in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed == needle || trimmed.hasPrefix(needle)
    }
}

private func replaceYAMLChild(_ block: [String], name: String, with replacement: [String]) -> [String] {
    guard let start = yamlChildIndex(block, name: name) else {
        return block + replacement
    }
    let indent = block[start].prefix { $0 == " " }.count
    var end = start + 1
    while end < block.count {
        let line = block[end]
        if line.trimmingCharacters(in: .whitespaces).isEmpty {
            end += 1
            continue
        }
        let lineIndent = line.prefix { $0 == " " }.count
        if lineIndent <= indent && !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            break
        }
        end += 1
    }
    var updated = block
    updated.replaceSubrange(start..<end, with: replacement)
    return updated
}

private func splitKeepingNewline(_ text: String) -> [String] {
    if text.isEmpty { return [] }
    var parts = text.components(separatedBy: "\n")
    if text.hasSuffix("\n") {
        parts.removeLast()
    }
    return parts
}

private func applyFile(url: URL, before: String, after: String, dryRun: Bool) throws -> String {
    let display = url.path
    if before == after {
        return "\(display)\nunchanged\n"
    }
    let header = dryRun ? "would write \(display)\n" : "wrote \(display)\n"
    if dryRun {
        return header + unifiedDiff(path: display, before: before, after: after) + "\n"
    }
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if !before.isEmpty {
        let backup = backupURL(for: url)
        if !FileManager.default.fileExists(atPath: backup.path) {
            try Data(before.utf8).write(to: backup, options: .atomic)
        }
    }
    if after.isEmpty {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    } else {
        try Data(after.utf8).write(to: url, options: .atomic)
        try setMode(url, 0o600)
    }
    return header + unifiedDiff(path: display, before: before, after: after) + "\n"
}

private func backupURL(for url: URL) -> URL {
    url.appendingPathExtension("bak")
}

func unifiedDiff(path: String, before: String, after: String) -> String {
    let oldLines = splitKeepingNewline(before)
    let newLines = splitKeepingNewline(after)
    var output = ["--- \(path)", "+++ \(path)"]
    for line in oldLines where !newLines.contains(line) {
        output.append("-\(line)")
    }
    for line in newLines where !oldLines.contains(line) {
        output.append("+\(line)")
    }
    if output.count == 2 {
        output.append("(rewritten)")
    }
    return output.joined(separator: "\n")
}

func json5ToJSON(_ text: String) throws -> String {
    var parser = JSON5Parser(text)
    let value = try parser.parseValue()
    try parser.skip()
    guard parser.finished else {
        throw AwakeFailure.usage("could not parse the agent config as JSON")
    }
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
}

private struct JSON5Parser {
    let text: String
    var index: String.Index

    init(_ text: String) {
        self.text = text
        index = text.startIndex
    }

    var finished: Bool { index >= text.endIndex }

    mutating func parseValue() throws -> Any {
        try skip()
        guard index < text.endIndex else {
            throw AwakeFailure.usage("could not parse the agent config as JSON")
        }
        let character = text[index]
        switch character {
        case "{":
            return try parseObject()
        case "[":
            return try parseArray()
        case "\"":
            return try parseString(quote: "\"")
        case "'":
            return try parseString(quote: "'")
        case "t", "f", "n":
            return try parseLiteral()
        default:
            if character == "-" || character.isNumber {
                return try parseNumber()
            }
            throw AwakeFailure.usage("could not parse the agent config as JSON")
        }
    }

    mutating func skip() throws {
        while index < text.endIndex {
            let character = text[index]
            if character.isWhitespace {
                advance()
                continue
            }
            if character == "/" {
                let next = text.index(after: index)
                if next < text.endIndex && text[next] == "/" {
                    index = next
                    while index < text.endIndex && text[index] != "\n" { advance() }
                    continue
                }
                if next < text.endIndex && text[next] == "*" {
                    index = text.index(after: next)
                    while index < text.endIndex {
                        if text[index] == "*" {
                            let after = text.index(after: index)
                            if after < text.endIndex && text[after] == "/" {
                                index = text.index(after: after)
                                break
                            }
                        }
                        advance()
                    }
                    continue
                }
            }
            return
        }
    }

    mutating func parseObject() throws -> [String: Any] {
        try expect("{")
        var object: [String: Any] = [:]
        try skip()
        if peek("}") {
            advance()
            return object
        }
        while index < text.endIndex {
            try skip()
            let key = try parseKey()
            try skip()
            try expect(":")
            let value = try parseValue()
            object[key] = value
            try skip()
            if peek(",") {
                advance()
                try skip()
                if peek("}") { advance(); break }
                continue
            }
            try expect("}")
            break
        }
        return object
    }

    mutating func parseArray() throws -> [Any] {
        try expect("[")
        var values: [Any] = []
        try skip()
        if peek("]") {
            advance()
            return values
        }
        while index < text.endIndex {
            values.append(try parseValue())
            try skip()
            if peek(",") {
                advance()
                try skip()
                if peek("]") { advance(); break }
                continue
            }
            try expect("]")
            break
        }
        return values
    }

    mutating func parseKey() throws -> String {
        try skip()
        if peek("\"") { return try parseString(quote: "\"") }
        if peek("'") { return try parseString(quote: "'") }
        let start = index
        while index < text.endIndex {
            let character = text[index]
            if character.isLetter || character.isNumber || character == "_" || character == "-" {
                advance()
            } else {
                break
            }
        }
        if start == index {
            throw AwakeFailure.usage("could not parse the agent config as JSON")
        }
        return String(text[start..<index])
    }

    mutating func parseString(quote: Character) throws -> String {
        try expect(quote)
        var value = ""
        while index < text.endIndex {
            let character = text[index]
            if character == "\\" {
                advance()
                guard index < text.endIndex else { break }
                value.append(text[index])
                advance()
                continue
            }
            if character == quote {
                advance()
                return value
            }
            value.append(character)
            advance()
        }
        throw AwakeFailure.usage("could not parse the agent config as JSON")
    }

    mutating func parseLiteral() throws -> Any {
        if take("true") { return true }
        if take("false") { return false }
        if take("null") { return NSNull() }
        throw AwakeFailure.usage("could not parse the agent config as JSON")
    }

    mutating func parseNumber() throws -> Any {
        let start = index
        if peek("-") { advance() }
        while index < text.endIndex && (text[index].isNumber || text[index] == ".") { advance() }
        let token = String(text[start..<index])
        if token.contains("."), let number = Double(token) { return number }
        if let number = Int(token) { return number }
        throw AwakeFailure.usage("could not parse the agent config as JSON")
    }

    mutating func take(_ word: String) -> Bool {
        let end = text.index(index, offsetBy: word.count, limitedBy: text.endIndex) ?? text.endIndex
        guard text[index..<end] == word else { return false }
        index = end
        return true
    }

    func peek(_ character: Character) -> Bool {
        index < text.endIndex && text[index] == character
    }

    mutating func expect(_ character: Character) throws {
        guard peek(character) else {
            throw AwakeFailure.usage("could not parse the agent config as JSON")
        }
        advance()
    }

    mutating func advance() {
        if index < text.endIndex {
            index = text.index(after: index)
        }
    }
}

private func resolve(_ home: URL, _ relative: String) -> URL {
    relative.split(separator: "/").reduce(home) { url, part in
        url.appendingPathComponent(String(part))
    }
}

private func fileExists(_ home: URL, _ relative: String) -> Bool {
    FileManager.default.fileExists(atPath: resolve(home, relative).path)
}

private func fileExists(_ path: String) -> Bool {
    FileManager.default.fileExists(atPath: path)
}

private func executableOnPath(_ name: String) -> Bool {
    guard let path = ProcessInfo.processInfo.environment["PATH"] else { return false }
    for directory in path.split(separator: ":") {
        let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(name).path
        if FileManager.default.isExecutableFile(atPath: candidate) {
            return true
        }
    }
    return false
}

private func setMode(_ url: URL, _ mode: mode_t) throws {
    let result = url.path.withCString { chmod($0, mode) }
    if result != 0 {
        throw AwakeFailure.usage("could not set permissions on \(url.path)")
    }
}
