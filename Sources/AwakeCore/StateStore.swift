import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct StateDocument: Codable {
    var version: Int
    var holds: [Hold]
}

public final class StateStore: @unchecked Sendable {
    public let directory: URL
    public let fileURL: URL

    public init(directory: URL) throws {
        self.directory = directory
        fileURL = directory.appendingPathComponent("state.json")
        let existed = FileManager.default.fileExists(atPath: directory.path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !existed {
            try posixChmod(directory.path, 0o700)
        }
    }

    public func load(now: Date) -> [Hold] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: fileURL)
            let document = try makeDecoder().decode(StateDocument.self, from: data)
            if document.version != Policy.version {
                throw AwakeFailure.usage("state version \(document.version)")
            }
            return document.holds
        } catch {
            let stamp = Int(now.timeIntervalSince1970 * 1000)
            let broken = directory.appendingPathComponent("state.json.broken-\(stamp)")
            try? FileManager.default.moveItem(at: fileURL, to: broken)
            return []
        }
    }

    public func save(_ holds: [Hold], timeZone: TimeZone) throws {
        let kept = holds.filter { $0.state == .active || $0.state == .waiting || $0.state == .degraded }
        let data = try makeEncoder(timeZone: timeZone).encode(StateDocument(version: Policy.version, holds: kept))
        let temp = directory.appendingPathComponent(".state.json.tmp-\(ProcessInfo.processInfo.processIdentifier)")
        try writeReplacing(data: data, temporary: temp, destination: fileURL, mode: 0o600)
        try posixChmod(fileURL.path, 0o600)
        try fsyncPath(directory.path)
    }
}

func posixChmod(_ path: String, _ mode: Int) throws {
    let rc = path.withCString { chmod($0, mode_t(mode)) }
    if rc != 0 {
        throw AwakeFailure.usage("chmod \(path) failed")
    }
}

func fsyncPath(_ path: String) throws {
    let fd = path.withCString { open($0, O_RDONLY) }
    if fd < 0 { return }
    defer { close(fd) }
    _ = fsync(fd)
}

private func writeReplacing(data: Data, temporary: URL, destination: URL, mode: Int) throws {
    if FileManager.default.fileExists(atPath: temporary.path) {
        try? FileManager.default.removeItem(at: temporary)
    }
    let fd = temporary.path.withCString { open($0, O_WRONLY | O_CREAT | O_TRUNC, mode_t(mode)) }
    if fd < 0 {
        throw AwakeFailure.usage("could not write \(temporary.path)")
    }
    var failed = false
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var written = 0
        while written < data.count {
            let n = write(fd, base.advanced(by: written), data.count - written)
            if n < 0 {
                failed = true
                return
            }
            written += n
        }
    }
    if fsync(fd) != 0 { failed = true }
    close(fd)
    if failed {
        throw AwakeFailure.usage("could not write \(temporary.path)")
    }
    let renamed = temporary.path.withCString { oldPath in
        destination.path.withCString { newPath in
            rename(oldPath, newPath)
        }
    }
    if renamed != 0 {
        throw AwakeFailure.usage("could not replace \(destination.path)")
    }
}
