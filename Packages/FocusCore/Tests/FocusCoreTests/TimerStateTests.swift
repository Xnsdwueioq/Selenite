// TimerStateTests.swift
// FocusCoreTests
//
// Фокус: currentBoundaryDate — честная (неклампленная) дата конца фазы,
// на которой держится reconcile.

@testable import FocusCore
import Foundation
import Testing

struct TimerStateTests {
  static let now = Date(timeIntervalSince1970: 1_720_000_000)
  static let config = TimerConfig(
    sessionCount: 4,
    sessionDuration: 25,
    shortBreaksEnabled: true,
    shortBreakDuration: 30,
    longBreaksEnabled: true,
    longBreakDuration: 60,
  )

  /// Идущая работа: граница = старт + длительность.
  @Test func `boundary is start plus duration for running work`() {
    var state = TimerState(config: Self.config)
    state.phase = .work(index: 0)
    state.currentIntervalStart = Self.now
    #expect(state.currentBoundaryDate == Self.now.addingTimeInterval(25))
  }

  /// Учитывает уже отработанные куски (после pause/resume).
  @Test func `boundary accounts for worked intervals`() {
    var state = TimerState(config: Self.config)
    state.phase = .work(index: 0)
    state.workedIntervals = [DateInterval(start: Self.now, end: Self.now.addingTimeInterval(10))] // 10 сек отработано
    let resumeAt = Self.now.addingTimeInterval(300)
    state.currentIntervalStart = resumeAt
    // осталось 25 − 10 = 15 → граница через 15 сек от возобновления
    #expect(state.currentBoundaryDate == resumeAt.addingTimeInterval(15))
  }

  /// На паузе якоря нет → границы нет.
  @Test func `boundary is nil when paused`() {
    var state = TimerState(config: Self.config)
    state.phase = .work(index: 0)
    state.workedIntervals = [DateInterval(start: Self.now, end: Self.now.addingTimeInterval(10))]
    state.currentIntervalStart = nil
    #expect(state.isPaused)
    #expect(state.currentBoundaryDate == nil)
  }

  /// idle / awaiting / finished — фаза не тикает, границы нет.
  @Test func `boundary is nil for non running phases`() {
    let idle = TimerState(config: Self.config)
    #expect(idle.currentBoundaryDate == nil)

    var awaiting = TimerState(config: Self.config)
    awaiting.phase = .awaiting(next: .shortBreak(afterIndex: 0))
    #expect(awaiting.currentBoundaryDate == nil)

    var finished = TimerState(config: Self.config)
    finished.phase = .finished
    #expect(finished.currentBoundaryDate == nil)
  }

  @Test func `is running is true only while countdown actually ticks`() {
    var running = TimerState(config: Self.config)
    running.phase = .work(index: 0)
    running.currentIntervalStart = Self.now
    #expect(running.isRunning)

    var paused = running
    paused.workedIntervals = [DateInterval(start: Self.now, end: Self.now.addingTimeInterval(10))]
    paused.currentIntervalStart = nil
    #expect(!paused.isRunning)

    let idle = TimerState(config: Self.config)
    #expect(!idle.isRunning)
    #expect(!idle.isPaused)

    var awaiting = TimerState(config: Self.config)
    awaiting.phase = .awaiting(next: .shortBreak(afterIndex: 0))
    #expect(!awaiting.isRunning)
    #expect(!awaiting.isPaused)

    var finished = TimerState(config: Self.config)
    finished.phase = .finished
    #expect(!finished.isRunning)
    #expect(!finished.isPaused)
  }

  @Test func `frozen remaining ignores now and subtracts worked`() {
    var paused = TimerState(config: Self.config)
    paused.phase = .work(index: 0)
    paused.workedIntervals = [DateInterval(start: Self.now, end: Self.now.addingTimeInterval(10))]
    paused.currentIntervalStart = nil
    #expect(paused.frozenRemaining == 15) // 25 − 10, без now

    let idle = TimerState(config: Self.config)
    #expect(idle.frozenRemaining == nil) // у idle нет длительности
  }

  @Test func `boundary stays in past while remaining clamps`() throws {
    var state = TimerState(config: Self.config)
    state.phase = .work(index: 0)
    state.currentIntervalStart = Self.now
    let past = Self.now.addingTimeInterval(100)

    #expect(state.currentBoundaryDate == Self.now.addingTimeInterval(25))
    #expect(state.remaining(at: past) == 0)
    #expect(try past.addingTimeInterval(#require(state.remaining(at: past))) == past)
  }
}
