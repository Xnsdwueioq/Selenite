import FocusCore
import SwiftUI
import UIKit

@main
struct SeleniteApp: App {
  @Environment(\.scenePhase) private var scenePhase

  @State private var timerEngine = TimerEngine(
    initialState: TimerState(defaults: .default),
    effectRunner: EffectRunner(
      openStore: {
        try await Task.detached {
          try LocalStore.open(
            legacyURL: {
              guard let directory = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: AppIdentifiers.appGroup,
              ) else {
                throw TimerStoreError.legacyContainerUnavailable
              }
              return directory.appendingPathComponent("snapshot.json")
            },
            makeID: { UUID() },
          )
        }.value
      },
      notificationScheduler: LocalNotificationScheduler(now: { Date() }),
    ),
    now: { Date() },
    makeID: { UUID() },
  )
  @State private var notificationStatusStore = NotificationStatusStore()
  private let appFlags = AppFlags()

  var body: some Scene {
    WindowGroup {
      ContentView()
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
          Task { await timerEngine.reconcile() }
        }
    }
    .environment(timerEngine)
    .environment(notificationStatusStore)
    .environment(\.appFlags, appFlags)
    .onChange(of: scenePhase, initial: true) { _, phase in
      timerEngine.setActive(phase == .active)
      Task {
        await timerEngine.reconcile()
        if phase == .active {
          await notificationStatusStore.refresh()
        }
      }
    }
  }
}
