enum PhaseSequence {
  static func contains(_ phase: Phase, in plan: TimerConfig) -> Bool {
    switch phase {
    case let .work(number): number > 0 && number <= plan.sessionCount
    case let .shortBreak(afterNumber): plan.shortBreaksEnabled && afterNumber > 0 && afterNumber < plan.sessionCount
    case .longBreak: plan.longBreaksEnabled
    }
  }

  static func passedWorkCount(at phase: Phase, in plan: TimerConfig) -> Int {
    switch phase {
    case let .work(number): number - 1
    case let .shortBreak(afterNumber): afterNumber
    case .longBreak: plan.sessionCount
    }
  }

  static func next(after phase: Phase, in plan: TimerConfig) -> Phase? {
    switch phase {
    case let .work(number):
      if number == plan.sessionCount {
        plan.longBreaksEnabled ? .longBreak : nil
      } else if plan.shortBreaksEnabled {
        .shortBreak(afterNumber: number)
      } else {
        .work(number: number + 1)
      }
    case let .shortBreak(afterNumber):
      .work(number: afterNumber + 1)
    case .longBreak:
      nil
    }
  }
}
