import Foundation
import Testing

@testable import MalocheCore

@Suite struct UsualDayTests {
    private let hour: TimeInterval = 3600
    private let usual = UsualDay(start: 9 * 3600, end: 17.5 * 3600, nightPause: 13 * 3600)

    private func block(_ day: String, _ start: String, _ end: String) -> Block {
        Block(
            activityId: Fixture.writing, startedAt: Fixture.at("\(day) \(start)"), endedAt: Fixture.at("\(day) \(end)"),
            source: .checkIn)
    }

    private func learn(_ blocks: [Block], today: String = "2026-11-09") -> UsualDay? {
        UsualDay.learn(from: blocks, today: Fixture.at("\(today) 00:00"), calendar: Fixture.berlin)
    }

    @Test func learnsNothingBelowFiveDaysWithEntries() {
        let days = ["2026-11-03", "2026-11-04", "2026-11-05", "2026-11-06"]
        #expect(learn(days.map { block($0, "09:00", "17:30") }) == nil)
    }

    @Test func learnsTheMedianFirstStartLastEndAndNightPause() throws {
        let blocks = [
            block("2026-11-02", "08:30", "12:00"), block("2026-11-02", "13:00", "17:00"),
            block("2026-11-03", "09:00", "17:30"),
            block("2026-11-04", "09:00", "11:00"), block("2026-11-04", "16:00", "17:30"),
            block("2026-11-05", "09:15", "18:00"),
            block("2026-11-06", "10:00", "19:00"),
            // today is not complete yet and does not count
            block("2026-11-09", "05:00", "05:30"),
        ]
        let learned = try #require(learn(blocks))
        #expect(learned.start == 9 * hour)
        #expect(learned.end == 17.5 * hour)
        // 16, 15.5, 15.75 and 16 hours
        #expect(learned.nightPause == 15.875 * hour)
    }

    @Test func onlyTheLastFourWeeksCount() throws {
        let early = ["2026-10-08", "2026-10-09", "2026-10-11"].map { block($0, "03:00", "04:00") }
        let recent = ["2026-10-12", "2026-11-03", "2026-11-04", "2026-11-05"].map { block($0, "09:00", "17:30") }
        #expect(learn(early + recent) == nil)
        let learned = try #require(learn(early + recent + [block("2026-11-06", "09:00", "17:30")]))
        #expect(learned.start == 9 * hour)
    }

    @Test func anEntryPastMidnightEndsItsDayAfterTwentyFourHours() throws {
        let days = ["2026-11-02", "2026-11-03", "2026-11-04", "2026-11-05", "2026-11-06"]
        var blocks = days.map { block($0, "09:00", "17:30") }
        blocks += ["2026-11-03", "2026-11-04", "2026-11-05"].map {
            Block(
                activityId: Fixture.writing, startedAt: Fixture.at("\($0) 23:00"),
                endedAt: Fixture.berlin.date(byAdding: .hour, value: 2, to: Fixture.at("\($0) 23:00"))!,
                source: .checkIn)
        }
        #expect(try #require(learn(blocks)).end == 25 * hour)
    }

    /// The usual start and end are wall-clock times, also from the day the clocks change.
    @Test(arguments: [("2026-03-29", "2026-04-01"), ("2026-10-25", "2026-10-28")])
    func learnedTimesKeepTheWallClockOnDaylightSavingDays(change: String, today: String) throws {
        let calendar = Fixture.berlin
        let day = Fixture.at("\(change) 00:00")
        func on(_ offset: Int) -> String {
            let date = calendar.date(byAdding: .day, value: offset, to: day)!
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        }
        let blocks = [
            block(on(-2), "08:00", "16:30"), block(on(-1), "08:30", "17:00"), block(on(0), "09:00", "17:30"),
            block(on(1), "09:30", "18:00"), block(on(2), "10:00", "18:30"),
        ]
        let learned = try #require(learn(blocks, today: today))
        #expect(learned.start == 9 * hour)
        #expect(learned.end == 17.5 * hour)
    }

    @Test(
        arguments: [
            ("2026-12-01 00:13", 2.0 / 60, false),
            ("2026-12-01 05:00", 4.5, false),
            ("2026-12-01 05:59", 6, false),
            ("2026-12-01 06:00", 2.0 / 60, true),
            ("2026-12-01 06:30", 10, true),
            ("2026-12-01 05:00", 10, true),
            ("2026-12-01 08:00", 2.0 / 60, true),
            ("2026-12-01 09:49", 8.3, true),
            ("2026-12-01 14:00", 0, true),
        ] as [(String, Double, Bool)])
    func aUseBeginsTheDayCloseToTheUsualStartOrAfterHalfANightPause(use: String, pauseHours: Double, begins: Bool) {
        #expect(
            usual.beginsDay(at: Fixture.at(use), pauseBefore: pauseHours * hour, calendar: Fixture.berlin) == begins)
    }

    @Test(arguments: [("2026-03-29 06:30", true), ("2026-10-25 05:45", false)])
    func theUsualStartIsAWallClockTimeOnDaylightSavingDays(use: String, begins: Bool) {
        #expect(usual.beginsDay(at: Fixture.at(use), pauseBefore: 60, calendar: Fixture.berlin) == begins)
    }

    @Test func hintsNameTheTimeRoundedToTheQuarterHour() {
        let learned = UsualDay(start: 9 * hour + 7 * 60, end: 17 * hour + 38 * 60, nightPause: 13 * hour)
        #expect(
            learned.start(on: Fixture.at("2026-12-01 12:00"), calendar: Fixture.berlin)
                == Fixture.at("2026-12-01 09:00"))
        #expect(
            learned.end(on: Fixture.at("2026-12-01 12:00"), calendar: Fixture.berlin) == Fixture.at("2026-12-01 17:45"))
        let later = UsualDay(start: 9 * hour + 8 * 60, end: 17 * hour, nightPause: 13 * hour)
        #expect(
            later.start(on: Fixture.at("2026-03-29 12:00"), calendar: Fixture.berlin) == Fixture.at("2026-03-29 09:15"))
    }
}
