import CPlatform
import Foundation

public enum Policy {
    public static let version = 1
    public static let productVersion = AwakeGeneratedVersion.version
    public static let buildNumber = AwakeGeneratedVersion.buildNumber
    public static let absoluteMaxSeconds = 12 * 60 * 60
    public static let defaultHardMaxSeconds = 2 * 60 * 60
    public static let defaultLeaseSeconds = 60
    public static let defaultSettleSeconds = 30
    public static let minSettleSeconds = 5
    public static let maxSettleSeconds = 600
    public static let disappearGraceSeconds = 10
    public static let detailsLimit = 128
    public static let assertionName = "awake"
    public static let bundleIdentifier = "com.willcraig.awake"
    public static let partialSuffixes = [".crdownload", ".download", ".part", ".opdownload"]
}

public struct AwakeTime: Equatable, Sendable {
    public var wall: Date
    public var monotonic: TimeInterval
    public var timeZone: TimeZone

    public init(wall: Date, monotonic: TimeInterval, timeZone: TimeZone) {
        self.wall = wall
        self.monotonic = monotonic
        self.timeZone = timeZone
    }
}

public protocol AwakeClock: Sendable {
    func now() -> AwakeTime
}

public struct SystemClock: AwakeClock {
    public init() {}

    public func now() -> AwakeTime {
        AwakeTime(
            wall: Date(),
            monotonic: awake_monotonic_seconds(),
            timeZone: .current
        )
    }
}

public final class ManualClock: AwakeClock, @unchecked Sendable {
    public var time: AwakeTime

    public init(_ time: AwakeTime) {
        self.time = time
    }

    public func now() -> AwakeTime { time }

    public func advance(_ seconds: TimeInterval) {
        time.wall = time.wall.addingTimeInterval(seconds)
        time.monotonic += seconds
    }

    public func setWall(_ wall: Date) {
        time.wall = wall
    }
}

public struct AwakeFailure: Error, Equatable, Sendable, CustomStringConvertible {
    public var code: String
    public var message: String
    public var exitCode: Int32

    public init(code: String, message: String, exitCode: Int32) {
        self.code = code
        self.message = message
        self.exitCode = exitCode
    }

    public var description: String { message }

    public static func usage(_ message: String) -> AwakeFailure {
        AwakeFailure(code: "usage", message: message, exitCode: 1)
    }

    public static func daemonUnavailable(_ message: String) -> AwakeFailure {
        AwakeFailure(code: "daemon_unavailable", message: message, exitCode: 2)
    }

    public static func holdNotFound(_ message: String) -> AwakeFailure {
        AwakeFailure(code: "hold_not_found", message: message, exitCode: 3)
    }

    public static func policy(_ message: String, code: String = "policy_refused") -> AwakeFailure {
        AwakeFailure(code: code, message: message, exitCode: 4)
    }

    public static func assertionFailed(_ message: String) -> AwakeFailure {
        AwakeFailure(code: "assertion_failed", message: message, exitCode: 5)
    }
}

public enum JSONCoding {
    public static let timeZoneKey = CodingUserInfoKey(rawValue: "awake.timeZone")!
}

public enum ISOOffset {
    public static func format(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = timeZone.secondsFromGMT(for: date)
        let sign = offset >= 0 ? "+" : "-"
        let absolute = abs(offset)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d%@%02d:%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0,
            parts.second ?? 0,
            sign,
            absolute / 3600,
            (absolute % 3600) / 60
        )
    }

    public static func parse(_ string: String) -> Date? {
        let pattern = #"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:\d{2})$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(string.startIndex..., in: string)
        guard let match = regex.firstMatch(in: string, range: range) else { return nil }
        func piece(_ index: Int) -> String? {
            let r = match.range(at: index)
            guard r.location != NSNotFound, let swift = Range(r, in: string) else { return nil }
            return String(string[swift])
        }
        guard
            let year = piece(1).flatMap(Int.init),
            let month = piece(2).flatMap(Int.init),
            let day = piece(3).flatMap(Int.init),
            let hour = piece(4).flatMap(Int.init),
            let minute = piece(5).flatMap(Int.init),
            let second = piece(6).flatMap(Int.init),
            let zone = piece(8)
        else { return nil }

        let offset: Int
        if zone == "Z" {
            offset = 0
        } else {
            let sign: Int = zone.hasPrefix("-") ? -1 : 1
            let body = zone.dropFirst()
            let bits = body.split(separator: ":")
            guard bits.count == 2, let zh = Int(bits[0]), let zm = Int(bits[1]) else { return nil }
            offset = sign * (zh * 3600 + zm * 60)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offset) ?? .gmt
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = hour
        parts.minute = minute
        parts.second = second
        guard let date = calendar.date(from: parts) else { return nil }
        if let fraction = piece(7), !fraction.isEmpty {
            let padded = fraction.padding(toLength: 9, withPad: "0", startingAt: 0)
            if let nanos = Int(padded.prefix(9)) {
                return date.addingTimeInterval(TimeInterval(nanos) / 1_000_000_000)
            }
        }
        return date
    }
}

public func formatProcessStart(sec: Int64, usec: Int64) -> String {
    String(format: "%lld.%06lld", sec, usec)
}

public func processName(from path: String) -> String {
    let name = URL(fileURLWithPath: path).lastPathComponent
    return name.isEmpty ? "unknown" : name
}

func encoderTimeZone(_ encoder: Encoder) -> TimeZone {
    encoder.userInfo[JSONCoding.timeZoneKey] as? TimeZone ?? .current
}

func makeEncoder(timeZone: TimeZone) -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.userInfo[JSONCoding.timeZoneKey] = timeZone
    return encoder
}

func makeDecoder() -> JSONDecoder {
    JSONDecoder()
}
