import FocusCore
import Foundation

nonisolated struct HistoryQuery: Sendable {
  let search: String
  let day: Date?
  let calendar: Calendar
  var offset = 0
  var limit = 40
  var expectedRevision: Int64?
}

nonisolated struct HistoryRow: Sendable, Identifiable {
  let id: SessionID
  let title: String?
  let startedAt: Date
  let endedAt: Date
  let duration: TimeInterval
}

nonisolated struct HistoryDay: Sendable, Identifiable {
  let date: Date
  let totalDuration: TimeInterval
  let rows: [HistoryRow]

  var id: Date { date }
}

nonisolated struct HistoryPage: Sendable {
  let days: [HistoryDay]
  let revision: Int64
  let nextOffset: Int?
}

nonisolated struct SessionRecord: Sendable {
  let session: Session
  let version: Int64
}

nonisolated struct RecentTitles: Sendable {
  let titles: [String]
  let revision: Int64
}

nonisolated enum HistoryStoreError: Error, Equatable, Sendable {
  case sessionMissing
  case versionConflict
  case historyChanged
  case invalidQuery
}

nonisolated enum DisciplineName {
  static func key(_ title: String?) -> String? {
    SessionDraft(title: title).title?.precomposedStringWithCanonicalMapping
      .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
  }
}
