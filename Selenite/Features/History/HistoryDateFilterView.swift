import SwiftUI

struct HistoryDateFilterView: View {
  @Environment(\.dismiss) private var dismiss
  @Binding var day: Date?
  @State private var selectedDay: Date

  init(day: Binding<Date?>) {
    _day = day
    _selectedDay = State(initialValue: day.wrappedValue ?? .now)
  }

  var body: some View {
    NavigationStack {
      Form {
        DatePicker("Дата начала сессии", selection: $selectedDay, displayedComponents: .date)
        if day != nil {
          Button("Показать все даты") {
            day = nil
            dismiss()
          }
        }
      }
      .navigationTitle("Фильтр по дате")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Отмена") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Применить") {
            day = selectedDay
            dismiss()
          }
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}
