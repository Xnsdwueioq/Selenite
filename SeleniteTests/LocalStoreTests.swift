import FocusCore
import Foundation
@testable import Selenite
import SwiftData
import Testing

struct LocalStoreTests {
  @Test func conflictingRevisionAndDuplicateRollBackEntireBatch() async throws {
    let store = try LocalStore.open(inMemory: true, legacyURL: { nil }, makeID: { UUID() })
    let initial = try initialState()
    let original = try await store.load(initialState: initial)
    let first = try session(number: 1)
    let second = try session(number: 2)
    let changedState = TimerState(defaults: initial.defaults, draft: SessionDraft(title: "Saved"))
    let receipt = try await store.commitTimer(expectedRevision: 0, nextState: changedState, sessions: [first])
    #expect(receipt.snapshot.revision == 1)
    #expect(receipt.historyRevision == 1)

    await #expect(throws: TimerStoreError.revisionConflict) {
      try await store.commitTimer(expectedRevision: original.snapshot.revision, nextState: initial, sessions: [second])
    }
    await #expect(throws: TimerStoreError.duplicateSession) {
      try await store.commitTimer(expectedRevision: 1, nextState: initial, sessions: [second, first])
    }
    await #expect(throws: TimerStoreError.duplicateSession) {
      try await store.commitTimer(expectedRevision: 1, nextState: initial, sessions: [second, second])
    }

    #expect(try await store.load(initialState: initial) == receipt)
    #expect(try await store.session(id: first.id) == first)
    #expect(try await store.session(id: second.id) == nil)
    let retry = try await store.commitTimer(expectedRevision: 1, nextState: initial, sessions: [second])
    #expect(retry.historyRevision == 2)
    #expect(try await store.session(id: second.id) == second)
  }

  @Test func storedSnapshotAndSessionsSurviveReopening() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let configuration = ModelConfiguration(
      url: directory.appendingPathComponent("Timer.store"), cloudKitDatabase: .none,
    )
    let initial = try initialState()
    let changedState = TimerState(defaults: initial.defaults, draft: SessionDraft(title: "Recorded"))
    let first = try session(number: 1)
    let second = try session(number: 2)

    do {
      let store = try LocalStore(configuration: configuration, legacyURL: { nil }, makeID: { UUID() })
      _ = try await store.load(initialState: initial)
      let written = try await store.commitTimer(expectedRevision: 0, nextState: changedState, sessions: [first, second])
      #expect(written.historyRevision == 1)
      let stateOnly = try await store.commitTimer(expectedRevision: 1, nextState: changedState, sessions: [])
      #expect(stateOnly.historyRevision == 1)
    }

    let reopened = try LocalStore(
      configuration: configuration,
      legacyURL: { throw TimerStoreError.legacyContainerUnavailable },
      makeID: { UUID() },
    )
    let loaded = try await reopened.load(initialState: initial)
    #expect(loaded.snapshot.state == changedState)
    #expect(loaded.snapshot.revision == 2)
    #expect(loaded.historyRevision == 1)
    #expect(try await reopened.session(id: first.id) == first)
    #expect(try await reopened.session(id: second.id) == second)
  }

  @Test func failedSaveLeavesSnapshotAndHistoryUnchanged() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("Timer.store")
    let initial = try initialState()
    let original: TimerReceipt
    do {
      let configuration = ModelConfiguration(url: url, cloudKitDatabase: .none)
      let store = try LocalStore(configuration: configuration, legacyURL: { nil }, makeID: { UUID() })
      original = try await store.load(initialState: initial)
    }

    let configuration = ModelConfiguration(url: url, allowsSave: false, cloudKitDatabase: .none)
    let readOnly = try LocalStore(configuration: configuration, legacyURL: { nil }, makeID: { UUID() })
    let recorded = try session(number: 1)
    await #expect(throws: (any Error).self) {
      try await readOnly.commitTimer(expectedRevision: 0, nextState: initial, sessions: [recorded])
    }
    #expect(try await readOnly.load(initialState: initial) == original)
    #expect(try await readOnly.session(id: recorded.id) == nil)
  }

  private func session(number: Int) throws -> Session {
    let start = Date(timeIntervalSince1970: 100)
    return try Session(
      id: .timer(cycleID: #require(UUID(uuidString: "78A5921D-8CF4-45AE-B838-596E7C37B1E2")), number: number),
      title: "Focus",
      startedAt: start,
      endedAt: start.addingTimeInterval(12),
      completion: .finishedEarly,
      work: [
        WorkInterval(start: start, end: start.addingTimeInterval(2)),
        WorkInterval(start: start.addingTimeInterval(8), end: start.addingTimeInterval(11)),
      ],
      pauses: [ResumedPause(pausedAt: start.addingTimeInterval(2), resumedAt: start.addingTimeInterval(8))],
    )
  }
}

struct LegacyTimerSnapshotTests {
  @Test func importsRunningAttemptAndKeepsOriginal() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("snapshot.json")
    let data = legacyData(phase: #"{"work":{"index":1}}"#, currentIntervalStart: 15)
    try data.write(to: url)
    let id = UUID()
    let state = try initialState()
    let store = try LocalStore.open(inMemory: true, legacyURL: { url }, makeID: { id })

    let loaded = try await store.load(initialState: state)
    let cycle = try #require(loaded.snapshot.state.cycle)
    #expect(cycle.id == id)
    #expect(loaded.snapshot.state.draft.title == "Selenite")
    #expect(loaded.snapshot.state.autoAdvance)
    #expect(loaded.historyRevision == 0)
    #expect(try await store.session(id: .timer(cycleID: id, number: 1)) == nil)
    guard case let .running(attempt, intervalStartedAt) = cycle.position else {
      Issue.record("Expected running legacy work")
      return
    }
    #expect(attempt.phase == .work(number: 2))
    #expect(attempt.startedAt == Date(timeIntervalSinceReferenceDate: 10))
    #expect(intervalStartedAt == Date(timeIntervalSinceReferenceDate: 15))
    #expect(attempt.closedActiveSpans.count == 1)
    let pause = try #require(attempt.resumedPauses.first)
    #expect(pause.pausedAt == Date(timeIntervalSinceReferenceDate: 12))
    #expect(pause.resumedAt == intervalStartedAt)
    #expect(try Data(contentsOf: url) == data)

    try Data("damaged after import".utf8).write(to: url)
    #expect(try await store.load(initialState: state) == loaded)
  }

  @Test func importsPausedBreakWithoutAddingHistory() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("snapshot.json")
    try legacyData(phase: #"{"shortBreak":{"afterIndex":0}}"#).write(to: url)
    let store = try LocalStore.open(inMemory: true, legacyURL: { url }, makeID: { UUID() })
    let loaded = try await store.load(initialState: initialState())
    let cycle = try #require(loaded.snapshot.state.cycle)
    guard case let .paused(attempt, pausedSince) = cycle.position else {
      Issue.record("Expected paused legacy break")
      return
    }
    #expect(attempt.phase == .shortBreak(afterNumber: 1))
    #expect(pausedSince == Date(timeIntervalSinceReferenceDate: 12))
    #expect(attempt.resumedPauses.isEmpty)
    #expect(loaded.historyRevision == 0)
  }

  @Test func zeroDurationLegacyWorkCanStillHaveAResumedPause() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("snapshot.json")
    try legacyData(phase: #"{"work":{"index":0}}"#, currentIntervalStart: 15, duration: 0).write(to: url)
    let store = try LocalStore.open(inMemory: true, legacyURL: { url }, makeID: { UUID() })
    let loaded = try await store.load(initialState: initialState())
    let cycle = try #require(loaded.snapshot.state.cycle)
    guard case let .running(attempt, intervalStartedAt) = cycle.position else {
      Issue.record("Expected running legacy work")
      return
    }
    #expect(attempt.closedActiveSpans.isEmpty)
    let pause = try #require(attempt.resumedPauses.first)
    #expect(pause.pausedAt == attempt.startedAt)
    #expect(pause.resumedAt == intervalStartedAt)
  }

  @Test func nearBoundaryPauseRetainsOneMillisecond() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("snapshot.json")
    try legacyData(phase: #"{"work":{"index":0}}"#, duration: 29.9998).write(to: url)
    let store = try LocalStore.open(inMemory: true, legacyURL: { url }, makeID: { UUID() })
    let state = try await store.load(initialState: initialState()).snapshot.state
    #expect(state.remaining(at: Date(timeIntervalSinceReferenceDate: 100)) == 0.001)
    let cycle = try #require(state.cycle)
    guard case let .paused(attempt, pausedSince) = cycle.position else {
      Issue.record("Expected paused legacy work")
      return
    }
    #expect(attempt.closedActiveSpans.last?.end == pausedSince)
    #expect(attempt.resumedPauses.isEmpty)
  }

  @Test func distinguishesAbsentCorruptUnreadableAndUnsupportedSnapshots() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let absentURL = directory.appendingPathComponent("absent.json")
    let absentStore = try LocalStore.open(inMemory: true, legacyURL: { absentURL }, makeID: { UUID() })
    let state = try initialState()
    #expect(try await absentStore.load(initialState: state).snapshot.state == state)

    let unreadableStore = try LocalStore.open(inMemory: true, legacyURL: { directory }, makeID: { UUID() })
    await #expect(throws: TimerStoreError.legacyReadFailed) {
      try await unreadableStore.load(initialState: state)
    }
    let unavailableStore = try LocalStore.open(
      inMemory: true,
      legacyURL: { throw TimerStoreError.legacyContainerUnavailable },
      makeID: { UUID() },
    )
    await #expect(throws: TimerStoreError.legacyContainerUnavailable) {
      try await unavailableStore.load(initialState: state)
    }

    let url = directory.appendingPathComponent("snapshot.json")
    let store = try LocalStore.open(inMemory: true, legacyURL: { url }, makeID: { UUID() })
    try Data(#"{"formatVersion":8}"#.utf8).write(to: url)
    await #expect(throws: TimerStoreError.unsupportedLegacyVersion) {
      try await store.load(initialState: state)
    }
    let corrupt = legacyData(phase: #"{"work":{"index":0}}"#, duration: -3)
    try corrupt.write(to: url)
    await #expect(throws: TimerStoreError.invalidLegacySnapshot) {
      try await store.load(initialState: state)
    }
    #expect(try Data(contentsOf: url) == corrupt)
    #expect(try await store.startFresh(initialState: state).snapshot.state == state)
    await #expect(throws: TimerStoreError.revisionConflict) {
      try await store.startFresh(initialState: state)
    }
    #expect(try Data(contentsOf: url) == corrupt)
  }

  private func legacyData(phase: String, currentIntervalStart: Int? = nil, duration: TimeInterval = 2) -> Data {
    let current = currentIntervalStart.map(String.init) ?? "null"
    return Data("""
    {
      "config": {
        "sessionCount": 3,
        "sessionDuration": 30,
        "shortBreaksEnabled": true,
        "shortBreakDuration": 10,
        "longBreaksEnabled": true,
        "longBreakDuration": 20,
        "autoAdvance": true
      },
      "phase": \(phase),
      "currentIntervalStart": \(current),
      "completedIndices": [0],
      "sessionTitle": "Selenite",
      "workedIntervals": [{"start": 10, "duration": \(duration)}]
    }
    """.utf8)
  }
}

private func initialState() throws -> TimerState {
  try TimerState(defaults: TimerConfig(
    sessionCount: 2,
    sessionDuration: 20,
    shortBreaksEnabled: true,
    shortBreakDuration: 10,
    longBreaksEnabled: false,
    longBreakDuration: 10,
  ))
}

private func temporaryDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  return directory
}
