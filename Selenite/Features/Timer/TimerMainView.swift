import FocusCore
import SwiftUI

struct TimerMainView: View {
  @Environment(TimerEngine.self) private var engine
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .title2) private var titleLineHeight: CGFloat = 32
  @FocusState private var isTitleFocused: Bool
  @State private var titleInput: TitleInput?
  @State private var isSubmitting = false
  @State private var commandMessage: LocalizedStringKey?
  @State private var failedEndCycle = false
  @State private var showsHistory = false

  var body: some View {
    GeometryReader { geometry in
      let isCompact = geometry.size.height < 300
      let inlineStatus = isCompact || dynamicTypeSize.isAccessibilitySize
      VStack(spacing: 8) {
        ZStack {
          if let snapshot = engine.snapshot {
            timer(snapshot, isCompact: isCompact)
          } else if engine.storageError == nil {
            ProgressView("Загружаем таймер")
          }
        }
        .frame(maxWidth: 440)
        .padding(.horizontal, 24)
        .padding(.bottom, max(0, min((geometry.size.height - 300) * 0.15, 84)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        if inlineStatus {
          status
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.bottom, 4)
        }
      }
      .overlay(alignment: .bottom) {
        if !inlineStatus {
          status
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
      }
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("История сессий", systemImage: "clock.arrow.circlepath") {
            isTitleFocused = false
            showsHistory = true
          }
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
    .navigationDestination(isPresented: $showsHistory) {
      SessionHistoryView()
    }
  }

  private func timer(_ snapshot: TimerSnapshot, isCompact: Bool) -> some View {
    VStack(spacing: isCompact ? 8 : 26) {
      VStack(spacing: 6) {
        sessionTitle(snapshot)
        TimerClockView(state: snapshot.state, isCompact: isCompact)
        cycleProgress(snapshot.state)
      }
      TimerActionButtons(
        controls: TimerControls(position: snapshot.state.cycle?.position),
        hasStorageError: engine.storageError != nil,
        hasInvalidTime: engine.hasInvalidTime,
      ) { event in
        submit(event, from: snapshot)
      }
    }
  }

  @ViewBuilder
  private func sessionTitle(_ snapshot: TimerSnapshot) -> some View {
    switch snapshot.state.cycle?.position.phase {
    case .shortBreak:
      Text("Перерыв")
        .font(.title2)
        .frame(minHeight: titleLineHeight)
    case .longBreak:
      Text("Длинный перерыв")
        .font(.title2)
        .frame(minHeight: titleLineHeight)
    case .work, nil:
      VStack(spacing: 8) {
        TextField(
          "Название занятия",
          text: Binding(
            get: { titleInput?.text ?? snapshot.state.draft.title ?? "" },
            set: { changeTitle($0, from: snapshot) },
          ),
          prompt: Text(verbatim: SessionDraft.defaultTitle).foregroundStyle(.secondary),
        )
        .font(.title2)
        .frame(minHeight: titleLineHeight)
        .multilineTextAlignment(.center)
        .focused($isTitleFocused)
        .submitLabel(.done)
        .onSubmit {
          submit(.updateTitle, from: snapshot)
          isTitleFocused = false
        }
        .disabled(isSubmitting || engine.storageError != nil || engine.hasInvalidTime)

        if isTitleFocused, !disables(.updateTitle) {
          RecentSessionTitleSuggestions(
            search: titleInput?.text ?? "",
            currentTitle: titleInput?.text ?? snapshot.state.draft.title,
          ) {
            changeTitle($0, from: snapshot)
            isTitleFocused = false
          }
        }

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
      if progress.total <= TimerConfig.maximumSessionCount {
        ViewThatFits(in: .horizontal) {
          progressRow(1 ... progress.total, progress: progress)
          VStack(spacing: 4) {
            let split = (progress.total + 1) / 2
            progressRow(1 ... split, progress: progress)
            if split < progress.total {
              progressRow((split + 1) ... progress.total, progress: progress)
            }
          }
        }
      } else {
        ProgressView(value: Double(progress.completed), total: Double(progress.total))
          .frame(maxWidth: 200)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Прогресс цикла")
    .accessibilityValue(progressAccessibilityValue(progress))
  }

  private func progressAccessibilityValue(_ progress: TimerProgress) -> Text {
    var value = Text("Завершено \(progress.completed) из \(progress.total).")
    if progress.skippedCount > 0 {
      value = Text("\(value) Пропущено: \(progress.skippedCount).")
    }
    if let active = progress.active {
      value = Text("\(value) Текущая сессия: \(active).")
    }
    return value
  }

  private func progressRow(_ numbers: ClosedRange<Int>, progress: TimerProgress) -> some View {
    HStack(spacing: 4) {
      ForEach(numbers, id: \.self) { number in
        let slot = progress.slot(number)
        RoundedRectangle(cornerRadius: 5)
          .fill(Color.accentColor.opacity(slot.opacity))
          .frame(width: 24, height: 24)
          .overlay {
            if slot == .skipped {
              Capsule()
                .fill(Color.accentColor)
                .frame(width: 10, height: 2)
            }
          }
      }
    }
    .fixedSize(horizontal: true, vertical: false)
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
        let startedWithBlankTitle = event == .start
          && titleInput.map { SessionDraft(title: $0.text).title == nil } == true
        if edit != nil || event == .endCycle || startedWithBlankTitle { titleInput = nil }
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
        let savedTitle = titleInput.map {
          let draft = SessionDraft(title: $0.text)
          return draft == state.draft || (draft.title == nil && state.draft.title == SessionDraft.defaultTitle)
        } == true
        if retriedEndCycle || savedTitle { titleInput = nil }
      }
      if result != .storageFailure {
        failedEndCycle = false
      }
    }
  }
}

struct TimerProgress {
  enum Slot {
    case pending, active, completed, skipped

    var opacity: Double {
      switch self {
      case .pending, .skipped: 0.20
      case .active: 0.55
      case .completed: 1
      }
    }
  }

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

  var skippedCount: Int { skipped.count }

  func slot(_ number: Int) -> Slot {
    if skipped.contains(number) { return .skipped }
    if number <= completed + skipped.count { return .completed }
    if number == active { return .active }
    return .pending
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
