import Foundation
import LIFTRCore

/// Presentation policy only. Saved labels never enter the independent motion detector.
public enum ProposalReviewPolicy {
  public static func overlapsSavedLabel(
    startTimestamp: TimeInterval, endTimestamp: TimeInterval, annotations: [SetAnnotation]
  ) -> Bool {
    guard startTimestamp.isFinite, endTimestamp.isFinite, endTimestamp > startTimestamp else {
      return false
    }
    return annotations.contains {
      $0.startTimestamp < endTimestamp && startTimestamp < $0.endTimestamp
    }
  }
}
