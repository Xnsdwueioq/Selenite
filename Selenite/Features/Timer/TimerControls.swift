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

struct TimerActionButtons: View {
  let controls: TimerControls
  let hasStorageError: Bool
  let hasInvalidTime: Bool
  let submit: (TimerEvent) -> Void

  var body: some View {
    HStack(spacing: 10) {
      arrow(controls.previous, icon: "chevron.left")
      primaryButton(controls.primary)
      arrow(controls.next, icon: "chevron.right")
    }
  }

  @ViewBuilder
  private func primaryButton(_ action: TimerControls.Action) -> some View {
    let button = Button {
      submit(action.event)
    } label: {
      Image(systemName: action.icon)
        .font(.title3.weight(.semibold))
        .frame(width: 44, height: 44)
        .contentTransition(.identity)
    }
    .accessibilityLabel(action.title)
    .buttonBorderShape(.circle)
    .tint(.accentColor)
    .disabled(isUnavailable(action.event))

    if #available(iOS 26, *) {
      button.buttonStyle(.glassProminent)
    } else {
      button.buttonStyle(.borderedProminent)
    }
  }

  private func arrow(_ action: TimerControls.Action?, icon: String) -> some View {
    Button {
      if let action { submit(action.event) }
    } label: {
      Image(systemName: icon)
        .font(.caption.weight(.semibold))
        .frame(width: 44, height: 44)
        .contentShape(.rect)
    }
    .accessibilityLabel(action?.title ?? "Действие недоступно")
    .buttonStyle(.plain)
    .foregroundStyle(action == nil ? Color.secondary : Color.accentColor)
    .disabled(action.map { isUnavailable($0.event) } ?? true)
    .accessibilityHidden(action == nil)
  }

  private func isUnavailable(_ event: TimerEvent) -> Bool {
    hasStorageError || (hasInvalidTime && event != .cancel)
  }
}
