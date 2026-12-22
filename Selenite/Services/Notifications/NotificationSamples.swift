//
//  NotificationSamples.swift
//  Selenite
//
//  Created by Eyhciurmrn Zmpodackrl on 7/28/26.
//

#if DEBUG
  import FocusCore
  import Foundation
  import SwiftUI

  nonisolated enum NotificationSamples {
    struct Sample: Sendable, Identifiable, CustomStringConvertible {
      let name: String
      let boundary: PhaseBoundary
      let title: String
      let body: String

      var id: String { name }
      var description: String { name }
    }

    static let anyDate = Date(timeIntervalSince1970: 0)
    static let sampleCycleID = UUID()

    static let all: [Sample] = [
      Sample(
        name: "сессия → короткий перерыв",
        boundary: PhaseBoundary(
          endingPhase: .work(number: 1),
          completionAt: anyDate,
          nextPhase: .shortBreak(afterNumber: 1),
          cycleID: sampleCycleID,
        ),
        title: "Сессия завершена",
        body: "Далее: короткий перерыв",
      ),
      Sample(
        name: "сессия → сессия, короткие перерывы выключены",
        boundary: PhaseBoundary(
          endingPhase: .work(number: 1),
          completionAt: anyDate,
          nextPhase: .work(number: 2),
          cycleID: sampleCycleID,
        ),
        title: "Сессия завершена",
        body: "Далее: сессия",
      ),
      Sample(
        name: "короткий перерыв → сессия",
        boundary: PhaseBoundary(
          endingPhase: .shortBreak(afterNumber: 1),
          completionAt: anyDate,
          nextPhase: .work(number: 2),
          cycleID: sampleCycleID,
        ),
        title: "Перерыв завершён",
        body: "Далее: сессия",
      ),
      Sample(
        name: "последняя сессия → длинный перерыв",
        boundary: PhaseBoundary(
          endingPhase: .work(number: 4),
          completionAt: anyDate,
          nextPhase: .longBreak,
          cycleID: sampleCycleID,
        ),
        title: "Сессия завершена",
        body: "Далее: длинный перерыв",
      ),
      Sample(
        name: "длинный перерыв → конец цикла",
        boundary: PhaseBoundary(
          endingPhase: .longBreak,
          completionAt: anyDate,
          nextPhase: nil,
          cycleID: sampleCycleID,
        ),
        title: "Цикл завершён",
        body: "Все сессии пройдены. Вернитесь в приложение для старта нового цикла",
      ),
    ]
  }

  #Preview("Уведомления на границах фаз") {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        ForEach(NotificationSamples.all) { sample in
          let content = NotificationContentBuilder.content(for: sample.boundary)

          VStack(alignment: .leading, spacing: 6) {
            Text(sample.name)
              .font(.caption2)
              .foregroundStyle(.secondary)

            HStack(alignment: .top, spacing: 10) {
              RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.tint)
                .frame(width: 38, height: 38)

              VStack(alignment: .leading, spacing: 2) {
                Text(content.title)
                  .font(.footnote.weight(.semibold))
                Text(content.body)
                  .font(.footnote)
                  .foregroundStyle(.secondary)
              }

              Spacer(minLength: 0)
            }
            .padding(12)
            .background(.regularMaterial, in: .rect(cornerRadius: 18, style: .continuous))
          }
        }
      }
      .padding()
    }
    .background(Color(.systemGroupedBackground))
  }
#endif
