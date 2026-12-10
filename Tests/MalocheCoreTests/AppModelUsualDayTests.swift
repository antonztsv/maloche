import Foundation
import Testing

@testable import MalocheCore

@MainActor @Suite struct AppModelUsualDayTests {
    private let clock = TestClock("2026-11-09 23:50")
    private let presenter = FakePresenter()

    private func tick(_ model: AppModel, at time: String) {
        clock.now = Fixture.at(time)
        model.send(.tick(idleSeconds: 0))
    }

    /// Days from 9:00 to 17:30, by default the six before Tuesday 2026-11-10.
    private func makeModel(
        days: [String] = ["2026-11-02", "2026-11-03", "2026-11-04", "2026-11-05", "2026-11-06", "2026-11-09"]
    ) throws -> AppModel {
        let database = try AppDatabase.inMemory()
        let writing = try database.createActivity(name: "Writing").id!
        for day in days {
            try database.insert(
                block: Block(
                    activityId: writing, startedAt: Fixture.at("\(day) 09:00"), endedAt: Fixture.at("\(day) 17:30"),
                    source: .checkIn))
        }
        let model = try AppModel(database: database, stateURL: nil, clock: clock, calendar: Fixture.berlin)
        model.presenter = presenter
        return model
    }

    @Test func aNightCheckInAsksWithoutPrefillAndDoneForTodayLeavesTheDayFree() throws {
        let model = try makeModel()
        tick(model, at: "2026-11-09 23:50")
        tick(model, at: "2026-11-10 00:11")
        tick(model, at: "2026-11-10 00:26")
        #expect(
            model.panel
                == .checkIn(
                    CheckIn(
                        mode: .timed, span: Fixture.span("2026-11-10 00:11", "2026-11-10 00:26"), prefill: nil,
                        usual: .start(Fixture.at("2026-11-10 09:00")))))

        model.doneForToday()
        #expect(model.nowRow == .off)
        tick(model, at: "2026-11-10 09:49")
        tick(model, at: "2026-11-10 10:04")
        guard case .checkIn(let checkIn) = model.panel else {
            Issue.record("no check-in after the night")
            return
        }
        #expect(checkIn.span == Fixture.span("2026-11-10 09:49", "2026-11-10 10:04"))
        #expect(checkIn.usual == nil)
    }

    /// Monday 2026-11-09 after five usual days, logged from 9:00 and away from 17:35 to 17:55.
    private func backAfterTheUsualEnd() throws -> AppModel {
        let model = try makeModel(days: ["2026-11-02", "2026-11-03", "2026-11-04", "2026-11-05", "2026-11-06"])
        tick(model, at: "09:00")
        model.send(.switchActivity(try model.database.activities().first { $0.name == "Writing" }!.id!))
        tick(model, at: "17:35")
        clock.now = Fixture.at("17:50")
        model.send(.systemAway(since: Fixture.at("17:35")))
        tick(model, at: "17:55")
        return model
    }

    @Test func doneForTodayOnTheReturnAfterTheUsualEndEndsTheDayWhenTheAbsenceBegan() throws {
        let model = try backAfterTheUsualEnd()
        #expect(
            model.panel
                == .awayReturn(
                    span: Fixture.span("17:35", "17:55"), prefill: model.builtIns.breakId,
                    usualEnd: Fixture.at("17:30")))
        model.perform(.doneForToday)
        #expect(model.panel == nil)
        #expect(model.nowRow == .doneForToday)
        #expect(try model.database.blocks(in: Fixture.span("00:00", "23:59")).last?.endedAt == Fixture.at("17:35"))
    }

    @Test func logOnTheReturnAfterTheUsualEndBooksTheTimeAway() throws {
        let model = try backAfterTheUsualEnd()
        model.log(.existing(model.builtIns.breakId))
        let blocks = try model.database.blocks(in: Fixture.span("17:00", "18:00"))
        #expect(
            blocks.contains {
                $0.activityId == model.builtIns.breakId && $0.interval == Fixture.span("17:35", "17:55")
            })
    }

    @Test func notWorkingOnALateCheckInLogsNothing() throws {
        let model = try makeModel()
        tick(model, at: "2026-11-09 23:50")
        tick(model, at: "2026-11-10 00:11")
        tick(model, at: "2026-11-10 00:26")
        model.perform(.notWorking)
        #expect(model.panel == nil)
        #expect(try model.database.blocks(in: Fixture.span("2026-11-10 00:00", "2026-11-10 23:59")).isEmpty)
        tick(model, at: "2026-11-10 00:45")
        #expect(model.panel == nil)
    }

    @Test func theCheckInByHandDuringALateUseAsksWithoutPrefillAndNotWorkingEndsIt() throws {
        let model = try makeModel()
        tick(model, at: "2026-11-09 23:50")
        tick(model, at: "2026-11-10 00:11")
        tick(model, at: "2026-11-10 00:20")
        model.checkIn()
        guard case .checkIn(let checkIn) = model.panel else {
            Issue.record("no check-in")
            return
        }
        #expect(checkIn.mode == .manual)
        #expect(checkIn.prefill == nil)
        #expect(checkIn.usual == .start(Fixture.at("2026-11-10 09:00")))
        #expect(model.panel?.secondaryAction(mode: model.mode) == .notWorking)
        model.perform(.notWorking)
        #expect(model.panel == nil)
        tick(model, at: "2026-11-10 00:40")
        #expect(model.panel == nil)
        #expect(try model.database.blocks(in: Fixture.span("2026-11-10 00:00", "2026-11-10 23:59")).isEmpty)
    }
}
