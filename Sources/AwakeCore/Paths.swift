import CPlatform
import Foundation

public struct ResolvedWatchPath: Equatable, Sendable {
    public var path: String
    public var exists: Bool
    public var isDirectory: Bool

    public init(path: String, exists: Bool, isDirectory: Bool) {
        self.path = path
        self.exists = exists
        self.isDirectory = isDirectory
    }
}

public struct AwakeLocations: Equatable, Sendable {
    public var directory: URL
    public var socketPath: String

    public init(directory: URL, socketPath: String) {
        self.directory = directory
        self.socketPath = socketPath
    }
}

public func defaultSupportDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    #if os(macOS)
    return home.appendingPathComponent("Library/Application Support/awake", isDirectory: true)
    #else
    return home.appendingPathComponent(".local/share/awake", isDirectory: true)
    #endif
}

public func resolveLocations(
    socketFlag: String?,
    environment: [String: String],
    home: URL = FileManager.default.homeDirectoryForCurrentUser
) -> AwakeLocations {
    let fallback = defaultSupportDirectory(home: home)
    let envSocket = environment["AWAKE_SOCKET"]
    let envDir = environment["AWAKE_STATE_DIR"]
    let chosenSocket = socketFlag ?? envSocket
    if let envDir {
        let directory = URL(fileURLWithPath: envDir, isDirectory: true)
        let socket = chosenSocket ?? directory.appendingPathComponent("awake.sock").path
        return AwakeLocations(directory: directory, socketPath: socket)
    }
    if let chosenSocket {
        let directory = URL(fileURLWithPath: chosenSocket).deletingLastPathComponent()
        return AwakeLocations(directory: directory, socketPath: chosenSocket)
    }
    return AwakeLocations(
        directory: fallback,
        socketPath: fallback.appendingPathComponent("awake.sock").path
    )
}

public func resolveWatchPath(
    _ raw: String,
    cwd: String = FileManager.default.currentDirectoryPath,
    home: String = FileManager.default.homeDirectoryForCurrentUser.path
) throws -> ResolvedWatchPath {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
        throw AwakeFailure.policy("path is empty", code: "policy_refused")
    }
    let expanded = expandTilde(trimmed, home: home)
    let absolute: String
    if expanded.hasPrefix("/") {
        absolute = expanded
    } else {
        absolute = URL(fileURLWithPath: cwd).appendingPathComponent(expanded).path
    }

    let resolved = try canonicalize(absolute)
    let homeResolved = canonicalPath(home) ?? home
    if resolved.path == "/" || resolved.path == homeResolved {
        throw AwakeFailure.policy("refusing to watch \(resolved.path)", code: "policy_refused")
    }
    if resolved.exists && resolved.isDirectory {
        let count = try countEntries(at: resolved.path, maxDepth: 2, limit: 200)
        if count > 200 {
            throw AwakeFailure.policy("directory has \(count) entries; the limit is 200", code: "policy_refused")
        }
    }
    if resolved.exists && !resolved.readable {
        throw AwakeFailure.policy("cannot read \(resolved.path)", code: "file_unreadable")
    }
    return ResolvedWatchPath(path: resolved.path, exists: resolved.exists, isDirectory: resolved.isDirectory)
}

private struct Canon {
    var path: String
    var exists: Bool
    var isDirectory: Bool
    var readable: Bool
}

private func expandTilde(_ path: String, home: String) -> String {
    if path == "~" { return home }
    if path.hasPrefix("~/") {
        return home + path.dropFirst(1)
    }
    return path
}

/// `realpath(3)`. On macOS this keeps `/private/tmp` when `/tmp` is a symlink.
/// Foundation's `resolvingSymlinksInPath()` strips that prefix, so watch paths
/// must not go through it or they stop matching vnode and stat paths.
public func canonicalPath(_ path: String) -> String? {
    guard let cString = awake_realpath(path) else { return nil }
    defer { free(cString) }
    return String(cString: cString)
}

/// Existing path via `realpath`, or the realpath of the parent plus the final component when the file is not there yet.
public func realpathWatchPath(_ path: String) -> String {
    if let existing = canonicalPath(path) {
        return existing
    }
    let url = URL(fileURLWithPath: path)
    let name = url.lastPathComponent
    guard !name.isEmpty, name != "/", name != ".", let parent = canonicalPath(url.deletingLastPathComponent().path) else {
        return path
    }
    return parent == "/" ? "/\(name)" : "\(parent)/\(name)"
}

private func canonicalize(_ path: String) throws -> Canon {
    if let resolved = canonicalPath(path) {
        let info = statPath(resolved)
        return Canon(path: resolved, exists: true, isDirectory: info.isDirectory, readable: info.readable)
    }
    let joined = realpathWatchPath(path)
    if joined == path, canonicalPath(URL(fileURLWithPath: path).deletingLastPathComponent().path) == nil {
        throw AwakeFailure.policy("path does not resolve", code: "policy_refused")
    }
    return Canon(path: joined, exists: false, isDirectory: false, readable: true)
}

private struct StatInfo {
    var exists: Bool
    var readable: Bool
    var isDirectory: Bool
    var size: Int64
    var mtime: TimeInterval
}

private func statPath(_ path: String) -> StatInfo {
    var exists: Int32 = 0
    var readable: Int32 = 1
    var isDir: Int32 = 0
    var size: Int64 = 0
    var sec: Int64 = 0
    var nsec: Int64 = 0
    _ = path.withCString { cString in
        awake_stat(cString, &exists, &readable, &isDir, &size, &sec, &nsec)
    }
    let mtime = TimeInterval(sec) + TimeInterval(nsec) / 1_000_000_000
    return StatInfo(
        exists: exists != 0,
        readable: readable != 0,
        isDirectory: isDir != 0,
        size: size,
        mtime: mtime
    )
}

private func countEntries(at path: String, maxDepth: Int, limit: Int) throws -> Int {
    let root = URL(fileURLWithPath: path, isDirectory: true)
    var count = 0
    var stack: [(URL, Int)] = [(root, 0)]
    while let (url, depth) = stack.popLast() {
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            )
        } catch {
            throw AwakeFailure.policy("cannot read \(url.path)", code: "file_unreadable")
        }
        for child in children {
            count += 1
            if count > limit { return count }
            let isDirectory = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory && depth + 1 < maxDepth {
                stack.append((child, depth + 1))
            }
        }
    }
    return count
}

public func posixModeBits(_ path: String) -> Int {
    path.withCString { Int(awake_mode_bits($0)) }
}

public final class WatchedFileProber: FileProber, @unchecked Sendable {
    private let lock = NSLock()
    private var ticks: [String: UInt64] = [:]

    public init() {}

    public func noteEvent(path: String) {
        lock.lock()
        ticks[path, default: 0] &+= 1
        lock.unlock()
    }

    public func probe(path: String) -> FileProbe {
        lock.lock()
        let tick = ticks[path] ?? 0
        lock.unlock()
        return probePath(path, eventTick: tick)
    }
}

public func probePath(_ path: String, eventTick: UInt64 = 0) -> FileProbe {
    let path = realpathWatchPath(path)
    let companions = downloadCompanions(for: path)
    let final = statPath(companions.finalPath)
    if final.exists && !final.readable {
        return FileProbe(readable: false, exists: true, isDirectory: final.isDirectory, eventTick: eventTick)
    }
    var partialExists = false
    var partialSize: Int64 = 0
    var partialMtime: TimeInterval = 0
    for partial in companions.partialPaths where partial != companions.finalPath {
        let info = statPath(partial)
        if info.exists && !info.readable {
            return FileProbe(readable: false, exists: true, eventTick: eventTick)
        }
        if info.exists {
            partialExists = true
            partialSize = info.size
            partialMtime = info.mtime
        }
    }
    if final.isDirectory && final.exists {
        let signature = directorySignature(companions.finalPath)
        if !signature.readable {
            return FileProbe(readable: false, exists: true, isDirectory: true, eventTick: eventTick)
        }
        return FileProbe(
            readable: true,
            exists: true,
            isDirectory: true,
            size: signature.size,
            mtime: signature.mtime,
            eventTick: eventTick
        )
    }
    return FileProbe(
        readable: true,
        exists: final.exists,
        isDirectory: false,
        size: final.size,
        mtime: final.mtime,
        partialExists: partialExists,
        partialSize: partialSize,
        partialMtime: partialMtime,
        eventTick: eventTick
    )
}

private func directorySignature(_ path: String) -> (readable: Bool, size: Int64, mtime: TimeInterval) {
    let root = URL(fileURLWithPath: path, isDirectory: true)
    var count: Int64 = 0
    var newest: TimeInterval = 0
    var stack: [(URL, Int)] = [(root, 0)]
    while let (url, depth) = stack.popLast() {
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
        } catch {
            return (false, 0, 0)
        }
        for child in children {
            count += 1
            let info = statPath(realpathWatchPath(child.path))
            if info.mtime > newest { newest = info.mtime }
            if info.isDirectory && depth + 1 < 2 {
                stack.append((child, depth + 1))
            }
        }
    }
    return (true, count, newest)
}
