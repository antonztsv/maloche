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

    /// Six days from 9:00 to 17:30 before Tuesday 2026-11-10.
    private func makeModel() throws -> AppModel {
        let database = try AppDatabase.inMemory()
        let writing = try database.createActivity(name: "Writing").id!
        for day in ["2026-11-02", "2026-11-03", "2026-11-04", "2026-11-05", "2026-11-06", "2026-11-09"] {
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
}
