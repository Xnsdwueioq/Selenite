//
//  LocalNotificationScheduler.swift
//  Selenite
//
//  Created by Eyhciurmrn Zmpodackrl on 7/27/26.
//

import FocusCore
import OSLog
import UserNotifications

nonisolated struct LocalNotificationScheduler: NotificationScheduling {
  private static let boundaryNotificationPrefix = "boundary."
  private let notificationCenter = UNUserNotificationCenter.current()
  private let now: () -> Date

  init(now: @escaping () -> Date) {
    self.now = now
  }

  func reschedule(to boundaries: [PhaseBoundary]) async {
    await cancelAll()
    for request in requests(for: boundaries) {
      do {
        try await notificationCenter.add(request)
      } catch {
        Logger.notifications.error(
          "Unable to add the notification with id='\(request.identifier)': \(error.localizedDescription)",
        )
      }
    }
  }

  func cancelAll() async {
    let requests = await notificationCenter.pendingNotificationRequests()
    let boundaryIdentifiers = ownIdentifiers(from: requests)
    notificationCenter.removePendingNotificationRequests(withIdentifiers: boundaryIdentifiers)
  }

  func requests(for boundaries: [PhaseBoundary]) -> [UNNotificationRequest] {
    guard let boundary = boundaries.first, let request = buildNotificationRequest(with: boundary) else { return [] }
    return [request]
  }

  func ownIdentifiers(from pending: [UNNotificationRequest]) -> [String] {
    pending.compactMap {
      if $0.identifier.hasPrefix(Self.boundaryNotificationPrefix) {
        return $0.identifier
      }
      return nil
    }
  }

  private func buildNotificationRequest(with boundary: PhaseBoundary) -> UNNotificationRequest? {
    let distanceToBoundary = boundary.completionAt.timeIntervalSince(now())
    guard distanceToBoundary.isFinite, distanceToBoundary > 0 else {
      Logger.notifications.warning("An attempt to create a notification for a past event")
      return nil
    }

    let phase: String
    switch boundary.endingPhase {
    case let .work(number): phase = "work.\(number)"
    case let .shortBreak(afterNumber): phase = "shortBreak.\(afterNumber)"
    case .longBreak: phase = "longBreak"
    }
    let timestamp = boundary.completionAt.timeIntervalSince1970 * 1000
    guard let milliseconds = Int64(exactly: timestamp.rounded()) else { return nil }
    let identifier = Self.boundaryNotificationPrefix + "\(boundary.cycleID.uuidString).\(phase).\(milliseconds)"

    // Content
    let content = UNMutableNotificationContent()
    (content.title, content.body) = NotificationContentBuilder.content(for: boundary)
    content.sound = .default

    // Trigger
    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: distanceToBoundary, repeats: false)

    // Request
    return UNNotificationRequest(
      identifier: identifier,
      content: content,
      trigger: trigger,
    )
  }
}
