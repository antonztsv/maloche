import Foundation
import Testing

@testable import MalocheCore

/// Monday and Tuesday 2026-11-09 and 10: Code Review (Relaunch, Acme), Support (Acme), Weekly, Break and Private.
@Suite struct TimeQueryTests {
    private let database: AppDatabase
    private let review: Int64
    private let support: Int64
    private let weekly: Int64
    private let breakId: Int64
    private let privateId: Int64

    init() throws {
        var database = try AppDatabase.inMemory()
        database.builtInNames = [.break: "Pause", .private: "Privat"]
        self.database = database
        let acme = try database.createCustomer(name: "Acme").id!
        let relaunch = try database.createProject(name: "Relaunch", customerId: acme).id!
        review = try database.createActivity(name: "Code Review", projectId: relaunch).id!
        support = try database.createActivity(name: "Support", customerId: acme).id!
        weekly = try database.createActivity(name: "Weekly").id!
        breakId = try database.builtIn(.break).id!
        privateId = try database.builtIn(.private).id!
        for (id, start, end) in [
            (review, "09:00", "10:30"), (breakId, "10:30", "10:45"), (support, "10:45", "12:00"),
            (privateId, "12:00", "12:30"), (weekly, "23:30", "2026-11-10 00:30"),
            (review, "2026-11-10 09:07", "2026-11-10 09:59"),
        ] {
            try insert(id, start, end)
        }
    }

    private func insert(_ id: Int64, _ start: String, _ end: String) throws {
        _ = try database.insert(
            block: Block(activityId: id, startedAt: Fixture.at(start), endedAt: Fixture.at(end), source: .checkIn))
    }

    private func minutes(_ value: Int) -> TimeInterval { TimeInterval(value * 60) }

    private func days(_ first: String, _ last: String) -> DateInterval {
        TimeQuery.days(
            from: Fixture.at("\(first) 12:00"), through: Fixture.at("\(last) 12:00"), calendar: Fixture.berlin)
    }

    private func lines(_ entries: [TimeQuery.Entry]) -> [String] {
        entries.map { entry in
            let place = [entry.project?.name, entry.customer?.name].compactMap { $0 }.joined(separator: ", ")
            return "\(entry.activity.name)\(place.isEmpty ? "" : " (\(place))") "
                + "\(Fixture.clock(entry.start))-\(Fixture.clock(entry.end))"
        }
    }

    @Test func daysRunFromTheFirstLocalMidnightToTheMidnightAfterTheLast() {
        #expect(days("2026-11-09", "2026-11-10") == Fixture.span("2026-11-09 00:00", "2026-11-11 00:00"))
        #expect(days("2026-10-25", "2026-10-25").duration == 25 * 3600)
    }

    @Test func entriesAreSplitAtMidnightWithTheirActivityProjectAndCustomer() throws {
        let entries = try database.timeEntries(in: days("2026-11-09", "2026-11-10"), calendar: Fixture.berlin)
        #expect(
            lines(entries) == [
                "Code Review (Relaunch, Acme) 09:00-10:30", "Pause 10:30-10:45", "Support (Acme) 10:45-12:00",
                "Privat 12:00-12:30", "Weekly 23:30-11-10 00:00", "Weekly 11-10 00:00-11-10 00:30",
                "Code Review (Relaunch, Acme) 11-10 09:07-11-10 09:59",
            ])
        #expect(entries.map(\.activity.kind)[1...3] == [.break, .regular, .private])
        let tuesday = try database.timeEntries(in: days("2026-11-10", "2026-11-10"), calendar: Fixture.berlin)
        #expect(lines(tuesday).first == "Weekly 11-10 00:00-11-10 00:30")
    }

    @Test func entriesKeepExactTimesAcrossTheChangeToWinterTime() throws {
        try insert(weekly, "2026-10-25 01:30", "2026-10-25 03:30")
        let entries = try database.timeEntries(in: days("2026-10-25", "2026-10-25"), calendar: Fixture.berlin)
        #expect(entries.count == 1)
        #expect(entries.first?.duration == minutes(180))
    }

    @Test func totalsLeaveOutPrivateAndSplitWorkAndBreaks() throws {
        let summary = try database.timeSummary(
            in: days("2026-11-09", "2026-11-10"), rounding: RoundingSettings(), calendar: Fixture.berlin)
        #expect(summary.work == minutes(277))
        #expect(summary.breaks == minutes(15))
        #expect(summary.days.map(\.work) == [minutes(195), minutes(82)])
        #expect(summary.customers.map { $0.customer?.name } == ["Acme", nil])
        #expect(summary.customers.map(\.duration) == [minutes(217), minutes(60)])
    }

    @Test func totalsAreRoundedLikeTheDashboardWhileEntriesStayExact() throws {
        let rounding = RoundingSettings(stepMinutes: 15, mode: .nearest, level: .dayAndActivity)
        let summary = try database.timeSummary(
            in: days("2026-11-09", "2026-11-10"), rounding: rounding, calendar: Fixture.berlin)
        // 52 minutes of Code Review on Tuesday count as 45
        #expect(summary.customers.map(\.duration) == [minutes(210), minutes(60)])
        #expect(summary.days.map(\.work) == [minutes(195), minutes(75)])
        let entries = try database.timeEntries(in: days("2026-11-10", "2026-11-10"), calendar: Fixture.berlin)
        #expect(entries.last?.duration == minutes(52))
    }
}
