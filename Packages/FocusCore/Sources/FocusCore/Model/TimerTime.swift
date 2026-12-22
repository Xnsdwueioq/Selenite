import Foundation

public enum TimerModelError: Error, Equatable, Sendable {
  case invalidPlan
  case invalidTime
  case invalidTimeline
  case invalidPhase
  case invalidRevision
}

enum TimerTime {
  // At this magnitude Date's Double retains sub-millisecond precision.
  static let limit: Int64 = 1 << 51

  static func milliseconds(_ seconds: TimeInterval) throws -> Int64 {
    let rounded = (seconds * 1_000).rounded()
    guard let value = Int64(exactly: rounded), (-limit ... limit).contains(value) else {
      throw TimerModelError.invalidTime
    }
    return value
  }

  static func milliseconds(_ date: Date) throws -> Int64 {
    try milliseconds(date.timeIntervalSince1970)
  }

  static func validate(_ milliseconds: Int64) throws -> Int64 {
    guard (-limit ... limit).contains(milliseconds) else { throw TimerModelError.invalidTime }
    return milliseconds
  }

  static func date(_ milliseconds: Int64) -> Date {
    Date(timeIntervalSince1970: seconds(milliseconds))
  }

  static func seconds(_ milliseconds: Int64) -> TimeInterval {
    TimeInterval(milliseconds) / 1_000
  }
}
