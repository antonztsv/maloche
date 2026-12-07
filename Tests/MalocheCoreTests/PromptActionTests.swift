import Foundation
import Testing

@testable import MalocheCore

/// Left of Log at most one button, for an action that books nothing.
@Suite struct PromptActionTests {
    private let span = Fixture.span("17:40", "18:25")
    private let usualEnd = Fixture.at("17:30")

    @Test func aCheckInOffersBreakAlsoAfterTheUsualEnd() {
        let checkIn = CheckIn(mode: .timed, span: span, prefill: Fixture.writing)
        #expect(PanelContent.checkIn(checkIn).secondaryAction(mode: .tracking) == .startBreak)
        var late = checkIn
        late.usual = .end(usualEnd)
        #expect(PanelContent.checkIn(late).secondaryAction(mode: .tracking) == .startBreak)
        #expect(PanelContent.checkIn(checkIn).secondaryAction(mode: .off) == nil)
    }

    @Test func aLateUseOffersNotWorking() {
        let checkIn = CheckIn(mode: .timed, span: span, prefill: nil, usual: .start(Fixture.at("09:00")))
        #expect(PanelContent.checkIn(checkIn).secondaryAction(mode: .tracking) == .notWorking)
    }

    @Test func aReturnAfterTheUsualEndOffersDoneForToday() {
        let away = PanelContent.awayReturn(span: span, prefill: Fixture.breakId)
        #expect(away.secondaryAction(mode: .tracking) == nil)
        let awayLate = PanelContent.awayReturn(span: span, prefill: Fixture.breakId, usualEnd: usualEnd)
        #expect(awayLate.secondaryAction(mode: .tracking) == .doneForToday)
        let fromBreak = PanelContent.breakReturn(span: span, prefill: Fixture.writing)
        #expect(fromBreak.secondaryAction(mode: .onBreak) == .stillOnBreak)
        let fromBreakLate = PanelContent.breakReturn(span: span, prefill: Fixture.writing, usualEnd: usualEnd)
        #expect(fromBreakLate.secondaryAction(mode: .onBreak) == .doneForToday)
    }
}
