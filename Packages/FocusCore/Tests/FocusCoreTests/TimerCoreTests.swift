import Foundation
import Testing
@testable import FocusCore

private let cycleID = UUID(uuid: (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

private func date(_ seconds: TimeInterval) -> Date {
  Date(timeIntervalSince1970: seconds)
}

private func plan(count: Int = 2, short: Bool = true, long: Bool = true) throws -> TimerConfig {
  try TimerConfig(
    sessionCount: count, sessionDuration: 10,
    shortBreaksEnabled: short, shortBreakDuration: 5,
    longBreaksEnabled: long, longBreakDuration: 20,
  )
}

private struct Scenario {
  var snapshot: TimerSnapshot
  var history: [Session] = []

  init(config: TimerConfig? = nil, auto: Bool = false) throws {
    snapshot = try TimerSnapshot(
      revision: 0,
      state: TimerState(defaults: config ?? plan(), autoAdvance: auto, draft: SessionDraft(title: " Физика ")),
    )
  }

  var state: TimerState { snapshot.state }

  @discardableResult
  mutating func step(
    _ event: TimerEvent? = nil,
    at time: TimeInterval,
    activeSince: TimeInterval? = nil,
    revision: Int64? = nil,
    title: TimerTitleEdit? = nil,
  ) throws -> Transition {
    let command = event.map {
      TimerCommand(event: $0, expectedRevision: revision ?? snapshot.revision, titleEdit: title)
    }
    let context = TimerContext(now: date(time), appActiveSince: activeSince.map(date), makeID: { cycleID })
    let result = TimerCore.reduce(snapshot, command, context: context)
    if case let .commitTimer(expectedRevision, nextState, sessions) = result.effects.first {
      #expect(expectedRevision == snapshot.revision)
      snapshot = try TimerSnapshot(revision: expectedRevision + 1, state: nextState)
      history.append(contentsOf: sessions)
    }
    return result
  }
}

@Test func phaseSequenceHonorsEnabledBreaks() throws {
  for count in [1, 3] {
    for short in [false, true] {
      for long in [false, true] {
        let config = try plan(count: count, short: short, long: long)
        var scenario = try Scenario(config: config)
        var expected: [Phase] = []
        for number in 1 ... count {
          expected.append(.work(number: number))
          if short, number < count { expected.append(.shortBreak(afterNumber: number)) }
        }
        if long { expected.append(.longBreak) }

        for (offset, phase) in expected.enumerated() {
          let time = Double(offset)
          try scenario.step(.start, at: time)
          #expect(scenario.state.cycle?.position.phase == phase)
          let next = TimerCore.notificationPlan(for: scenario.state).only?.nextPhase
          #expect(next == expected.dropFirst(offset + 1).first)
          try scenario.step(.finishEarly, at: time)
        }

        #expect(scenario.state.cycle == nil)
        #expect(scenario.state.completedSessions == 0)
        #expect(scenario.state.draft.title == "Физика")
        #expect(scenario.history.isEmpty)
      }
    }
  }
}

@Test func skippingFirstWorkWaitsForBreakAndKeepsLaterHistoryIndependent() throws {
  var scenario = try Scenario(auto: true)

  let skip = try scenario.step(.skipWork, at: 0, activeSince: 0)
  #expect(skip.disposition == .accepted)
  #expect(scenario.state.cycle?.id == cycleID)
  #expect(scenario.state.cycle?.position == .ready(.shortBreak(afterNumber: 1)))
  #expect(scenario.state.cycle?.skippedWorkNumbers == [1])
  #expect(scenario.state.completedSessions == 0)
  #expect(scenario.state.draft.title == "Физика")
  #expect(scenario.history.isEmpty)
  #expect(TimerCore.notificationPlan(for: scenario.state).isEmpty)

  try scenario.step(.start, at: 1, activeSince: 0)
  try scenario.step(at: 6, activeSince: 0)
  #expect(scenario.state.cycle?.position.phase == .work(number: 2))
  #expect(scenario.state.cycle?.skippedWorkNumbers == [1])
  #expect(scenario.state.completedSessions == 0)
  try scenario.step(at: 16, activeSince: 0)
  #expect(scenario.state.cycle?.position.phase == .longBreak)
  #expect(scenario.state.completedSessions == 1)
  #expect(scenario.history.map(\.id) == [.timer(cycleID: cycleID, number: 2)])
}

@Test func skippingReadyWorkAfterCancelDoesNotSaveTheDiscardedAttempt() throws {
  var scenario = try Scenario(config: plan(count: 3, short: false, long: false), auto: true)
  try scenario.step(.start, at: 0)
  #expect(try scenario.step(.skipWork, at: 1).disposition == .unavailable)
  #expect(try scenario.step(.skipWork, at: -1).disposition == .invalidTime)
  try scenario.step(.pause, at: 2)
  try scenario.step(.cancel, at: 3)
  #expect(scenario.state.cycle?.position == .ready(.work(number: 1)))
  #expect(scenario.state.cycle?.skippedWorkNumbers.isEmpty == true)

  let revision = scenario.snapshot.revision
  try scenario.step(.skipWork, at: 4, activeSince: 0)
  #expect(scenario.state.cycle?.position == .ready(.work(number: 2)))
  #expect(scenario.state.cycle?.skippedWorkNumbers == [1])
  #expect(try scenario.step(.skipWork, at: 4, revision: revision).disposition == .stale)
  try scenario.step(.skipWork, at: 5, activeSince: 0)
  #expect(scenario.state.cycle?.position == .ready(.work(number: 3)))
  #expect(scenario.state.cycle?.skippedWorkNumbers == [1, 2])
  try scenario.step(.skipWork, at: 6, activeSince: 0)
  #expect(scenario.state.cycle == nil)
  #expect(scenario.state.completedSessions == 0)
  #expect(scenario.state.draft.title == "Физика")
  #expect(scenario.history.isEmpty)
}

@Test func skippingOnlyWorkRetainsEnabledLongBreak() throws {
  var scenario = try Scenario(config: plan(count: 1))

  try scenario.step(.skipWork, at: 0)
  #expect(scenario.state.cycle?.position == .ready(.longBreak))
  #expect(scenario.state.cycle?.skippedWorkNumbers == [1])
  #expect(scenario.state.completedSessions == 0)
  #expect(scenario.history.isEmpty)
}

@Test func skippedWorkRoundTripsAndOlderCycleDataDecodes() throws {
  let config = try plan()
  let position = CyclePosition.ready(.work(number: 2))
  let cycle = try Cycle(id: cycleID, plan: config, position: position, skippedWorkNumbers: [1])
  let data = try JSONEncoder().encode(cycle)
  #expect(try JSONDecoder().decode(Cycle.self, from: data) == cycle)

  var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  old.removeValue(forKey: "skippedWorkNumbers")
  let legacyCycle = try JSONDecoder().decode(Cycle.self, from: JSONSerialization.data(withJSONObject: old))
  #expect(legacyCycle.skippedWorkNumbers.isEmpty)
  #expect(TimerState(defaults: config, cycle: legacyCycle).completedSessions == 1)

  #expect(throws: TimerModelError.invalidPhase) {
    try Cycle(id: cycleID, plan: config, position: position, skippedWorkNumbers: [2])
  }
}

@Test func delayedActiveReconciliationCommitsChronologicallyWithOneNotification() throws {
  var scenario = try Scenario(auto: true)
  try scenario.step(.start, at: 0, activeSince: 0)
  let result = try scenario.step(at: 30, activeSince: 0)

  #expect(scenario.history.map(\.id) == [.timer(cycleID: cycleID, number: 1), .timer(cycleID: cycleID, number: 2)])
  #expect(scenario.history.map(\.startedAt) == [date(0), date(15)])
  #expect(scenario.history.map(\.endedAt) == [date(10), date(25)])
  #expect(scenario.history.map(\.completion) == [.natural, .natural])
  #expect(result.effects.count == 2)
  #expect(result.effects.last == .replaceNotifications([
    PhaseBoundary(endingPhase: .longBreak, completionAt: date(45), nextPhase: nil, cycleID: cycleID),
  ]))
  #expect(scenario.state.remaining(at: date(30)) == 15)
  #expect(try scenario.step(at: 30, activeSince: 0).effects.isEmpty)
}

@Test(arguments: [nil, 10, 30] as [TimeInterval?])
func returningAfterBoundaryDoesNotBackdateNextPhase(activeSince: TimeInterval?) throws {
  var scenario = try Scenario(auto: true)
  try scenario.step(.start, at: 0)
  try scenario.step(at: 30, activeSince: activeSince)

  #expect(scenario.state.cycle?.position == .ready(.shortBreak(afterNumber: 1)))
  #expect(scenario.history.map(\.endedAt) == [date(10)])
  #expect(TimerCore.notificationPlan(for: scenario.state).isEmpty)
}

@Test func returningBeforeBoundaryStillAutoAdvances() throws {
  var scenario = try Scenario(auto: true)
  try scenario.step(.start, at: 0)
  try scenario.step(at: 30, activeSince: 8)
  #expect(scenario.history.count == 2)
  #expect(scenario.state.cycle?.position.phase == .longBreak)
}

@Test func exactBoundaryTakesPrecedenceOverCommandAndTitle() throws {
  var scenario = try Scenario(auto: true)
  try scenario.step(.start, at: 0)
  let finishingRevision = scenario.snapshot.revision
  let outcome = try scenario.step(.finishEarly, at: 10, activeSince: 0, title: .set("Оптика"))

  #expect(outcome.disposition == .stale)
  #expect(scenario.history.map(\.completion) == [.natural])
  #expect(scenario.history.map(\.title) == ["Физика"])
  #expect(scenario.state.cycle?.position.phase == .shortBreak(afterNumber: 1))
  #expect(try scenario.step(.cancel, at: 11, revision: finishingRevision).effects.isEmpty)
  #expect(scenario.history.count == 1)
}

@Test func pausedFinishPreservesIntervalsAndUsesCommandTime() throws {
  var scenario = try Scenario(auto: true)
  try scenario.step(.start, at: 0)
  let pauseRevision = scenario.snapshot.revision
  let pausing = try scenario.step(.pause, at: 4)
  #expect(pausing.effects.last == .replaceNotifications([]))
  #expect(try scenario.step(.pause, at: 5, revision: pauseRevision).disposition == .stale)
  #expect(scenario.state.remaining(at: date(50)) == 6)
  try scenario.step(.resume, at: 6)
  try scenario.step(.pause, at: 9)
  try scenario.step(.finishEarly, at: 12, title: .set(" Оптика "))

  let session = try #require(scenario.history.first)
  #expect(session.title == "Оптика")
  #expect(session.endedAt == date(12))
  #expect(session.completion == .finishedEarly)
  #expect(session.duration == 7)
  #expect(session.work == [
    try WorkInterval(start: date(0), end: date(4)),
    try WorkInterval(start: date(6), end: date(9)),
  ])
  #expect(session.pauses == [try ResumedPause(pausedAt: date(4), resumedAt: date(6))])
  #expect(scenario.state.cycle?.position == .ready(.shortBreak(afterNumber: 1)))
}

@Test func resumeImmediatelyBeforeEndCycleKeepsResumedPause() throws {
  var scenario = try Scenario(auto: true)
  try scenario.step(.start, at: 0)
  try scenario.step(.pause, at: 4)
  try scenario.step(.resume, at: 6)
  try scenario.step(.endCycle, at: 6)

  let session = try #require(scenario.history.first)
  #expect(session.title == "Физика")
  #expect(session.endedAt == date(6))
  #expect(session.completion == .cycleEnded)
  #expect(session.duration == 4)
  #expect(session.pauses == [try ResumedPause(pausedAt: date(4), resumedAt: date(6))])
  #expect(scenario.state.cycle == nil)
  #expect(scenario.state.draft.title == nil)
}

@Test func canceledAttemptKeepsWorkPositionButDiscardsElapsedTime() throws {
  var scenario = try Scenario(auto: true)
  try scenario.step(.start, at: 0)
  try scenario.step(.pause, at: 4)
  try scenario.step(.cancel, at: 7)
  #expect(scenario.state.cycle?.position == .ready(.work(number: 1)))
  #expect(scenario.state.remaining(at: date(100)) == 10)
  #expect(scenario.history.isEmpty)
  try scenario.step(.start, at: 9)
  try scenario.step(.finishEarly, at: 11)
  #expect(scenario.history.map(\.id) == [.timer(cycleID: cycleID, number: 1)])
  #expect(scenario.history.map(\.startedAt) == [date(9)])
  #expect(scenario.history.map(\.duration) == [2])
}

@Test func clockRollbackPreservesSnapshotUntilCancel() throws {
  var scenario = try Scenario()
  try scenario.step(.start, at: 10)
  try scenario.step(.pause, at: 14)
  try scenario.step(.resume, at: 16)
  let original = scenario.snapshot
  let backward = try scenario.step(.finishEarly, at: 15)

  #expect(backward.disposition == .invalidTime)
  #expect(backward.effects.isEmpty)
  #expect(scenario.snapshot == original)
  #expect(scenario.state.remaining(at: date(15)) == 6)
  #expect(try scenario.step(.cancel, at: 15).disposition == .accepted)
  #expect(scenario.state.cycle?.position == .ready(.work(number: 1)))
}

@Test func changingDefaultsOnlyAffectsTheNextCycleAndTitleKeepsPlan() throws {
  var scenario = try Scenario()
  try scenario.step(.start, at: 0)
  #expect(try scenario.step(.updateDefaults(plan(count: 3)), at: 1).disposition == .unavailable)

  let newDefaults = try plan(short: false)
  try scenario.step(.updateDefaults(newDefaults), at: 1)
  let title = try scenario.step(.updateTitle, at: 2, title: .clear)
  #expect(title.effects.count == 1)
  try scenario.step(.finishEarly, at: 3)
  #expect(scenario.state.defaults == newDefaults)
  #expect(scenario.state.cycle?.position == .ready(.shortBreak(afterNumber: 1)))
  #expect(scenario.history.first?.title == nil)
  #expect(try scenario.step(.updateTitle, at: 4, title: .set("ignored")).disposition == .unavailable)
  #expect(try scenario.step(.skipBreak, at: 5).disposition == .accepted)
  #expect(scenario.state.cycle?.position == .ready(.work(number: 2)))
}

@Test func displayUsesDateWhileRunningAndRemainingWhilePaused() throws {
  var scenario = try Scenario()
  #expect(TimerDisplay.reading(for: scenario.state) == .upcoming(10))
  try scenario.step(.start, at: 0.0004)
  #expect(TimerDisplay.reading(for: scenario.state) == .counting(until: date(10)))
  try scenario.step(.pause, at: 1.2346)
  #expect(TimerDisplay.reading(for: scenario.state) == .frozen(8.765))
  try scenario.step(.cancel, at: 2)
  #expect(TimerDisplay.reading(for: scenario.state) == .upcoming(10))
}

@Test func decodingEnforcesPlanBoundsAndTimeline() throws {
  #expect(throws: TimerModelError.invalidPlan) { try plan(count: 1_001) }
  #expect(throws: TimerModelError.invalidTimeline) {
    try Attempt(
      phase: .work(number: 1),
      startedAt: date(0),
      closedActiveSpans: [
        WorkInterval(start: date(0), end: date(2)),
        WorkInterval(start: date(3), end: date(4)),
      ],
    )
  }
  let original = try plan()
  var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
  json["sessionMilliseconds"] = 0
  let invalid = try JSONSerialization.data(withJSONObject: json)
  #expect(throws: TimerModelError.invalidPlan) { try JSONDecoder().decode(TimerConfig.self, from: invalid) }

  let attempt = try Attempt(phase: .work(number: 1), startedAt: date(0))
  #expect(throws: TimerModelError.invalidTimeline) {
    try Cycle(id: cycleID, plan: original, position: .running(attempt, intervalStartedAt: date(5)))
  }

  var scenario = try Scenario()
  try scenario.step(.start, at: 0)
  try scenario.step(.pause, at: 2)
  let data = try JSONEncoder().encode(scenario.snapshot)
  #expect(try JSONDecoder().decode(TimerSnapshot.self, from: data) == scenario.snapshot)
}

@Test func startingWorkWithEmptyTitleStoresSelenite() throws {
  var scenario = try Scenario()
  try scenario.step(.updateTitle, at: 0, title: .clear)
  #expect(scenario.state.draft.title == nil)
  try scenario.step(.start, at: 1, title: .set("  "))
  #expect(scenario.state.draft.title == "Selenite")
  try scenario.step(.finishEarly, at: 2)
  #expect(scenario.history.first?.title == "Selenite")
  try scenario.step(.endCycle, at: 3)
  #expect(scenario.state.draft.title == nil)
}

@Test func autosetTitleWhenFirstWorkStartsAfterSkippedWorkAndBreak() throws {
  var scenario = try Scenario(auto: true)
  try scenario.step(.updateTitle, at: 0, title: .clear)
  try scenario.step(.skipWork, at: 0)
  try scenario.step(.start, at: 1, activeSince: 0)
  #expect(scenario.state.draft.title == nil)

  try scenario.step(at: 6, activeSince: 0)
  #expect(scenario.state.cycle?.position.phase == .work(number: 2))
  #expect(scenario.state.draft.title == "Selenite")
}

@Test func settingsLimitNewCyclesToTenSessionsAndPreserveExistingCounts() throws {
  var scenario = try Scenario()
  let currentMaximum = try plan(count: 10)
  let legacy = try plan(count: 11)
  #expect(try scenario.step(.updateDefaults(legacy), at: 0).disposition == .unavailable)
  #expect(try scenario.step(.updateDefaults(currentMaximum), at: 1).disposition == .accepted)

  var imported = try Scenario(config: legacy)
  #expect(try imported.step(.updateDefaults(plan(count: 11, short: false)), at: 0).disposition == .accepted)
  #expect(try imported.step(.start, at: 1).disposition == .accepted)
  #expect(imported.state.cycle?.plan.sessionCount == 10)
  #expect(imported.state.defaults.sessionCount == 10)

  var skipped = try Scenario(config: legacy)
  #expect(try skipped.step(.skipWork, at: 0).disposition == .accepted)
  #expect(skipped.state.cycle?.plan.sessionCount == 10)
}

private extension Array {
  var only: Element? { count == 1 ? first : nil }
}
