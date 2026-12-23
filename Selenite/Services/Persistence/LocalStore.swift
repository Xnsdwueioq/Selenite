import FocusCore
import Foundation
import SwiftData

actor LocalStore: ModelActor, TimerStoring {
  nonisolated let modelExecutor: any ModelExecutor
  nonisolated let modelContainer: ModelContainer

  private let legacyURL: @Sendable () throws -> URL?
  private let makeID: @Sendable () -> UUID
  private let formatVersion = 1

  nonisolated static func open(
    inMemory: Bool = false,
    legacyURL: @escaping @Sendable () throws -> URL?,
    makeID: @escaping @Sendable () -> UUID,
  ) throws -> LocalStore {
    let schema = Schema(versionedSchema: TimerSchemaV1.self)
    let configuration = ModelConfiguration(
      "Timer",
      schema: schema,
      isStoredInMemoryOnly: inMemory,
      groupContainer: .none,
      cloudKitDatabase: .none,
    )
    return try LocalStore(configuration: configuration, legacyURL: legacyURL, makeID: makeID)
  }

  init(
    configuration: ModelConfiguration,
    legacyURL: @escaping @Sendable () throws -> URL?,
    makeID: @escaping @Sendable () -> UUID,
  ) throws {
    let schema = Schema(versionedSchema: TimerSchemaV1.self)
    let container = try ModelContainer(for: schema, configurations: [configuration])
    let context = ModelContext(container)
    context.autosaveEnabled = false
    modelContainer = container
    modelExecutor = DefaultSerialModelExecutor(modelContext: context)
    self.legacyURL = legacyURL
    self.makeID = makeID
  }

  func load(initialState: TimerState) throws -> TimerReceipt {
    if let (timer, metadata) = try storedState() {
      let snapshot: TimerSnapshot
      do {
        let state = try JSONDecoder().decode(TimerState.self, from: timer.state)
        snapshot = try TimerSnapshot(revision: timer.revision, state: state)
      } catch {
        throw TimerStoreError.invalidStoredData
      }
      return TimerReceipt(snapshot: snapshot, historyRevision: metadata.historyRevision)
    }
    let imported = try LegacyTimerSnapshot.read(from: legacyURL(), makeID: makeID)
    return try initialize(state: imported ?? initialState)
  }

  func startFresh(initialState: TimerState) throws -> TimerReceipt {
    guard try storedState() == nil else { throw TimerStoreError.revisionConflict }
    return try initialize(state: initialState)
  }

  func commitTimer(
    expectedRevision: Int64,
    nextState: TimerState,
    sessions: [Session],
  ) throws -> TimerReceipt {
    let data = try JSONEncoder().encode(nextState)
    return try transaction {
      guard let (timer, metadata) = try storedState() else { throw TimerStoreError.invalidStoredData }
      guard timer.revision == expectedRevision else { throw TimerStoreError.revisionConflict }
      guard timer.revision < Int64.max,
            sessions.isEmpty || metadata.historyRevision < Int64.max
      else { throw TimerStoreError.invalidStoredData }

      let revision = timer.revision + 1
      let historyRevision = metadata.historyRevision + (sessions.isEmpty ? 0 : 1)
      let snapshot = try TimerSnapshot(revision: revision, state: nextState)
      var keys = Set<String>()
      for session in sessions {
        let key = session.id.storageKey
        guard keys.insert(key).inserted, try storedSession(key: key) == nil else {
          throw TimerStoreError.duplicateSession
        }
        try modelContext.insert(TimerSchemaV1.StoredSession(key: key, session: session))
      }
      timer.state = data
      timer.revision = revision
      metadata.historyRevision = historyRevision
      return TimerReceipt(snapshot: snapshot, historyRevision: historyRevision)
    }
  }

  func session(id: SessionID) throws -> Session? {
    try storedSession(key: id.storageKey)?.value(id: id)
  }

  private func initialize(state: TimerState) throws -> TimerReceipt {
    let snapshot = try TimerSnapshot(revision: 0, state: state)
    let data = try JSONEncoder().encode(state)
    try transaction {
      modelContext.insert(TimerSchemaV1.StoredTimer(revision: 0, formatVersion: formatVersion, state: data))
      modelContext.insert(TimerSchemaV1.StoreMetadata(historyRevision: 0, legacyImportCompleted: true))
    }
    return TimerReceipt(snapshot: snapshot, historyRevision: 0)
  }

  private func transaction<Result>(_ body: () throws -> Result) throws -> Result {
    do {
      var result: Result?
      try modelContext.transaction {
        result = try body()
      }
      guard let result else { throw TimerStoreError.invalidStoredData }
      return result
    } catch {
      modelContext.rollback()
      throw error
    }
  }

  private func storedState() throws -> (TimerSchemaV1.StoredTimer, TimerSchemaV1.StoreMetadata)? {
    var timers = FetchDescriptor<TimerSchemaV1.StoredTimer>()
    timers.fetchLimit = 2
    var metadata = FetchDescriptor<TimerSchemaV1.StoreMetadata>()
    metadata.fetchLimit = 2
    let storedTimers = try modelContext.fetch(timers)
    let storedMetadata = try modelContext.fetch(metadata)

    if storedTimers.isEmpty, storedMetadata.isEmpty {
      var sessions = FetchDescriptor<TimerSchemaV1.StoredSession>()
      sessions.fetchLimit = 1
      guard try modelContext.fetch(sessions).isEmpty else { throw TimerStoreError.invalidStoredData }
      return nil
    }
    guard storedTimers.count == 1,
          storedMetadata.count == 1,
          let timer = storedTimers.first,
          let metadata = storedMetadata.first,
          timer.formatVersion == formatVersion,
          timer.revision >= 0,
          metadata.legacyImportCompleted,
          metadata.historyRevision >= 0
    else { throw TimerStoreError.invalidStoredData }
    return (timer, metadata)
  }

  private func storedSession(key: String) throws -> TimerSchemaV1.StoredSession? {
    var descriptor = FetchDescriptor<TimerSchemaV1.StoredSession>(
      predicate: #Predicate { $0.key == key },
    )
    descriptor.fetchLimit = 1
    return try modelContext.fetch(descriptor).first
  }
}

extension LocalStore {
  func history(_ query: HistoryQuery) throws -> HistoryPage {
    guard query.offset >= 0, query.limit > 0, query.limit <= 200,
          query.offset <= Int.max - query.limit
    else { throw HistoryStoreError.invalidQuery }
    let revision = try storedState()?.1.historyRevision ?? 0
    if let expected = query.expectedRevision, expected != revision {
      throw HistoryStoreError.historyChanged
    }
    let search = DisciplineName.key(query.search)
    let selectedDay = try query.day.map { try dayInterval(for: $0, calendar: query.calendar) }
    let slice = try historySlice(query: query, day: selectedDay, search: search)
    let days = try historyDays(slice, calendar: query.calendar, search: search)
    return HistoryPage(
      days: days,
      revision: revision,
      nextOffset: slice.hasMore ? query.offset + query.limit : nil,
    )
  }

  func sessionRecord(id: SessionID) throws -> SessionRecord? {
    guard let row = try storedSession(key: id.storageKey) else { return nil }
    return try SessionRecord(session: row.value(id: id), version: row.version)
  }

  func recentTitles(matching search: String, limit: Int) throws -> RecentTitles {
    guard (0 ... 200).contains(limit) else { throw HistoryStoreError.invalidQuery }
    let revision = try storedState()?.1.historyRevision ?? 0
    guard limit > 0 else { return RecentTitles(titles: [], revision: revision) }
    let term = DisciplineName.key(search)
    var descriptor = FetchDescriptor<TimerSchemaV1.StoredSession>(
      sortBy: [SortDescriptor(\.endedAt, order: .reverse), SortDescriptor(\.key, order: .reverse)],
    )
    descriptor.includePendingChanges = false
    var seen: Set<String> = []
    var titles: [String] = []
    for row in try modelContext.fetch(descriptor, batchSize: 128) {
      try Task.checkCancellation()
      guard let title = row.title, let key = DisciplineName.key(title),
            term.map(key.contains) != false, seen.insert(key).inserted
      else { continue }
      titles.append(title)
      if titles.count == limit { break }
    }
    return RecentTitles(titles: titles, revision: revision)
  }

  func renameSession(id: SessionID, expectedVersion: Int64, title: String?) throws -> Int64 {
    let title = SessionDraft(title: title).title
    return try editSession(id: id, expectedVersion: expectedVersion) { row in
      guard row.title != title else { return false }
      guard row.version < Int64.max else { throw TimerStoreError.invalidStoredData }
      row.title = title
      row.version += 1
      return true
    }
  }

  func deleteSession(id: SessionID, expectedVersion: Int64) throws -> Int64 {
    try editSession(id: id, expectedVersion: expectedVersion) { row in
      modelContext.delete(row)
      return true
    }
  }

  private func editSession(
    id: SessionID,
    expectedVersion: Int64,
    _ edit: (TimerSchemaV1.StoredSession) throws -> Bool,
  ) throws -> Int64 {
    try transaction {
      guard let row = try storedSession(key: id.storageKey) else { throw HistoryStoreError.sessionMissing }
      guard row.version >= 0,
            let (_, metadata) = try storedState(),
            metadata.historyRevision < Int64.max
      else { throw TimerStoreError.invalidStoredData }
      guard row.version == expectedVersion else { throw HistoryStoreError.versionConflict }
      if try edit(row) { metadata.historyRevision += 1 }
      return metadata.historyRevision
    }
  }

  private struct HistorySlice {
    var keys: Set<String> = []
    var newestDay: DateInterval?
    var oldestDay: DateInterval?
    var hasMore = false
  }

  private func historySlice(
    query: HistoryQuery,
    day: DateInterval?,
    search: String?,
  ) throws -> HistorySlice {
    let dateRange = day.map { $0.start ..< $0.end }
    var descriptor = try historyDescriptor(in: dateRange)
    var matched = 0
    if search == nil {
      descriptor.fetchOffset = query.offset
      descriptor.fetchLimit = query.limit + 1
      matched = query.offset
    }
    var slice = HistorySlice()
    for row in try modelContext.fetch(descriptor, batchSize: 128) {
      try Task.checkCancellation()
      guard row.matches(search) else { continue }
      if matched >= query.offset {
        if slice.keys.count == query.limit {
          slice.hasMore = true
          break
        }
        let date = try dayInterval(for: row.startDate, calendar: query.calendar)
        if slice.newestDay == nil { slice.newestDay = date }
        slice.oldestDay = date
        slice.keys.insert(row.key)
      }
      matched += 1
    }
    return slice
  }

  private func historyDays(
    _ slice: HistorySlice,
    calendar: Calendar,
    search: String?,
  ) throws -> [HistoryDay] {
    guard let first = slice.oldestDay, let last = slice.newestDay else { return [] }
    var descriptor = try historyDescriptor(in: first.start ..< last.end)
    descriptor.relationshipKeyPathsForPrefetching = [\.work]
    var groups: [HistoryDay] = []
    var date = last.start
    var duration: TimeInterval = 0
    var rows: [HistoryRow] = []
    for row in try modelContext.fetch(descriptor, batchSize: 128) {
      try Task.checkCancellation()
      guard row.matches(search) else { continue }
      let rowDate = calendar.startOfDay(for: row.startDate)
      if rowDate != date {
        if !rows.isEmpty { groups.append(HistoryDay(date: date, totalDuration: duration, rows: rows)) }
        date = rowDate
        duration = 0
        rows = []
      }
      let focus = try row.focusDuration()
      duration += focus
      if slice.keys.contains(row.key) {
        rows.append(try row.summary(duration: focus))
      }
    }
    if !rows.isEmpty { groups.append(HistoryDay(date: date, totalDuration: duration, rows: rows)) }
    return groups
  }

  private func historyDescriptor(in range: Range<Date>?) throws -> FetchDescriptor<TimerSchemaV1.StoredSession> {
    let predicate: Predicate<TimerSchemaV1.StoredSession>?
    if let range {
      let lower = try databaseBoundary(for: range.lowerBound)
      let upper = try databaseBoundary(for: range.upperBound)
      predicate = #Predicate { $0.startedAt >= lower && $0.startedAt < upper }
    } else {
      predicate = nil
    }
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [SortDescriptor(\.startedAt, order: .reverse), SortDescriptor(\.key, order: .reverse)],
    )
    descriptor.includePendingChanges = false
    return descriptor
  }

  private func dayInterval(for date: Date, calendar: Calendar) throws -> DateInterval {
    guard date.timeIntervalSince1970.isFinite, let interval = calendar.dateInterval(of: .day, for: date)
    else { throw HistoryStoreError.invalidQuery }
    return interval
  }

  private func databaseBoundary(for date: Date) throws -> Int64 {
    guard let value = Int64(exactly: (date.timeIntervalSince1970 * 1_000).rounded(.up))
    else { throw HistoryStoreError.invalidQuery }
    return value
  }
}

private extension TimerSchemaV1.StoredSession {
  var startDate: Date { Date(timeIntervalSince1970: Double(startedAt) / 1_000) }

  func matches(_ search: String?) -> Bool {
    guard let search else { return true }
    return DisciplineName.key(title)?.contains(search) == true
  }

  func focusDuration() throws -> TimeInterval {
    var duration: TimeInterval = 0
    guard !work.isEmpty else { throw TimerStoreError.invalidStoredData }
    for interval in work {
      let (milliseconds, overflow) = interval.end.subtractingReportingOverflow(interval.start)
      guard !overflow, milliseconds > 0 else { throw TimerStoreError.invalidStoredData }
      duration += Double(milliseconds) / 1_000
    }
    return duration
  }

  func summary(duration: TimeInterval) throws -> HistoryRow {
    let id = try SessionID(storageKey: key)
    guard endedAt > startedAt else { throw TimerStoreError.invalidStoredData }
    return HistoryRow(
      id: id,
      title: title,
      startedAt: startDate,
      endedAt: Date(timeIntervalSince1970: Double(endedAt) / 1_000),
      duration: duration,
    )
  }
}

private extension SessionID {
  nonisolated init(storageKey: String) throws {
    let components = storageKey.split(separator: ":")
    guard components.count == 3, components[0] == "timer",
          let cycleID = UUID(uuidString: String(components[1])),
          let number = Int(components[2]), number > 0
    else { throw TimerStoreError.invalidStoredData }
    self = .timer(cycleID: cycleID, number: number)
  }

  nonisolated var storageKey: String {
    switch self {
    case let .timer(cycleID, number): "timer:\(cycleID.uuidString):\(number)"
    }
  }
}
