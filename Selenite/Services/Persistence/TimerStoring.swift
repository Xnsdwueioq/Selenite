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
}
