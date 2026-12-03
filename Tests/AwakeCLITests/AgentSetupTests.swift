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
    #expect(try String(contentsOf: resolveTest(home, ".cursor/skills/awake/SKILL.md"), encoding: .utf8) == "skill body\n")
    #expect(try String(contentsOf: resolveTest(home, "Library/Application Support/Claude/skills/awake/SKILL.md"), encoding: .utf8) == "skill body\n")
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
    #expect(report.contains(resolveTest(home, ".cursor/skills/awake/SKILL.md").path))
    #expect(!FileManager.default.fileExists(atPath: resolveTest(home, ".cursor/mcp.json").path))
    #expect(!FileManager.default.fileExists(atPath: resolveTest(home, ".cursor/skills/awake/SKILL.md").path))
}

@Test func setupCopiesCursorAndClaudeDesktopSkills() throws {
    let home = temporaryHome()
    defer { remove(home) }
    let skill = "skill body\n"
    let report = try runAgentSetup(
        home: home,
        clientNames: ["cursor", "claude-desktop"],
        dryRun: false,
        uninstall: false,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: skill,
        probeApplications: false
    )
    let cursorSkill = resolveTest(home, ".cursor/skills/awake/SKILL.md")
    let desktopSkill = resolveTest(home, "Library/Application Support/Claude/skills/awake/SKILL.md")
    #expect(try String(contentsOf: cursorSkill, encoding: .utf8) == skill)
    #expect(try String(contentsOf: desktopSkill, encoding: .utf8) == skill)
    #expect(report.contains("wrote \(cursorSkill.path)"))
    #expect(report.contains("wrote \(desktopSkill.path)"))
    #expect(FileManager.default.fileExists(atPath: resolveTest(home, ".cursor/mcp.json").path))
    #expect(FileManager.default.fileExists(atPath: resolveTest(home, "Library/Application Support/Claude/claude_desktop_config.json").path))

    let again = try runAgentSetup(
        home: home,
        clientNames: ["cursor", "claude-desktop"],
        dryRun: false,
        uninstall: false,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: skill,
        probeApplications: false
    )
    #expect(again.contains("\(cursorSkill.path)\nunchanged"))
    #expect(again.contains("\(desktopSkill.path)\nunchanged"))

    _ = try runAgentSetup(
        home: home,
        clientNames: ["cursor", "claude-desktop"],
        dryRun: false,
        uninstall: true,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: skill,
        probeApplications: false
    )
    #expect(!FileManager.default.fileExists(atPath: cursorSkill.path))
    #expect(!FileManager.default.fileExists(atPath: desktopSkill.path))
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

@Test func uninstallLeavesConfigsWithoutAwakeUntouched() throws {
    let home = temporaryHome()
    defer { remove(home) }
    let fixtures = [
        (
            "Library/Application Support/Claude/claude_desktop_config.json",
            "{\n  \"preferences\": {\"theme\": \"dark\"},\n  \"mcpServers\": {\n    \"other\": {\"command\": \"echo\", \"args\": [\"hi\"]}\n  }\n}\n"
        ),
        (
            ".claude.json",
            "{\"numStartups\":12,\"mcpServers\":{\"docs\":{\"command\":\"uvx\",\"args\":[\"mcp\"]}}}\n"
        ),
        (
            ".cursor/mcp.json",
            "{\n    \"mcpServers\": {\n        \"zebra\": { \"command\": \"z\" },\n        \"alpha\": { \"command\": \"echo\", \"args\": [\"stay awake\"] }\n    }\n}"
        ),
        (
            ".codex/config.toml",
            "model = \"gpt\"\n\n[mcp_servers.docs]\ncommand = \"uvx\""
        ),
        (
            ".hermes/config.yaml",
            "# keep me\nmodel: local\nmcp_servers:\n  docs:\n    command: \"uvx\""
        ),
        (
            ".openclaw/openclaw.json",
            "{\n    // not the awake server\n    mcp: { servers: { docs: { command: \"uvx\", args: [\"mcp-server-fetch\"], }, }, },\n}\n"
        ),
    ]
    var originals: [String: Data] = [:]
    for (relative, contents) in fixtures {
        let url = resolveTest(home, relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(contents.utf8)
        try data.write(to: url)
        originals[relative] = data
    }

    let report = try runAgentSetup(
        home: home,
        clientNames: ["claude-desktop", "claude-code", "cursor", "codex", "hermes", "openclaw"],
        dryRun: false,
        uninstall: true,
        command: "/Applications/Awake.app/Contents/MacOS/awake",
        skill: "skill\n",
        probeApplications: false
    )
    #expect(!report.contains("wrote "))
    #expect(!report.contains("would write"))

    for (relative, original) in originals {
        let url = resolveTest(home, relative)
        let after = try Data(contentsOf: url)
        #expect(after == original)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("bak").path))
    }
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

@Test func defaultMCPCommandPrefersInvokingAppBundleOverApplications() {
    let freshlyBuilt = "/tmp/build/Awake.app/Contents/MacOS/awake"
    let installed = "/Applications/Awake.app/Contents/MacOS/awake"
    let chosen = defaultMCPCommand(
        argv0: freshlyBuilt,
        currentDirectory: "/tmp",
        environment: [:],
        applicationsBinary: installed,
        isExecutable: { $0 == freshlyBuilt || $0 == installed }
    )
    #expect(chosen == freshlyBuilt)

    let devBinary = "/tmp/repo/.build/debug/awake"
    let fallbackToInstalled = defaultMCPCommand(
        argv0: devBinary,
        currentDirectory: "/tmp",
        environment: [:],
        applicationsBinary: installed,
        isExecutable: { $0 == devBinary || $0 == installed }
    )
    #expect(fallbackToInstalled == installed)

    let devOnly = defaultMCPCommand(
        argv0: devBinary,
        currentDirectory: "/tmp",
        environment: [:],
        applicationsBinary: installed,
        isExecutable: { $0 == devBinary }
    )
    #expect(devOnly == devBinary)
}

@Test func setupResolvesSymlinkedBundleAndBundledSkill() throws {
    let root = temporaryHome()
    defer { remove(root) }
    let app = root.appendingPathComponent("Fresh/Awake.app", isDirectory: true)
    let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
    let skillDir = app.appendingPathComponent("Contents/Resources/skills/awake", isDirectory: true)
    let binDir = root.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

    let bundledBinary = macOS.appendingPathComponent("awake")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: bundledBinary)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundledBinary.path)

    let skillText = "# bundled skill\n"
    try Data(skillText.utf8).write(to: skillDir.appendingPathComponent("SKILL.md"))

    let symlink = binDir.appendingPathComponent("awake")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: bundledBinary)

    let commandFromSymlink = defaultMCPCommand(
        argv0: symlink.path,
        currentDirectory: "/tmp",
        environment: [:],
        applicationsBinary: "/Applications/Awake.app/Contents/MacOS/awake"
    )
    #expect(commandFromSymlink.hasSuffix("/Fresh/Awake.app/Contents/MacOS/awake"))

    let commandFromPath = defaultMCPCommand(
        argv0: "awake",
        currentDirectory: "/tmp",
        environment: ["PATH": binDir.path],
        applicationsBinary: "/Applications/Awake.app/Contents/MacOS/awake"
    )
    #expect(commandFromPath.hasSuffix("/Fresh/Awake.app/Contents/MacOS/awake"))

    let loadedSkill = try loadBundledSkill(
        argv0: "awake",
        currentDirectory: "/tmp",
        environment: ["PATH": binDir.path],
        applicationsSkillPath: root.appendingPathComponent("nonexistent/SKILL.md").path
    )
    #expect(loadedSkill == skillText)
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
