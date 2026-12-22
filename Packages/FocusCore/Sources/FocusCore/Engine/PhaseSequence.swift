// PhaseSequence.swift
// FocusCore
// Created by Eyhciurmrn Zmpodackrl on 7/24/26.

/// Навигация по графу `Phase` при данном `TimerConfig`.
enum PhaseSequence {
  /// Следующая фаза после `phase` без `awaiting`.
  static func next(after phase: Phase, config: TimerConfig) -> Phase {
    switch phase {
    case let .work(index):
      if index >= config.sessionCount - 1 {
        config.longBreaksEnabled ? .longBreak : .finished
      } else if config.shortBreaksEnabled {
        .shortBreak(afterIndex: index)
      } else {
        .work(index: index + 1)
      }

    case let .shortBreak(afterIndex: index):
      .work(index: index + 1)

    case .longBreak:
      .finished

    case .idle:
      .work(index: 0)

    case .awaiting, .finished:
      .idle
    }
  }

  /// Предыдущая фаза перед `phase`, или `nil`, если её нет (начало цикла /
  /// терминальные фазы). Используется при шаге назад из `.awaiting`.
  static func previous(before phase: Phase, config: TimerConfig) -> Phase? {
    switch phase {
    case let .work(index):
      if index == 0 { return nil }
      return config.shortBreaksEnabled
        ? .shortBreak(afterIndex: index - 1)
        : .work(index: index - 1)

    case let .shortBreak(afterIndex):
      return .work(index: afterIndex)

    case .longBreak:
      return .work(index: config.sessionCount - 1)

    case .idle, .awaiting, .finished:
      return nil
    }
  }
}
