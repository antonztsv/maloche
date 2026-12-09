import Foundation

/// A read tool call as the MCP process hands it to the app, one JSON line.
public struct ToolRequest: Codable, Equatable, Sendable {
    public var tool: String
    public var arguments: [String: JSONValue]?

    public init(tool: String, arguments: [String: JSONValue]?) {
        self.tool = tool
        self.arguments = arguments
    }
}

/// JSON text for the client, or with `isError` a short message that says how to ask instead.
public struct ToolResult: Codable, Equatable, Sendable {
    public var text: String
    public var isError: Bool

    public init(text: String, isError: Bool) {
        self.text = text
        self.isError = isError
    }
}

/// The read tools for AI clients, answered from the database; nothing here changes data.
public enum ReadCommands {
    public static let tools = ["list_activities", "list_entries", "summarize"]
    public static let maxDays = 366
    /// Names the switch as the settings show it, in the language of the app.
    static var switchedOff: String {
        String(
            localized:
                "maloche doesn’t share your time right now. Turn on “Allow AI clients to read your time” in maloche Settings, Integrations, then ask again."
        )
    }

    /// Answers a request line with a result line, a line that is no request with an error.
    public static func answer(
        line: Data, database: AppDatabase, rounding: RoundingSettings, allowed: Bool, calendar: Calendar
    ) -> Data {
        let result =
            if let request = try? JSONDecoder().decode(ToolRequest.self, from: line) {
                answer(request, database: database, rounding: rounding, allowed: allowed, calendar: calendar)
            } else {
                ToolResult(text: "The request was not a tool call maloche understands.", isError: true)
            }
        return (try? JSONEncoder().encode(result)) ?? Data()
    }

    public static func answer(
        _ request: ToolRequest, database: AppDatabase, rounding: RoundingSettings, allowed: Bool, calendar: Calendar
    ) -> ToolResult {
        guard tools.contains(request.tool) else {
            return failure("There is no tool \(request.tool). Use list_activities, list_entries or summarize.")
        }
        guard allowed else { return failure(switchedOff) }
        let arguments = request.arguments ?? [:]
        do {
            switch request.tool {
            case "list_activities":
                return try success(ActivityList(database: database))
            case "list_entries":
                let range = try DayRange(arguments, calendar: calendar)
                let entries = try database.timeEntries(in: range.interval, calendar: calendar)
                return try success(EntryList(range: range, entries: entries, calendar: calendar))
            default:
                let range = try DayRange(arguments, calendar: calendar)
                guard let grouping = arguments["group_by"]?.string.flatMap(Grouping.init(rawValue:)) else {
                    throw Invalid("group_by must be day, activity, project or customer.")
                }
                let summary = try database.timeSummary(in: range.interval, rounding: rounding, calendar: calendar)
                return try success(
                    Totals(range: range, grouping: grouping, summary: summary, rounding: rounding, calendar: calendar))
            }
        } catch let invalid as Invalid {
            return failure(invalid.message)
        } catch {
            return failure("maloche could not read its data. Try again in a moment.")
        }
    }

    private static func success(_ value: some Encodable) throws -> ToolResult {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return ToolResult(text: String(decoding: try encoder.encode(value), as: UTF8.self), isError: false)
    }

    private static func failure(_ message: String) -> ToolResult {
        ToolResult(text: message, isError: true)
    }

    struct Invalid: Error {
        var message: String

        init(_ message: String) {
            self.message = message
        }
    }

    /// Local calendar days `from` through `to`, both included.
    struct DayRange {
        var from: String
        var to: String
        var interval: DateInterval

        init(_ arguments: [String: JSONValue], calendar: Calendar) throws {
            func day(_ name: String) throws -> (String, Date) {
                guard let value = arguments[name] else {
                    throw Invalid("\(name) is required. Give from and to as dates like 2026-11-30.")
                }
                guard let text = value.string, let date = Self.date(text, calendar: calendar) else {
                    throw Invalid("\(name) must be a date like 2026-11-30.")
                }
                return (text, date)
            }
            let (from, first) = try day("from")
            let (to, last) = try day("to")
            guard first <= last else { throw Invalid("to is before from. Give the earlier day as from.") }
            let days = (Self.gregorian(calendar).dateComponents([.day], from: first, to: last).day ?? 0) + 1
            guard days <= ReadCommands.maxDays else {
                throw Invalid(
                    "The range has \(days) days, at most \(ReadCommands.maxDays) are allowed. Ask for a shorter range.")
            }
            self.from = from
            self.to = to
            interval = TimeQuery.days(from: first, through: last, calendar: calendar)
        }

        /// ISO dates are Gregorian whatever calendar the Mac shows, the time zone stays the app's.
        static func gregorian(_ calendar: Calendar) -> Calendar {
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = calendar.timeZone
            return gregorian
        }

        /// Noon of a YYYY-MM-DD day in the time zone of `calendar`.
        static func date(_ text: String, calendar: Calendar) -> Date? {
            let calendar = gregorian(calendar)
            let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            guard text.utf8.count == 10, parts.map(\.count) == [4, 2, 2],
                parts.allSatisfy({ $0.allSatisfy { ("0"..."9").contains($0) } })
            else { return nil }
            let numbers = parts.compactMap { Int($0) }
            guard numbers.count == 3 else { return nil }
            let wanted = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2], hour: 12)
            guard let date = calendar.date(from: wanted) else { return nil }
            let found = calendar.dateComponents([.year, .month, .day], from: date)
            return (found.year, found.month, found.day) == (numbers[0], numbers[1], numbers[2]) ? date : nil
        }
    }

    enum Grouping: String, Encodable {
        case day, activity, project, customer
    }

    static func kind(_ kind: ActivityKind) -> String {
        switch kind {
        case .regular: "work"
        case .break: "break"
        case .private: "private"
        }
    }

    /// Two decimals at most, durations are whole seconds.
    static func minutes(_ duration: TimeInterval) -> Double {
        (duration / 60 * 100).rounded() / 100
    }

    struct ActivityList: Encodable {
        struct Item: Encodable {
            var name: String
            var project: String?
            var customer: String?
            var kind: String
            var archived: Bool

            enum CodingKeys: String, CodingKey {
                case name, project, customer, kind, archived
            }

            /// Without project or customer the key says null.
            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(name, forKey: .name)
                try container.encode(project, forKey: .project)
                try container.encode(customer, forKey: .customer)
                try container.encode(kind, forKey: .kind)
                try container.encode(archived, forKey: .archived)
            }
        }

        var activities: [Item]

        init(database: AppDatabase) throws {
            let projects = try database.projects().byId
            let customers = try database.customers().byId
            activities = try database.shownActivities()
                .sorted {
                    ($0.kind == .regular ? 0 : 1, $0.kind.rawValue, $0.name.lowercased())
                        < ($1.kind == .regular ? 0 : 1, $1.kind.rawValue, $1.name.lowercased())
                }
                .map { activity in
                    Item(
                        name: activity.name, project: activity.projectId.flatMap { projects[$0]?.name },
                        customer: activity.customerId(projects: projects).flatMap { customers[$0]?.name },
                        kind: ReadCommands.kind(activity.kind), archived: activity.archived)
                }
        }
    }

    struct EntryList: Encodable {
        struct Item: Encodable {
            var start: String
            var end: String
            var minutes: Double
            var activity: String
            var project: String?
            var customer: String?
            var kind: String

            enum CodingKeys: String, CodingKey {
                case start, end, minutes, activity, project, customer, kind
            }

            /// Without project or customer the key says null.
            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(start, forKey: .start)
                try container.encode(end, forKey: .end)
                try container.encode(minutes, forKey: .minutes)
                try container.encode(activity, forKey: .activity)
                try container.encode(project, forKey: .project)
                try container.encode(customer, forKey: .customer)
                try container.encode(kind, forKey: .kind)
            }
        }

        var from: String
        var to: String
        var entries: [Item]

        init(range: DayRange, entries: [TimeQuery.Entry], calendar: Calendar) {
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime]
            format.timeZone = calendar.timeZone
            from = range.from
            to = range.to
            self.entries = entries.map { entry in
                Item(
                    start: format.string(from: entry.start), end: format.string(from: entry.end),
                    minutes: ReadCommands.minutes(entry.duration), activity: entry.activity.name,
                    project: entry.project?.name, customer: entry.customer?.name,
                    kind: ReadCommands.kind(entry.activity.kind))
            }
        }
    }

    struct Totals: Encodable {
        struct Group: Encodable {
            var grouping: Grouping
            var date: String?
            var activity: String?
            var project: String?
            var customer: String?
            var workMinutes: Double
            var breakMinutes: Double?

            enum CodingKeys: String, CodingKey {
                case date, activity, project, customer, workMinutes, breakMinutes
            }

            /// The keys of the grouping, null where a project or customer is missing.
            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                switch grouping {
                case .day:
                    try container.encode(date, forKey: .date)
                    try container.encode(breakMinutes, forKey: .breakMinutes)
                case .activity:
                    try container.encode(activity, forKey: .activity)
                    try container.encode(project, forKey: .project)
                    try container.encode(customer, forKey: .customer)
                case .project:
                    try container.encode(project, forKey: .project)
                    try container.encode(customer, forKey: .customer)
                case .customer:
                    try container.encode(customer, forKey: .customer)
                }
                try container.encode(workMinutes, forKey: .workMinutes)
            }
        }

        var from: String
        var to: String
        var groupBy: Grouping
        var rounding: String
        var workMinutes: Double
        var breakMinutes: Double
        var groups: [Group]

        init(
            range: DayRange, grouping: Grouping, summary: PeriodSummary, rounding: RoundingSettings,
            calendar: Calendar
        ) {
            from = range.from
            to = range.to
            groupBy = grouping
            self.rounding = Self.describe(rounding)
            workMinutes = ReadCommands.minutes(summary.work)
            breakMinutes = ReadCommands.minutes(summary.breaks)
            let minutes = ReadCommands.minutes
            switch grouping {
            case .day:
                var format = Date.ISO8601FormatStyle(timeZone: calendar.timeZone)
                format = format.year().month().day()
                groups = summary.days.filter { $0.work > 0 || $0.breaks > 0 }.map { day in
                    Group(
                        grouping: grouping, date: day.interval.start.formatted(format),
                        workMinutes: minutes(day.work), breakMinutes: minutes(day.breaks))
                }
            case .customer:
                groups = summary.customers.map {
                    Group(grouping: grouping, customer: $0.customer?.name, workMinutes: minutes($0.duration))
                }
            case .project:
                groups = summary.customers.flatMap { customer in
                    customer.projects.map {
                        Group(
                            grouping: grouping, project: $0.project?.name, customer: customer.customer?.name,
                            workMinutes: minutes($0.duration))
                    }
                }
            case .activity:
                groups = summary.customers.flatMap { customer in
                    customer.projects.flatMap { project in
                        project.activities.map {
                            Group(
                                grouping: grouping, activity: $0.activity.name, project: project.project?.name,
                                customer: customer.customer?.name, workMinutes: minutes($0.duration))
                        }
                    }
                }
            }
        }

        static func describe(_ rounding: RoundingSettings) -> String {
            guard let step = rounding.stepMinutes, step > 0 else { return "none" }
            let mode = rounding.mode == .up ? "up" : "to the nearest"
            let level =
                switch rounding.level {
                case .entry: "per entry"
                case .dayAndActivity: "per day and activity"
                case .period: "per activity over the range, days per day and activity"
                }
            return "\(step) minutes, \(mode), \(level)"
        }
    }
}
