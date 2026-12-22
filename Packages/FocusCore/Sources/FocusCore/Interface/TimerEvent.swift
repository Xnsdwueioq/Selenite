public enum TimerTitleEdit: Sendable, Equatable {
  case set(String)
  case clear

  var draft: SessionDraft {
    switch self {
    case let .set(title): SessionDraft(title: title)
    case .clear: SessionDraft()
    }
  }
}

public enum TimerEvent: Sendable, Equatable {
  case start
  case pause
  case resume
  case cancel
  case finishEarly
  case skipWork
  case skipBreak
  case endCycle
  case updateTitle
  case setAutoAdvance(Bool)
  case updateDefaults(TimerConfig)
}

public struct TimerCommand: Sendable, Equatable {
  public let event: TimerEvent
  public let expectedRevision: Int64
  public let titleEdit: TimerTitleEdit?

  public init(event: TimerEvent, expectedRevision: Int64, titleEdit: TimerTitleEdit? = nil) {
    self.event = event
    self.expectedRevision = expectedRevision
    self.titleEdit = titleEdit
  }
}
