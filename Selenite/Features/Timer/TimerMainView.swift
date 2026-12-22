import FocusCore
import SwiftUI

struct TimerMainView: View {
  @Environment(TimerEngine.self) private var engine
  @FocusState private var isTitleFocused: Bool
  @State private var editedTitle: String?
  @State private var isSubmitting = false
  @State private var showsSettings = false
  @State private var commandMessage: LocalizedStringKey?
  @State private var failedEndCycle = false

  var body: some View {
    GeometryReader { geometry in
      ScrollView {
        VStack(spacing: 24) {
          if let snapshot = engine.snapshot {
            timer(snapshot)
          } else if engine.storageError == nil {
            ProgressView("Загружаем таймер")
          }
          status
        }
        .frame(maxWidth: 440)
        .padding(.horizontal, 24)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
      }
      .scrollDismissesKeyboard(.interactively)
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("Настройки", systemImage: "gearshape") {
            showsSettings = true
          }
          .disabled(engine.snapshot == nil)

          if let snapshot = engine.snapshot {
            Button("Закончить цикл", systemImage: "stop") {
              submit(.endCycle, from: snapshot)
            }
            .disabled(disables(.endCycle) || (snapshot.state.cycle == nil && snapshot.state.draft.title == nil))
          }
        } label: {
          Label("Действия таймера", systemImage: "ellipsis")
            .labelStyle(.iconOnly)
        }
      }
    }
    .navigationDestination(isPresented: $showsSettings) {
      TimerSettingsView()
    }
  }

  private func timer(_ snapshot: TimerSnapshot) -> some View {
    VStack(spacing: 26) {
      VStack(spacing: 6) {
        sessionTitle(snapshot)
        TimerClockView(reading: TimerDisplay.reading(for: snapshot.state))
        cycleProgress(snapshot.state)
      }
      actions(snapshot)
    }
  }

  @ViewBuilder
  private func sessionTitle(_ snapshot: TimerSnapshot) -> some View {
    switch snapshot.state.cycle?.position.phase {
    case .shortBreak:
      Text("Перерыв")
        .font(.title2)
    case .longBreak:
      Text("Длинный перерыв")
        .font(.title2)
    case .work, nil:
      VStack(spacing: 8) {
        TextField("Название занятия", text: Binding(
          get: { editedTitle ?? snapshot.state.draft.title ?? "" },
          set: { editedTitle = $0 },
        ))
        .font(.title2)
        .multilineTextAlignment(.center)
        .focused($isTitleFocused)
        .submitLabel(.done)
        .onSubmit {
          submit(.updateTitle, from: snapshot)
          isTitleFocused = false
        }
        .onChange(of: isTitleFocused) { _, focused in
          if !focused { submit(.updateTitle, from: snapshot) }
        }
        .disabled(isSubmitting || engine.storageError != nil || engine.hasInvalidTime)

        if titleEdit(for: snapshot) != nil, !isTitleFocused {
          Button("Сохранить название") {
            submit(.updateTitle, from: snapshot)
          }
          .disabled(isSubmitting || engine.storageError != nil || engine.hasInvalidTime)
        }
      }
    }
  }

  private func cycleProgress(_ state: TimerState) -> some View {
    let total = state.cycle?.plan.sessionCount ?? state.defaults.sessionCount
    let completed = state.completedSessions
    let current = if case let .work(number) = state.cycle?.position.phase { number } else { 0 }

    return Group {
      if total <= 12 {
        HStack(spacing: 4) {
          ForEach(1 ... total, id: \.self) { number in
            RoundedRectangle(cornerRadius: 4)
              .fill(Color.accentColor.opacity(number <= completed ? 1 : (number == current ? 0.55 : 0.20)))
              .frame(width: 18, height: 18)
          }
        }
      } else {
        ProgressView(value: Double(completed), total: Double(total))
          .frame(maxWidth: 200)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Прогресс цикла")
    .accessibilityValue(
      current > 0 ? Text("Завершено \(completed) из \(total), текущая сессия \(current)")
        : Text("Завершено \(completed) из \(total)"),
    )
  }

  private func actions(_ snapshot: TimerSnapshot) -> some View {
    let controls = TimerControls(position: snapshot.state.cycle?.position)

    return HStack(spacing: 10) {
      arrow(controls.previous, icon: "chevron.left", snapshot: snapshot)

      Button {
        submit(controls.primary.event, from: snapshot)
      } label: {
        Label(controls.primary.title, systemImage: controls.primary.icon)
          .labelStyle(.iconOnly)
          .font(.title3.weight(.semibold))
          .foregroundStyle(.white)
          .frame(width: 50, height: 50)
          .background(disables(controls.primary.event) ? Color.secondary : Color.accentColor, in: .circle)
      }
      .buttonStyle(.plain)
      .disabled(disables(controls.primary.event))

      arrow(controls.next, icon: "chevron.right", snapshot: snapshot)
    }
  }

  private func arrow(_ action: TimerControls.Action?, icon: String, snapshot: TimerSnapshot) -> some View {
    Button {
      if let action { submit(action.event, from: snapshot) }
    } label: {
      Label(action?.title ?? "Действие недоступно", systemImage: icon)
        .labelStyle(.iconOnly)
        .font(.caption.weight(.semibold))
        .frame(width: 44, height: 44)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(action == nil ? Color.secondary : Color.accentColor)
    .disabled(action.map { disables($0.event) } ?? true)
    .accessibilityHidden(action == nil)
  }

  @ViewBuilder
  private var status: some View {
    if engine.storageError != nil {
      VStack(spacing: 8) {
        Label("Не удалось сохранить или загрузить таймер", systemImage: "exclamationmark.triangle")
        Button("Повторить", action: retry)
          .disabled(isSubmitting)
      }
    } else if engine.hasInvalidTime {
      VStack(spacing: 8) {
        Label("Проверьте дату и время устройства", systemImage: "clock.badge.exclamationmark")
        Button("Проверить снова", action: retry)
          .disabled(isSubmitting)
      }
    } else if let commandMessage {
      Text(commandMessage)
        .foregroundStyle(.secondary)
    }
  }

  private func disables(_ event: TimerEvent) -> Bool {
    isSubmitting || engine.storageError != nil || (engine.hasInvalidTime && event != .cancel)
  }

  private func titleEdit(for snapshot: TimerSnapshot) -> TimerTitleEdit? {
    if case .shortBreak = snapshot.state.cycle?.position.phase { return nil }
    if case .longBreak = snapshot.state.cycle?.position.phase { return nil }
    guard let editedTitle else { return nil }
    let title = SessionDraft(title: editedTitle).title
    guard title != snapshot.state.draft.title else { return nil }
    return title.map(TimerTitleEdit.set) ?? .clear
  }

  private func submit(_ event: TimerEvent, from snapshot: TimerSnapshot) {
    let edit = titleEdit(for: snapshot)
    guard !disables(event), event != .updateTitle || edit != nil else { return }
    isSubmitting = true
    isTitleFocused = false
    commandMessage = nil
    let command = TimerCommand(event: event, expectedRevision: snapshot.revision, titleEdit: edit)
    Task {
      defer { isSubmitting = false }
      switch await engine.send(command) {
      case .accepted:
        if edit != nil || event == .endCycle { editedTitle = nil }
      case .stale, .unavailable:
        commandMessage = "Таймер обновился. Повторите действие."
      case .storageFailure:
        failedEndCycle = event == .endCycle
      case .reconciled, .invalidTime:
        break
      }
    }
  }

  private func retry() {
    guard !isSubmitting else { return }
    isSubmitting = true
    commandMessage = nil
    Task {
      defer { isSubmitting = false }
      let result = await engine.retry()
      if result == .reconciled, let state = engine.snapshot?.state {
        let retriedEndCycle = failedEndCycle && state.cycle == nil && state.draft.title == nil
        if retriedEndCycle || editedTitle.map({ SessionDraft(title: $0).title == state.draft.title }) == true {
          editedTitle = nil
        }
      }
      if result != .storageFailure {
        failedEndCycle = false
      }
    }
  }
}
