import Foundation

public struct WorkInterval: Codable, Sendable, Equatable {
  let startMilliseconds: Int64
  let endMilliseconds: Int64

  public var start: Date { TimerTime.date(startMilliseconds) }
  public var end: Date { TimerTime.date(endMilliseconds) }
  public var duration: TimeInterval { TimerTime.seconds(length) }
  var length: Int64 { endMilliseconds - startMilliseconds }

  public init(start: Date, end: Date) throws {
    try self.init(startMilliseconds: TimerTime.milliseconds(start), endMilliseconds: TimerTime.milliseconds(end))
  }

  init(startMilliseconds: Int64, endMilliseconds: Int64) throws {
    guard startMilliseconds < endMilliseconds else { throw TimerModelError.invalidTimeline }
    self.startMilliseconds = try TimerTime.validate(startMilliseconds)
    self.endMilliseconds = try TimerTime.validate(endMilliseconds)
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      startMilliseconds: values.decode(Int64.self, forKey: .startMilliseconds),
      endMilliseconds: values.decode(Int64.self, forKey: .endMilliseconds),
    )
  }
}

public struct ResumedPause: Codable, Sendable, Equatable {
  private let interval: WorkInterval
  public var pausedAt: Date { interval.start }
  public var resumedAt: Date { interval.end }
  public var duration: TimeInterval { interval.duration }
  var startMilliseconds: Int64 { interval.startMilliseconds }
  var endMilliseconds: Int64 { interval.endMilliseconds }

  public init(pausedAt: Date, resumedAt: Date) throws {
    interval = try WorkInterval(start: pausedAt, end: resumedAt)
  }

  init(startMilliseconds: Int64, endMilliseconds: Int64) throws {
    interval = try WorkInterval(startMilliseconds: startMilliseconds, endMilliseconds: endMilliseconds)
  }
}

public struct Attempt: Codable, Sendable, Equatable {
  public let phase: Phase
  let startedMilliseconds: Int64
  public let closedActiveSpans: [WorkInterval]
  public let resumedPauses: [ResumedPause]
  public var startedAt: Date { TimerTime.date(startedMilliseconds) }

  var elapsedActive: Int64 { closedActiveSpans.reduce(0) { $0 + $1.length } }
  var lastAction: Int64 {
    max(closedActiveSpans.last?.endMilliseconds ?? startedMilliseconds,
        resumedPauses.last?.endMilliseconds ?? startedMilliseconds)
  }

  public init(
    phase: Phase,
    startedAt: Date,
    closedActiveSpans: [WorkInterval] = [],
    resumedPauses: [ResumedPause] = [],
  ) throws {
    try self.init(
      phase: phase,
      startedMilliseconds: TimerTime.milliseconds(startedAt),
      closedActiveSpans: closedActiveSpans,
      resumedPauses: resumedPauses,
    )
  }

  init(
    phase: Phase,
    startedMilliseconds: Int64,
    closedActiveSpans: [WorkInterval] = [],
    resumedPauses: [ResumedPause] = [],
  ) throws {
    try Self.validateTimeline(start: startedMilliseconds, work: closedActiveSpans, pauses: resumedPauses)
    self.phase = phase
    self.startedMilliseconds = try TimerTime.validate(startedMilliseconds)
    self.closedActiveSpans = closedActiveSpans
    self.resumedPauses = resumedPauses
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      phase: values.decode(Phase.self, forKey: .phase),
      startedMilliseconds: values.decode(Int64.self, forKey: .startedMilliseconds),
      closedActiveSpans: values.decode([WorkInterval].self, forKey: .closedActiveSpans),
      resumedPauses: values.decode([ResumedPause].self, forKey: .resumedPauses),
    )
  }

  static func validateTimeline(start: Int64, work: [WorkInterval], pauses: [ResumedPause]) throws {
    var cursor = start
    var workIndex = 0
    var pauseIndex = 0
    while workIndex < work.count || pauseIndex < pauses.count {
      if workIndex < work.count, work[workIndex].startMilliseconds == cursor {
        cursor = work[workIndex].endMilliseconds
        workIndex += 1
      } else if pauseIndex < pauses.count, pauses[pauseIndex].startMilliseconds == cursor {
        cursor = pauses[pauseIndex].endMilliseconds
        pauseIndex += 1
      } else {
        throw TimerModelError.invalidTimeline
      }
    }
  }
}
