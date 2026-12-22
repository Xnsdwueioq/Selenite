import Foundation

public enum ClockReading: Sendable, Equatable {
  case counting(until: Date)
  case frozen(TimeInterval)
  case upcoming(TimeInterval)
}

public enum TimerDisplay {
  public static func reading(for state: TimerState) -> ClockReading {
    guard let cycle = state.cycle else { return .upcoming(state.defaults.sessionDuration) }
    switch cycle.position {
    case let .ready(phase):
      return .upcoming(TimerTime.seconds(cycle.plan.milliseconds(for: phase)))
    case let .paused(attempt, _):
      return .frozen(TimerTime.seconds(cycle.plan.milliseconds(for: attempt.phase) - attempt.elapsedActive))
    case let .running(attempt, _):
      let remaining = cycle.plan.milliseconds(for: attempt.phase) - attempt.elapsedActive
      return .counting(until: TimerTime.date(attempt.lastAction + remaining))
    }
  }
}
