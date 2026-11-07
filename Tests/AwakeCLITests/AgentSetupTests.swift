import Foundation
import Testing
@testable import awake

@Test func parsesMCPAndSetup() throws {
    #expect(try Awake.parseAsRoot(["mcp"]) is MCPCommand)
    let setup = try #require(try Awake.parseAsRoot(["setup", "--dry-run", "--client", "cursor", "--uninstall"]) as? Setup)
    #expect(setup.dryRun)
    #expect(setup.uninstall)
    #expect(setup.client == ["cursor"])
}

@Test func setupWritesOnlyUnderTheTempHome() throws {
    let home = temporaryHome()
    defer { remove(home) }
    let outside = FileManager.default.temporaryDirectory.appendingPathComponent("awake-outside-\(UUID().uuidString)")
    try Data("keep\n".utf8).write(to: outside)
    defer { remove(outside) }
    let before = try Data(contentsOf: outside)

    let report = try runAgentSetup(
        home: home,
        clientNames: ["cursor", "claude-desktop", "claude-code", "codex", "hermes", "openclaw"],
        dryRun: false,
        uninstall: false,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: "skill body\n",
        probeApplications: false
    )
    #expect(report.contains(home.path))
    #expect(!report.contains("No supported agent clients"))
    #expect(try Data(contentsOf: outside) == before)

    let cursor = try String(contentsOf: resolveTest(home, ".cursor/mcp.json"), encoding: .utf8)
    let cursorJSON = try JSONSerialization.jsonObject(with: Data(cursor.utf8)) as? [String: Any]
    let servers = cursorJSON?["mcpServers"] as? [String: Any]
    let awake = servers?["awake"] as? [String: Any]
    #expect(awake?["command"] as? String == "/Applications/Awake.app/Contents/MacOS/awake")
    #expect(awake?["args"] as? [String] == ["mcp"])

    let desktop = resolveTest(home, "Library/Application Support/Claude/claude_desktop_config.json")
    #expect(FileManager.default.fileExists(atPath: desktop.path))
    #expect(FileManager.default.fileExists(atPath: resolveTest(home, ".claude/skills/awake/SKILL.md").path))
    #expect(FileManager.default.fileExists(atPath: resolveTest(home, ".hermes/skills/awake/SKILL.md").path))
    #expect(FileManager.default.fileExists(atPath: resolveTest(home, ".openclaw/skills/awake/SKILL.md").path))
    #expect(FileManager.default.fileExists(atPath: resolveTest(home, ".codex/skills/awake/SKILL.md").path))
    let toml = try String(contentsOf: resolveTest(home, ".codex/config.toml"), encoding: .utf8)
    #expect(toml.contains("[mcp_servers.awake]"))
    #expect(toml.contains("args = [\"mcp\"]"))
}

@Test func setupPreservesOtherEntriesAndIsIdempotent() throws {
    let home = temporaryHome()
    defer { remove(home) }
    let cursor = resolveTest(home, ".cursor/mcp.json")
    try FileManager.default.createDirectory(at: cursor.deletingLastPathComponent(), withIntermediateDirectories: true)
    let original = """
    {
      "mcpServers": {
        "other": { "command": "echo", "args": ["hi"] }
      }
    }
    """
    try Data(original.utf8).write(to: cursor)

    _ = try runAgentSetup(
        home: home,
        clientNames: ["cursor"],
        dryRun: false,
        uninstall: false,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: "skill\n",
        probeApplications: false
    )
    let merged = try json(cursor)
    let servers = try #require(merged["mcpServers"] as? [String: Any])
    #expect(servers["other"] != nil)
    #expect(servers["awake"] != nil)
    #expect(FileManager.default.fileExists(atPath: cursor.appendingPathExtension("bak").path))

    let again = try runAgentSetup(
        home: home,
        clientNames: ["cursor"],
        dryRun: false,
        uninstall: false,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: "skill\n",
        probeApplications: false
    )
    #expect(again.contains("unchanged"))
    let backups = try FileManager.default.contentsOfDirectory(at: cursor.deletingLastPathComponent(), includingPropertiesForKeys: nil)
    #expect(backups.filter { $0.lastPathComponent.contains(".bak") }.count == 1)

    _ = try runAgentSetup(
        home: home,
        clientNames: ["cursor"],
        dryRun: false,
        uninstall: true,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: "skill\n",
        probeApplications: false
    )
    let after = try json(cursor)
    let remaining = try #require(after["mcpServers"] as? [String: Any])
    #expect(remaining["awake"] == nil)
    #expect(remaining["other"] != nil)
}

@Test func dryRunWritesNothing() throws {
    let home = temporaryHome()
    defer { remove(home) }
    let report = try runAgentSetup(
        home: home,
        clientNames: ["cursor"],
        dryRun: true,
        uninstall: false,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: "skill\n",
        probeApplications: false
    )
    #expect(report.contains("would write"))
    #expect(report.contains("mcpServers"))
    #expect(!FileManager.default.fileExists(atPath: resolveTest(home, ".cursor/mcp.json").path))
}

@Test func hermesAndOpenClawKeepNeighborServers() throws {
    let home = temporaryHome()
    defer { remove(home) }
    let hermes = resolveTest(home, ".hermes/config.yaml")
    try FileManager.default.createDirectory(at: hermes.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("# keep me\nmodel: local\nmcp_servers:\n  docs:\n    command: \"uvx\"\n".utf8).write(to: hermes)

    let openclaw = resolveTest(home, ".openclaw/openclaw.json")
    try FileManager.default.createDirectory(at: openclaw.deletingLastPathComponent(), withIntermediateDirectories: true)
    let json5 = """
    {
      // workspace stays
      agents: { defaults: { workspace: "~/.openclaw/workspace" } },
      mcp: {
        servers: {
          docs: { command: "uvx", args: ["mcp-server-fetch"], },
        },
      },
    }
    """
    try Data(json5.utf8).write(to: openclaw)

    _ = try runAgentSetup(
        home: home,
        clientNames: ["hermes", "openclaw"],
        dryRun: false,
        uninstall: false,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: "skill body\n",
        probeApplications: false
    )
    let yaml = try String(contentsOf: hermes, encoding: .utf8)
    #expect(yaml.contains("# keep me"))
    #expect(yaml.contains("model: local"))
    #expect(yaml.contains("docs:"))
    #expect(yaml.contains("command: \"uvx\""))
    #expect(yaml.contains("awake:"))
    #expect(yaml.contains("- mcp"))

    let decoded = try json(openclaw)
    let agents = try #require(decoded["agents"] as? [String: Any])
    #expect(agents["defaults"] != nil)
    let servers = try #require((decoded["mcp"] as? [String: Any])?["servers"] as? [String: Any])
    #expect(servers["docs"] != nil)
    #expect(servers["awake"] != nil)
    #expect(try String(contentsOf: resolveTest(home, ".openclaw/skills/awake/SKILL.md"), encoding: .utf8) == "skill body\n")
}

@Test func codexTomlKeepsOtherServers() throws {
    let home = temporaryHome()
    defer { remove(home) }
    let config = resolveTest(home, ".codex/config.toml")
    try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("model = \"gpt\"\n\n[mcp_servers.docs]\ncommand = \"uvx\"\n".utf8).write(to: config)
    _ = try runAgentSetup(
        home: home,
        clientNames: ["codex"],
        dryRun: false,
        uninstall: false,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: "skill\n",
        probeApplications: false
    )
    let toml = try String(contentsOf: config, encoding: .utf8)
    #expect(toml.contains("model = \"gpt\""))
    #expect(toml.contains("[mcp_servers.docs]"))
    #expect(toml.contains("[mcp_servers.awake]"))
    #expect(toml.contains("command = \"/Applications/Awake.app/Contents/MacOS/awake\""))
}

@Test func detectsOnlyClientsPresentUnderHome() throws {
    let home = temporaryHome()
    defer { remove(home) }
    try FileManager.default.createDirectory(at: resolveTest(home, ".cursor"), withIntermediateDirectories: true)
    let report = try runAgentSetup(
        home: home,
        clientNames: [],
        dryRun: true,
        uninstall: false,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: "skill\n",
        probeApplications: false
    )
    #expect(report.contains(".cursor/mcp.json"))
    #expect(!report.contains("claude_desktop_config.json"))
    #expect(!report.contains(".hermes/config.yaml"))
}

private func temporaryHome() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("awake-home-\(UUID().uuidString)", isDirectory: true)
}

private func remove(_ url: URL) {
    try? FileManager.default.removeItem(at: url)
}

private func resolveTest(_ home: URL, _ relative: String) -> URL {
    relative.split(separator: "/").reduce(home) { url, part in
        url.appendingPathComponent(String(part))
    }
}

private func json(_ url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}
