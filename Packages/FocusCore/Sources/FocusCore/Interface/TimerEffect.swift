public enum TimerDisposition: Sendable, Equatable {
  case accepted
  case reconciled
  case stale
  case unavailable
  case invalidTime
}

public enum TimerEffect: Sendable, Equatable {
  case commitTimer(expectedRevision: Int64, nextState: TimerState, sessions: [Session])
  case replaceNotifications([PhaseBoundary])
}

public struct Transition: Sendable, Equatable {
  public let disposition: TimerDisposition
  public let effects: [TimerEffect]
}
