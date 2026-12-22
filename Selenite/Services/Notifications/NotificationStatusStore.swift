//
//  NotificationStatusStore.swift
//  Selenite
//
//  Created by Eyhciurmrn Zmpodackrl on 7/29/26.
//

import Foundation

@Observable
final class NotificationStatusStore {
  private(set) var status: NotificationStatus?

  @ObservationIgnored private var refreshID: UUID?
  @ObservationIgnored private var isRequestingAuthorization = false

  func refresh() async {
    guard !isRequestingAuthorization else { return }
    let id = UUID()
    refreshID = id
    let current = await NotificationAuthorization.current()
    guard refreshID == id, !isRequestingAuthorization else { return }
    status = current
  }

  func requestAuthorization() async {
    guard !isRequestingAuthorization else { return }
    refreshID = nil
    isRequestingAuthorization = true
    defer { isRequestingAuthorization = false }
    status = await NotificationAuthorization.requestAuthorization()
  }
}
