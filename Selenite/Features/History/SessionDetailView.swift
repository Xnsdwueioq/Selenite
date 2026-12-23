import FocusCore
import SwiftUI

struct SessionDetailView: View {
  let sessionID: SessionID

  @Environment(TimerEngine.self) private var timer
  @Environment(\.dismiss) private var dismiss
  @Environment(\.calendar) private var calendar
  @Environment(\.timeZone) private var timeZone

  @State private var record: SessionRecord?
  @State private var retry = 0
  @State private var loadFailed = false
  @State private var feedback: LocalizedStringKey?
  @State private var isMutating = false
  @State private var isClosing = false

  @State private var newTitle = ""
  @State private var renameVersion: Int64?
  @State private var deleteVersion: Int64?
  @State private var showsRename = false
  @State private var showsDelete = false

  var body: some View {
    let key = requestKey
    List {
      if let record {
        summary(record.session)
        intervals(record.session.work)
        editActions(for: record)
      } else if !loadFailed {
        ProgressView()
          .frame(maxWidth: .infinity)
      }

      if loadFailed {
        Section {
          Label("Не удалось загрузить сессию", systemImage: "exclamationmark.circle")
          Button("Повторить") { retry += 1 }
        }
      }
      if let feedback {
        Section {
          Text(feedback)
        }
      }
    }
    .listStyle(.insetGrouped)
    .navigationTitle("Сессия")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: key) {
      await load(for: key)
    }
    .alert("Переименовать сессию", isPresented: $showsRename) {
      TextField("Название", text: $newTitle)
        .textInputAutocapitalization(.sentences)
      Button("Сохранить") {
        if let renameVersion { mutate(.rename(newTitle), version: renameVersion) }
      }
      Button("Отмена", role: .cancel) {}
    }
    .confirmationDialog("Удалить сессию?", isPresented: $showsDelete, titleVisibility: .visible) {
      Button("Удалить сессию", role: .destructive) {
        if let deleteVersion { mutate(.delete, version: deleteVersion) }
      }
      Button("Отмена", role: .cancel) {}
    }
  }

  private var requestKey: RequestKey {
    RequestKey(revision: timer.historyRevision, retry: retry)
  }

  private var displayCalendar: Calendar {
    var display = calendar
    display.timeZone = timeZone
    return display
  }

  private func summary(_ session: Session) -> some View {
    Section {
      if let title = session.title {
        LabeledContent("Название", value: title)
      } else {
        LabeledContent("Название", value: "Без названия")
      }
      LabeledContent("Начало", value: HistoryFormat.dateTime(session.startedAt, in: displayCalendar))
      LabeledContent("Завершение", value: HistoryFormat.dateTime(session.endedAt, in: displayCalendar))
      LabeledContent("Время работы", value: HistoryFormat.duration(session.duration))
      LabeledContent("Паузы", value: session.pauses.count.formatted())
      if session.completion != .natural {
        Label("Завершена досрочно", systemImage: "flag")
      }
    }
  }

  private func intervals(_ spans: [WorkInterval]) -> some View {
    Section("Интервалы работы") {
      ForEach(spans.indices, id: \.self) { index in
        let span = spans[index]
        LabeledContent {
          Text(HistoryFormat.duration(span.duration))
        } label: {
          Text(HistoryFormat.timeRange(
            start: span.start, end: span.end, in: displayCalendar, includeSeconds: true,
          ))
        }
      }
    }
  }

  private func editActions(for record: SessionRecord) -> some View {
    Section {
      Button("Переименовать") {
        newTitle = record.session.title ?? ""
        renameVersion = record.version
        showsRename = true
      }
      Button("Удалить сессию", role: .destructive) {
        deleteVersion = record.version
        showsDelete = true
      }
    }
    .disabled(isMutating || loadFailed)
  }

  private func load(for request: RequestKey) async {
    guard request == requestKey, !isClosing else { return }
    loadFailed = false
    do {
      let updated = try await timer.sessionRecord(id: sessionID)
      guard !Task.isCancelled, request == requestKey else { return }
      if let updated {
        record = updated
      } else {
        record = nil
        close()
      }
    } catch {
      guard !Task.isCancelled, request == requestKey else { return }
      loadFailed = true
    }
  }

  private func close() {
    guard !isClosing else { return }
    isClosing = true
    dismiss()
  }

  private func mutate(_ mutation: Mutation, version: Int64) {
    guard !isMutating, !isClosing else { return }
    isMutating = true
    feedback = nil
    Task {
      defer { isMutating = false }
      do {
        switch mutation {
        case let .rename(title):
          _ = try await timer.renameSession(id: sessionID, expectedVersion: version, title: title)
        case .delete:
          _ = try await timer.deleteSession(id: sessionID, expectedVersion: version)
          close()
        }
      } catch HistoryStoreError.sessionMissing {
        close()
      } catch HistoryStoreError.versionConflict {
        feedback = "Сессия изменилась. Проверьте данные и повторите действие."
        retry += 1
      } catch {
        feedback = "Не удалось сохранить изменения. Попробуйте ещё раз."
      }
    }
  }
}

private extension SessionDetailView {
  struct RequestKey: Hashable {
    let revision: Int64
    let retry: Int
  }

  enum Mutation {
    case rename(String)
    case delete
  }
}
