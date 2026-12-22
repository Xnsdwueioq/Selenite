import Foundation

public enum SessionID: Codable, Sendable, Equatable, Hashable {
  case timer(cycleID: UUID, number: Int)
}

public enum SessionCompletion: Codable, Sendable, Equatable {
  case natural
  case finishedEarly
  case cycleEnded
}

public struct Session: Codable, Sendable, Equatable {
  public let id: SessionID
  public let title: String?
  public let completion: SessionCompletion
  public let work: [WorkInterval]
  public let pauses: [ResumedPause]
  private let startedMilliseconds: Int64
  private let endedMilliseconds: Int64

  public var startedAt: Date { TimerTime.date(startedMilliseconds) }
  public var endedAt: Date { TimerTime.date(endedMilliseconds) }
  public var duration: TimeInterval { TimerTime.seconds(work.reduce(0) { $0 + $1.length }) }

  public init(
    id: SessionID,
    title: String?,
    startedAt: Date,
    endedAt: Date,
    completion: SessionCompletion,
    work: [WorkInterval],
    pauses: [ResumedPause],
  ) throws {
    try self.init(
      id: id,
      title: title,
      startedMilliseconds: TimerTime.milliseconds(startedAt),
      endedMilliseconds: TimerTime.milliseconds(endedAt),
      completion: completion,
      work: work,
      pauses: pauses,
    )
  }

  init(
    id: SessionID,
    title: String?,
    startedMilliseconds: Int64,
    endedMilliseconds: Int64,
    completion: SessionCompletion,
    work: [WorkInterval],
    pauses: [ResumedPause],
  ) throws {
    guard case let .timer(_, number) = id, number > 0 else { throw TimerModelError.invalidPhase }
    guard let lastWork = work.last,
          lastWork.endMilliseconds <= endedMilliseconds,
          (pauses.last?.endMilliseconds ?? startedMilliseconds) <= endedMilliseconds,
          completion != .natural || lastWork.endMilliseconds == endedMilliseconds
    else { throw TimerModelError.invalidTimeline }
    try Attempt.validateTimeline(start: startedMilliseconds, work: work, pauses: pauses)

    self.id = id
    self.title = SessionDraft(title: title).title
    self.startedMilliseconds = try TimerTime.validate(startedMilliseconds)
    self.endedMilliseconds = try TimerTime.validate(endedMilliseconds)
    self.completion = completion
    self.work = work
    self.pauses = pauses
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: values.decode(SessionID.self, forKey: .id),
      title: values.decodeIfPresent(String.self, forKey: .title),
      startedMilliseconds: values.decode(Int64.self, forKey: .startedMilliseconds),
      endedMilliseconds: values.decode(Int64.self, forKey: .endedMilliseconds),
      completion: values.decode(SessionCompletion.self, forKey: .completion),
      work: values.decode([WorkInterval].self, forKey: .work),
      pauses: values.decode([ResumedPause].self, forKey: .pauses),
    )
  }
}
