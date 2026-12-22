public enum Phase: Codable, Sendable, Equatable {
  case work(number: Int)
  case shortBreak(afterNumber: Int)
  case longBreak
}
