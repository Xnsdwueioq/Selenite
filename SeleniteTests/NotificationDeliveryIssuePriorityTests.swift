//
//  NotificationDeliveryIssuePriorityTests.swift
//  SeleniteTests
//
//  Created by Eyhciurmrn Zmpodackrl on 7/29/26.
//

@testable import Selenite
import Testing

@Suite("Приоритет проблем доставки")
struct NotificationDeliveryIssuePriorityTests {
  struct Case: Sendable, CustomTestStringConvertible {
    let name: String
    let issues: Set<NotificationDeliveryIssue>
    let expected: NotificationDeliveryIssue

    var testDescription: String { name }
  }

  static let allNonEmptySubsets: [Set<NotificationDeliveryIssue>] = {
    let all = NotificationDeliveryIssue.allCases
    return (1 ..< (1 << all.count)).map { mask in
      Set(all.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
    }
  }()

  static let cases: [Case] = [
    Case(
      name: "сводка важнее выключенных баннеров",
      issues: [.alertsDisabled, .scheduledDelivery],
      expected: .scheduledDelivery,
    ),
    Case(
      name: "сводка важнее выключенного звука",
      issues: [.scheduledDelivery, .soundDisabled],
      expected: .scheduledDelivery,
    ),
    Case(
      name: "сводка важнее выключенного локскрина",
      issues: [.lockScreenDisabled, .scheduledDelivery],
      expected: .scheduledDelivery,
    ),
    Case(
      name: "звук важнее баннеров",
      issues: [.alertsDisabled, .soundDisabled],
      expected: .soundDisabled,
    ),
    Case(
      name: "баннеры важнее локскрина",
      issues: [.alertsDisabled, .lockScreenDisabled],
      expected: .alertsDisabled,
    ),
    Case(
      name: "звук важнее локскрина",
      issues: [.soundDisabled, .lockScreenDisabled],
      expected: .soundDisabled,
    ),
    Case(
      name: "локскрин важнее центра уведомлений",
      issues: [.lockScreenDisabled, .notificationCenterDisabled],
      expected: .lockScreenDisabled,
    ),
    Case(
      name: "тройка со сводкой",
      issues: [.alertsDisabled, .lockScreenDisabled, .scheduledDelivery],
      expected: .scheduledDelivery,
    ),
    Case(
      name: "тройка без сводки",
      issues: [.alertsDisabled, .soundDisabled, .lockScreenDisabled],
      expected: .soundDisabled,
    ),
    Case(
      name: "сломано всё сразу",
      issues: Set(NotificationDeliveryIssue.allCases),
      expected: .scheduledDelivery,
    ),
  ]

  @Test
  func `список приоритетов покрывает каждый случай ровно один раз`() {
    #expect(Set(NotificationDeliveryIssue.bySeverity) == Set(NotificationDeliveryIssue.allCases))
    #expect(NotificationDeliveryIssue.bySeverity.count == NotificationDeliveryIssue.allCases.count)
  }

  @Test
  func `без проблем показывать нечего`() {
    #expect(NotificationDeliveryIssue.mostSevere(in: []) == nil)
  }

  @Test(arguments: NotificationDeliveryIssue.allCases)
  func `единственная проблема возвращается как есть`(_ issue: NotificationDeliveryIssue) {
    #expect(NotificationDeliveryIssue.mostSevere(in: [issue]) == issue)
  }

  @Test(arguments: cases)
  func `most severe`(_ testCase: Case) {
    #expect(NotificationDeliveryIssue.mostSevere(in: testCase.issues) == testCase.expected)
  }

  @Test(arguments: allNonEmptySubsets)
  func `для любого непустого набора результат принадлежит набору`(_ issues: Set<NotificationDeliveryIssue>) throws {
    let mostSevere = try #require(NotificationDeliveryIssue.mostSevere(in: issues))
    #expect(issues.contains(mostSevere))
  }
}
