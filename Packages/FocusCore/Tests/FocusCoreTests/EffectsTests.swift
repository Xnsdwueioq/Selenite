// EffectsTests.swift
// FocusCoreTests
//
// Пинят КАНОНИЧЕСКИЙ ПОРЯДОК веера эффектов (не только состав).
// Остальные тесты используют `.contains`, поэтому порядок здесь — их дополнение.

@testable import FocusCore
import Foundation
import Testing

struct EffectsTests {
  static let now = Date(timeIntervalSince1970: 1_720_000_000)
  static let config = TimerConfig(
    sessionCount: 4,
    sessionDuration: 25,
    shortBreaksEnabled: true,
    shortBreakDuration: 30,
    longBreaksEnabled: true,
    longBreakDuration: 60,
  )

  /// Идущая работа — `.reschedule` даст непустой план.
  func running() -> TimerState {
    var state = TimerState(config: Self.config)
    state.phase = .work(index: 0)
    state.currentIntervalStart = Self.now
    return state
  }

  /// Ожидание — `.reschedule` даст пустой план (границ впереди нет).
  func awaiting() -> TimerState {
    var state = TimerState(config: Self.config)
    state.phase = .awaiting(next: .shortBreak(afterIndex: 0))
    return state
  }

  private func savedSession(_ effects: [TimerEffect]) -> CompletedSession? {
    for effect in effects { if case let .saveCompleted(session) = effect { return session } }
    return nil
  }

  // MARK: - Порядок веера без сохранения сессии

  @Test func `keep emits only surface quartet in order`() {
    let state = running()
    let effects = TimerCore.effects(after: state, notifications: .keep)
    #expect(effects == [
      .persistSnapshot(state),
      .syncLiveActivity(state),
      .pushToWatch(state),
      .reloadWidgets,
    ])
  }

  @Test func `cancel sits between snapshot and push readers`() {
    let state = running()
    let effects = TimerCore.effects(after: state, notifications: .cancel)
    #expect(effects == [
      .persistSnapshot(state),
      .cancelNotifications,
      .syncLiveActivity(state),
      .pushToWatch(state),
      .reloadWidgets,
    ])
  }

  @Test func `reschedule with future plan emits reschedule`() {
    let state = running()
    let plan = Schedule.boundaries(for: state, now: Self.now)
    #expect(!plan.isEmpty) // санити: границы впереди есть

    let effects = TimerCore.effects(after: state, notifications: .reschedule(now: Self.now))
    #expect(effects == [
      .persistSnapshot(state),
      .rescheduleNotifications(plan),
      .syncLiveActivity(state),
      .pushToWatch(state),
      .reloadWidgets,
    ])
  }

  /// Ключевое решение: пустой план вырождается в cancel, а не reschedule([]).
  @Test func `reschedule with empty plan degrades to cancel`() {
    let state = awaiting()
    #expect(Schedule.boundaries(for: state, now: Self.now).isEmpty) // санити

    let effects = TimerCore.effects(after: state, notifications: .reschedule(now: Self.now))
    #expect(effects == [
      .persistSnapshot(state),
      .cancelNotifications,
      .syncLiveActivity(state),
      .pushToWatch(state),
      .reloadWidgets,
    ])
    #expect(!effects.contains(.rescheduleNotifications([])))
  }

  // MARK: - Сохранение сессии: календарь ВСЕГДА рядом (гейта в ядре нет)

  @Test func `saving inserts save then calendar right after snapshot`() {
    let state = running()
    let session = CompletedSession.create(
      from: state, with: UUID(), terminationReason: .completed, sessionIndex: 0,
    )
    let effects = TimerCore.effects(after: state, notifications: .cancel, saving: [session])
    #expect(effects == [
      .persistSnapshot(state),
      .saveCompleted(session),
      .addCalendarEvent(session), // без всякого calendarSyncEnabled — политика в оболочке
      .cancelNotifications,
      .syncLiveActivity(state),
      .pushToWatch(state),
      .reloadWidgets,
    ])
  }

  /// Несколько сессий (случай reconcile): каждая даёт пару save+calendar,
  /// в порядке передачи, между snapshot и уведомлениями.
  @Test func `multiple sessions emit save pairs in order`() {
    let state = running()
    let firstSession = CompletedSession.create(
      from: state, with: UUID(), terminationReason: .completed, sessionIndex: 0,
    )
    let secondSession = CompletedSession.create(
      from: state, with: UUID(), terminationReason: .completed, sessionIndex: 1,
    )
    let effects = TimerCore.effects(after: state, notifications: .keep, saving: [firstSession, secondSession])
    #expect(effects == [
      .persistSnapshot(state),
      .saveCompleted(firstSession), .addCalendarEvent(firstSession),
      .saveCompleted(secondSession), .addCalendarEvent(secondSession),
      .syncLiveActivity(state),
      .pushToWatch(state),
      .reloadWidgets,
    ])
  }

  /// reloadWidgets — последним при любом наборе (после persist И saveCompleted).
  @Test func `reload widgets is always last`() {
    let state = running()
    let session = CompletedSession.create(
      from: state, with: UUID(), terminationReason: .completed, sessionIndex: 0,
    )
    let directives: [TimerCore.Notifications] = [.keep, .cancel, .reschedule(now: Self.now)]
    for notif in directives {
      #expect(TimerCore.effects(after: state, notifications: notif).last == .reloadWidgets)
      #expect(TimerCore.effects(after: state, notifications: notif, saving: [session]).last == .reloadWidgets)
    }
  }

  // MARK: - Интеграция через reduce

  /// Граница работы в РУЧНОМ режиме: сессия сохраняется, календарь эмитится всегда,
  /// а reschedule вырождается в cancel (впереди — awaiting без границ).
  @Test func `work boundary manual produces full ordered fan`() {
    var state = TimerState(config: Self.config)
    state.phase = .work(index: 0)
    state.currentIntervalStart = Self.now
    let ctx = TimerContext(now: Self.now.addingTimeInterval(25), makeID: { UUID() })

    let (next, effects) = TimerCore.reduce(state, .boundaryReached, context: ctx)

    #expect(next.phase == .awaiting(next: .shortBreak(afterIndex: 0)))
    guard let saved = savedSession(effects) else {
      Issue.record("ожидали .saveCompleted в веере")
      return
    }
    #expect(effects == [
      .persistSnapshot(next),
      .saveCompleted(saved),
      .addCalendarEvent(saved),
      .cancelNotifications,
      .syncLiveActivity(next),
      .pushToWatch(next),
      .reloadWidgets,
    ])
  }

  /// Граница работы в АВТО-режиме: следующая фаза бежит → reschedule с планом.
  @Test func `work boundary auto produces reschedule fan`() {
    var cfg = Self.config
    cfg.autoAdvance = true
    var state = TimerState(config: cfg)
    state.phase = .work(index: 0)
    state.currentIntervalStart = Self.now
    let boundary = Self.now.addingTimeInterval(25)
    let ctx = TimerContext(now: boundary, makeID: { UUID() })

    let (next, effects) = TimerCore.reduce(state, .boundaryReached, context: ctx)

    #expect(next.phase == .shortBreak(afterIndex: 0))
    let plan = Schedule.boundaries(for: next, now: boundary)
    #expect(!plan.isEmpty)
    #expect(effects.contains(.rescheduleNotifications(plan)))
    #expect(!effects.contains(.cancelNotifications))
    #expect(effects.last == .reloadWidgets)
  }
}
