import FocusCore
import Foundation
@testable import Selenite
import Testing

@MainActor
@Suite("Черновик названия таймера")
struct TimerTitleInputTests {
  @Test
  func titleInputPreservesLocalTextWithoutOverwritingAnotherWindow() throws {
    let config = TimerConfig.default
    let cycleID = UUID()
    let phase = try Cycle(id: cycleID, plan: config, position: .ready(.work(number: 1)))
    let original = TimerState(defaults: config, draft: SessionDraft(title: "Физика"), cycle: phase)
    let input = TitleInput(text: "Оптика", state: original)

    let withAutoAdvance = TimerState(defaults: config, autoAdvance: true, draft: original.draft, cycle: phase)
    let renamed = TimerState(defaults: config, draft: SessionDraft(title: "Биология"), cycle: phase)
    let breakPhase = try Cycle(id: cycleID, plan: config, position: .ready(.shortBreak(afterNumber: 1)))
    let nextPhase = TimerState(defaults: config, draft: original.draft, cycle: breakPhase)

    #expect(input.matches(withAutoAdvance))
    #expect(!input.matches(renamed))
    #expect(!input.matches(nextPhase))
    #expect(input.text == "Оптика")
  }
}
