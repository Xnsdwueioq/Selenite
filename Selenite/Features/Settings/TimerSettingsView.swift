import FocusCore
import SwiftUI
import UIKit

struct TimerSettingsView: View {
  @Environment(TimerEngine.self) private var timer
  @Environment(NotificationStatusStore.self) private var notifications
  @Environment(\.openURL) private var openURL

  @State private var isSaving = false
  @State private var isRequestingPermission = false
  @State private var feedback: LocalizedStringKey?

  var body: some View {
    List {
      if let snapshot = timer.snapshot {
        Group {
          sessionSettings(snapshot)
          breakSettings(snapshot)
          advanceSettings(snapshot)
        }
        .disabled(isSaving || timer.storageError != nil || timer.hasInvalidTime)
      } else if timer.storageError == nil {
        ProgressView()
      }
      status
      notificationSettings
    }
    .listStyle(.insetGrouped)
    .navigationTitle("Настройки")
  }

  private func sessionSettings(_ snapshot: TimerSnapshot) -> some View {
    let value = snapshot.state.defaults.sessionCount
    return Section {
      duration("Рабочая сессия", \.sessionDuration, snapshot: snapshot)
      Stepper(
        value: Binding(
          get: { value },
          set: { change(\.sessionCount, to: $0, snapshot: snapshot) },
        ),
        in: 1 ... max(20, value),
      ) {
        LabeledContent("Сессий в цикле", value: value.formatted())
      }
    } header: {
      Text("Сессии")
    } footer: {
      if snapshot.state.cycle != nil {
        Text("Длительность и количество сессий можно менять между циклами.")
      }
    }
    .disabled(snapshot.state.cycle != nil)
  }

  private func breakSettings(_ snapshot: TimerSnapshot) -> some View {
    let config = snapshot.state.defaults
    return Section {
      Toggle("Короткие перерывы", isOn: Binding(
        get: { config.shortBreaksEnabled },
        set: { change(\.shortBreaksEnabled, to: $0, snapshot: snapshot) },
      ))
      duration("Короткий перерыв", \.shortBreakDuration, snapshot: snapshot)
        .disabled(snapshot.state.cycle != nil || !config.shortBreaksEnabled)

      Toggle("Длинный перерыв", isOn: Binding(
        get: { config.longBreaksEnabled },
        set: { change(\.longBreaksEnabled, to: $0, snapshot: snapshot) },
      ))
      duration("Длинный перерыв", \.longBreakDuration, snapshot: snapshot)
        .disabled(snapshot.state.cycle != nil || !config.longBreaksEnabled)
    } header: {
      Text("Перерывы")
    } footer: {
      if snapshot.state.cycle != nil {
        Text("Изменения переключателей применятся к следующему циклу.")
      }
    }
  }

  private func advanceSettings(_ snapshot: TimerSnapshot) -> some View {
    Section {
      Toggle("Автопереход", isOn: Binding(
        get: { snapshot.state.autoAdvance },
        set: { send(.setAutoAdvance($0), snapshot: snapshot) },
      ))
    } footer: {
      Text("Следующая фаза запустится автоматически, если таймер дойдёт до конца в активном приложении.")
    }
  }

  private func duration(
    _ label: LocalizedStringKey,
    _ field: WritableKeyPath<EditableDefaults, TimeInterval>,
    snapshot: TimerSnapshot,
  ) -> some View {
    let seconds = EditableDefaults(snapshot.state.defaults)[keyPath: field]
    let increment = seconds < 3_600 ? seconds.rounded(.down) + 1 : nil
    let decrement = seconds > 1 ? seconds.rounded(.up) - 1 : nil
    return Stepper(
      onIncrement: durationAction(increment, field: field, snapshot: snapshot),
      onDecrement: durationAction(decrement, field: field, snapshot: snapshot),
    ) {
      LabeledContent {
        Text("\(seconds.formatted()) с")
      } label: {
        Text(label)
      }
    }
  }

  private func durationAction(
    _ value: TimeInterval?,
    field: WritableKeyPath<EditableDefaults, TimeInterval>,
    snapshot: TimerSnapshot,
  ) -> (() -> Void)? {
    guard let value else { return nil }
    return { change(field, to: value, snapshot: snapshot) }
  }

  @ViewBuilder
  private var status: some View {
    if timer.storageError != nil || timer.hasInvalidTime {
      Section {
        if timer.storageError != nil {
          Text("Не удалось сохранить или загрузить настройки.")
          Button("Повторить") {
            run { await timer.retry() }
          }
          .disabled(isSaving)
        } else {
          Text("Проверьте дату и время на устройстве.")
        }
      }
    } else if let feedback {
      Section {
        Text(feedback)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var notificationSettings: some View {
    Section {
      switch notifications.status?.authorization {
      case .notDetermined:
        Button("Разрешить уведомления") {
          isRequestingPermission = true
          Task {
            defer { isRequestingPermission = false }
            await notifications.requestAuthorization()
            await timer.reconcile()
          }
        }
        .disabled(isRequestingPermission)
      case .denied:
        Button("Открыть системные настройки") {
          if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
          }
        }
      case .authorized:
        Label("Разрешены", systemImage: "checkmark.circle")
      case nil:
        ProgressView()
      }
      if let warning = notifications.status?.warningText {
        Text(warning)
          .foregroundStyle(.secondary)
      }
    } header: {
      Text("Уведомления")
    }
    .task {
      await notifications.refresh()
    }
  }

  private func change<Value>(
    _ field: WritableKeyPath<EditableDefaults, Value>,
    to value: Value,
    snapshot: TimerSnapshot,
  ) {
    var edited = EditableDefaults(snapshot.state.defaults)
    edited[keyPath: field] = value
    do {
      send(.updateDefaults(try edited.config()), snapshot: snapshot)
    } catch {
      feedback = "Это значение нельзя сохранить. Выберите другую длительность или количество сессий."
    }
  }

  private func send(_ event: TimerEvent, snapshot: TimerSnapshot) {
    let command = TimerCommand(event: event, expectedRevision: snapshot.revision)
    run { await timer.send(command) }
  }

  private func run(_ operation: @escaping @MainActor () async -> CommandResult) {
    guard !isSaving else { return }
    isSaving = true
    feedback = nil
    Task {
      defer { isSaving = false }
      switch await operation() {
      case .stale:
        feedback = "Состояние таймера изменилось. Повторите действие."
      case .unavailable:
        feedback = "Настройка недоступна на текущей фазе."
      case .accepted, .reconciled, .invalidTime, .storageFailure:
        break
      }
    }
  }
}

private struct EditableDefaults {
  var sessionCount: Int
  var sessionDuration: TimeInterval
  var shortBreaksEnabled: Bool
  var shortBreakDuration: TimeInterval
  var longBreaksEnabled: Bool
  var longBreakDuration: TimeInterval

  init(_ config: TimerConfig) {
    sessionCount = config.sessionCount
    sessionDuration = config.sessionDuration
    shortBreaksEnabled = config.shortBreaksEnabled
    shortBreakDuration = config.shortBreakDuration
    longBreaksEnabled = config.longBreaksEnabled
    longBreakDuration = config.longBreakDuration
  }

  func config() throws -> TimerConfig {
    try TimerConfig(
      sessionCount: sessionCount,
      sessionDuration: sessionDuration,
      shortBreaksEnabled: shortBreaksEnabled,
      shortBreakDuration: shortBreakDuration,
      longBreaksEnabled: longBreaksEnabled,
      longBreakDuration: longBreakDuration,
    )
  }
}
