import FocusCore

nonisolated struct TimerReceipt: Sendable, Equatable {
  let snapshot: TimerSnapshot
  let historyRevision: Int64
}

nonisolated enum TimerStoreError: Error, Sendable, Equatable {
  case revisionConflict
  case duplicateSession
  case legacyContainerUnavailable
  case legacyReadFailed
  case unsupportedLegacyVersion
  case invalidLegacySnapshot
  case invalidStoredData
}

nonisolated protocol TimerStoring: Sendable {
  func load(initialState: TimerState) async throws -> TimerReceipt
  func commitTimer(
    expectedRevision: Int64,
    nextState: TimerState,
    sessions: [Session],
  ) async throws -> TimerReceipt
  func history(_ query: HistoryQuery) async throws -> HistoryPage
  func sessionRecord(id: SessionID) async throws -> SessionRecord?
  func recentTitles(matching search: String, limit: Int) async throws -> RecentTitles
  func renameSession(id: SessionID, expectedVersion: Int64, title: String?) async throws -> Int64
  func deleteSession(id: SessionID, expectedVersion: Int64) async throws -> Int64
}
