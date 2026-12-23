import FocusCore

@MainActor
final class EffectRunner {
  private let openStore: () async throws -> any TimerStoring
  private let notificationScheduler: any NotificationScheduling
  private var store: (any TimerStoring)?
  private var opening: Task<any TimerStoring, any Error>?
  private var pendingPlan: [PhaseBoundary]?
  private var notificationTask: Task<Void, Never>?

  init(
    openStore: @escaping () async throws -> any TimerStoring,
    notificationScheduler: any NotificationScheduling,
  ) {
    self.openStore = openStore
    self.notificationScheduler = notificationScheduler
  }

  func load(initialState: TimerState) async throws -> TimerReceipt {
    try await storage().load(initialState: initialState)
  }

  func commit(_ write: TimerWrite) async throws -> TimerReceipt {
    try await storage().commitTimer(
      expectedRevision: write.expectedRevision,
      nextState: write.nextState,
      sessions: write.sessions,
    )
  }

  func replaceNotifications(with plan: [PhaseBoundary]) {
    pendingPlan = plan
    guard notificationTask == nil else { return }

    notificationTask = Task {
      while let plan = pendingPlan {
        pendingPlan = nil
        if plan.isEmpty {
          await notificationScheduler.cancelAll()
        } else {
          await notificationScheduler.reschedule(to: plan)
        }
      }
      notificationTask = nil
    }
  }

  func storage() async throws -> any TimerStoring {
    if let store { return store }
    if let opening { return try await opening.value }

    let task = Task { try await openStore() }
    opening = task
    defer { opening = nil }

    let opened = try await task.value
    store = opened
    return opened
  }
}

struct TimerWrite {
  let expectedRevision: Int64
  let nextState: TimerState
  let sessions: [Session]
}
