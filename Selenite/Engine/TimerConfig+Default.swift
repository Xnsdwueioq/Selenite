import FocusCore

extension TimerConfig {
  static let `default`: TimerConfig = {
    do {
      return try TimerConfig(
        sessionCount: 4,
        sessionDuration: 6,
        shortBreaksEnabled: true,
        shortBreakDuration: 5,
        longBreaksEnabled: true,
        longBreakDuration: 30,
      )
    } catch {
      preconditionFailure("Invalid bundled timer defaults: \(error)")
    }
  }()
}
