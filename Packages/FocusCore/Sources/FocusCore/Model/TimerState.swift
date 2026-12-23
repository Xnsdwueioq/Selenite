import Foundation

public struct SessionDraft: Codable, Sendable, Equatable {
  public static let defaultTitle = "Selenite"

  public let title: String?

  public init(title: String? = nil) {
    let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.title = trimmed?.isEmpty == true ? nil : trimmed
  }

  var namedForWork: SessionDraft {
    title == nil ? SessionDraft(title: Self.defaultTitle) : self
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(title: try values.decodeIfPresent(String.self, forKey: .title))
  }
}

public enum CyclePosition: Codable, Sendable, Equatable {
  case ready(Phase)
  case running(Attempt, intervalStartedAt: Date)
  case paused(Attempt, pausedSince: Date)

  public var phase: Phase {
    switch self {
    case let .ready(phase): phase
    case let .running(attempt, _), let .paused(attempt, _): attempt.phase
    }
  }

  private enum Stored: Codable {
    case ready(Phase)
    case running(Attempt, intervalStartedAt: Int64)
    case paused(Attempt, pausedSince: Int64)
  }

  public init(from decoder: any Decoder) throws {
    switch try Stored(from: decoder) {
    case let .ready(phase):
      self = .ready(phase)
    case let .running(attempt, start):
      self = .running(attempt, intervalStartedAt: TimerTime.date(try TimerTime.validate(start)))
    case let .paused(attempt, start):
      self = .paused(attempt, pausedSince: TimerTime.date(try TimerTime.validate(start)))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    let stored: Stored =
      switch self {
      case let .ready(phase): .ready(phase)
      case let .running(attempt, start): .running(attempt, intervalStartedAt: try TimerTime.milliseconds(start))
      case let .paused(attempt, start): .paused(attempt, pausedSince: try TimerTime.milliseconds(start))
      }
    try stored.encode(to: encoder)
  }
}

public struct Cycle: Codable, Sendable, Equatable {
  public let id: UUID
  public let plan: TimerConfig
  public let position: CyclePosition
  public let skippedWorkNumbers: Set<Int>

  public init(
    id: UUID,
    plan: TimerConfig,
    position: CyclePosition,
    skippedWorkNumbers: Set<Int> = [],
  ) throws {
    guard PhaseSequence.contains(position.phase, in: plan) else { throw TimerModelError.invalidPhase }
    let passedCount = PhaseSequence.passedWorkCount(at: position.phase, in: plan)
    guard skippedWorkNumbers.allSatisfy({ $0 > 0 && $0 <= passedCount }) else {
      throw TimerModelError.invalidPhase
    }

    switch position {
    case .ready:
      self.position = position
    case let .running(attempt, intervalStartedAt):
      let start = try TimerTime.milliseconds(intervalStartedAt)
      let remaining = plan.milliseconds(for: attempt.phase) - attempt.elapsedActive
      guard start == attempt.lastAction, remaining > 0 else { throw TimerModelError.invalidTimeline }
      _ = try TimerTime.validate(start + remaining)
      self.position = .running(attempt, intervalStartedAt: TimerTime.date(start))
    case let .paused(attempt, pausedSince):
      let start = try TimerTime.milliseconds(pausedSince)
      guard start == attempt.lastAction, attempt.elapsedActive < plan.milliseconds(for: attempt.phase) else {
        throw TimerModelError.invalidTimeline
      }
      self.position = .paused(attempt, pausedSince: TimerTime.date(start))
    }

    self.id = id
    self.plan = plan
    self.skippedWorkNumbers = skippedWorkNumbers
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: values.decode(UUID.self, forKey: .id),
      plan: values.decode(TimerConfig.self, forKey: .plan),
      position: values.decode(CyclePosition.self, forKey: .position),
      skippedWorkNumbers: values.decodeIfPresent(Set<Int>.self, forKey: .skippedWorkNumbers) ?? [],
    )
  }

  func repositioned(to position: CyclePosition) throws -> Cycle {
    try Cycle(id: id, plan: plan, position: position, skippedWorkNumbers: skippedWorkNumbers)
  }

  var boundaryMilliseconds: Int64? {
    guard case let .running(attempt, _) = position else { return nil }
    return attempt.lastAction + plan.milliseconds(for: attempt.phase) - attempt.elapsedActive
  }
}

public struct TimerState: Codable, Sendable, Equatable {
  public let defaults: TimerConfig
  public let autoAdvance: Bool
  public let draft: SessionDraft
  public let cycle: Cycle?

  public init(
    defaults: TimerConfig,
    autoAdvance: Bool = false,
    draft: SessionDraft = SessionDraft(),
    cycle: Cycle? = nil,
  ) {
    self.defaults = defaults
    self.autoAdvance = autoAdvance
    self.draft = draft
    self.cycle = cycle
  }

  public var currentBoundaryDate: Date? { cycle?.boundaryMilliseconds.map(TimerTime.date) }
  public var completedSessions: Int {
    guard let cycle else { return 0 }
    return PhaseSequence.passedWorkCount(at: cycle.position.phase, in: cycle.plan) - cycle.skippedWorkNumbers.count
  }

  public func remaining(at now: Date) -> TimeInterval {
    guard let cycle else { return defaults.sessionDuration }
    let planned = cycle.plan.milliseconds(for: cycle.position.phase)
    switch cycle.position {
    case .ready:
      return TimerTime.seconds(planned)
    case let .paused(attempt, _):
      return TimerTime.seconds(planned - attempt.elapsedActive)
    case let .running(attempt, _):
      let time = (try? TimerTime.milliseconds(now)) ?? attempt.lastAction
      let elapsed = max(0, time - attempt.lastAction)
      return TimerTime.seconds(max(0, planned - attempt.elapsedActive - elapsed))
    }
  }
}

public struct TimerSnapshot: Codable, Sendable, Equatable {
  public let revision: Int64
  public let state: TimerState

  public init(revision: Int64, state: TimerState) throws {
    guard revision >= 0 else { throw TimerModelError.invalidRevision }
    self.revision = revision
    self.state = state
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      revision: values.decode(Int64.self, forKey: .revision),
      state: values.decode(TimerState.self, forKey: .state),
    )
  }
}
