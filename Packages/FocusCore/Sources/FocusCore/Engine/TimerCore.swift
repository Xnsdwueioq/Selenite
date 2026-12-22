import Foundation

public enum TimerCore {
  public static func reduce(
    _ snapshot: TimerSnapshot,
    _ command: TimerCommand?,
    context: TimerContext,
  ) -> Transition {
    do {
      return try reduce(snapshot, command, now: TimerTime.milliseconds(context.now), context: context)
    } catch {
      return Transition(disposition: .invalidTime, effects: [])
    }
  }

  public static func notificationPlan(for state: TimerState) -> [PhaseBoundary] {
    guard let cycle = state.cycle, let completionAt = state.currentBoundaryDate else { return [] }
    let phase = cycle.position.phase
    return [
      PhaseBoundary(
        endingPhase: phase,
        completionAt: completionAt,
        nextPhase: PhaseSequence.next(after: phase, in: cycle.plan),
        cycleID: cycle.id,
      ),
    ]
  }

  private static func reduce(
    _ snapshot: TimerSnapshot,
    _ command: TimerCommand?,
    now: Int64,
    context: TimerContext,
  ) throws -> Transition {
    var state = snapshot.state
    var sessions: [Session] = []
    if let attempt = state.cycle?.position.attempt, now < attempt.lastAction {
      if command?.event != .cancel || command?.expectedRevision != snapshot.revision {
        return Transition(disposition: .invalidTime, effects: [])
      }
    }

    let activeSince = try context.appActiveSince.map(TimerTime.milliseconds)
    var advanced = false
    while let cycle = state.cycle, let boundary = cycle.boundaryMilliseconds, boundary <= now {
      advanced = true
      if let session = try completedSession(cycle, draft: state.draft, at: boundary, reason: .natural) {
        sessions.append(session)
      }
      let startsNext = state.autoAdvance && activeSince.map { $0 < boundary } == true
      let nextCycle = try advance(cycle, startingAt: startsNext ? boundary : nil)
      state = TimerState(defaults: state.defaults, autoAdvance: state.autoAdvance, draft: state.draft, cycle: nextCycle)
    }

    let disposition: TimerDisposition
    if let command {
      if advanced || command.expectedRevision != snapshot.revision {
        disposition = .stale
      } else if let result = try apply(command, to: state, at: now, makeID: context.makeID) {
        disposition = .accepted
        state = result.state
        if let session = result.session {
          sessions.append(session)
        }
      } else {
        disposition = .unavailable
      }
    } else {
      disposition = .reconciled
    }

    var effects: [TimerEffect] = []
    if state != snapshot.state || !sessions.isEmpty {
      effects.append(.commitTimer(expectedRevision: snapshot.revision, nextState: state, sessions: sessions))
      let plan = notificationPlan(for: state)
      if plan != notificationPlan(for: snapshot.state) {
        effects.append(.replaceNotifications(plan))
      }
    }
    return Transition(disposition: disposition, effects: effects)
  }

  private static func apply(
    _ command: TimerCommand,
    to state: TimerState,
    at now: Int64,
    makeID: @Sendable () -> UUID,
  ) throws -> (state: TimerState, session: Session?)? {
    var cycle = state.cycle
    let canEditTitle = cycle?.position.phase.isBreak != true
    guard command.titleEdit == nil || canEditTitle else { return nil }

    var draft = command.titleEdit?.draft ?? state.draft
    var defaults = state.defaults
    var autoAdvance = state.autoAdvance
    var session: Session?
    switch command.event {
    case .start:
      if let current = cycle {
        guard case let .ready(phase) = current.position else { return nil }
        cycle = try startedCycle(id: current.id, plan: current.plan, phase: phase, at: now)
      } else {
        cycle = try startedCycle(id: makeID(), plan: defaults, phase: .work(number: 1), at: now)
      }
    case .pause:
      guard let current = cycle, case let .running(attempt, _) = current.position else { return nil }
      let closed = try closingInterval(attempt, at: now)
      cycle = try Cycle(id: current.id, plan: current.plan, position: .paused(closed, pausedSince: TimerTime.date(now)))
    case .resume:
      guard let current = cycle, case let .paused(attempt, _) = current.position else { return nil }
      var pauses = attempt.resumedPauses
      if now > attempt.lastAction {
        pauses.append(try ResumedPause(startMilliseconds: attempt.lastAction, endMilliseconds: now))
      }
      let resumed = try Attempt(
        phase: attempt.phase,
        startedMilliseconds: attempt.startedMilliseconds,
        closedActiveSpans: attempt.closedActiveSpans,
        resumedPauses: pauses,
      )
      cycle = try Cycle(
        id: current.id, plan: current.plan, position: .running(resumed, intervalStartedAt: TimerTime.date(now)),
      )
    case .cancel:
      guard let current = cycle, current.position.attempt != nil else { return nil }
      cycle = try Cycle(id: current.id, plan: current.plan, position: .ready(current.position.phase))
    case .finishEarly:
      guard let current = cycle, current.position.attempt != nil else { return nil }
      session = try completedSession(current, draft: draft, at: now, reason: .finishedEarly)
      cycle = try advance(current, startingAt: nil)
    case .skipBreak:
      guard let current = cycle, current.position.phase.isBreak else { return nil }
      cycle = try advance(current, startingAt: nil)
    case .endCycle:
      if let current = cycle {
        session = try completedSession(current, draft: draft, at: now, reason: .cycleEnded)
      }
      cycle = nil
      draft = SessionDraft()
    case .updateTitle:
      guard command.titleEdit != nil else { return nil }
    case let .setAutoAdvance(enabled):
      autoAdvance = enabled
    case let .updateDefaults(config):
      guard cycle == nil || defaults.hasSameDurationsAndCount(as: config) else { return nil }
      defaults = config
    }
    return (TimerState(defaults: defaults, autoAdvance: autoAdvance, draft: draft, cycle: cycle), session)
  }

  private static func advance(_ cycle: Cycle, startingAt time: Int64?) throws -> Cycle? {
    guard let phase = PhaseSequence.next(after: cycle.position.phase, in: cycle.plan) else { return nil }
    if let time {
      return try startedCycle(id: cycle.id, plan: cycle.plan, phase: phase, at: time)
    }
    return try Cycle(id: cycle.id, plan: cycle.plan, position: .ready(phase))
  }

  private static func startedCycle(id: UUID, plan: TimerConfig, phase: Phase, at time: Int64) throws -> Cycle {
    let attempt = try Attempt(phase: phase, startedMilliseconds: time)
    return try Cycle(id: id, plan: plan, position: .running(attempt, intervalStartedAt: TimerTime.date(time)))
  }

  private static func closingInterval(_ attempt: Attempt, at time: Int64) throws -> Attempt {
    guard time > attempt.lastAction else { return attempt }
    var work = attempt.closedActiveSpans
    work.append(try WorkInterval(startMilliseconds: attempt.lastAction, endMilliseconds: time))
    return try Attempt(
      phase: attempt.phase,
      startedMilliseconds: attempt.startedMilliseconds,
      closedActiveSpans: work,
      resumedPauses: attempt.resumedPauses,
    )
  }

  private static func completedSession(
    _ cycle: Cycle,
    draft: SessionDraft,
    at time: Int64,
    reason: SessionCompletion,
  ) throws -> Session? {
    guard case let .work(number) = cycle.position.phase, var attempt = cycle.position.attempt else { return nil }
    if case .running = cycle.position {
      attempt = try closingInterval(attempt, at: time)
    }
    guard !attempt.closedActiveSpans.isEmpty else { return nil }
    return try Session(
      id: .timer(cycleID: cycle.id, number: number),
      title: draft.title,
      startedMilliseconds: attempt.startedMilliseconds,
      endedMilliseconds: time,
      completion: reason,
      work: attempt.closedActiveSpans,
      pauses: attempt.resumedPauses,
    )
  }
}

private extension CyclePosition {
  var attempt: Attempt? {
    switch self {
    case .ready: nil
    case let .running(attempt, _), let .paused(attempt, _): attempt
    }
  }
}

private extension Phase {
  var isBreak: Bool {
    switch self {
    case .work: false
    case .shortBreak, .longBreak: true
    }
  }
}
