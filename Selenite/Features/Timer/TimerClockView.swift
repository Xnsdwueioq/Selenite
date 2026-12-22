import FocusCore
import SwiftUI

struct TimerClockView: View {
  let reading: ClockReading

  var body: some View {
    switch reading {
    case let .counting(until):
      TimelineView(.periodic(from: .now, by: 0.2)) { context in
        clock(seconds: until.timeIntervalSince(context.date))
      }
    case let .frozen(seconds), let .upcoming(seconds):
      clock(seconds: seconds)
    }
  }

  private func clock(seconds: TimeInterval) -> some View {
    let wholeSeconds = Int(max(0, seconds).rounded(.up))
    let minutes = wholeSeconds / 60
    let tail = wholeSeconds % 60
    let digits = String(format: "%02lld:%02lld", Int64(minutes), Int64(tail))

    return Text(verbatim: digits)
      .font(.system(size: 64, weight: .medium))
      .monospacedDigit()
      .lineLimit(1)
      .minimumScaleFactor(0.35)
      .accessibilityLabel("Осталось")
      .accessibilityValue(Duration.seconds(wholeSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds])))
  }
}
