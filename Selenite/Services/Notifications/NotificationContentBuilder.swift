//
//  NotificationContentBuilder.swift
//  Selenite
//
//  Created by Eyhciurmrn Zmpodackrl on 7/28/26.
//

import FocusCore
import Foundation

nonisolated enum NotificationContentBuilder {
  static func content(for boundary: PhaseBoundary) -> (title: String, body: String) {
    (title(for: boundary), body(for: boundary))
  }

  private static func title(for boundary: PhaseBoundary) -> String {
    guard boundary.nextPhase != nil else {
      return String(localized: "notification.title.cycleFinished", defaultValue: "Цикл завершён")
    }

    switch boundary.endingPhase {
    case .work:
      return String(localized: "notification.title.workFinished", defaultValue: "Сессия завершена")
    case .shortBreak:
      return String(localized: "notification.title.shortBreakFinished", defaultValue: "Перерыв завершён")
    case .longBreak:
      return String(localized: "notification.title.longBreakFinished", defaultValue: "Длинный перерыв завершён")
    }
  }

  private static func body(for boundary: PhaseBoundary) -> String {
    guard let nextPhase = boundary.nextPhase else {
      return String(
        localized: "notification.body.cycleFinished",
        defaultValue: "Все сессии пройдены. Вернитесь в приложение для старта нового цикла",
      )
    }

    let detail = nextPhase.displayName
    return String(localized: "notification.body.manualNext", defaultValue: "Далее: \(detail)")
  }
}
