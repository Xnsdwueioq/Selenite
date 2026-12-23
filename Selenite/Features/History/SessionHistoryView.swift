import FocusCore
import SwiftUI

struct SessionHistoryView: View {
  @Environment(TimerEngine.self) private var timer
  @Environment(\.calendar) private var calendar
  @Environment(\.timeZone) private var timeZone

  @State private var search = ""
  @State private var day: Date?
  @State private var showsDateFilter = false
  @State private var selectedSession: SessionID?
  @State private var loaded: LoadedHistory?
  @State private var nextRequest: PageRequest?
  @State private var retry = 0
  @State private var error: LoadError?

  var body: some View {
    let key = queryKey
    let pageRequest = nextRequest
    List {
      if let loaded, loaded.key == key {
        historySections(loaded.days)
        if loaded.days.isEmpty {
          emptyHistory
        }
        if let offset = loaded.nextOffset {
          loadMoreButton(offset: offset, revision: loaded.revision, key: key)
        }
      } else if error == nil {
        ProgressView()
          .frame(maxWidth: .infinity)
      }

      if error == .firstPage {
        ContentUnavailableView {
          Label("Не удалось открыть историю", systemImage: "exclamationmark.circle")
        } actions: {
          Button("Повторить", action: refresh)
        }
        .listRowBackground(Color.clear)
      }
    }
    .listStyle(.insetGrouped)
    .navigationTitle("История сессий")
    .navigationBarTitleDisplayMode(.large)
    .navigationDestination(item: $selectedSession) { id in
      SessionDetailView(sessionID: id)
    }
    .searchable(text: $search, prompt: "Поиск по названию")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          showsDateFilter = true
        } label: {
          Label("Фильтр по дате", systemImage: day == nil ? "calendar" : "calendar.badge.checkmark")
        }
        .accessibilityValue(day.map { HistoryFormat.day($0, in: displayCalendar) } ?? "Все даты")
      }
    }
    .sheet(isPresented: $showsDateFilter) {
      HistoryDateFilterView(day: $day)
    }
    .task(id: key) {
      await loadFirstPage(for: key)
    }
    .task(id: pageRequest) {
      if let pageRequest { await loadNextPage(pageRequest) }
    }
  }

  private var displayCalendar: Calendar {
    var display = calendar
    display.timeZone = timeZone
    return display
  }

  private var queryKey: QueryKey {
    QueryKey(search: search, day: day, calendar: displayCalendar, revision: timer.historyRevision, retry: retry)
  }

  private var emptyHistory: some View {
    ContentUnavailableView(
      day == nil && search.isEmpty ? "История пока пуста" : "Сессии не найдены",
      systemImage: day == nil && search.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass",
    )
    .listRowBackground(Color.clear)
  }

  @ViewBuilder
  private func historySections(_ days: [HistoryDay]) -> some View {
    ForEach(days) { group in
      Section {
        ForEach(group.rows) { row in
          Button {
            selectedSession = row.id
          } label: {
            historyRow(row)
          }
          .buttonStyle(.plain)
        }
      } header: {
        Text("\(HistoryFormat.day(group.date, in: displayCalendar)) — \(HistoryFormat.duration(group.totalDuration))")
          .textCase(nil)
      }
    }
  }

  private func historyRow(_ row: HistoryRow) -> some View {
    HStack(alignment: .firstTextBaseline) {
      VStack(alignment: .leading, spacing: 3) {
        if let title = row.title {
          Text(title)
        } else {
          Text("Без названия")
        }
        Text(HistoryFormat.timeRange(start: row.startedAt, end: row.endedAt, in: displayCalendar))
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      Text(HistoryFormat.duration(row.duration))
        .foregroundStyle(.secondary)
      Image(systemName: "chevron.forward")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
    }
    .contentShape(.rect)
  }

  private func loadMoreButton(offset: Int, revision: Int64, key: QueryKey) -> some View {
    Section {
      if nextRequest != nil {
        ProgressView()
          .frame(maxWidth: .infinity)
      } else {
        Button(error == .nextPage ? "Повторить загрузку" : "Загрузить ещё") {
          error = nil
          nextRequest = PageRequest(key: key, offset: offset, revision: revision)
        }
      }
    }
  }

  private func refresh() {
    retry += 1
  }

  private func loadFirstPage(for key: QueryKey) async {
    guard key == queryKey else { return }
    nextRequest = nil
    error = nil
    do {
      let page = try await timer.history(HistoryQuery(search: key.search, day: key.day, calendar: key.calendar))
      guard !Task.isCancelled, key == queryKey else { return }
      loaded = LoadedHistory(key: key, days: page.days, revision: page.revision, nextOffset: page.nextOffset)
    } catch {
      guard !Task.isCancelled, key == queryKey else { return }
      self.error = .firstPage
    }
  }

  private func loadNextPage(_ request: PageRequest) async {
    guard request.key == queryKey, request == nextRequest else { return }
    defer {
      if nextRequest == request { nextRequest = nil }
    }

    do {
      let page = try await timer.history(HistoryQuery(
        search: request.key.search,
        day: request.key.day,
        calendar: request.key.calendar,
        offset: request.offset,
        expectedRevision: request.revision,
      ))
      guard !Task.isCancelled, request.key == queryKey, var current = loaded else { return }
      current.append(page)
      loaded = current
    } catch HistoryStoreError.historyChanged {
      guard !Task.isCancelled, request.key == queryKey else { return }
      refresh()
    } catch {
      guard !Task.isCancelled, request.key == queryKey else { return }
      self.error = .nextPage
    }
  }
}

private extension SessionHistoryView {
  struct QueryKey: Hashable {
    let search: String
    let day: Date?
    let calendar: Calendar
    let revision: Int64
    let retry: Int
  }

  struct PageRequest: Equatable {
    let key: QueryKey
    let offset: Int
    let revision: Int64
  }

  struct LoadedHistory {
    let key: QueryKey
    var days: [HistoryDay]
    let revision: Int64
    var nextOffset: Int?

    mutating func append(_ page: HistoryPage) {
      for day in page.days {
        if let last = days.last, last.date == day.date {
          days[days.count - 1] = HistoryDay(
            date: day.date, totalDuration: day.totalDuration, rows: last.rows + day.rows,
          )
        } else {
          days.append(day)
        }
      }
      nextOffset = page.nextOffset
    }
  }

  enum LoadError {
    case firstPage
    case nextPage
  }
}
