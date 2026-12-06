import Foundation
import LIFTRCore
import XCTest

@testable import LIFTRMotion

final class ExperimentalDetectorTests: XCTestCase {
  private func rotation(time: Double, phase: Double, amplitude: Double = 0.8) -> MotionSample {
    let angle = amplitude * (1 - cos(phase)) / 2
    return .init(
      timestamp: time,
      userAcceleration: .init(x: 0.08 * sin(phase), y: 0.02 * cos(phase), z: 0),
      rotationRate: .init(x: 0, y: 0, z: amplitude * Double.pi / 2 * sin(phase)),
      gravity: .init(x: 0, y: 0, z: -1),
      attitude: .init(x: 0, y: 0, z: sin(angle / 2), w: cos(angle / 2)))
  }
  private func rest(_ t: Double) -> MotionSample {
    .init(
      timestamp: t, userAcceleration: .init(x: 0, y: 0, z: 0),
      rotationRate: .init(x: 0, y: 0, z: 0), gravity: .init(x: 0, y: 0, z: -1),
      attitude: .init(x: 0, y: 0, z: 0, w: 1))
  }
  @discardableResult private func cycles(
    _ number: Int, start: Double,
    detector: inout ExperimentalActivityDetector
  ) -> [ExperimentalActivityDetector.Event] {
    var events: [ExperimentalActivityDetector.Event] = []
    for index in 0..<(number * 100) {
      let elapsed = Double(index) / 50
      events += detector.consume(rotation(time: start + elapsed, phase: elapsed * .pi))
    }
    return events
  }
  @discardableResult private func still(
    _ duration: Double, start: Double,
    detector: inout ExperimentalActivityDetector
  ) -> [ExperimentalActivityDetector.Event] {
    var events: [ExperimentalActivityDetector.Event] = []
    for index in 0..<Int(duration * 50) {
      events += detector.consume(rest(start + Double(index) / 50))
    }
    return events
  }
  private func proposals(_ events: [ExperimentalActivityDetector.Event])
    -> [ExperimentalActivityDetector.Proposal]
  {
    events.compactMap { if case .proposed(let value) = $0 { value } else { nil } }
  }
  func testCompleteCyclesThenSustainedEvidenceLossProducesOneProposal() {
    var detector = ExperimentalActivityDetector()
    let active = cycles(6, start: 100, detector: &detector)
    XCTAssertTrue(proposals(active).isEmpty)
    let events = still(12, start: 112, detector: &detector)
    let result = proposals(events)
    XCTAssertEqual(result.count, 1)
    XCTAssertEqual(result.first?.estimatedReps, 6)
    XCTAssertEqual(result.first?.cycles.count, 6)
    XCTAssertGreaterThanOrEqual(result.first!.proposedAtTimestamp - result.first!.endTimestamp, 8)
    XCTAssertTrue(proposals(still(30, start: 124, detector: &detector)).isEmpty)
  }
  func testSavedManualIntervalSuppressesDelayedReviewButLaterSetStillProposes() {
    var detector = ExperimentalActivityDetector()
    cycles(6, start: 100, detector: &detector)
    // A person can finish and save before the detector's eight-second end delay.
    let saved = SetAnnotation(
      exerciseID: "machine_chest_press", startTimestamp: 100.5, endTimestamp: 111.8,
      actualReps: nil, boundarySource: .manualTap, repCountSource: .unknown)
    let delayed = proposals(still(22, start: 112, detector: &detector)).first!
    XCTAssertTrue(
      ProposalReviewPolicy.overlapsSavedLabel(
        startTimestamp: delayed.startTimestamp, endTimestamp: delayed.endTimestamp,
        annotations: [saved]))
    detector.resolve(proposalID: delayed.id, stillExercising: false)
    cycles(4, start: 134, detector: &detector)
    let next = proposals(still(12, start: 142, detector: &detector)).first!
    XCTAssertNotEqual(next.id, delayed.id)
    XCTAssertFalse(
      ProposalReviewPolicy.overlapsSavedLabel(
        startTimestamp: next.startTimestamp, endTimestamp: next.endTimestamp,
        annotations: [saved]))
    XCTAssertEqual(next.estimatedReps, 4)
  }
  func testBriefPauseDoesNotPromptOrSplitCycles() {
    var detector = ExperimentalActivityDetector()
    cycles(4, start: 100, detector: &detector)
    XCTAssertTrue(proposals(still(6, start: 108, detector: &detector)).isEmpty)
    let resumed = cycles(4, start: 114, detector: &detector)
    XCTAssertTrue(proposals(resumed).isEmpty)
    let output = proposals(still(12, start: 122, detector: &detector))
    XCTAssertEqual(output.count, 1)
    XCTAssertEqual(output.first?.estimatedReps, 8)
  }
  func testOneOrTwoCyclesExpireBackToRestingWithoutPrompt() {
    var detector = ExperimentalActivityDetector()
    cycles(2, start: 100, detector: &detector)
    XCTAssertTrue(proposals(still(20, start: 104, detector: &detector)).isEmpty)
    XCTAssertEqual(detector.snapshot.state, .resting)
  }
  func testNoSamplesDoNotBecomeEvidenceOfInactivityAndGapCannotBridgeReps() {
    var detector = ExperimentalActivityDetector()
    cycles(4, start: 100, detector: &detector)
    let snapshot = detector.snapshot
    XCTAssertEqual(detector.snapshot, snapshot)
    let gap = detector.consume(rest(200))
    XCTAssertTrue(gap.contains { if case .sampleGap = $0 { true } else { false } })
    XCTAssertTrue(proposals(gap).isEmpty)
    XCTAssertNil(detector.snapshot.estimatedReps)
  }
  func testStillExercisingSuppressesRepeatedPromptsUntilNewMotion() {
    var detector = ExperimentalActivityDetector()
    cycles(4, start: 100, detector: &detector)
    let first = proposals(still(12, start: 108, detector: &detector)).first!
    detector.resolve(proposalID: first.id, stillExercising: true)
    XCTAssertTrue(proposals(still(25, start: 120, detector: &detector)).isEmpty)
    cycles(4, start: 145, detector: &detector)
    let next = proposals(still(12, start: 153, detector: &detector))
    XCTAssertEqual(next.count, 1)
  }
  func testLaterNewSetSupersedesOldPromptAndDoesNotWedgeDetector() {
    var detector = ExperimentalActivityDetector()
    cycles(4, start: 100, detector: &detector)
    let first = proposals(still(22, start: 108, detector: &detector)).first!
    let resumed = cycles(4, start: 130, detector: &detector)
    XCTAssertTrue(
      resumed.contains { if case .superseded(let id, _) = $0 { id == first.id } else { false } })
    let next = proposals(still(12, start: 138, detector: &detector))
    XCTAssertEqual(next.count, 1)
    XCTAssertEqual(next.first?.estimatedReps, 4)
  }
  func testLargeIrregularWristMotionDoesNotKeepExerciseAlive() {
    var detector = ExperimentalActivityDetector()
    cycles(4, start: 100, detector: &detector)
    var events: [ExperimentalActivityDetector.Event] = []
    for index in 0..<750 {
      let t = 108 + Double(index) / 50
      var sample = rest(t)
      sample.userAcceleration = .init(x: sin(t * 4.1), y: cos(t * 2.3), z: sin(t * 3.7))
      sample.rotationRate = .init(
        x: 1.5 * sin(t * 7.3), y: 0.5 * cos(t * 4.7), z: 0.3 * sin(t * 11.1))
      events += detector.consume(sample)
    }
    XCTAssertEqual(proposals(events).count, 1)
    XCTAssertEqual(proposals(events).first?.estimatedReps, 4)
  }
  func testInvalidConfigurationIsClampedAndMemoryIsBounded() {
    var configuration = ExperimentalActivityDetector.Configuration()
    configuration.minimumCycles = -100
    configuration.maximumRetainedCycles = -100
    configuration.endEvidenceGap = .nan
    configuration.maximumSampleGap = -.infinity
    var detector = ExperimentalActivityDetector(configuration: configuration)
    still(100, start: 100, detector: &detector)
    XCTAssertLessThanOrEqual(detector.snapshot.retainedSamples, 750)
    XCTAssertLessThanOrEqual(detector.snapshot.bufferedCycles, 200)
    XCTAssertEqual(detector.snapshot.state, .resting)
  }
  func testQuietGripOrOneWristMovementNeverBecomesExercise() {
    var detector = ExperimentalActivityDetector()
    var events = cycles(1, start: 100, detector: &detector)
    events += still(30, start: 102, detector: &detector)
    XCTAssertTrue(proposals(events).isEmpty)
    XCTAssertNil(detector.snapshot.estimatedReps)
  }
  func testWalkingContextVetoDoesNotTurnGaitLikeCyclesIntoSets() {
    var detector = ExperimentalActivityDetector()
    _ = detector.setWalkingContext(isWalking: true, timestamp: 100)
    var events = cycles(10, start: 100, detector: &detector)
    events += still(12, start: 120, detector: &detector)
    XCTAssertTrue(proposals(events).isEmpty)
    XCTAssertEqual(detector.snapshot.state, .resting)
    _ = detector.setWalkingContext(isWalking: false, timestamp: 132)
    cycles(6, start: 132, detector: &detector)
    let result = proposals(still(12, start: 144, detector: &detector))
    XCTAssertEqual(result.first?.estimatedReps, 6)
  }
  func testResumedCyclesCancelPendingPromptWithoutDuplicatingEpisode() {
    var detector = ExperimentalActivityDetector()
    cycles(4, start: 100, detector: &detector)
    let first = proposals(still(8.5, start: 108, detector: &detector)).first!
    let resumed = cycles(4, start: 116.5, detector: &detector)
    XCTAssertTrue(
      resumed.contains { if case .cancelled(let id, _) = $0 { id == first.id } else { false } })
    let result = proposals(still(12, start: 124.5, detector: &detector))
    XCTAssertEqual(result.count, 1)
    XCTAssertEqual(result.first?.estimatedReps, 8)
  }

  func testSlowCompleteCyclesRemainEligibleWithoutAClipLengthOrCountPrior() {
    var detector = ExperimentalActivityDetector()
    for index in 0..<900 {
      let elapsed = Double(index) / 50
      let omega = 2 * Double.pi / 6
      var frame = rotation(time: 100 + elapsed, phase: elapsed * omega)
      frame.rotationRate.z = 0.4 * omega * sin(elapsed * omega)
      _ = detector.consume(frame)
    }
    let result = proposals(still(12, start: 118, detector: &detector))
    XCTAssertEqual(result.first?.estimatedReps, 3)
  }
  func testLowMotionNeverSuppliesPreciseRepsAndLaterBoutCanReplaceOldPrompt() {
    var detector = ExperimentalActivityDetector()
    for index in 0..<500 {
      let elapsed = Double(index) / 50
      _ = detector.consume(rotation(time: 100 + elapsed, phase: elapsed * .pi, amplitude: 0.04))
    }
    let first = proposals(still(22, start: 110, detector: &detector)).first
    XCTAssertNotNil(first)
    XCTAssertNil(first?.estimatedReps)
    for index in 0..<500 {
      let elapsed = Double(index) / 50
      _ = detector.consume(rotation(time: 132 + elapsed, phase: elapsed * .pi, amplitude: 0.04))
    }
    let second = proposals(still(12, start: 142, detector: &detector)).first
    XCTAssertNotNil(second)
    XCTAssertNil(second?.estimatedReps)
  }

}
