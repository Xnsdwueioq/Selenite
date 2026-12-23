import FocusCore
import Foundation
import OSLog

enum CommandResult: Equatable {
  case accepted
  case reconciled
  case stale
  case unavailable
  case invalidTime
  case storageFailure

  init(_ disposition: TimerDisposition) {
    switch disposition {
    case .accepted: self = .accepted
    case .reconciled: self = .reconciled
    case .stale: self = .stale
    case .unavailable: self = .unavailable
    case .invalidTime: self = .invalidTime
    }
  }
}

@MainActor
@Observable
final class TimerEngine {
  private(set) var snapshot: TimerSnapshot?
  private(set) var historyRevision: Int64 = 0
  private(set) var storageError: (any Error)?
  private(set) var hasInvalidTime = false

  private let initialState: TimerState
  private let effectRunner: EffectRunner
  private let now: () -> Date
  private let makeID: @Sendable () -> UUID

  @ObservationIgnored private var activeSince: Date?
  @ObservationIgnored private var pendingWrite: TimerWrite?
  @ObservationIgnored private var queueTail: Task<CommandResult, Never>?
  @ObservationIgnored private var boundaryTask: Task<Void, Never>?
  @ObservationIgnored private var boundaryToken: UUID?

  init(
    initialState: TimerState,
    effectRunner: EffectRunner,
    now: @escaping () -> Date,
    makeID: @escaping @Sendable () -> UUID,
  ) {
    self.initialState = initialState
    self.effectRunner = effectRunner
    self.now = now
    self.makeID = makeID
  }

  func setActive(_ isActive: Bool) {
    if isActive {
      if activeSince == nil { activeSince = now() }
    } else {
      activeSince = nil
    }
  }

  @discardableResult
  func send(_ command: TimerCommand) async -> CommandResult {
    let requestedAt = now()
    return await enqueue {
      await self.process(command, requestedAt: requestedAt)
    }
  }

  @discardableResult
  func reconcile() async -> CommandResult {
    await enqueue {
      await self.process(nil, refreshNotifications: true)
    }
  }

  @discardableResult
  func retry() async -> CommandResult {
    await enqueue {
      if let write = self.pendingWrite {
        do {
          self.publish(try await self.effectRunner.commit(write))
        } catch TimerStoreError.revisionConflict {
          return await self.recoverConflict()
        } catch {
          return self.fail(error)
        }
      }
      return await self.process(nil, refreshNotifications: true)
    }
  }

  func history(_ query: HistoryQuery) async throws -> HistoryPage {
    let store = try await effectRunner.storage()
    try Task.checkCancellation()
    let page = try await store.history(query)
    updateHistoryRevision(page.revision)
    return page
  }

  func sessionRecord(id: SessionID) async throws -> SessionRecord? {
    let store = try await effectRunner.storage()
    try Task.checkCancellation()
    return try await store.sessionRecord(id: id)
  }

  func recentTitles(matching search: String, limit: Int) async throws -> RecentTitles {
    let store = try await effectRunner.storage()
    try Task.checkCancellation()
    let result = try await store.recentTitles(matching: search, limit: limit)
    updateHistoryRevision(result.revision)
    return result
  }

  @discardableResult
  func renameSession(id: SessionID, expectedVersion: Int64, title: String?) async throws -> Int64 {
    let revision = try await effectRunner.storage().renameSession(
      id: id, expectedVersion: expectedVersion, title: title,
    )
    updateHistoryRevision(revision)
    return revision
  }

  @discardableResult
  func deleteSession(id: SessionID, expectedVersion: Int64) async throws -> Int64 {
    let revision = try await effectRunner.storage().deleteSession(id: id, expectedVersion: expectedVersion)
    updateHistoryRevision(revision)
    return revision
  }

  private func updateHistoryRevision(_ revision: Int64) {
    if revision > historyRevision { historyRevision = revision }
  }

  private func enqueue(_ operation: @escaping @MainActor () async -> CommandResult) async -> CommandResult {
    let previous = queueTail
    let task = Task {
      _ = await previous?.value
      return await operation()
    }
    queueTail = task
    return await task.value
  }

  private func process(
    _ command: TimerCommand?,
    requestedAt: Date? = nil,
    refreshNotifications: Bool = false,
    loadedReceipt: TimerReceipt? = nil,
  ) async -> CommandResult {
    guard pendingWrite == nil else { return .storageFailure }
    let baseline: TimerSnapshot
    let receipt: TimerReceipt?
    do {
      (baseline, receipt) = try await readBaseline(loadedReceipt)
    } catch {
      return fail(error)
    }

    let moment = command?.expectedRevision == baseline.revision ? (requestedAt ?? now()) : now()
    let continuity = activeSince.flatMap { $0 <= moment ? $0 : nil }
    let transition = TimerCore.reduce(
      baseline,
      command,
      context: TimerContext(now: moment, appActiveSince: continuity, makeID: makeID),
    )
    let committed: (receipt: TimerReceipt?, replacement: [PhaseBoundary]?)
    do {
      committed = try await commit(transition.effects)
    } catch TimerStoreError.revisionConflict where loadedReceipt == nil {
      return await recoverConflict()
    } catch {
      return fail(error)
    }

    if let saved = committed.receipt ?? receipt {
      publish(saved)
    }
    return finish(
      CommandResult(transition.disposition),
      replacement: committed.replacement,
      refreshNotifications: refreshNotifications,
    )
  }

  private func readBaseline(_ loadedReceipt: TimerReceipt?) async throws -> (TimerSnapshot, TimerReceipt?) {
    if let loadedReceipt { return (loadedReceipt.snapshot, loadedReceipt) }
    if let snapshot { return (snapshot, nil) }
    let receipt = try await effectRunner.load(initialState: initialState)
    return (receipt.snapshot, receipt)
  }

  private func commit(
    _ effects: [TimerEffect],
  ) async throws -> (receipt: TimerReceipt?, replacement: [PhaseBoundary]?) {
    var receipt: TimerReceipt?
    var replacement: [PhaseBoundary]?
    for effect in effects {
      switch effect {
      case let .commitTimer(expectedRevision, nextState, sessions):
        let write = TimerWrite(expectedRevision: expectedRevision, nextState: nextState, sessions: sessions)
        pendingWrite = write
        receipt = try await effectRunner.commit(write)
      case let .replaceNotifications(plan):
        replacement = plan
      }
    }
    return (receipt, replacement)
  }

  private func finish(
    _ result: CommandResult,
    replacement: [PhaseBoundary]?,
    refreshNotifications: Bool,
  ) -> CommandResult {
    guard let snapshot else { return .storageFailure }
    let restoreNotifications = refreshNotifications || hasInvalidTime
    hasInvalidTime = result == .invalidTime
    if hasInvalidTime {
      cancelBoundary()
      effectRunner.replaceNotifications(with: [])
      return result
    }

    scheduleBoundary(for: snapshot)
    let plan = restoreNotifications ? TimerCore.notificationPlan(for: snapshot.state) : replacement
    if let plan {
      effectRunner.replaceNotifications(with: plan)
    }
    return result
  }

  private func recoverConflict() async -> CommandResult {
    pendingWrite = nil
    let latest: TimerReceipt
    do {
      latest = try await effectRunner.load(initialState: initialState)
    } catch {
      snapshot = nil
      return fail(error)
    }
    let result = await process(nil, refreshNotifications: true, loadedReceipt: latest)
    return result == .reconciled ? .stale : result
  }

  private func publish(_ receipt: TimerReceipt) {
    snapshot = receipt.snapshot
    updateHistoryRevision(receipt.historyRevision)
    pendingWrite = nil
    storageError = nil
  }

  private func fail(_ error: any Error) -> CommandResult {
    storageError = error
    cancelBoundary()
    Logger.timerEngine.error("Timer storage failed: \(String(describing: error), privacy: .private)")
    return .storageFailure
  }

  private func cancelBoundary() {
    boundaryTask?.cancel()
    boundaryTask = nil
    boundaryToken = nil
  }

  private func scheduleBoundary(for snapshot: TimerSnapshot) {
    cancelBoundary()
    guard let boundary = snapshot.state.currentBoundaryDate else { return }
    let delay = boundary.timeIntervalSince(now())
    let token = UUID()
    boundaryToken = token

    boundaryTask = Task { [weak self] in
      do {
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        try Task.checkCancellation()
      } catch {
        return
      }
      guard let self else { return }
      _ = await self.enqueue {
        guard self.boundaryToken == token, self.snapshot?.revision == snapshot.revision else {
          return .stale
        }
        self.boundaryTask = nil
        self.boundaryToken = nil
        return await self.process(nil)
      }
    }
  }
}
