import Foundation

public struct TimerContext: Sendable {
  public let now: Date
  public let appActiveSince: Date?
  public let makeID: @Sendable () -> UUID

  public init(now: Date, appActiveSince: Date?, makeID: @escaping @Sendable () -> UUID) {
    self.now = now
    self.appActiveSince = appActiveSince
    self.makeID = makeID
  }
}
