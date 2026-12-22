//
//  LocalNotificationSchedulerTests.swift
//  SeleniteTests
//
//  Created by Eyhciurmrn Zmpodackrl on 7/28/26.
//

import FocusCore
import Foundation
@testable import Selenite
import Testing
import UserNotifications

@Suite("Планировщик локальных уведомлений")
struct LocalNotificationSchedulerTests {
  static let now = Date(timeIntervalSince1970: 1_785_000_000)
  static let cycleID = UUID()

  private let scheduler = LocalNotificationScheduler(now: { now })

  private func boundary(offset: TimeInterval) -> PhaseBoundary {
    PhaseBoundary(
      endingPhase: .work(number: 1),
      completionAt: Self.now.addingTimeInterval(offset),
      nextPhase: .shortBreak(afterNumber: 1),
      cycleID: Self.cycleID,
    )
  }

  private func identifier(offset: TimeInterval) -> String {
    "boundary.\(Self.cycleID.uuidString).work.1.\(Int((Self.now.timeIntervalSince1970 + offset) * 1000))"
  }

  @Test
  func `планируется только ближайшая заявленная граница`() {
    let requests = scheduler.requests(for: [boundary(offset: 10), boundary(offset: 20)])

    #expect(requests.map(\.identifier) == [identifier(offset: 10)])
  }

  @Test
  func `просроченная граница не заменяется будущей из старой цепочки`() {
    #expect(scheduler.requests(for: [boundary(offset: -10), boundary(offset: 10)]).isEmpty)
  }

  @Test
  func `граница ровно в now принадлежит прошлому и не планируется`() {
    #expect(scheduler.requests(for: [boundary(offset: 0)]).isEmpty)
  }

  @Test
  func `интервал триггера равен расстоянию от now до границы`() throws {
    let requests = scheduler.requests(for: [boundary(offset: 1500)])

    let trigger = try #require(requests.first?.trigger as? UNTimeIntervalNotificationTrigger)
    #expect(trigger.timeInterval == 1500)
    #expect(trigger.repeats == false)
  }

  @Test
  func `уведомление несёт звук и текст границы`() throws {
    let boundary = boundary(offset: 300)

    let request = try #require(scheduler.requests(for: [boundary]).first)

    let expected = NotificationContentBuilder.content(for: boundary)
    #expect(request.content.title == expected.title)
    #expect(request.content.body == expected.body)
    #expect(request.content.sound == .default)
  }

  @Test
  func `снимаются только свои идентификаторы`() {
    let pending = ["boundary.100", "streak.boundary.200", "boundary.300", "streak.400"]
      .map {
        UNNotificationRequest(
          identifier: $0,
          content: UNMutableNotificationContent(),
          trigger: nil,
        )
      }

    #expect(scheduler.ownIdentifiers(from: pending) == ["boundary.100", "boundary.300"])
  }
}
