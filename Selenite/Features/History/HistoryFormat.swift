import Foundation

enum HistoryFormat {
  static func day(_ date: Date, in calendar: Calendar) -> String {
    var format = Date.FormatStyle.dateTime.day().month(.wide).year()
    format.calendar = calendar
    format.timeZone = calendar.timeZone
    return date.formatted(format)
  }

  static func dateTime(_ date: Date, in calendar: Calendar) -> String {
    var format = Date.FormatStyle.dateTime.day().month(.abbreviated).year().hour().minute()
    format.calendar = calendar
    format.timeZone = calendar.timeZone
    return date.formatted(format)
  }

  static func timeRange(start: Date, end: Date, in calendar: Calendar, includeSeconds: Bool = false) -> String {
    var format = Date.FormatStyle.dateTime.hour().minute()
    if includeSeconds { format = format.second() }
    format.calendar = calendar
    format.timeZone = calendar.timeZone
    let endFormat = calendar.isDate(start, inSameDayAs: end) ? format : format.day().month(.abbreviated)
    return "\(start.formatted(format))–\(end.formatted(endFormat))"
  }

  static func duration(_ seconds: TimeInterval) -> String {
    let duration = Duration.seconds(seconds)
    return duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
  }
}
