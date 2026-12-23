import FocusCore
import SwiftUI
import UIKit

struct TimerSettingsView: View {
  @Environment(TimerEngine.self) private var timer
  @Environment(NotificationStatusStore.self) private var notifications
  @Environment(\.openURL) private var openURL

  @State private var writeTask: Task<Void, Never>?
  @State private var isSavingToggle = false
  @State private var isRetrying = false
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
        .disabled(timer.storageError != nil || timer.hasInvalidTime)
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
    Section {
      duration("Рабочая сессия", \.sessionDuration, snapshot: snapshot)
      SettingsSlider(
        label: "Сессий в цикле",
        value: Double(snapshot.state.defaults.sessionCount),
        maximum: Double(TimerConfig.maximumSessionCount),
        seconds: false,
      ) { await change(\.sessionCount, to: Int($0)) }
    } header: {
      Text("Сессии")
    }
    .disabled(snapshot.state.cycle != nil)
  }

  private func breakSettings(_ snapshot: TimerSnapshot) -> some View {
    let config = snapshot.state.defaults
    return Section {
      Toggle("Короткие перерывы", isOn: Binding(
        get: { config.shortBreaksEnabled },
        set: { value in saveToggle { await change(\.shortBreaksEnabled, to: value) } },
      ))
      .disabled(isSavingToggle)
      duration("Короткий перерыв", \.shortBreakDuration, snapshot: snapshot)
        .disabled(snapshot.state.cycle != nil || !config.shortBreaksEnabled)

      Toggle("Длинный перерыв", isOn: Binding(
        get: { config.longBreaksEnabled },
        set: { value in saveToggle { await change(\.longBreaksEnabled, to: value) } },
      ))
      .disabled(isSavingToggle)
      duration("Длинный перерыв", \.longBreakDuration, snapshot: snapshot)
        .disabled(snapshot.state.cycle != nil || !config.longBreaksEnabled)
    } header: {
      Text("Перерывы")
    }
  }

  private func advanceSettings(_ snapshot: TimerSnapshot) -> some View {
    Section {
      Toggle("Автопереход", isOn: Binding(
        get: { snapshot.state.autoAdvance },
        set: { value in saveToggle { await send(.setAutoAdvance(value)) } },
      ))
      .disabled(isSavingToggle)
    }
  }

  private func duration(
    _ label: LocalizedStringKey,
    _ field: WritableKeyPath<EditableDefaults, TimeInterval>,
    snapshot: TimerSnapshot,
  ) -> some View {
    SettingsSlider(
      label: label,
      value: EditableDefaults(snapshot.state.defaults)[keyPath: field],
      maximum: 3_600,
      seconds: true,
    ) { await change(field, to: $0) }
  }

  @ViewBuilder
  private var status: some View {
    if timer.storageError != nil || timer.hasInvalidTime {
      Section {
        if timer.storageError != nil {
          Text("Не удалось сохранить или загрузить настройки.")
          Button("Повторить") {
            isRetrying = true
            Task {
              defer { isRetrying = false }
              await run { await timer.retry() }
            }
          }
          .disabled(isRetrying)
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

  private func saveToggle(_ operation: @escaping @MainActor () async -> Void) {
    guard !isSavingToggle else { return }
    isSavingToggle = true
    Task {
      defer { isSavingToggle = false }
      await operation()
    }
  }

  private func change<Value>(_ field: WritableKeyPath<EditableDefaults, Value>, to value: Value) async {
    await run {
      guard let snapshot = timer.snapshot else { return .unavailable }
      var edited = EditableDefaults(snapshot.state.defaults)
      edited[keyPath: field] = value
      do {
        return await timer.send(TimerCommand(
          event: .updateDefaults(try edited.config()),
          expectedRevision: snapshot.revision,
        ))
      } catch {
        return .unavailable
      }
    }
  }

  private func send(_ event: TimerEvent) async {
    await run {
      guard let snapshot = timer.snapshot else { return .unavailable }
      return await timer.send(TimerCommand(event: event, expectedRevision: snapshot.revision))
    }
  }

  private func run(_ operation: @escaping @MainActor () async -> CommandResult) async {
    let previous = writeTask
    let task = Task {
      await previous?.value
      switch await operation() {
      case .stale:
        feedback = "Состояние таймера изменилось. Повторите действие."
      case .unavailable:
        feedback = "Настройку нельзя сохранить. Проверьте значение и состояние таймера."
      case .accepted, .reconciled, .invalidTime, .storageFailure:
        feedback = nil
      }
    }
    writeTask = task
    await task.value
  }
}

private struct SettingsSlider: View {
  let label: LocalizedStringKey
  let value: Double
  let maximum: Double
  let seconds: Bool
  let save: (Double) async -> Void

  @State private var draft: Double?
  @State private var revision = UUID()

  private var amount: Text {
    let formatted = (draft ?? value).formatted()
    return seconds ? Text("\(formatted) с") : Text(formatted)
  }

  var body: some View {
    VStack(alignment: .leading) {
      LabeledContent { amount } label: { Text(label) }
        .accessibilityHidden(true)

      // A logarithmic scale keeps small test durations easy to select.
      Slider(
        value: Binding(
          get: { sliderPosition(min(maximum, max(1, draft ?? value))) },
          set: { draft = min(maximum, max(1, (seconds ? exp($0) : $0).rounded())) },
        ),
        in: sliderPosition(1) ... sliderPosition(maximum),
        onEditingChanged: editingChanged,
      ) {
        Text(label)
      }
      .accessibilityValue(amount)
      .accessibilityAdjustableAction { direction in
        let current = draft ?? value
        switch direction {
        case .increment where current < maximum:
          select(current.rounded(.down) + 1)
        case .decrement where current > 1:
          select(min(maximum, current.rounded(.up) - 1))
        default:
          break
        }
      }
    }
  }

  private func sliderPosition(_ value: Double) -> Double {
    seconds ? log(value) : value
  }

  private func editingChanged(_ isEditing: Bool) {
    if isEditing {
      revision = UUID()
    } else if let draft {
      select(draft)
    }
  }

  private func select(_ selection: Double) {
    let id = UUID()
    revision = id
    draft = selection
    Task {
      await save(selection)
      if revision == id {
        draft = nil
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
