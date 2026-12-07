import Foundation

/// What AI clients read: entries and totals of whole local days; times stay exact, totals follow the rounding.
public enum TimeQuery {
    /// A block, or its part on one local day.
    public struct Entry: Equatable, Sendable {
        public var start: Date
        public var end: Date
        public var activity: Activity
        public var project: Project?
        public var customer: Customer?

        public var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    /// From local midnight of the day of `first` to local midnight after the day of `last`.
    public static func days(from first: Date, through last: Date, calendar: Calendar) -> DateInterval {
        let start = calendar.startOfDay(for: first)
        let end = calendar.dateInterval(of: .day, for: last)?.end ?? last
        return DateInterval(start: start, end: max(start, end))
    }

    /// Every block clipped to each local day of `days`, with Break and Private.
    public static func entries(
        in days: DateInterval, blocks: [Block], activities: [Activity], projects: [Project], customers: [Customer],
        calendar: Calendar
    ) -> [Entry] {
        let activitiesById = activities.byId
        let projectsById = projects.byId
        let customersById = customers.byId
        let blocks = blocks.sorted { $0.startedAt < $1.startedAt }
        return Period(days: days).days(calendar: calendar).flatMap { day in
            blocks.compactMap { block -> Entry? in
                let start = max(block.startedAt, day.start)
                let end = min(block.endedAt, day.end)
                guard start < end, let activity = activitiesById[block.activityId] else { return nil }
                let project = activity.projectId.flatMap { projectsById[$0] }
                let customer = activity.customerId(projects: projectsById).flatMap { customersById[$0] }
                return Entry(start: start, end: end, activity: activity, project: project, customer: customer)
            }
        }
    }

    /// Totals as the dashboard shows them: work and break apart, Private left out, rounded by `rounding`.
    public static func summary(
        in days: DateInterval, blocks: [Block], activities: [Activity], projects: [Project], customers: [Customer],
        rounding: RoundingSettings, calendar: Calendar
    ) -> PeriodSummary {
        Reports.summary(
            of: Period(days: days), blocks: blocks, activities: activities, projects: projects, customers: customers,
            calendar: calendar
        ).rounded(by: rounding)
    }
}

extension Period {
    /// Whole local days, which the reports only read through `interval`.
    init(days: DateInterval) {
        kind = .day
        interval = days
    }
}

extension AppDatabase {
    /// Activities with Break and Private under the names the app shows.
    func shownActivities() throws -> [Activity] {
        try activities().map { activity in
            var activity = activity
            activity.name = builtInNames[activity.kind] ?? activity.name
            return activity
        }
    }

    public func timeEntries(in days: DateInterval, calendar: Calendar) throws -> [TimeQuery.Entry] {
        TimeQuery.entries(
            in: days, blocks: try blocks(in: days), activities: try shownActivities(), projects: try projects(),
            customers: try customers(), calendar: calendar)
    }

    public func timeSummary(in days: DateInterval, rounding: RoundingSettings, calendar: Calendar) throws
        -> PeriodSummary
    {
        TimeQuery.summary(
            in: days, blocks: try blocks(in: days), activities: try shownActivities(), projects: try projects(),
            customers: try customers(), rounding: rounding, calendar: calendar)
    }
}
