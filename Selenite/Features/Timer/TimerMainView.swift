import FocusCore
import SwiftUI

struct TimerMainView: View {
  @Environment(TimerEngine.self) private var engine
  @FocusState private var isTitleFocused: Bool
  @State private var titleInput: TitleInput?
  @State private var isSubmitting = false
  @State private var commandMessage: LocalizedStringKey?
  @State private var failedEndCycle = false

  var body: some View {
    GeometryReader { geometry in
      let isCompact = geometry.size.height < 300
      VStack(spacing: isCompact ? 8 : 24) {
        if let snapshot = engine.snapshot {
          timer(snapshot, isCompact: isCompact)
        } else if engine.storageError == nil {
          ProgressView("Загружаем таймер")
        }
        status
      }
      .frame(maxWidth: 440)
      .padding(.horizontal, 24)
      .padding(.bottom, max(0, min((geometry.size.height - 300) * 0.15, 84)))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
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
        .disabled(engine.snapshot == nil)
      }
    }
  }

  private func timer(_ snapshot: TimerSnapshot, isCompact: Bool) -> some View {
    VStack(spacing: isCompact ? 8 : 26) {
      VStack(spacing: 6) {
        sessionTitle(snapshot)
        TimerClockView(state: snapshot.state, isCompact: isCompact)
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
        TextField(
          "Название занятия",
          text: Binding(
            get: { titleInput?.text ?? snapshot.state.draft.title ?? "" },
            set: { changeTitle($0, from: snapshot) },
          ),
          prompt: Text("Selenite").foregroundStyle(.secondary),
        )
        .font(.title2)
        .multilineTextAlignment(.center)
        .focused($isTitleFocused)
        .submitLabel(.done)
        .onSubmit {
          submit(.updateTitle, from: snapshot)
          isTitleFocused = false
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
    let progress = TimerProgress(state)

    return Group {
      if progress.total <= 8 {
        HStack(spacing: 5) {
          ForEach(1 ... progress.total, id: \.self) { number in
            progressSquare(completed: progress.isComplete(number), isActive: number == progress.active)
          }
        }
      } else {
        ProgressView(value: Double(progress.completed), total: Double(progress.total))
          .frame(maxWidth: 200)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Прогресс цикла")
    .accessibilityValue(
      progress.active.map { Text("Завершено \(progress.completed) из \(progress.total), текущая сессия \($0)") }
        ?? Text("Завершено \(progress.completed) из \(progress.total)"),
    )
  }

  private func progressSquare(completed: Bool, isActive: Bool) -> some View {
    let square = RoundedRectangle(cornerRadius: 5)
    return square
      .strokeBorder(Color.accentColor.opacity(0.42), lineWidth: 1.5)
      .background(alignment: .leading) {
        if completed || isActive {
          Rectangle()
            .fill(Color.accentColor)
            .frame(width: completed ? 26 : 13)
        }
      }
      .frame(width: 26, height: 26)
      .clipShape(square)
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
    guard let titleInput else { return nil }
    let title = SessionDraft(title: titleInput.text).title
    guard title != snapshot.state.draft.title else { return nil }
    return title.map(TimerTitleEdit.set) ?? .clear
  }

  private func changeTitle(_ text: String, from snapshot: TimerSnapshot) {
    if text == (snapshot.state.draft.title ?? "") {
      titleInput = nil
    } else if titleInput != nil {
      titleInput?.text = text
    } else {
      titleInput = TitleInput(text: text, state: snapshot.state)
    }
  }

  private func submit(_ event: TimerEvent, from snapshot: TimerSnapshot) {
    guard !disables(event) else { return }
    let proposed = titleEdit(for: snapshot)
    let needsConfirmation = proposed != nil && titleInput?.matches(snapshot.state) == false
    if needsConfirmation, event == .updateTitle, let titleInput {
      self.titleInput = TitleInput(text: titleInput.text, state: snapshot.state)
      commandMessage = "Название или фаза изменились. Проверьте текст и сохраните ещё раз."
      return
    }
    let edit = needsConfirmation ? nil : proposed
    if event == .updateTitle, edit == nil {
      titleInput = nil
      return
    }
    isSubmitting = true
    isTitleFocused = false
    commandMessage = nil
    let command = TimerCommand(event: event, expectedRevision: snapshot.revision, titleEdit: edit)
    Task {
      defer { isSubmitting = false }
      switch await engine.send(command) {
      case .accepted:
        if edit != nil || event == .endCycle { titleInput = nil }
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
        if retriedEndCycle || titleInput.map({ SessionDraft(title: $0.text) == state.draft }) == true {
          titleInput = nil
        }
      }
      if result != .storageFailure {
        failedEndCycle = false
      }
    }
  }
}

struct TimerProgress {
  let total: Int
  let completed: Int
  let active: Int?
  private let skipped: Set<Int>

  init(_ state: TimerState) {
    total = state.cycle?.plan.sessionCount ?? state.defaults.sessionCount
    completed = state.completedSessions
    skipped = state.cycle?.skippedWorkNumbers ?? []
    active = switch state.cycle?.position {
    case let .running(attempt, _), let .paused(attempt, _):
      if case let .work(number) = attempt.phase { number } else { nil }
    case .ready, nil: nil
    }
  }

  func isComplete(_ number: Int) -> Bool {
    number <= completed + skipped.count && !skipped.contains(number)
  }
}

struct TitleInput {
  var text: String
  private let confirmedDraft: SessionDraft
  private let cycleID: UUID?
  private let phase: Phase?

  init(text: String, state: TimerState) {
    self.text = text
    confirmedDraft = state.draft
    cycleID = state.cycle?.id
    phase = state.cycle?.position.phase
  }

  func matches(_ state: TimerState) -> Bool {
    confirmedDraft == state.draft && cycleID == state.cycle?.id && phase == state.cycle?.position.phase
  }
}
