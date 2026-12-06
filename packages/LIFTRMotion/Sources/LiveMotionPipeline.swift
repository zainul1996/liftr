import Foundation
import LIFTRCore

/// A bounded mailbox keeps analysis outside the raw writer lock. At most one drain is queued.
/// If analysis falls behind, raw samples remain on disk and cycle continuity is invalidated.
public final class LiveMotionPipeline: @unchecked Sendable {
  public typealias Update =
    @Sendable (
      UUID, [ExperimentalActivityDetector.Event], ExperimentalActivityDetector.Snapshot, Int
    ) -> Void
  private let lock = NSLock()
  private let queue: DispatchQueue
  private let capacity: Int
  private var generation: UUID?
  private var pending: [MotionSample] = []
  private var commands: [(UUID, Bool)] = []
  private var walking: (Bool, TimeInterval)?
  private var draining = false
  private var invalidated = false
  private var dropped = 0
  private var engineID: UUID?
  private var engine = ExperimentalActivityDetector()
  private var lastDelivery: TimeInterval = 0
  private let update: Update

  public init(capacity: Int = 256, queue: DispatchQueue? = nil, update: @escaping Update) {
    self.capacity = max(8, min(2_000, capacity))
    self.queue = queue ?? DispatchQueue(label: "app.liftr.experimental-analysis", qos: .utility)
    self.update = update
  }
  public func start(recordingID: UUID) {
    lock.lock()
    generation = recordingID
    pending = []
    commands = []
    walking = nil
    dropped = 0
    invalidated = true
    lock.unlock()
  }
  public func accept(recordingID: UUID, sample: MotionSample) {
    lock.lock()
    guard generation == recordingID else {
      lock.unlock()
      return
    }
    if pending.count == capacity {
      pending.removeFirst()
      dropped += 1
      invalidated = true
    }
    pending.append(sample)
    scheduleDrainLocked()
    lock.unlock()
  }
  public func resolve(recordingID: UUID, proposalID: UUID, stillExercising: Bool) {
    lock.lock()
    guard generation == recordingID else {
      lock.unlock()
      return
    }
    commands.append((proposalID, stillExercising))
    if commands.count > 16 { commands.removeFirst() }
    scheduleDrainLocked()
    lock.unlock()
  }
  public func setWalking(recordingID: UUID, isWalking: Bool, timestamp: TimeInterval) {
    lock.lock()
    guard generation == recordingID else {
      lock.unlock()
      return
    }
    walking = (isWalking, timestamp)
    scheduleDrainLocked()
    lock.unlock()
  }
  public func stop(recordingID: UUID) {
    lock.lock()
    if generation == recordingID {
      generation = nil
      pending = []
      commands = []
      walking = nil
    }
    lock.unlock()
  }
  private func scheduleDrainLocked() {
    guard !draining else { return }
    draining = true
    queue.async { [weak self] in self?.drain() }
  }
  private func drain() {
    while true {
      lock.lock()
      guard let id = generation, !pending.isEmpty || !commands.isEmpty || walking != nil else {
        draining = false
        lock.unlock()
        return
      }
      let batch = pending
      pending.removeAll(keepingCapacity: true)
      let responses = commands
      commands.removeAll(keepingCapacity: true)
      let walkingChange = walking
      walking = nil
      let reset = invalidated
      invalidated = false
      let dropCount = dropped
      lock.unlock()
      if engineID != id {
        engine = .init()
        engineID = id
        lastDelivery = 0
      } else if reset {
        engine.invalidateContinuity()
      }
      var events: [ExperimentalActivityDetector.Event] = []
      if let walkingChange {
        events += engine.setWalkingContext(isWalking: walkingChange.0, timestamp: walkingChange.1)
      }
      for response in responses {
        engine.resolve(proposalID: response.0, stillExercising: response.1)
      }
      for sample in batch { events += engine.consume(sample) }
      let snapshot = engine.snapshot
      let time = snapshot.lastSampleTimestamp ?? 0
      if !events.isEmpty || time - lastDelivery >= 0.5 {
        lock.lock()
        let current = generation == id
        lock.unlock()
        if current {
          update(id, events, snapshot, dropCount)
          lastDelivery = time
        }
      }
    }
  }
}
