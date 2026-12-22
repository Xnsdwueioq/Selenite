import SwiftUI

struct ContentView: View {
  var body: some View {
    TabView {
      NavigationStack {
        TimerMainView()
      }
      .tabItem {
        Label("Таймер", systemImage: "timer")
      }

      NavigationStack {
        TimerSettingsView()
      }
      .tabItem {
        Label("Настройки", systemImage: "gearshape")
      }
    }
  }
}
