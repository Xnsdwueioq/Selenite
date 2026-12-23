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
      let draft = startsNext && nextCycle?.position.phase.isBreak == false ? state.draft.namedForWork : state.draft
      state = TimerState(defaults: state.defaults, autoAdvance: state.autoAdvance, draft: draft, cycle: nextCycle)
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
    let canEditTitle = state.cycle?.position.phase.isBreak != true
    guard command.titleEdit == nil || canEditTitle else { return nil }

    let draft = command.titleEdit?.draft ?? state.draft
    switch command.event {
    case .start, .pause, .resume, .cancel:
      guard let cycle = try moveAttempt(command.event, in: state, at: now, makeID: makeID) else { return nil }
      let nextDraft = command.event == .start && !cycle.position.phase.isBreak ? draft.namedForWork : draft
      let defaults = state.cycle == nil ? cycle.plan : state.defaults
      return (TimerState(defaults: defaults, autoAdvance: state.autoAdvance, draft: nextDraft, cycle: cycle), nil)
    case .finishEarly, .skipBreak, .endCycle:
      return try finish(command.event, in: state, draft: draft, at: now)
    case .skipWork:
      return try skipUnstartedWork(in: state, draft: draft, makeID: makeID).map { ($0, nil) }
    case .updateTitle, .setAutoAdvance, .updateDefaults:
      return update(command, in: state, draft: draft).map { ($0, nil) }
    }
  }

  private static func moveAttempt(
    _ event: TimerEvent,
    in state: TimerState,
    at now: Int64,
    makeID: @Sendable () -> UUID,
  ) throws -> Cycle? {
    switch event {
    case .start:
      if let cycle = state.cycle {
        guard case let .ready(phase) = cycle.position else { return nil }
        return try cycle.repositioned(to: runningPosition(for: phase, at: now))
      }
      return try Cycle(
        id: makeID(),
        plan: state.defaults.limitedForNewCycle(),
        position: runningPosition(for: .work(number: 1), at: now),
      )
    case .pause:
      guard let cycle = state.cycle, case let .running(attempt, _) = cycle.position else { return nil }
      let closed = try closingInterval(attempt, at: now)
      return try cycle.repositioned(to: .paused(closed, pausedSince: TimerTime.date(now)))
    case .resume:
      guard let cycle = state.cycle, case let .paused(attempt, _) = cycle.position else { return nil }
      return try resume(attempt, in: cycle, at: now)
    case .cancel:
      guard let cycle = state.cycle, cycle.position.attempt != nil else { return nil }
      return try cycle.repositioned(to: .ready(cycle.position.phase))
    default:
      return nil
    }
  }

  private static func resume(_ attempt: Attempt, in cycle: Cycle, at time: Int64) throws -> Cycle {
    var pauses = attempt.resumedPauses
    if time > attempt.lastAction {
      pauses.append(try ResumedPause(startMilliseconds: attempt.lastAction, endMilliseconds: time))
    }
    let resumed = try Attempt(
      phase: attempt.phase,
      startedMilliseconds: attempt.startedMilliseconds,
      closedActiveSpans: attempt.closedActiveSpans,
      resumedPauses: pauses,
    )
    return try cycle.repositioned(to: .running(resumed, intervalStartedAt: TimerTime.date(time)))
  }

  private static func finish(
    _ event: TimerEvent,
    in state: TimerState,
    draft: SessionDraft,
    at now: Int64,
  ) throws -> (state: TimerState, session: Session?)? {
    let next: Cycle?
    let remainingDraft: SessionDraft
    let session: Session?
    switch event {
    case .finishEarly:
      guard let cycle = state.cycle, cycle.position.attempt != nil else { return nil }
      session = try completedSession(cycle, draft: draft, at: now, reason: .finishedEarly)
      next = try advance(cycle, startingAt: nil)
      remainingDraft = draft
    case .skipBreak:
      guard let cycle = state.cycle, cycle.position.phase.isBreak else { return nil }
      session = nil
      next = try advance(cycle, startingAt: nil)
      remainingDraft = draft
    case .endCycle:
      session = try state.cycle.flatMap { try completedSession($0, draft: draft, at: now, reason: .cycleEnded) }
      next = nil
      remainingDraft = SessionDraft()
    default:
      return nil
    }
    return (
      TimerState(defaults: state.defaults, autoAdvance: state.autoAdvance, draft: remainingDraft, cycle: next),
      session,
    )
  }

  private static func skipUnstartedWork(
    in state: TimerState,
    draft: SessionDraft,
    makeID: @Sendable () -> UUID,
  ) throws -> TimerState? {
    let cycle = state.cycle
    let position = cycle?.position ?? .ready(.work(number: 1))
    guard case let .ready(.work(number)) = position else { return nil }

    let plan = try cycle?.plan ?? state.defaults.limitedForNewCycle()
    let skipped = (cycle?.skippedWorkNumbers ?? []).union([number])
    let next = try PhaseSequence.next(after: position.phase, in: plan).map { phase in
      try Cycle(id: cycle?.id ?? makeID(), plan: plan, position: .ready(phase), skippedWorkNumbers: skipped)
    }
    let defaults = cycle == nil ? plan : state.defaults
    return TimerState(defaults: defaults, autoAdvance: state.autoAdvance, draft: draft, cycle: next)
  }

  private static func update(_ command: TimerCommand, in state: TimerState, draft: SessionDraft) -> TimerState? {
    var defaults = state.defaults
    var autoAdvance = state.autoAdvance
    switch command.event {
    case .updateTitle:
      guard command.titleEdit != nil else { return nil }
    case let .setAutoAdvance(enabled):
      autoAdvance = enabled
    case let .updateDefaults(config):
      guard state.cycle == nil || defaults.hasSameDurationsAndCount(as: config) else { return nil }
      guard config.sessionCount <= TimerConfig.maximumSessionCount || config.sessionCount == defaults.sessionCount
      else { return nil }
      defaults = config
    default:
      return nil
    }
    return TimerState(defaults: defaults, autoAdvance: autoAdvance, draft: draft, cycle: state.cycle)
  }

  private static func advance(_ cycle: Cycle, startingAt time: Int64?) throws -> Cycle? {
    guard let phase = PhaseSequence.next(after: cycle.position.phase, in: cycle.plan) else { return nil }
    if let time {
      return try cycle.repositioned(to: runningPosition(for: phase, at: time))
    }
    return try cycle.repositioned(to: .ready(phase))
  }

  private static func runningPosition(for phase: Phase, at time: Int64) throws -> CyclePosition {
    let attempt = try Attempt(phase: phase, startedMilliseconds: time)
    return .running(attempt, intervalStartedAt: TimerTime.date(time))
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
