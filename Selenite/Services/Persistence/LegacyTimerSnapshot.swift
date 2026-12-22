import FocusCore
import Foundation

nonisolated struct LegacyTimerSnapshot: Decodable {
  private struct Version: Decodable {
    let version: Int?
    let formatVersion: Int?
  }

  private struct Config: Decodable {
    let sessionCount: Int
    let sessionDuration: TimeInterval
    let shortBreaksEnabled: Bool
    let shortBreakDuration: TimeInterval
    let longBreaksEnabled: Bool
    let longBreakDuration: TimeInterval
    let autoAdvance: Bool
  }

  private enum LegacyPhase: Decodable {
    case idle
    case work(index: Int)
    case shortBreak(afterIndex: Int)
    case longBreak
    indirect case awaiting(next: LegacyPhase)
    case finished
  }

  /// The old DateInterval encoding uses a start and a duration.
  private struct Interval: Decodable {
    let start: Date
    let duration: TimeInterval
  }

  private let config: Config
  private let phase: LegacyPhase
  private let completedIndices: Set<Int>
  private let sessionTitle: String
  private let cycleID: UUID?
  private let workedIntervals: [Interval]
  private let currentIntervalStart: Date?

  static func read(from url: URL?, makeID: () -> UUID) throws -> TimerState? {
    guard let url else { return nil }

    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
      return nil
    } catch {
      throw TimerStoreError.legacyReadFailed
    }

    do {
      let decoder = JSONDecoder()
      let version = try decoder.decode(Version.self, from: data)
      guard [version.version, version.formatVersion].compactMap({ $0 }).allSatisfy({ $0 == 0 }) else {
        throw TimerStoreError.unsupportedLegacyVersion
      }
      return try decoder.decode(Self.self, from: data).state(makeID: makeID)
    } catch let error as TimerStoreError {
      throw error
    } catch {
      throw TimerStoreError.invalidLegacySnapshot
    }
  }

  private func state(makeID: () -> UUID) throws -> TimerState {
    let defaults = try TimerConfig(
      sessionCount: config.sessionCount,
      sessionDuration: config.sessionDuration,
      shortBreaksEnabled: config.shortBreaksEnabled,
      shortBreakDuration: config.shortBreakDuration,
      longBreaksEnabled: config.longBreaksEnabled,
      longBreakDuration: config.longBreakDuration,
    )
    guard completedIndices.allSatisfy({ $0 >= 0 && $0 < defaults.sessionCount }) else {
      throw TimerStoreError.invalidLegacySnapshot
    }
    let draft = SessionDraft(title: sessionTitle)
    let cycle: Cycle?
    switch phase {
    case .idle, .finished:
      cycle = nil
    case let .awaiting(next):
      guard workedIntervals.isEmpty, currentIntervalStart == nil else {
        throw TimerStoreError.invalidLegacySnapshot
      }
      cycle = try Cycle(id: cycleID ?? makeID(), plan: defaults, position: .ready(workPhase(next)))
    case .work, .shortBreak, .longBreak:
      let position = try activePosition(phase: workPhase(phase))
      cycle = try Cycle(id: cycleID ?? makeID(), plan: defaults, position: position)
    }
    return TimerState(defaults: defaults, autoAdvance: config.autoAdvance, draft: draft, cycle: cycle)
  }

  private func workPhase(_ phase: LegacyPhase) throws -> Phase {
    switch phase {
    case let .work(index) where index >= 0 && index < config.sessionCount:
      return .work(number: index + 1)
    case let .shortBreak(afterIndex) where afterIndex >= 0 && afterIndex < config.sessionCount - 1:
      return .shortBreak(afterNumber: afterIndex + 1)
    case .longBreak:
      return .longBreak
    default:
      throw TimerStoreError.invalidLegacySnapshot
    }
  }

  private func activePosition(phase: Phase) throws -> CyclePosition {
    guard let sourceStart = workedIntervals.first?.start ?? currentIntervalStart else {
      throw TimerStoreError.invalidLegacySnapshot
    }
    let planned: TimeInterval
    switch phase {
    case .work: planned = config.sessionDuration
    case .shortBreak: planned = config.shortBreakDuration
    case .longBreak: planned = config.longBreakDuration
    }

    var timeline = try LegacyTimeline(start: sourceStart, planned: planned)
    for interval in workedIntervals {
      try timeline.appendWork(interval)
    }
    if let currentIntervalStart {
      try timeline.resume(at: currentIntervalStart)
    }

    let attempt = try Attempt(
      phase: phase,
      startedAt: timeline.startedAt,
      closedActiveSpans: timeline.work,
      resumedPauses: timeline.pauses,
    )
    if currentIntervalStart != nil {
      return .running(attempt, intervalStartedAt: timeline.cursor)
    }
    return .paused(attempt, pausedSince: timeline.cursor)
  }

  private struct LegacyTimeline {
    let startedAt: Date
    var cursor: Date
    var work: [WorkInterval] = []
    var pauses: [ResumedPause] = []

    private let planned: TimeInterval
    private let plannedMillis: Int64
    private var sourceEnd: Date
    private var activeTotal: TimeInterval = 0
    private var pausedTotal: TimeInterval = 0

    init(start: Date, planned: TimeInterval) throws {
      sourceEnd = start
      self.planned = planned
      plannedMillis = try Self.milliseconds(planned)
      startedAt = Date(timeIntervalSince1970: Double(try Self.milliseconds(start.timeIntervalSince1970)) / 1_000)
      cursor = startedAt
    }

    mutating func appendWork(_ interval: Interval) throws {
      guard interval.duration.isFinite, interval.duration >= 0 else {
        throw TimerStoreError.invalidLegacySnapshot
      }
      try resume(at: interval.start)
      let start = cursor
      activeTotal += interval.duration
      guard activeTotal < planned else { throw TimerStoreError.invalidLegacySnapshot }
      sourceEnd = interval.start.addingTimeInterval(interval.duration)
      try advanceCursor()
      if start < cursor {
        work.append(try WorkInterval(start: start, end: cursor))
      }
    }

    mutating func resume(at date: Date) throws {
      guard date >= sourceEnd else { throw TimerStoreError.invalidLegacySnapshot }
      let start = cursor
      pausedTotal += date.timeIntervalSince(sourceEnd)
      sourceEnd = date
      try advanceCursor()
      if start < cursor {
        pauses.append(try ResumedPause(pausedAt: start, resumedAt: cursor))
      }
    }

    private mutating func advanceCursor() throws {
      // An unfinished legacy phase can round up to its full plan. Keep the
      // last millisecond for the remaining work and move adjacent endpoints
      // together so quantization doesn't fabricate a pause or an overlap.
      let active = min(try Self.milliseconds(activeTotal), plannedMillis - 1)
      let paused = try Self.milliseconds(pausedTotal)
      let (elapsed, overflow) = active.addingReportingOverflow(paused)
      guard !overflow else { throw TimerStoreError.invalidLegacySnapshot }
      cursor = startedAt.addingTimeInterval(Double(elapsed) / 1_000)
    }

    private static func milliseconds(_ seconds: TimeInterval) throws -> Int64 {
      guard let value = Int64(exactly: (seconds * 1_000).rounded()) else {
        throw TimerStoreError.invalidLegacySnapshot
      }
      return value
    }
  }
}
