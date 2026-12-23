import Foundation
import SwiftUI

struct RecentSessionTitleSuggestions: View {
  @Environment(TimerEngine.self) private var engine

  let search: String
  let currentTitle: String?
  let select: (String) -> Void

  @State private var result: Result?

  private struct Request: Equatable {
    let search: String
    let historyRevision: Int64
  }

  private struct Result {
    let request: Request
    let titles: [String]
  }

  var body: some View {
    let request = Request(search: DisciplineName.key(search) ?? "", historyRevision: engine.historyRevision)
    let titles = result?.request == request
      ? (result?.titles ?? []).filter { $0 != currentTitle }
      : []

    Group {
      if !titles.isEmpty {
        suggestions(titles)
      }
    }
    .task(id: request) {
      await load(request)
    }
  }

  private func suggestions(_ titles: [String]) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 6) {
        ForEach(titles, id: \.self) { title in
          Button(title) { select(title) }
            .lineLimit(1)
        }
      }
      .fixedSize(horizontal: true, vertical: false)

      Menu("Недавние названия", systemImage: "clock") {
        ForEach(titles, id: \.self) { title in
          Button(title) { select(title) }
        }
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
  }

  private func load(_ request: Request) async {
    do {
      let recent = try await engine.recentTitles(matching: request.search, limit: 4)
      try Task.checkCancellation()
      guard recent.revision >= request.historyRevision,
            engine.historyRevision == request.historyRevision
      else { return }
      result = Result(request: request, titles: recent.titles)
    } catch {
      if !Task.isCancelled {
        result = nil
      }
    }
  }
}
