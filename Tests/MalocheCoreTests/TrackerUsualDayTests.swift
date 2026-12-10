import Foundation
import Testing

@testable import MalocheCore

/// Tuesday 2026-12-01: the Mac was used from 0:13 to 1:31 and again from 9:49.
@Suite struct TrackerUsualDayTests {
    private let usual = UsualDay(start: 9 * 3600, end: 17.5 * 3600, nightPause: 13 * 3600)
    private let interval = TrackerSettings(checkInInterval: 15 * 60)

    private func night(usual: UsualDay?) -> Harness {
        var h = Harness(
            at: "2026-12-01 00:13", answered: false, settings: interval, usual: usual, inputBefore: "2026-12-01 00:11")
        h.tick()
        return h
    }

    private func lateCheckIn(_ start: String, _ end: String) -> TrackerEffect {
        .showCheckIn(
            CheckInPrompt(
                span: Fixture.span("2026-12-01 \(start)", "2026-12-01 \(end)"), prefill: nil, canSplit: false,
                usual: .start(Fixture.at("2026-12-01 09:00"))))
    }

    private func checkIn(_ start: String, _ end: String) -> TrackerEffect {
        .showCheckIn(CheckInPrompt(span: Fixture.span(start, end), prefill: Fixture.writing, canSplit: false))
    }

    /// The Mac slept from the last tick until `time`.
    private func wake(_ h: inout Harness, at time: String) {
        h.now = Fixture.at(time)
        h.lastInput = h.now
        h.tick()
    }

    @Test func doneForTodayDuringALateUseLeavesTheNextDayFree() {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:28")
        #expect(h.takePrompts() == [lateCheckIn("00:13", "00:28")])
        h.send(.doneForToday)
        _ = h.takePrompts()
        h.pass(to: "2026-12-01 01:31")
        #expect(h.takePrompts().isEmpty)
        #expect(h.tracker.state.doneDay == nil)

        wake(&h, at: "2026-12-01 09:49")
        h.pass(to: "2026-12-01 10:04")
        #expect(h.takePrompts() == [checkIn("2026-12-01 09:49", "2026-12-01 10:04")])
        h.send(.checkInAnswered(Fixture.writing))
        #expect(h.timeline == ["Writing 12-01 09:49-12-01 10:04"])
    }

    @Test func doneForTodayAfterNotWorkingLeavesTheNextDayFree() {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:28")
        h.send(.checkInDismissed)
        h.send(.doneForToday)
        #expect(h.tracker.state.doneDay == nil)
        wake(&h, at: "2026-12-01 09:49")
        h.pass(to: "2026-12-01 10:04")
        #expect(h.takePrompts().last == checkIn("2026-12-01 09:49", "2026-12-01 10:04"))
    }

    @Test func doneForTodayAfterABreakDuringALateUseLeavesTheNextDayFree() {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:20")
        h.send(.startBreak)
        h.pass(to: "2026-12-01 00:25")
        h.send(.doneForToday)
        #expect(h.tracker.state.doneDay == nil)
        #expect(h.timeline.isEmpty)
        wake(&h, at: "2026-12-01 09:49")
        h.pass(to: "2026-12-01 10:04")
        #expect(h.takePrompts().last == checkIn("2026-12-01 09:49", "2026-12-01 10:04"))
    }

    @Test func notWorkingEndsTheLateUseUntilTheNextAbsence() {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:28")
        _ = h.takePrompts()
        h.send(.checkInDismissed)
        h.pass(to: "2026-12-01 00:50")
        #expect(h.takePrompts().isEmpty)
        h.pass(to: "2026-12-01 01:10", idle: true)
        h.pass(to: "2026-12-01 01:26")
        #expect(h.takePrompts() == [lateCheckIn("01:11", "01:26")])
        #expect(h.blocks.isEmpty)
    }

    @Test func anAbsenceEndsTheLateUseWithoutAReturnQuestion() {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:20")
        h.pass(to: "2026-12-01 00:45", idle: true)
        h.pass(to: "2026-12-01 01:01")
        #expect(h.takePrompts() == [lateCheckIn("00:13", "00:28"), .hidePrompt, lateCheckIn("00:46", "01:01")])
        #expect(h.blocks.isEmpty)
    }

    @Test func anActivityLoggedDuringALateUseBeginsTheDayWithTheFirstUse() {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:28")
        h.send(.checkInAnswered(Fixture.reading))
        #expect(h.timeline == ["Reading 12-01 00:13-12-01 00:28"])
        h.send(.doneForToday)
        #expect(h.tracker.state.doneDay == Fixture.at("2026-12-01 00:00"))
        _ = h.takePrompts()
        wake(&h, at: "2026-12-01 09:49")
        h.pass(to: "2026-12-01 10:04")
        #expect(h.takePrompts().isEmpty)
    }

    @Test func withoutLearnedValuesANightUseBeginsTheDayAsBefore() {
        var h = night(usual: nil)
        h.pass(to: "2026-12-01 00:28")
        #expect(h.takePrompts() == [checkIn("2026-12-01 00:13", "2026-12-01 00:28")])
        h.send(.doneForToday)
        #expect(h.tracker.state.doneDay == Fixture.at("2026-12-01 00:00"))
    }

    @Test(arguments: [
        ("2026-12-01 06:30", "2026-11-30 20:30", "2026-12-01 06:45"),
        ("2026-12-01 08:00", "2026-12-01 07:58", "2026-12-01 08:15"),
    ])
    func aUseCloseToTheUsualStartOrAfterANightBeginsTheDay(use: String, inputBefore: String, end: String) {
        var h = Harness(at: use, answered: false, settings: interval, usual: usual, inputBefore: inputBefore)
        h.tick()
        h.pass(to: end)
        #expect(h.takePrompts() == [checkIn(use, end)])
    }

    @Test func onTheDaylightSavingDayTheUsualStartIsAWallClockTime() {
        let sunday = TrackerSettings(
            checkInInterval: 15 * 60, schedule: WorkSchedule(plans: [1: .init(start: 8 * 60, end: 18 * 60)]))
        var h = Harness(
            at: "2026-03-29 06:30", answered: false, settings: sunday, usual: usual, inputBefore: "2026-03-29 06:28")
        h.tick()
        h.pass(to: "2026-03-29 06:45")
        #expect(h.takePrompts() == [checkIn("2026-03-29 06:30", "2026-03-29 06:45")])
    }

    @Test func aLateUseOutlastsARestartAndAStateFromBeforeStillLoads() throws {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:20")
        try h.relaunch()
        h.pass(to: "2026-12-01 00:28")
        #expect(h.takePrompts() == [lateCheckIn("00:13", "00:28")])

        let data = try JSONEncoder().encode(h.tracker.state)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["late"] != nil)
        json.removeValue(forKey: "late")
        let old = try JSONDecoder().decode(TrackerState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.late == nil)
        #expect(old.phase == h.tracker.state.phase)
    }

    // MARK: Usual end, Monday 2026-11-09 logged from 8:00 with a plan until 20:00

    private let evening = TrackerSettings(
        checkInInterval: Fixture.noCheckIns.checkInInterval,
        schedule: WorkSchedule(plans: [2: .init(start: 8 * 60, end: 20 * 60)]))

    private func worked(until time: String, usual: UsualDay?) -> Harness {
        var h = Harness(at: "08:00", settings: evening, usual: usual)
        h.tick()
        h.pass(to: time)
        return h
    }

    @Test func anAbsenceBeforeTheUsualEndAsksTheUsualReturnQuestion() {
        var h = worked(until: "17:00", usual: usual)
        h.pass(to: "17:20", idle: true)
        h.pass(to: "17:21")
        #expect(h.takePrompts() == [.showAwayReturn(span: Fixture.span("17:00", "17:21"), prefill: Fixture.breakId)])
    }

    @Test func doneForTodayOnTheReturnAfterTheUsualEndEndsTheDayWhenTheAbsenceBegan() throws {
        var h = worked(until: "17:40", usual: usual)
        h.pass(to: "18:24", idle: true)
        h.pass(to: "18:30")
        let back = TrackerEffect.showAwayReturn(
            span: Fixture.span("17:40", "18:25"), prefill: Fixture.breakId, usualEnd: Fixture.at("17:30"))
        #expect(h.takePrompts() == [back])
        try h.relaunch()
        #expect(h.takePrompts() == [back])
        h.send(.dayEndedWhenAway)
        _ = h.takePrompts()
        #expect(h.timeline == ["Writing 08:00-17:40"])
        #expect(h.tracker.state.doneDay == Fixture.at("00:00"))
        #expect(h.tracker.mode == .off)
        h.pass(to: "19:00")
        #expect(h.takePrompts().isEmpty)
        #expect(h.timeline == ["Writing 08:00-17:40"])
    }

    @Test func logOnTheReturnAfterTheUsualEndBooksLikeAnyReturn() {
        var h = worked(until: "17:40", usual: usual)
        h.pass(to: "18:24", idle: true)
        h.pass(to: "18:30")
        h.send(.awayAnswered(.break))
        #expect(h.timeline == ["Writing 08:00-17:40", "Break 17:40-18:25", "Writing 18:25-18:30"])
    }

    @Test func doneForTodayOnTheBreakReturnAfterTheUsualEndEndsTheDayWithTheBreak() {
        var h = worked(until: "17:40", usual: usual)
        h.send(.startBreak)
        h.pass(to: "18:24", idle: true)
        h.pass(to: "18:30")
        #expect(
            h.takePrompts() == [
                .showBreakReturn(
                    span: Fixture.span("17:40", "18:25"), prefill: Fixture.writing, usualEnd: Fixture.at("17:30"))
            ])
        h.send(.dayEndedWhenAway)
        _ = h.takePrompts()
        #expect(h.timeline == ["Writing 08:00-17:40"])
        #expect(h.tracker.state.doneDay == Fixture.at("00:00"))
        h.pass(to: "19:00")
        #expect(h.takePrompts().isEmpty)
        #expect(h.timeline == ["Writing 08:00-17:40"])
    }

    @Test func aBreakBeforeTheUsualEndReturnsAsUsual() {
        var h = worked(until: "17:00", usual: usual)
        h.send(.startBreak)
        h.pass(to: "17:44", idle: true)
        h.pass(to: "17:45")
        #expect(
            h.takePrompts() == [.showBreakReturn(span: Fixture.span("17:00", "17:45"), prefill: Fixture.writing)])
    }

    @Test func withoutLearnedValuesAnEveningAbsenceAsksTheUsualReturnQuestion() {
        var h = worked(until: "17:40", usual: nil)
        h.pass(to: "18:24", idle: true)
        h.pass(to: "18:25")
        #expect(h.takePrompts() == [.showAwayReturn(span: Fixture.span("17:40", "18:25"), prefill: Fixture.breakId)])
    }

    @Test func aCheckInFromTheUsualEndNamesIt() {
        var h = Harness(at: "17:00", settings: interval, usual: usual)
        h.tick()
        h.pass(to: "17:15")
        #expect(h.takePrompts() == [checkIn("17:00", "17:15")])
        h.send(.checkInAnswered(Fixture.writing))
        h.pass(to: "17:30")
        #expect(
            h.takePrompts() == [
                .showCheckIn(
                    CheckInPrompt(
                        span: Fixture.span("17:15", "17:30"), prefill: Fixture.writing, canSplit: false,
                        usual: .end(Fixture.at("17:30"))))
            ])
    }

    // MARK: Review notes

    @Test(arguments: [nil, 3600] as [TimeInterval?])
    func turningTrackingOffEndsALateUseWithoutBooking(duration: TimeInterval?) {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:25")
        h.send(.turnOff(for: duration))
        _ = h.takePrompts()
        wake(&h, at: "2026-12-01 09:49")
        if duration == nil { h.send(.turnOn) }
        h.pass(to: "2026-12-01 10:04")
        #expect(h.takePrompts().last == checkIn("2026-12-01 09:49", "2026-12-01 10:04"))
        h.send(.checkInAnswered(Fixture.writing))
        #expect(h.timeline == ["Writing 12-01 09:49-12-01 10:04"])
    }

    @Test func aBreakDuringALateUseStaysPartOfItAndAnAbsenceEndsIt() {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:20")
        h.send(.startBreak)
        #expect(h.tracker.mode == .tracking)
        h.pass(to: "2026-12-01 00:50", idle: true)
        wake(&h, at: "2026-12-01 08:00")
        h.pass(to: "2026-12-01 08:15")
        let prompts = h.takePrompts()
        #expect(!prompts.contains { if case .showBreakReturn = $0 { true } else { false } })
        #expect(prompts.last == checkIn("2026-12-01 08:00", "2026-12-01 08:15"))
        #expect(h.timeline.isEmpty)
    }

    @Test func theLateUseCheckInByHandAsksLikeTheTimedOne() {
        var h = night(usual: usual)
        h.pass(to: "2026-12-01 00:20")
        #expect(h.tracker.lateHint == .start(Fixture.at("2026-12-01 09:00")))
        h.send(.checkInAnswered(Fixture.writing))
        #expect(h.tracker.lateHint == nil)
    }
}
