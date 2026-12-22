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

private extension SessionID {
  nonisolated var storageKey: String {
    switch self {
    case let .timer(cycleID, number): "timer:\(cycleID.uuidString):\(number)"
    }
  }
}
