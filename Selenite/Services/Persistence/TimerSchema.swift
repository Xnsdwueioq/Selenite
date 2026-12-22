import FocusCore
import Foundation
import SwiftData

nonisolated enum TimerSchemaV1: VersionedSchema {
  static let versionIdentifier = Schema.Version(1, 0, 0)
  static var models: [any PersistentModel.Type] {
    [StoredTimer.self, StoredSession.self, StoredWorkInterval.self, StoredPause.self, StoreMetadata.self]
  }

  @Model
  final class StoredTimer {
    var revision: Int64
    var formatVersion: Int
    var state: Data

    init(revision: Int64, formatVersion: Int, state: Data) {
      self.revision = revision
      self.formatVersion = formatVersion
      self.state = state
    }
  }

  @Model
  final class StoreMetadata {
    var historyRevision: Int64
    var legacyImportCompleted: Bool

    init(historyRevision: Int64, legacyImportCompleted: Bool) {
      self.historyRevision = historyRevision
      self.legacyImportCompleted = legacyImportCompleted
    }
  }

  @Model
  final class StoredSession {
    @Attribute(.unique) var key: String
    var version: Int64
    var title: String?
    var startedAt: Int64
    var endedAt: Int64
    var completion: String
    @Relationship(deleteRule: .cascade, inverse: \StoredWorkInterval.session)
    var work: [StoredWorkInterval]
    @Relationship(deleteRule: .cascade, inverse: \StoredPause.session)
    var pauses: [StoredPause]

    init(key: String, session: Session) throws {
      self.key = key
      version = 0
      title = session.title
      startedAt = try Self.milliseconds(session.startedAt)
      endedAt = try Self.milliseconds(session.endedAt)
      switch session.completion {
      case .natural: completion = "natural"
      case .finishedEarly: completion = "finishedEarly"
      case .cycleEnded: completion = "cycleEnded"
      }
      work = try session.work.enumerated().map { ordinal, interval in
        try StoredWorkInterval(
          ordinal: ordinal,
          start: Self.milliseconds(interval.start),
          end: Self.milliseconds(interval.end),
        )
      }
      pauses = try session.pauses.enumerated().map { ordinal, pause in
        try StoredPause(
          ordinal: ordinal,
          pausedAt: Self.milliseconds(pause.pausedAt),
          resumedAt: Self.milliseconds(pause.resumedAt),
        )
      }
    }

    func value(id: SessionID) throws -> Session {
      let completion: SessionCompletion
      switch self.completion {
      case "natural": completion = .natural
      case "finishedEarly": completion = .finishedEarly
      case "cycleEnded": completion = .cycleEnded
      default: throw TimerStoreError.invalidStoredData
      }
      let orderedWork = work.sorted { $0.ordinal < $1.ordinal }
      let orderedPauses = pauses.sorted { $0.ordinal < $1.ordinal }
      guard version >= 0,
            orderedWork.enumerated().allSatisfy({ $0.offset == $0.element.ordinal }),
            orderedPauses.enumerated().allSatisfy({ $0.offset == $0.element.ordinal })
      else { throw TimerStoreError.invalidStoredData }
      do {
        return try Session(
          id: id,
          title: title,
          startedAt: Self.date(startedAt),
          endedAt: Self.date(endedAt),
          completion: completion,
          work: orderedWork.map { try WorkInterval(start: Self.date($0.start), end: Self.date($0.end)) },
          pauses: orderedPauses.map {
            try ResumedPause(pausedAt: Self.date($0.pausedAt), resumedAt: Self.date($0.resumedAt))
          },
        )
      } catch {
        throw TimerStoreError.invalidStoredData
      }
    }

    private static func milliseconds(_ date: Date) throws -> Int64 {
      guard let value = Int64(exactly: (date.timeIntervalSince1970 * 1_000).rounded()) else {
        throw TimerStoreError.invalidStoredData
      }
      return value
    }

    private static func date(_ milliseconds: Int64) -> Date {
      Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }
  }

  @Model
  final class StoredWorkInterval {
    var ordinal: Int
    var start: Int64
    var end: Int64
    var session: StoredSession?

    init(ordinal: Int, start: Int64, end: Int64) {
      self.ordinal = ordinal
      self.start = start
      self.end = end
    }
  }

  @Model
  final class StoredPause {
    var ordinal: Int
    var pausedAt: Int64
    var resumedAt: Int64
    var session: StoredSession?

    init(ordinal: Int, pausedAt: Int64, resumedAt: Int64) {
      self.ordinal = ordinal
      self.pausedAt = pausedAt
      self.resumedAt = resumedAt
    }
  }
}
