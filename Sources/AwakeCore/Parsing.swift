import Foundation

public func parseDuration(_ raw: String) throws -> Int {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty {
        throw AwakeFailure.usage("duration is empty")
    }
    let units: [Character: Int] = ["h": 3600, "m": 60, "s": 1]
    let order: [Character] = ["h", "m", "s"]
    var index = text.startIndex
    var lastRank = -1
    var total = 0
    var sawUnit = false
    while index < text.endIndex {
        guard text[index].isNumber else {
            throw AwakeFailure.usage("duration \(raw) needs units, like 2h, 90m, 1h30m, or 45s")
        }
        var value = 0
        while index < text.endIndex, text[index].isNumber {
            let digit = Int(String(text[index])) ?? 0
            if value > (Int.max - digit) / 10 {
                throw AwakeFailure.usage("duration \(raw) is too large")
            }
            value = value * 10 + digit
            index = text.index(after: index)
        }
        guard index < text.endIndex, let factor = units[text[index]] else {
            throw AwakeFailure.usage("bare numbers are not a duration; use 2h, 90m, or 45s")
        }
        let unit = text[index]
        guard let rank = order.firstIndex(of: unit), rank > lastRank else {
            throw AwakeFailure.usage("duration units must be hours, then minutes, then seconds")
        }
        lastRank = rank
        index = text.index(after: index)
        if value > Int.max / factor {
            throw AwakeFailure.usage("duration \(raw) is too large")
        }
        total += value * factor
        sawUnit = true
    }
    if !sawUnit || total <= 0 {
        throw AwakeFailure.usage("duration must be greater than 0")
    }
    return total
}

public struct UntilParse: Equatable, Sendable {
    public var date: Date
    public var rolledToNextDay: Bool

    public init(date: Date, rolledToNextDay: Bool) {
        self.date = date
        self.rolledToNextDay = rolledToNextDay
    }
}

public func parseUntil(_ raw: String, now: Date, timeZone: TimeZone) throws -> UntilParse {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty {
        throw AwakeFailure.usage("until is empty")
    }
    if text.contains("T") || text.hasSuffix("Z") || text.contains("-") && text.contains(":") && text.count > 8 {
        guard let date = ISOOffset.parse(text) else {
            throw AwakeFailure.usage("until \(raw) is not HH:MM or an ISO-8601 time")
        }
        if date <= now {
            throw AwakeFailure.usage("until \(raw) is in the past")
        }
        return UntilParse(date: date, rolledToNextDay: false)
    }

    let pattern = #"^(\d{1,2}):(\d{2})(?::(\d{2}))?$"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    else {
        throw AwakeFailure.usage("until \(raw) is not HH:MM or an ISO-8601 time")
    }
    func piece(_ index: Int) -> String? {
        let range = match.range(at: index)
        guard range.location != NSNotFound, let swift = Range(range, in: text) else { return nil }
        return String(text[swift])
    }
    guard let hour = piece(1).flatMap(Int.init), let minute = piece(2).flatMap(Int.init) else {
        throw AwakeFailure.usage("until \(raw) is not HH:MM or an ISO-8601 time")
    }
    let second = piece(3).flatMap(Int.init) ?? 0
    if hour > 23 || minute > 59 || second > 59 {
        throw AwakeFailure.usage("until \(raw) is not a clock time")
    }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    var parts = calendar.dateComponents([.year, .month, .day], from: now)
    parts.hour = hour
    parts.minute = minute
    parts.second = second
    guard var date = calendar.date(from: parts) else {
        throw AwakeFailure.usage("until \(raw) is not a clock time")
    }
    var rolled = false
    if date <= now {
        guard let next = calendar.date(byAdding: .day, value: 1, to: date) else {
            throw AwakeFailure.usage("until \(raw) is not a clock time")
        }
        date = next
        rolled = true
    }
    if date <= now {
        guard let next = calendar.date(byAdding: .day, value: 1, to: date) else {
            throw AwakeFailure.usage("until \(raw) is not a clock time")
        }
        date = next
        rolled = true
    }
    return UntilParse(date: date, rolledToNextDay: rolled)
}
