import FocusCore
import Foundation
@testable import Selenite
import Testing

@MainActor
@Suite("Подтверждение переходов таймера", .timeLimit(.minutes(1)))
struct TimerEngineTests {
  private let date = Date(timeIntervalSince1970: 1_800_000_000)

  @Test
  func `queued commands see only confirmed state and survive caller cancellation`() async throws {
    let store = TimerStoreStub()
    let scheduler = NotificationSchedulerStub()
    let engine = try makeEngine(store: store, scheduler: scheduler, now: { date })
    #expect(await engine.reconcile() == .reconciled)
    let gate = await store.holdNextCommit()
    let start = TimerCommand(event: .start, expectedRevision: 0)

    let first = Task { await engine.send(start) }
    await gate.waitUntilEntered()
    let duplicate = Task { await engine.send(start) }
    first.cancel()

    #expect(engine.snapshot?.revision == 0)
    #expect(engine.snapshot?.state.cycle == nil)
    #expect(scheduler.startedPlans.isEmpty)
    await gate.release()

    #expect(await first.value == .accepted)
    #expect(await duplicate.value == .stale)
    #expect(engine.snapshot?.revision == 1)
    #expect(await store.attempts.count == 1)
  }

  @Test
  func `startup waits for catch-up commit before exposing a restored snapshot`() async throws {
    let store = TimerStoreStub()
    let scheduler = NotificationSchedulerStub()
    let initial = try fixtureState(autoAdvance: true)
    _ = try await store.load(initialState: initial)
    let attempt = try Attempt(phase: .work(number: 1), startedAt: date)
    let cycle = try Cycle(
      id: UUID(), plan: initial.defaults, position: .running(attempt, intervalStartedAt: date),
    )
    let saved = TimerState(defaults: initial.defaults, autoAdvance: true, cycle: cycle)
    _ = try await store.commitTimer(expectedRevision: 0, nextState: saved, sessions: [])
    let gate = await store.holdNextCommit()
    let engine = try makeEngine(store: store, scheduler: scheduler, now: { date + 10 })
    engine.setActive(true)

    let startup = Task { await engine.reconcile() }
    await gate.waitUntilEntered()

    #expect(engine.snapshot == nil)
    #expect(scheduler.startedPlans.isEmpty)
    await gate.release()

    #expect(await startup.value == .reconciled)
    #expect(engine.snapshot?.revision == 2)
    #expect(engine.snapshot?.state.cycle?.position == .ready(.shortBreak(afterNumber: 1)))
    #expect(engine.historyRevision == 1)
    #expect(await store.attempts.last?.sessions.first?.endedAt == date + 6)
  }

  @Test
  func `failed finish keeps confirmed snapshot and retries the same session`() async throws {
    let store = TimerStoreStub()
    let scheduler = NotificationSchedulerStub()
    var clock = date
    let engine = try makeEngine(store: store, scheduler: scheduler, now: { clock })
    #expect(await engine.reconcile() == .reconciled)
    #expect(await engine.send(TimerCommand(event: .start, expectedRevision: 0)) == .accepted)
    let started = try #require(engine.snapshot)
    clock += 2
    await store.rejectNextCommit()
    let finish = TimerCommand(event: .finishEarly, expectedRevision: started.revision)

    #expect(await engine.send(finish) == .storageFailure)
    #expect(engine.snapshot == started)
    #expect(engine.historyRevision == 0)
    #expect(await engine.send(finish) == .storageFailure)

    clock += 2
    #expect(await engine.retry() == .reconciled)
    let attempts = await store.attempts
    #expect(attempts.count == 3)
    #expect(attempts.dropFirst().first == attempts.last)
    #expect(attempts.last?.sessions.first?.endedAt == date + 2)
    #expect(engine.snapshot?.revision == 2)
    #expect(engine.historyRevision == 1)
    #expect(engine.storageError == nil)
  }

  @Test
  func `conflict reloads the saved revision without replaying the rejected command`() async throws {
    let store = TimerStoreStub()
    let scheduler = NotificationSchedulerStub()
    var clock = date
    let engine = try makeEngine(store: store, scheduler: scheduler, now: { clock })
    #expect(await engine.reconcile() == .reconciled)
    #expect(await engine.send(TimerCommand(event: .start, expectedRevision: 0)) == .accepted)
    let started = try #require(engine.snapshot)

    let externalState = TimerState(defaults: started.state.defaults, draft: SessionDraft(title: "Математика"))
    _ = try await store.commitTimer(expectedRevision: 1, nextState: externalState, sessions: [])
    clock += 1

    #expect(await engine.send(TimerCommand(event: .pause, expectedRevision: 1)) == .stale)
    #expect(engine.snapshot?.revision == 2)
    #expect(engine.snapshot?.state == externalState)
    #expect(engine.storageError == nil)
    #expect(await store.attempts.count == 3)
  }

  @Test
  func `a valid command restores notifications after the clock catches up`() async throws {
    let store = TimerStoreStub()
    let scheduler = NotificationSchedulerStub()
    var clock = date
    let engine = try makeEngine(store: store, scheduler: scheduler, now: { clock })
    #expect(await engine.reconcile() == .reconciled)
    #expect(await engine.send(TimerCommand(event: .start, expectedRevision: 0)) == .accepted)
    await scheduler.waitForPlan(after: 0)
    let previousCancellations = scheduler.cancellations
    let titleEdit = TimerCommand(event: .updateTitle, expectedRevision: 1, titleEdit: .set("Физика"))

    clock = date - 1
    #expect(await engine.send(titleEdit) == .invalidTime)
    #expect(engine.hasInvalidTime)
    await scheduler.waitForCancellation(after: previousCancellations)

    clock = date + 1
    #expect(await engine.send(titleEdit) == .accepted)
    #expect(!engine.hasInvalidTime)
    await scheduler.waitForPlan(after: 1)
    #expect(scheduler.startedPlans.last == scheduler.startedPlans.first)
  }

  @Test
  func `pause commits during notification delivery and title keeps its cancellation`() async throws {
    let store = TimerStoreStub()
    let scheduler = NotificationSchedulerStub()
    let delivery = SuspendedOperation()
    scheduler.holdDelivery = delivery
    var clock = date
    let engine = try makeEngine(store: store, scheduler: scheduler, now: { clock })
    #expect(await engine.reconcile() == .reconciled)
    #expect(await engine.send(TimerCommand(event: .start, expectedRevision: 0)) == .accepted)
    await delivery.waitUntilEntered()
    let previousCancellations = scheduler.cancellations
    clock += 1

    #expect(await engine.send(TimerCommand(event: .pause, expectedRevision: 1)) == .accepted)
    #expect(await engine.send(TimerCommand(
      event: .updateTitle, expectedRevision: 2, titleEdit: .set("Физика"),
    )) == .accepted)
    #expect(engine.snapshot?.revision == 3)
    #expect(scheduler.cancellations == previousCancellations)

    await delivery.release()
    await scheduler.waitForCancellation(after: previousCancellations)
    #expect(scheduler.startedPlans.count == 1)
    #expect(scheduler.cancellations == previousCancellations + 1)
  }

  @Test
  func `timer commits and history edits publish a shared revision`() async throws {
    let store = try LocalStore.open(inMemory: true, legacyURL: { nil }, makeID: { UUID() })
    let scheduler = NotificationSchedulerStub()
    var clock = date
    let engine = try makeEngine(store: store, scheduler: scheduler, now: { clock })
    #expect(await engine.reconcile() == .reconciled)
    #expect(await engine.send(TimerCommand(
      event: .start, expectedRevision: 0, titleEdit: .set("Физика"),
    )) == .accepted)
    clock += 2
    #expect(await engine.send(TimerCommand(event: .finishEarly, expectedRevision: 1)) == .accepted)

    let query = HistoryQuery(search: "", day: date, calendar: Calendar(identifier: .gregorian))
    let page = try await engine.history(query)
    let row = try #require(page.days.first?.rows.first)
    let record = try #require(try await engine.sessionRecord(id: row.id))
    #expect(engine.historyRevision == 1)
    #expect(record.session.work.first?.duration == 2)
    #expect(try await engine.recentTitles(matching: "", limit: 8).titles == ["Физика"])

    let renamed = try await engine.renameSession(id: row.id, expectedVersion: record.version, title: "Оптика")
    #expect(renamed == 2)
    #expect(engine.historyRevision == 2)
    #expect(engine.snapshot?.revision == 2)
    #expect(try await engine.recentTitles(matching: "", limit: 8).titles == ["Оптика"])

    let updated = try #require(try await engine.sessionRecord(id: row.id))
    let deleted = try await engine.deleteSession(id: row.id, expectedVersion: updated.version)
    #expect(deleted == 3)
    #expect(engine.historyRevision == 3)
    #expect(try await engine.history(query).days.isEmpty)
    #expect(try await engine.recentTitles(matching: "", limit: 8).titles.isEmpty)
  }

  private func makeEngine(
    store: any TimerStoring,
    scheduler: NotificationSchedulerStub,
    now: @escaping () -> Date,
  ) throws -> TimerEngine {
    TimerEngine(
      initialState: try fixtureState(),
      effectRunner: EffectRunner(openStore: { store }, notificationScheduler: scheduler),
      now: now,
      makeID: { UUID() },
    )
  }

  private func fixtureState(autoAdvance: Bool = false) throws -> TimerState {
    let config = try TimerConfig(
      sessionCount: 2, sessionDuration: 6,
      shortBreaksEnabled: true, shortBreakDuration: 5,
      longBreaksEnabled: false, longBreakDuration: 30,
    )
    return TimerState(defaults: config, autoAdvance: autoAdvance)
  }
}

private actor TimerStoreStub: TimerStoring {
  nonisolated struct AttemptedWrite: Sendable, Equatable {
    let revision: Int64
    let state: TimerState
    let sessions: [Session]
  }

  private var receipt: TimerReceipt?
  private var nextGate: SuspendedOperation?
  private var rejectNext = false
  private(set) var attempts: [AttemptedWrite] = []

  func load(initialState: TimerState) throws -> TimerReceipt {
    if let receipt { return receipt }
    let snapshot = try TimerSnapshot(revision: 0, state: initialState)
    let initial = TimerReceipt(snapshot: snapshot, historyRevision: 0)
    receipt = initial
    return initial
  }

  func history(_ query: HistoryQuery) -> HistoryPage {
    HistoryPage(days: [], revision: receipt?.historyRevision ?? 0, nextOffset: nil)
  }

  func sessionRecord(id: SessionID) -> SessionRecord? { nil }

  func recentTitles(matching search: String, limit: Int) -> RecentTitles {
    RecentTitles(titles: [], revision: receipt?.historyRevision ?? 0)
  }

  func renameSession(id: SessionID, expectedVersion: Int64, title: String?) throws -> Int64 {
    throw HistoryStoreError.sessionMissing
  }

  func deleteSession(id: SessionID, expectedVersion: Int64) throws -> Int64 {
    throw HistoryStoreError.sessionMissing
  }

  func holdNextCommit() -> SuspendedOperation {
    let gate = SuspendedOperation()
    nextGate = gate
    return gate
  }

  func rejectNextCommit() {
    rejectNext = true
  }

  func commitTimer(expectedRevision: Int64, nextState: TimerState, sessions: [Session]) async throws -> TimerReceipt {
    attempts.append(AttemptedWrite(revision: expectedRevision, state: nextState, sessions: sessions))
    if let gate = nextGate {
      nextGate = nil
      await gate.enter()
    }
    if rejectNext {
      rejectNext = false
      throw TimerStoreError.invalidStoredData
    }
    guard let receipt, receipt.snapshot.revision == expectedRevision else {
      throw TimerStoreError.revisionConflict
    }
    let snapshot = try TimerSnapshot(revision: expectedRevision + 1, state: nextState)
    let next = TimerReceipt(
      snapshot: snapshot,
      historyRevision: receipt.historyRevision + (sessions.isEmpty ? 0 : 1),
    )
    self.receipt = next
    return next
  }
}

private actor SuspendedOperation {
  private var didEnter = false
  private var waitingForEntry: CheckedContinuation<Void, Never>?
  private var waitingForRelease: CheckedContinuation<Void, Never>?

  func enter() async {
    await withCheckedContinuation { continuation in
      waitingForRelease = continuation
      didEnter = true
      waitingForEntry?.resume()
      waitingForEntry = nil
    }
  }

  func waitUntilEntered() async {
    guard !didEnter else { return }
    await withCheckedContinuation { waitingForEntry = $0 }
  }

  func release() {
    waitingForRelease?.resume()
    waitingForRelease = nil
  }
}

@MainActor
private final class NotificationSchedulerStub: NotificationScheduling {
  var holdDelivery: SuspendedOperation?
  private(set) var startedPlans: [[PhaseBoundary]] = []
  private(set) var cancellations = 0
  private var waitingForCancellation: CheckedContinuation<Void, Never>?
  private var waitingForPlan: CheckedContinuation<Void, Never>?

  func reschedule(to boundaries: [PhaseBoundary]) async {
    startedPlans.append(boundaries)
    waitingForPlan?.resume()
    waitingForPlan = nil
    if let holdDelivery {
      self.holdDelivery = nil
      await holdDelivery.enter()
    }
  }

  func cancelAll() async {
    cancellations += 1
    waitingForCancellation?.resume()
    waitingForCancellation = nil
  }

  func waitForPlan(after count: Int) async {
    guard startedPlans.count <= count else { return }
    await withCheckedContinuation { waitingForPlan = $0 }
  }

  func waitForCancellation(after count: Int) async {
    guard cancellations <= count else { return }
    await withCheckedContinuation { waitingForCancellation = $0 }
  }
}
