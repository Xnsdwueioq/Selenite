import FocusCore
import Foundation
@testable import Selenite
import SwiftData
import Testing

@MainActor
@Suite("Хранилище истории")
struct HistoryStoreTests {
  @Test
  func sessionCrossingMidnightBelongsToItsStartDayWithFullPageTotals() async throws {
    let midnight = Date(timeIntervalSince1970: 1_728_000_000)
    let crossing = try makeSession(number: 1, title: "Swift", start: midnight - 20, seconds: 60)
    let sameDay = try makeSession(number: 2, title: "SwiftUI", start: midnight - 120, seconds: 25)
    let nextDay = try makeSession(number: 3, title: "Swift", start: midnight + 10, seconds: 30)
    let store = try await opened(with: [crossing, nextDay, sameDay])

    var query = HistoryQuery(search: " SWIFT ", day: midnight - 1, calendar: calendar(), limit: 1)
    let first = try await store.history(query)
    #expect(first.days.first?.rows.map(\.id) == [crossing.id])
    #expect(first.days.first?.totalDuration == 85)
    #expect(first.days.first?.date == midnight - 86_400)
    #expect(first.nextOffset == 1)

    query.offset = try #require(first.nextOffset)
    query.expectedRevision = first.revision
    let last = try await store.history(query)
    #expect(last.days.first?.rows.map(\.id) == [sameDay.id])
    #expect(last.days.first?.totalDuration == 85)
    #expect(last.nextOffset == nil)

    let tomorrow = try await store.history(HistoryQuery(search: "", day: midnight, calendar: calendar()))
    #expect(tomorrow.days.first?.rows.map(\.id) == [nextDay.id])
    #expect(tomorrow.days.first?.totalDuration == 30)
    let zoned = try await store.history(HistoryQuery(search: "", day: midnight, calendar: calendar(offset: 3_600)))
    #expect(zoned.days.first?.rows.map(\.id) == [nextDay.id, crossing.id, sameDay.id])
    #expect(zoned.days.first?.totalDuration == 115)
  }

  @Test
  func orderingIsStableAndEditsInvalidateContinuation() async throws {
    let start = Date(timeIntervalSince1970: 1_728_000_000)
    let first = try makeSession(number: 1, title: "First", start: start)
    let second = try makeSession(number: 2, title: "Second", start: start)
    let store = try await opened(with: [first, second])

    var query = HistoryQuery(search: "", day: nil, calendar: calendar(), limit: 1)
    let page = try await store.history(query)
    #expect(page.days.first?.rows.map(\.id) == [second.id])
    query.offset = try #require(page.nextOffset)
    query.expectedRevision = page.revision

    let next = try await store.history(query)
    #expect(next.days.first?.rows.map(\.id) == [first.id])
    #expect(try await store.renameSession(id: first.id, expectedVersion: 0, title: "Changed") == page.revision + 1)

    await #expect(throws: HistoryStoreError.historyChanged) { try await store.history(query) }
  }

  @Test
  func renameAndDeleteUpdateTitlesAndRejectStaleRecordVersions() async throws {
    let start = Date(timeIntervalSince1970: 1_728_000_000)
    let old = try makeSession(number: 1, title: "Étude", start: start)
    let recent = try makeSession(number: 2, title: "ÉTUDE", start: start + 150, paused: true)
    let untitled = try makeSession(number: 3, title: nil, start: start + 300)
    let store = try await opened(with: [old, recent, untitled])
    let search = "  e\u{301}tu  "

    let found = try await store.recentTitles(matching: search, limit: 3)
    #expect(found.titles == ["ÉTUDE"])
    let history = try await store.history(HistoryQuery(search: search, day: nil, calendar: calendar()))
    #expect(history.days.first?.rows.map(\.id) == [recent.id, old.id])

    let renamed = try await store.renameSession(id: recent.id, expectedVersion: 0, title: " SwiftUI ")
    #expect(renamed == found.revision + 1)
    let record = try #require(try await store.sessionRecord(id: recent.id))
    #expect(record.version == 1)
    #expect(record.session.title == "SwiftUI")
    #expect(record.session.work == recent.work)
    #expect(record.session.pauses == recent.pauses)
    #expect(record.session.completion == recent.completion)

    await #expect(throws: HistoryStoreError.versionConflict) {
      try await store.renameSession(id: recent.id, expectedVersion: 0, title: "Wrong")
    }
    await #expect(throws: HistoryStoreError.versionConflict) {
      try await store.deleteSession(id: recent.id, expectedVersion: 0)
    }
    #expect(try await store.recentTitles(matching: search, limit: 3).titles == ["Étude"])

    _ = try await store.deleteSession(id: old.id, expectedVersion: 0)
    let afterDelete = try await store.recentTitles(matching: search, limit: 3)
    #expect(afterDelete.titles.isEmpty)
    #expect(afterDelete.revision == renamed + 1)
    #expect(try await store.sessionRecord(id: old.id) == nil)
    await #expect(throws: HistoryStoreError.sessionMissing) {
      try await store.deleteSession(id: old.id, expectedVersion: 0)
    }

    _ = try await store.deleteSession(id: recent.id, expectedVersion: record.version)
    let probe = ModelContext(store.modelContainer)
    #expect(try probe.fetchCount(FetchDescriptor<TimerSchemaV1.StoredWorkInterval>()) == 1)
    #expect(try probe.fetchCount(FetchDescriptor<TimerSchemaV1.StoredPause>()) == 0)
  }

  private func opened(with sessions: [Session]) async throws -> LocalStore {
    let store = try LocalStore.open(inMemory: true, legacyURL: { nil }, makeID: { UUID() })
    let initial = TimerState(defaults: TimerConfig.default)
    _ = try await store.load(initialState: initial)
    _ = try await store.commitTimer(expectedRevision: 0, nextState: initial, sessions: sessions)
    return store
  }

  private func calendar(offset: Int = 0) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: offset) ?? .gmt
    return calendar
  }

  private func makeSession(
    number: Int,
    title: String?,
    start: Date,
    seconds: TimeInterval = 20,
    paused: Bool = false,
  ) throws -> Session {
    let cycleID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    let finish = start + seconds + (paused ? 10 : 0)
    let work: [WorkInterval]
    let pauses: [ResumedPause]
    if paused {
      work = [
        try WorkInterval(start: start, end: start + 5),
        try WorkInterval(start: start + 15, end: finish),
      ]
      pauses = [try ResumedPause(pausedAt: start + 5, resumedAt: start + 15)]
    } else {
      work = [try WorkInterval(start: start, end: finish)]
      pauses = []
    }
    return try Session(
      id: .timer(cycleID: cycleID, number: number),
      title: title,
      startedAt: start,
      endedAt: finish,
      completion: .finishedEarly,
      work: work,
      pauses: pauses,
    )
  }
}
