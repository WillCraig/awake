// TRACKED PLACEHOLDER — do not ship. scripts/version.ts --write-swift stamps
// the git-derived version here before every real build; CI never commits the
// stamped file, and the version check fails if a binary still reports this.
public enum AwakeGeneratedVersion {
    public static let version = "0.0.0-unstamped"
    public static let buildNumber = "0"
}
