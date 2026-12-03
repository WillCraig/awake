import AwakeCore
import Foundation

/// Persists menu bar preferences. Uses `UserDefaults.standard` by default, or an
/// isolated suite name when `--defaults-suite` / `AWAKE_DEFAULTS_SUITE` is set so
/// tests never mutate `~/Library/Preferences/com.willcraig.awake.plist`.
public final class MenuPreferences: @unchecked Sendable {
    public static let keepDisplayAwakeKey = "keepDisplayAwake"
    public static let defaultKeepDisplayAwake = true

    private let lock = NSLock()
    private let defaults: UserDefaults
    public let suiteName: String?

    public init(suiteName: String? = nil) {
        let trimmed = suiteName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty, let suite = UserDefaults(suiteName: trimmed) {
            self.defaults = suite
            self.suiteName = trimmed
        } else {
            self.defaults = .standard
            self.suiteName = nil
        }
    }

    public init(defaults: UserDefaults, suiteName: String? = nil) {
        self.defaults = defaults
        self.suiteName = suiteName
    }

    public var keepDisplayAwake: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            if let value = defaults.object(forKey: Self.keepDisplayAwakeKey) as? Bool {
                return value
            }
            return Self.defaultKeepDisplayAwake
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue, forKey: Self.keepDisplayAwakeKey)
        }
    }

    /// Clears Awake's managed preference keys so first-run defaults apply cleanly.
    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: Self.keepDisplayAwakeKey)
        if let suiteName {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }
}

/// Launch arguments and environment overrides for `AwakeMenuBar`, allowing UI
/// tests and local smoke runs to isolate socket, state directory, preferences,
/// and animation behavior without touching user state.
public struct MenuLaunchOptions: Equatable, Sendable {
    public var socketPath: String?
    public var stateDirectory: String?
    public var defaultsSuite: String?
    public var resetPreferences: Bool
    public var disableAnimations: Bool
    public var uiTesting: Bool

    public init(
        socketPath: String? = nil,
        stateDirectory: String? = nil,
        defaultsSuite: String? = nil,
        resetPreferences: Bool = false,
        disableAnimations: Bool = false,
        uiTesting: Bool = false
    ) {
        self.socketPath = socketPath
        self.stateDirectory = stateDirectory
        self.defaultsSuite = defaultsSuite
        self.resetPreferences = resetPreferences
        self.disableAnimations = disableAnimations
        self.uiTesting = uiTesting
    }

    /// Faster polling during UI tests so menu rows update without sleeps.
    public var pollInterval: TimeInterval {
        uiTesting ? 0.25 : 1.0
    }

    /// Normal operation polls every other pulse; UI tests poll every pulse.
    public var pollEveryPulses: Int {
        uiTesting ? 1 : 2
    }

    public static func parse(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> MenuLaunchOptions {
        var options = MenuLaunchOptions()
        if let envSuite = environment["AWAKE_DEFAULTS_SUITE"], !envSuite.isEmpty {
            options.defaultsSuite = envSuite
        }
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--socket":
                if index + 1 < arguments.count {
                    options.socketPath = arguments[index + 1]
                    index += 1
                }
            case "--state-dir":
                if index + 1 < arguments.count {
                    options.stateDirectory = arguments[index + 1]
                    index += 1
                }
            case "--defaults-suite":
                if index + 1 < arguments.count {
                    options.defaultsSuite = arguments[index + 1]
                    index += 1
                }
            case "--reset-preferences":
                options.resetPreferences = true
            case "--disable-animations":
                options.disableAnimations = true
            case "--uitesting":
                options.uiTesting = true
                options.disableAnimations = true
            default:
                break
            }
            index += 1
        }
        return options
    }

    public func resolvedLocations(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AwakeLocations {
        var merged = environment
        if let stateDirectory, !stateDirectory.isEmpty {
            merged["AWAKE_STATE_DIR"] = stateDirectory
        }
        return resolveLocations(socketFlag: socketPath, environment: merged, home: home)
    }
}
