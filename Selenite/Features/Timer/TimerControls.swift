import FocusCore
import SwiftUI

struct TimerControls {
  struct Action {
    let event: TimerEvent
    let title: LocalizedStringKey
    let icon: String
  }

  let primary: Action
  let previous: Action?
  let next: Action?

  init(position: CyclePosition?) {
    let start = Action(event: .start, title: "Старт", icon: "play.fill")
    let skipWork = Action(event: .skipWork, title: "Пропустить сессию", icon: "chevron.right")
    let skipBreak = Action(event: .skipBreak, title: "Пропустить перерыв", icon: "chevron.right")
    let cancel = Action(event: .cancel, title: "Отменить текущую фазу", icon: "chevron.left")
    let finishEarly = Action(event: .finishEarly, title: "Завершить досрочно", icon: "chevron.right")

    switch position {
    case nil:
      primary = start
      previous = nil
      next = skipWork
    case let .ready(phase):
      primary = start
      previous = nil
      next = switch phase {
      case .work: skipWork
      case .shortBreak, .longBreak: skipBreak
      }
    case .running:
      primary = Action(event: .pause, title: "Пауза", icon: "pause.fill")
      previous = cancel
      next = finishEarly
    case .paused:
      primary = Action(event: .resume, title: "Продолжить", icon: "play.fill")
      previous = cancel
      next = finishEarly
    }
  }
}
