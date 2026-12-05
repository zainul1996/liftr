import Foundation
import LIFTRCore

/// A causal engineering baseline. It does not classify exercises or provide calibrated confidence.
/// Raw capture and human labels must remain independent of this detector.
public struct ExperimentalActivityDetector: Sendable {
  public static let version = "causal-phase-pilot-1"
  public static var defaultParameterSnapshot: [String: Double] {
    [
      "endEvidenceGapSeconds": 8, "maximumCompletionGraceSeconds": 3,
      "maximumSampleGapSeconds": 0.25, "minimumStrongCycles": 3, "minimumWeakCycles": 4,
      "maximumRetainedCycles": 80, "causalLowpassTauSeconds": 0.08,
      "minimumPhaseIntegralRad": 0.06, "minimumOrientationExcursionRad": 0.075,
      "minimumAccelerationRMSG": 0.007, "gyroDeadbandRadPerSecond": 0.08,
      "lowMotionThresholdScale": 0.25, "minimumPhaseSeconds": 0.14,
      "phaseQuietCompletionSeconds": 0.30, "maximumOppositePhaseGapSeconds": 0.9,
      "minimumCycleSeconds": 0.7, "maximumCycleSeconds": 7,
      "minimumOutboundReturnRatio": 0.35, "closureAbsoluteToleranceRad": 0.06,
      "maximumClosureExcursionFraction": 0.65, "minimumNeighborDurationRatio": 0.5,
      "maximumNeighborDurationRatio": 2, "minimumNeighborExcursionRatio": 0.35,
      "maximumNeighborExcursionRatio": 2.8, "initialRepeatMaximumGapSeconds": 3,
      "maximumRecentCyclesPerAxis": 12, "rollingSampleCapacity": 750,
      "analysisMailboxCapacity": 256, "analysisResponseMailboxCapacity": 16,
      "maximumConfirmedContextAgeSeconds": 600, "UIUpdateSeconds": 0.5,
      "targetRawHz": 50,
    ]
  }
  public struct Configuration: Equatable, Sendable {
    public var endEvidenceGap: TimeInterval = 8
    public var maximumSampleGap: TimeInterval = 0.25
    public var minimumCycles = 3
    public var maximumRetainedCycles = 80
    public init() {}
  }
  public enum State: String, Sendable {
    case resting, possibleActivity, active, possibleEnd, awaitingReview
  }
  public enum Evidence: String, Sendable { case repeatedRotation, lowMotionPeriodicity }
  public struct Cycle: Equatable, Sendable {
    public var startTimestamp: TimeInterval
    public var turnTimestamp: TimeInterval
    public var endTimestamp: TimeInterval
    public var angularExcursion: Double
    public var duration: TimeInterval { endTimestamp - startTimestamp }
  }
  public struct Proposal: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var startTimestamp: TimeInterval
    public var endTimestamp: TimeInterval
    public var proposedAtTimestamp: TimeInterval
    public var estimatedReps: Int?
    public var evidence: Evidence
    public var cycles: [Cycle]
    public var limitations: [String]
  }
  public enum Event: Sendable {
    case stateChanged(State, timestamp: TimeInterval)
    case proposed(Proposal)
    case cancelled(proposalID: UUID, timestamp: TimeInterval)
    case sampleGap(timestamp: TimeInterval)
    case superseded(proposalID: UUID, timestamp: TimeInterval)
    case walkingContextChanged(isWalking: Bool, timestamp: TimeInterval)
  }
  public struct Snapshot: Equatable, Sendable {
    public var state: State
    public var estimatedReps: Int?
    public var lastSampleTimestamp: TimeInterval?
    public var retainedSamples: Int
    public var bufferedCycles: Int
  }

  private let configuration: Configuration
  private var state: State = .resting
  private var walkingVeto = false
  private var lastTimestamp: TimeInterval?
  private var filteredGyro = [0.0, 0, 0]
  private var axes = (0..<3).map { _ in AxisTracker(scale: 1) }
  private var weakAxes = (0..<3).map { _ in AxisTracker(scale: 0.25) }
  private var lockedAxis: Int?
  private var lockedWeak = false
  private var acceptedCycles: [Cycle] = []
  private var totalCycles = 0
  private var episodeStart: TimeInterval?
  private var lastExerciseEvidence: TimeInterval?
  private var pending: Proposal?
  private var suppressUntilNextCycle = false
  private var retainedSamples: [MotionSample] = []
  private var sampleCursor = 0

  public init(configuration: Configuration = .init()) {
    var valid = configuration
    valid.endEvidenceGap =
      configuration.endEvidenceGap.isFinite ? min(60, max(4, configuration.endEvidenceGap)) : 8
    valid.maximumSampleGap =
      configuration.maximumSampleGap.isFinite
      ? min(2, max(0.1, configuration.maximumSampleGap)) : 0.25
    valid.minimumCycles = min(12, max(3, configuration.minimumCycles))
    valid.maximumRetainedCycles = min(
      200, max(valid.minimumCycles, configuration.maximumRetainedCycles))
    self.configuration = valid
  }
  public var snapshot: Snapshot {
    .init(
      state: state,
      estimatedReps: lockedWeak || totalCycles == 0
        || totalCycles > configuration.maximumRetainedCycles ? nil : totalCycles,
      lastSampleTimestamp: lastTimestamp, retainedSamples: retainedSamples.count,
      bufferedCycles: acceptedCycles.count)
  }

  /// Call only for accepted full-rate raw samples. Nonfinite/reordered samples never advance time.
  public mutating func consume(_ sample: MotionSample) -> [Event] {
    guard Self.finite(sample), lastTimestamp.map({ sample.timestamp > $0 }) ?? true else {
      return []
    }
    var events: [Event] = []
    let dt = lastTimestamp.map { sample.timestamp - $0 } ?? 0.02
    if lastTimestamp != nil, dt > configuration.maximumSampleGap {
      if let pending {
        events.append(.cancelled(proposalID: pending.id, timestamp: sample.timestamp))
      }
      resetEpisode()
      axes = (0..<3).map { _ in AxisTracker(scale: 1) }
      weakAxes = (0..<3).map { _ in AxisTracker(scale: 0.25) }
      filteredGyro = [0, 0, 0]
      setState(.resting, at: sample.timestamp, events: &events)
      events.append(.sampleGap(timestamp: sample.timestamp))
    }
    lastTimestamp = sample.timestamp
    // At most 750 full sensor frames are retained, about 15 seconds at the requested rate.
    if retainedSamples.count < 750 {
      retainedSamples.append(sample)
    } else {
      retainedSamples[sampleCursor] = sample
      sampleCursor = (sampleCursor + 1) % 750
    }
    if walkingVeto { return events }
    let raw = [sample.rotationRate.x, sample.rotationRate.y, sample.rotationRate.z]
    let alpha = min(1, dt / (0.08 + dt))
    for axis in 0..<3 { filteredGyro[axis] += alpha * (raw[axis] - filteredGyro[axis]) }
    let acceleration = sqrt(
      pow(sample.userAcceleration.x, 2) + pow(sample.userAcceleration.y, 2)
        + pow(sample.userAcceleration.z, 2))
    var strongCandidates: [(Int, Cycle)] = []
    var weakCandidates: [(Int, Cycle)] = []
    for axis in 0..<3 {
      if let cycle = axes[axis].consume(
        sample, velocity: filteredGyro[axis], acceleration: acceleration, dt: min(dt, 0.1))
      {
        strongCandidates.append((axis, cycle))
      }
      if let cycle = weakAxes[axis].consume(
        sample, velocity: filteredGyro[axis], acceleration: acceleration, dt: min(dt, 0.1))
      {
        weakCandidates.append((axis, cycle))
      }
    }
    for axis in 0..<3 {
      axes[axis].expire(before: sample.timestamp - configuration.endEvidenceGap)
      weakAxes[axis].expire(before: sample.timestamp - configuration.endEvidenceGap)
    }
    // New repeated motion after a long gap is a fresh possible bout. The old proposal
    // remains in the immutable journal and receives an explicit superseded event.
    if let lastExerciseEvidence,
      sample.timestamp - lastExerciseEvidence > configuration.endEvidenceGap + 6,
      !strongCandidates.isEmpty || !weakCandidates.isEmpty
    {
      let fresh = axes.enumerated().filter {
        $0.element.recent.count >= configuration.minimumCycles
          && ($0.element.recent.first?.startTimestamp ?? 0) > lastExerciseEvidence
      }
      let strong = fresh.max(by: { $0.element.recent.count < $1.element.recent.count })
      let weak = weakAxes.enumerated().filter {
        $0.element.recent.count >= 4
          && ($0.element.recent.first?.startTimestamp ?? 0) > lastExerciseEvidence
      }.max(by: { $0.element.recent.count < $1.element.recent.count })
      if let next = strong ?? weak {
        if let pending {
          events.append(.superseded(proposalID: pending.id, timestamp: sample.timestamp))
        }
        resetEpisode()
        lock(axis: next.offset, weak: strong == nil, cycles: next.element.recent)
        setState(.active, at: sample.timestamp, events: &events)
      }
    }
    if let lockedAxis {
      let candidates = lockedWeak ? weakCandidates : strongCandidates
      if let cycle = candidates.first(where: { $0.0 == lockedAxis })?.1,
        cycle.endTimestamp > (acceptedCycles.last?.endTimestamp ?? 0) + 0.01, matchesEpisode(cycle)
      {
        accept(cycle)
        if let pending {
          events.append(.cancelled(proposalID: pending.id, timestamp: sample.timestamp))
          self.pending = nil
        }
        suppressUntilNextCycle = false
        setState(.active, at: sample.timestamp, events: &events)
      }
    } else {
      let qualified = axes.enumerated().filter {
        $0.element.recent.count >= configuration.minimumCycles
      }
      if let best = qualified.max(by: { $0.element.recent.count < $1.element.recent.count }) {
        lock(axis: best.offset, weak: false, cycles: best.element.recent)
        setState(.active, at: sample.timestamp, events: &events)
      } else if let best = weakAxes.enumerated().filter({ $0.element.recent.count >= 4 })
        .max(by: { $0.element.recent.count < $1.element.recent.count })
      {
        lock(axis: best.offset, weak: true, cycles: best.element.recent)
        setState(.active, at: sample.timestamp, events: &events)
      } else if axes.contains(where: { !$0.recent.isEmpty })
        || weakAxes.contains(where: { !$0.recent.isEmpty })
      {
        setState(.possibleActivity, at: sample.timestamp, events: &events)
      } else {
        setState(.resting, at: sample.timestamp, events: &events)
      }
    }
    if lockedAxis != nil, pending == nil, !suppressUntilNextCycle, let lastExerciseEvidence {
      let quiet = sample.timestamp - lastExerciseEvidence
      let returning =
        lockedAxis.map { index in
          (lockedWeak ? weakAxes[index] : axes[index]).hasPlausibleReturn
        } ?? false
      // A partly completed return can add at most three seconds of grace. Generic
      // motion never changes lastExerciseEvidence and cannot postpone a prompt forever.
      let completionGrace = returning && quiet < configuration.endEvidenceGap + 3
      if quiet >= configuration.endEvidenceGap && !completionGrace {
        let proposal = Proposal(
          id: UUID(), startTimestamp: episodeStart ?? lastExerciseEvidence,
          endTimestamp: lastExerciseEvidence, proposedAtTimestamp: sample.timestamp,
          estimatedReps: lockedWeak || totalCycles > configuration.maximumRetainedCycles
            ? nil : totalCycles,
          evidence: lockedWeak ? .lowMotionPeriodicity : .repeatedRotation,
          cycles: acceptedCycles,
          limitations: [
            "Experimental causal motion evidence, not exercise recognition.",
            "Intervals and cycle count need human review; ordinary movements may resemble exercise.",
          ])
        pending = proposal
        setState(.awaitingReview, at: sample.timestamp, events: &events)
        events.append(.proposed(proposal))
      } else if quiet >= 2 {
        setState(.possibleEnd, at: sample.timestamp, events: &events)
      }
    }
    return events
  }

  /// Optional system activity context is a disclosed veto, never a human exercise label.
  /// Unavailable or denied context leaves this false; it does not block raw capture.
  public mutating func setWalkingContext(isWalking: Bool, timestamp: TimeInterval) -> [Event] {
    guard isWalking != walkingVeto else { return [] }
    var events: [Event] = []
    if let pending { events.append(.cancelled(proposalID: pending.id, timestamp: timestamp)) }
    walkingVeto = isWalking
    invalidateContinuity()
    events.append(.walkingContextChanged(isWalking: isWalking, timestamp: timestamp))
    return events
  }

  /// A user response changes proposal lifecycle, never the raw stream or the human label.
  public mutating func resolve(proposalID: UUID, stillExercising: Bool) {
    guard pending?.id == proposalID else { return }
    pending = nil
    if stillExercising {
      suppressUntilNextCycle = true
      state = .active
    } else {
      resetEpisode()
      axes = (0..<3).map { _ in AxisTracker(scale: 1) }
      weakAxes = (0..<3).map { _ in AxisTracker(scale: 0.25) }
      state = .resting
    }
  }

  /// Backpressure or a dropped analysis batch invalidates cycle continuity without stopping raw capture.
  public mutating func invalidateContinuity() {
    resetEpisode()
    axes = (0..<3).map { _ in AxisTracker(scale: 1) }
    weakAxes = (0..<3).map { _ in AxisTracker(scale: 0.25) }
    state = .resting
  }

  private mutating func setState(_ next: State, at time: TimeInterval, events: inout [Event]) {
    if state != next {
      state = next
      events.append(.stateChanged(next, timestamp: time))
    }
  }
  private mutating func lock(axis: Int, weak: Bool, cycles: [Cycle]) {
    lockedAxis = axis
    lockedWeak = weak
    acceptedCycles = Array(cycles.suffix(configuration.maximumRetainedCycles))
    totalCycles = cycles.count
    episodeStart = cycles.first?.startTimestamp
    lastExerciseEvidence = cycles.last?.endTimestamp
  }
  private mutating func accept(_ cycle: Cycle) {
    acceptedCycles.append(cycle)
    if acceptedCycles.count > configuration.maximumRetainedCycles { acceptedCycles.removeFirst() }
    totalCycles += 1
    lastExerciseEvidence = cycle.endTimestamp
  }
  private func matchesEpisode(_ cycle: Cycle) -> Bool {
    guard let last = acceptedCycles.last, cycle.startTimestamp >= last.endTimestamp - 0.05,
      cycle.endTimestamp - last.endTimestamp < configuration.endEvidenceGap + 6
    else { return false }
    let recent = acceptedCycles.suffix(5)
    let duration = recent.map(\.duration).sorted()[recent.count / 2]
    let excursion = recent.map(\.angularExcursion).sorted()[recent.count / 2]
    return (0.5...2).contains(cycle.duration / max(duration, 0.001))
      && (0.35...2.8).contains(cycle.angularExcursion / max(excursion, 0.001))
  }
  private mutating func resetEpisode() {
    lockedAxis = nil
    lockedWeak = false
    acceptedCycles = []
    totalCycles = 0
    episodeStart = nil
    lastExerciseEvidence = nil
    pending = nil
    suppressUntilNextCycle = false
  }
  private static func finite(_ sample: MotionSample) -> Bool {
    let norm =
      sample.attitude.x * sample.attitude.x + sample.attitude.y * sample.attitude.y
      + sample.attitude.z * sample.attitude.z + sample.attitude.w * sample.attitude.w
    guard (0.5...1.5).contains(norm) else { return false }
    return [
      sample.timestamp, sample.rotationRate.x, sample.rotationRate.y, sample.rotationRate.z,
      sample.userAcceleration.x, sample.userAcceleration.y, sample.userAcceleration.z,
      sample.gravity.x, sample.gravity.y, sample.gravity.z, sample.attitude.x, sample.attitude.y,
      sample.attitude.z, sample.attitude.w,
    ].allSatisfy(\.isFinite)
  }
}

private struct AxisTracker: Sendable {
  struct Phase: Sendable {
    var sign: Int
    var start: TimeInterval
    var end: TimeInterval
    var integral: Double
    var startAttitude: Quaternion
    var endAttitude: Quaternion
    var maximumExcursion: Double
    var accelerationSum: Double
    var samples: Int
  }
  let scale: Double
  var recent: [ExperimentalActivityDetector.Cycle] = []
  private var current: Phase?
  private var outbound: Phase?
  init(scale: Double) { self.scale = scale }

  mutating func consume(_ sample: MotionSample, velocity: Double, acceleration: Double, dt: Double)
    -> ExperimentalActivityDetector.Cycle?
  {
    let sign = velocity > 0.08 * scale ? 1 : velocity < -0.08 * scale ? -1 : 0
    if sign == 0 {
      if let phase = current, sample.timestamp - phase.end > 0.30 {
        current = nil
        return completed(phase)
      }
      return nil
    }
    if var phase = current, phase.sign == sign {
      phase.end = sample.timestamp
      phase.integral += abs(velocity) * dt
      phase.endAttitude = sample.attitude
      phase.maximumExcursion = max(
        phase.maximumExcursion, Self.distance(phase.startAttitude, sample.attitude))
      phase.accelerationSum += acceleration * acceleration
      phase.samples += 1
      current = phase
      return nil
    }
    let finished: ExperimentalActivityDetector.Cycle?
    if let phase = current { finished = completed(phase) } else { finished = nil }
    current = .init(
      sign: sign, start: sample.timestamp, end: sample.timestamp,
      integral: abs(velocity) * dt, startAttitude: sample.attitude,
      endAttitude: sample.attitude, maximumExcursion: 0,
      accelerationSum: acceleration * acceleration, samples: 1)
    return finished
  }
  var hasPlausibleReturn: Bool {
    guard let first = outbound, let second = current else { return false }
    return first.sign != second.sign && second.integral >= 0.02 * scale
  }
  mutating func expire(before cutoff: TimeInterval) {
    if let last = recent.last, last.endTimestamp < cutoff { recent = [] }
    if let outbound, outbound.end < cutoff { self.outbound = nil }
    if let current, current.end < cutoff { self.current = nil }
  }
  private mutating func completed(_ phase: Phase) -> ExperimentalActivityDetector.Cycle? {
    guard phase.end - phase.start >= 0.14, phase.integral >= 0.06 * scale else {
      outbound = nil
      return nil
    }
    guard let first = outbound else {
      outbound = phase
      return nil
    }
    guard first.sign != phase.sign, phase.start - first.end <= 0.9,
      (0.7...7).contains(phase.end - first.start)
    else {
      outbound = phase
      return nil
    }
    outbound = nil
    let smaller = min(first.integral, phase.integral)
    let larger = max(first.integral, phase.integral)
    let excursion = max(
      first.maximumExcursion, Self.distance(first.startAttitude, phase.startAttitude))
    let closure = Self.distance(first.startAttitude, phase.endAttitude)
    let accelerationRMS = sqrt(
      (first.accelerationSum + phase.accelerationSum) / Double(first.samples + phase.samples))
    guard smaller / larger >= 0.35, excursion >= 0.075 * scale,
      closure <= 0.06 + 0.65 * excursion,
      accelerationRMS >= 0.007 * scale
    else { return nil }
    let cycle = ExperimentalActivityDetector.Cycle(
      startTimestamp: first.start,
      turnTimestamp: first.end, endTimestamp: phase.end, angularExcursion: excursion)
    if let last = recent.last {
      let ratio = cycle.duration / max(last.duration, 0.001)
      let amplitude = cycle.angularExcursion / max(last.angularExcursion, 0.001)
      if cycle.startTimestamp - last.endTimestamp > 3 || !(0.5...2).contains(ratio)
        || !(0.35...2.8).contains(amplitude)
      {
        recent = []
      }
    }
    recent.append(cycle)
    if recent.count > 12 { recent.removeFirst() }
    return cycle
  }
  static func distance(_ first: Quaternion, _ last: Quaternion) -> Double {
    let normA = sqrt(first.x * first.x + first.y * first.y + first.z * first.z + first.w * first.w)
    let normB = sqrt(last.x * last.x + last.y * last.y + last.z * last.z + last.w * last.w)
    guard normA > 0.1, normB > 0.1 else { return .infinity }
    let dot =
      abs(first.x * last.x + first.y * last.y + first.z * last.z + first.w * last.w)
      / (normA * normB)
    return 2 * acos(min(1, max(0, dot)))
  }
}
