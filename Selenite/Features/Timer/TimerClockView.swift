import FocusCore
import SwiftUI

struct TimerClockView: View {
  let state: TimerState
  let isCompact: Bool

  var body: some View {
    TimelineView(.animation(minimumInterval: 0.2, paused: state.currentBoundaryDate == nil)) { context in
      clock(seconds: state.remaining(at: context.date))
    }
  }

  private func clock(seconds: TimeInterval) -> some View {
    let wholeSeconds = Int(max(0, seconds).rounded(.up))
    let minutes = wholeSeconds / 60
    let tail = wholeSeconds % 60
    let digits = String(format: "%02lld:%02lld", Int64(minutes), Int64(tail))

    return Text(verbatim: digits)
      .font(.system(size: isCompact ? 48 : 64, weight: .medium))
      .monospacedDigit()
      .lineLimit(1)
      .minimumScaleFactor(0.35)
      .accessibilityLabel("Осталось")
      .accessibilityValue(Duration.seconds(wholeSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds])))
  }
}
