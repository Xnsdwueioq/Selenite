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
    #expect(TimerProgress(canceled).slot(1) == .pending)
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
    #expect(progress.slot(1) == .skipped)
    #expect(progress.slot(2) == .completed)
    #expect(progress.slot(3) == .pending)
    #expect(TimerControls(position: nil).next?.event == .skipWork)
  }

  @Test
  func longBreakDistinguishesSkippedAndCompletedWork() throws {
    let plan = try TimerConfig(
      sessionCount: 2, sessionDuration: 6,
      shortBreaksEnabled: false, shortBreakDuration: 5,
      longBreaksEnabled: true, longBreakDuration: 30,
    )
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    let cycleID = UUID()

    for firstEvent in [TimerEvent.skipWork, .start] {
      var snapshot = try TimerSnapshot(revision: 0, state: TimerState(defaults: plan))
      let commands = firstEvent == .skipWork ? [firstEvent, .start, .finishEarly]
        : [firstEvent, .finishEarly, .start, .finishEarly]
      for (offset, event) in commands.enumerated() {
        let result = TimerCore.reduce(
          snapshot, TimerCommand(event: event, expectedRevision: snapshot.revision),
          context: TimerContext(now: time + Double(offset), appActiveSince: time, makeID: { cycleID }),
        )
        guard case let .commitTimer(_, state, _) = result.effects.first else {
          Issue.record("No state saved for \(event)")
          return
        }
        snapshot = try TimerSnapshot(revision: snapshot.revision + 1, state: state)
      }

      let progress = TimerProgress(snapshot.state)
      #expect(snapshot.state.cycle?.position == .ready(.longBreak))
      #expect(progress.active == nil)
      #expect(progress.slot(1) == (firstEvent == .skipWork ? .skipped : .completed))
      #expect(progress.slot(2) == .completed)
    }
  }

}
