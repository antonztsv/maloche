import Foundation

/// When the day usually starts and ends, derived from the entries of the last four weeks.
public struct UsualDay: Equatable, Sendable {
    /// Median start of the first entry of a day, wall-clock seconds after local midnight.
    public var start: TimeInterval
    /// Median end of the last entry of a day, wall-clock seconds after local midnight of its day, past 24 h after
    /// midnight.
    public var end: TimeInterval
    /// Median time from the last entry of a day to the first entry of the next day with entries.
    public var nightPause: TimeInterval

    public static let minimumDays = 5
    public static let days = 28
    /// A use at most this long before the usual start begins the day.
    public static let earlyStart: TimeInterval = 3 * 3600

    public init(start: TimeInterval, end: TimeInterval, nightPause: TimeInterval) {
        self.start = start
        self.end = end
        self.nightPause = nightPause
    }

    /// From the blocks of the four weeks before `today`, grouped by the local day they start on; nil below five days.
    public static func learn(from blocks: [Block], today: Date, calendar: Calendar) -> UsualDay? {
        let today = calendar.startOfDay(for: today)
        guard let first = calendar.date(byAdding: .day, value: -days, to: today) else { return nil }
        let byDay = Dictionary(grouping: blocks) { calendar.startOfDay(for: $0.startedAt) }
            .filter { first <= $0.key && $0.key < today }
        guard byDay.count >= minimumDays else { return nil }
        let days = byDay.keys.sorted().map { day in
            let blocks = byDay[day]!
            return (
                start: blocks.map(\.startedAt).min()!, end: blocks.map(\.endedAt).max()!, day: day
            )
        }
        let starts = days.map { wallClock($0.start, after: $0.day, calendar: calendar) }
        let ends = days.map { wallClock($0.end, after: $0.day, calendar: calendar) }
        let pauses = zip(days, days.dropFirst()).map { $1.start.timeIntervalSince($0.end) }
        return UsualDay(start: median(starts), end: median(ends), nightPause: median(pauses))
    }

    /// A use that would begin the day begins it close to the usual start or after at least half a night pause;
    /// otherwise it is the late end of the evening before.
    public func beginsDay(at use: Date, pauseBefore: TimeInterval, calendar: Calendar) -> Bool {
        let time = Self.wallClock(use, after: calendar.startOfDay(for: use), calendar: calendar)
        return time >= start - Self.earlyStart || pauseBefore >= nightPause / 2
    }

    /// The usual start on the day of `date`, rounded to the quarter hour as the hints name it.
    public func start(on date: Date, calendar: Calendar) -> Date {
        Self.date(Self.quarterHour(start), on: date, calendar: calendar)
    }

    /// The usual end on the day of `date`, rounded to the quarter hour as the hints name it.
    public func end(on date: Date, calendar: Calendar) -> Date {
        Self.date(Self.quarterHour(end), on: date, calendar: calendar)
    }

    /// Wall-clock seconds of `date` after the local midnight of `day`, so DST days keep their clock times.
    static func wallClock(_ date: Date, after day: Date, calendar: Calendar) -> TimeInterval {
        let parts = calendar.dateComponents([.day, .hour, .minute, .second], from: day, to: date)
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        let days = parts.day ?? 0
        return TimeInterval(days * 86400 + (time.hour ?? 0) * 3600 + (time.minute ?? 0) * 60 + (time.second ?? 0))
    }

    /// The wall-clock time `seconds` after local midnight of the day of `date`.
    static func date(_ seconds: TimeInterval, on date: Date, calendar: Calendar) -> Date {
        let whole = Int(seconds)
        let day = calendar.date(byAdding: .day, value: whole / 86400, to: calendar.startOfDay(for: date)) ?? date
        let rest = whole % 86400
        return calendar.date(bySettingHour: rest / 3600, minute: rest % 3600 / 60, second: rest % 60, of: day) ?? day
    }

    private static func quarterHour(_ seconds: TimeInterval) -> TimeInterval {
        (seconds / 900).rounded(.toNearestOrAwayFromZero) * 900
    }

    private static func median(_ values: [TimeInterval]) -> TimeInterval {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

/// A line under the check-in title that names the learned start or end.
public enum UsualHint: Equatable, Sendable {
    case start(Date)
    case end(Date)
}
