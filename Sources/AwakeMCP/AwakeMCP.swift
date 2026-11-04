import AwakeCore

/// M3 fills this target with the stdio MCP server. The tool names are fixed
/// by the plan so the skill and the server cannot drift apart later.
public enum AwakeMCP {
    public static let toolNames = ["create_hold", "release_hold", "renew_hold", "get_status"]
    public static let milestone = "M3"
}
