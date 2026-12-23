import Foundation

public struct TimerConfig: Codable, Sendable, Equatable {
  public static let maximumSessionCount = 10

  public let sessionCount: Int
  public let shortBreaksEnabled: Bool
  public let longBreaksEnabled: Bool
  private let sessionMilliseconds: Int64
  private let shortBreakMilliseconds: Int64
  private let longBreakMilliseconds: Int64

  public var sessionDuration: TimeInterval { TimerTime.seconds(sessionMilliseconds) }
  public var shortBreakDuration: TimeInterval { TimerTime.seconds(shortBreakMilliseconds) }
  public var longBreakDuration: TimeInterval { TimerTime.seconds(longBreakMilliseconds) }

  public init(
    sessionCount: Int,
    sessionDuration: TimeInterval,
    shortBreaksEnabled: Bool,
    shortBreakDuration: TimeInterval,
    longBreaksEnabled: Bool,
    longBreakDuration: TimeInterval,
  ) throws {
    try self.init(
      sessionCount: sessionCount,
      sessionMilliseconds: TimerTime.milliseconds(sessionDuration),
      shortBreaksEnabled: shortBreaksEnabled,
      shortBreakMilliseconds: TimerTime.milliseconds(shortBreakDuration),
      longBreaksEnabled: longBreaksEnabled,
      longBreakMilliseconds: TimerTime.milliseconds(longBreakDuration),
    )
  }

  private init(
    sessionCount: Int,
    sessionMilliseconds: Int64,
    shortBreaksEnabled: Bool,
    shortBreakMilliseconds: Int64,
    longBreaksEnabled: Bool,
    longBreakMilliseconds: Int64,
  ) throws {
    // Bounds the work of catching up a continuously active cycle.
    guard (1 ... 1_000).contains(sessionCount),
          (1 ... TimerTime.limit).contains(sessionMilliseconds),
          (1 ... TimerTime.limit).contains(shortBreakMilliseconds),
          (1 ... TimerTime.limit).contains(longBreakMilliseconds)
    else { throw TimerModelError.invalidPlan }

    let work = sessionMilliseconds * Int64(sessionCount)
    let shortBreaks = shortBreakMilliseconds * Int64(shortBreaksEnabled ? sessionCount - 1 : 0)
    let longBreak = longBreaksEnabled ? longBreakMilliseconds : 0
    guard work + shortBreaks + longBreak <= TimerTime.limit else { throw TimerModelError.invalidPlan }

    self.sessionCount = sessionCount
    self.sessionMilliseconds = sessionMilliseconds
    self.shortBreaksEnabled = shortBreaksEnabled
    self.shortBreakMilliseconds = shortBreakMilliseconds
    self.longBreaksEnabled = longBreaksEnabled
    self.longBreakMilliseconds = longBreakMilliseconds
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      sessionCount: values.decode(Int.self, forKey: .sessionCount),
      sessionMilliseconds: values.decode(Int64.self, forKey: .sessionMilliseconds),
      shortBreaksEnabled: values.decode(Bool.self, forKey: .shortBreaksEnabled),
      shortBreakMilliseconds: values.decode(Int64.self, forKey: .shortBreakMilliseconds),
      longBreaksEnabled: values.decode(Bool.self, forKey: .longBreaksEnabled),
      longBreakMilliseconds: values.decode(Int64.self, forKey: .longBreakMilliseconds),
    )
  }

  func limitedForNewCycle() throws -> TimerConfig {
    guard sessionCount > Self.maximumSessionCount else { return self }
    return try TimerConfig(
      sessionCount: Self.maximumSessionCount,
      sessionMilliseconds: sessionMilliseconds,
      shortBreaksEnabled: shortBreaksEnabled,
      shortBreakMilliseconds: shortBreakMilliseconds,
      longBreaksEnabled: longBreaksEnabled,
      longBreakMilliseconds: longBreakMilliseconds,
    )
  }

  func milliseconds(for phase: Phase) -> Int64 {
    switch phase {
    case .work: sessionMilliseconds
    case .shortBreak: shortBreakMilliseconds
    case .longBreak: longBreakMilliseconds
    }
  }

  func hasSameDurationsAndCount(as other: Self) -> Bool {
    sessionCount == other.sessionCount && sessionMilliseconds == other.sessionMilliseconds
      && shortBreakMilliseconds == other.shortBreakMilliseconds
      && longBreakMilliseconds == other.longBreakMilliseconds
  }
}
