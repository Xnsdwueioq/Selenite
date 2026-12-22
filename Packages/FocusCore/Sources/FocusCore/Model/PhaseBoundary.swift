import Foundation

public struct PhaseBoundary: Sendable, Equatable {
  public let endingPhase: Phase
  public let completionAt: Date
  public let nextPhase: Phase?
  public let cycleID: UUID

  public init(endingPhase: Phase, completionAt: Date, nextPhase: Phase?, cycleID: UUID) {
    self.endingPhase = endingPhase
    self.completionAt = completionAt
    self.nextPhase = nextPhase
    self.cycleID = cycleID
  }
}
