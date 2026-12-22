import FocusCore
import Foundation
@testable import Selenite
import Testing

@MainActor
@Suite("Индикатор и кнопки таймера")
struct TimerProgressTests {
  @Test
  func canceledWorkReturnsToAnEmptySquare() throws {
    let config = TimerConfig.default
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    let cycleID = UUID()
    let attempt = try Attempt(phase: .work(number: 1), startedAt: time)
    let running = try Cycle(id: cycleID, plan: config, position: .running(attempt, intervalStartedAt: time))
    let snapshot = try TimerSnapshot(revision: 1, state: TimerState(defaults: config, cycle: running))

    #expect(TimerProgress(snapshot.state).active == 1)
    let result = TimerCore.reduce(
      snapshot, TimerCommand(event: .cancel, expectedRevision: 1),
      context: TimerContext(now: time.addingTimeInterval(1), appActiveSince: time, makeID: { cycleID }),
    )

    guard case let .commitTimer(_, canceled, _) = result.effects.first else {
      Issue.record("Cancel did not commit")
      return
    }
    #expect(TimerProgress(canceled).active == nil)
    #expect(!TimerProgress(canceled).isComplete(1))
    #expect(TimerControls(position: canceled.cycle?.position).next?.event == .skipWork)
  }

  @Test
  func skippedSquareStaysEmptyWhenLaterWorkCompletes() throws {
    let config = TimerConfig.default
    let cycle = try Cycle(
      id: UUID(), plan: config, position: .ready(.work(number: 3)), skippedWorkNumbers: [1],
    )
    let progress = TimerProgress(TimerState(defaults: config, cycle: cycle))

    #expect(progress.completed == 1)
    #expect(progress.active == nil)
    #expect(!progress.isComplete(1))
    #expect(progress.isComplete(2))
    #expect(!progress.isComplete(3))
    #expect(TimerControls(position: nil).next?.event == .skipWork)
  }
}
