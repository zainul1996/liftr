#if os(watchOS)
  import CoreMotion
  import Foundation
  import LIFTRCore

  /// Serial callbacks stream to disk through a token-checked capture lifetime.
  public final class DeviceMotionRecorder: @unchecked Sendable {
    private let manager = CMMotionManager()
    private let activityManager = CMMotionActivityManager()
    private let queue: OperationQueue = {
      let queue = OperationQueue()
      queue.name = "app.liftr.motion"
      queue.maxConcurrentOperationCount = 1
      queue.qualityOfService = .userInitiated
      return queue
    }()
    private let capture = MotionCapture()
    private let updateLock = NSLock()
    private var latestUpdate: TimeInterval = 0
    public var onUpdate: (@Sendable (UUID, MotionQuality) -> Void)?
    /// Called for every sample accepted by the raw writer, after releasing its lock.
    /// Consumers must check recording identity and bound any asynchronous work.
    public var onAcceptedSample: (@Sendable (UUID, MotionSample) -> Void)?
    /// Optional system walking context. Nil means unavailable/denied/unknown, never stationary proof.
    public var onActivityContext: (@Sendable (UUID, Bool?, String, TimeInterval) -> Void)?
    public var onFailure: (@Sendable (UUID, String) -> Void)?
    #if DEBUG && targetEnvironment(simulator)
      private var syntheticTimer: DispatchSourceTimer?
      private var isSyntheticUITest: Bool {
        ProcessInfo.processInfo.arguments.contains("--liftr-ui-testing")
          && ProcessInfo.processInfo.environment["LIFTR_UI_TESTING"] == "1"
      }
    #endif
    public init() {}

    public func start(directory: URL, metadata: RecordingMetadata) throws {
      #if DEBUG && targetEnvironment(simulator)
        if isSyntheticUITest {
          if ProcessInfo.processInfo.environment["LIFTR_UI_TEST_MOTION_FAILURE"] == "1" {
            throw MotionError.unavailable
          }
          let token = try capture.start(directory: directory, metadata: metadata)
          resetUpdateClock()
          let started = ProcessInfo.processInfo.systemUptime
          onActivityContext?(metadata.id, nil, "synthetic context unavailable", started)
          let timer = DispatchSource.makeTimerSource(
            queue: DispatchQueue(label: "app.liftr.synthetic-ui-test"))
          timer.schedule(deadline: .now(), repeating: .milliseconds(20))
          timer.setEventHandler { [weak self] in
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = now - started
            var sample = MotionSample(
              timestamp: now, userAcceleration: .init(x: 0, y: sin(now * 4) * 0.2, z: 0),
              rotationRate: .init(x: 0, y: 0, z: 0), gravity: .init(x: 0, y: -1, z: 0),
              attitude: .init(x: 0, y: 0, z: 0, w: 1))
            let pattern = ProcessInfo.processInfo.environment["LIFTR_UI_TEST_PATTERN"]
            if pattern == "proposal" || pattern == "proposalTwice" {
              let motionTime = elapsed - (pattern == "proposalTwice" && elapsed >= 42 ? 42 : 8)
              let moving = motionTime >= 0 && motionTime < 12
              let phase = moving ? motionTime * .pi : 0
              let angle = moving ? 0.4 * (1 - cos(phase)) : 0
              sample.userAcceleration = .init(
                x: moving ? 0.08 * sin(phase) : 0, y: moving ? 0.02 * cos(phase) : 0, z: 0)
              sample.rotationRate = .init(x: 0, y: 0, z: moving ? 0.4 * .pi * sin(phase) : 0)
              sample.gravity = .init(x: 0, y: 0, z: -1)
              sample.attitude = .init(x: 0, y: 0, z: sin(angle / 2), w: cos(angle / 2))
            }
            self?.receive(sample, token: token, recordingID: metadata.id)
          }
          syntheticTimer = timer
          timer.resume()
          return
        }
      #endif
      guard manager.isDeviceMotionAvailable else { throw MotionError.unavailable }
      guard CMMotionManager.availableAttitudeReferenceFrames().contains(.xArbitraryZVertical) else {
        throw MotionError.referenceFrameUnavailable
      }
      let token = try capture.start(directory: directory, metadata: metadata)
      resetUpdateClock()
      manager.deviceMotionUpdateInterval = 1 / metadata.sensorConfiguration.targetHz
      manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) {
        [weak self] motion, error in
        guard let self else { return }
        if let error {
          self.fail(error.localizedDescription, token: token, recordingID: metadata.id)
          return
        }
        guard let motion else { return }
        let q = motion.attitude.quaternion
        let sample = MotionSample(
          timestamp: motion.timestamp,
          userAcceleration: .init(
            x: motion.userAcceleration.x, y: motion.userAcceleration.y, z: motion.userAcceleration.z
          ),
          rotationRate: .init(
            x: motion.rotationRate.x, y: motion.rotationRate.y, z: motion.rotationRate.z),
          gravity: .init(x: motion.gravity.x, y: motion.gravity.y, z: motion.gravity.z),
          attitude: .init(x: q.x, y: q.y, z: q.z, w: q.w))
        self.receive(sample, token: token, recordingID: metadata.id)
      }
      if metadata.sessionInfo?.pilotEnabled == true {
        startWalkingContext(recordingID: metadata.id)
      }
    }
    private func resetUpdateClock() {
      updateLock.lock()
      latestUpdate = 0
      updateLock.unlock()
    }
    private func receive(_ sample: MotionSample, token: UUID, recordingID: UUID) {
      do {
        guard let quality = try capture.append(sample, token: token) else { return }
        onAcceptedSample?(recordingID, sample)
        updateLock.lock()
        let shouldUpdate = sample.timestamp - latestUpdate >= 0.5
        if shouldUpdate { latestUpdate = sample.timestamp }
        updateLock.unlock()
        if shouldUpdate { onUpdate?(recordingID, quality) }
      } catch { fail(error.localizedDescription, token: token, recordingID: recordingID) }
    }
    @discardableResult public func stop() -> MotionQuality {
      let quality = capture.stop()
      manager.stopDeviceMotionUpdates()
      activityManager.stopActivityUpdates()
      #if DEBUG && targetEnvironment(simulator)
        syntheticTimer?.cancel()
        syntheticTimer = nil
      #endif
      return quality
    }
    public func snapshot() -> MotionQuality { capture.snapshot() }
    public func checkpoint(annotations: [SetAnnotation]) throws {
      try capture.checkpoint(annotations: annotations)
    }
    public func finish(metadata: RecordingMetadata, annotations: [SetAnnotation]) throws -> URL {
      try capture.finish(metadata: metadata, annotations: annotations)
    }
    public func preserveDraft() {
      _ = stop()
      capture.preserveDraft()
    }
    private func fail(_ message: String, token: UUID, recordingID: UUID) {
      guard capture.fail(token: token) else { return }
      manager.stopDeviceMotionUpdates()
      activityManager.stopActivityUpdates()
      #if DEBUG && targetEnvironment(simulator)
        syntheticTimer?.cancel()
        syntheticTimer = nil
      #endif
      onFailure?(recordingID, message)
    }
    private func startWalkingContext(recordingID: UUID) {
      let now = ProcessInfo.processInfo.systemUptime
      guard CMMotionActivityManager.isActivityAvailable() else {
        onActivityContext?(recordingID, nil, "system walking context unavailable", now)
        return
      }
      let authorization = CMMotionActivityManager.authorizationStatus()
      guard authorization != .denied && authorization != .restricted else {
        onActivityContext?(recordingID, nil, "system walking context permission denied", now)
        return
      }
      activityManager.startActivityUpdates(to: queue) { [weak self] activity in
        guard let activity else {
          self?.onActivityContext?(
            recordingID, nil, "system walking context unknown", ProcessInfo.processInfo.systemUptime
          )
          return
        }
        let highConfidenceWalking =
          activity.confidence == .high && (activity.walking || activity.running)
        self?.onActivityContext?(
          recordingID, highConfidenceWalking,
          highConfidenceWalking
            ? "high-confidence system walking/running veto" : "no high-confidence walking veto",
          ProcessInfo.processInfo.systemUptime)
      }
    }
    public enum MotionError: LocalizedError {
      case unavailable, referenceFrameUnavailable
      public var errorDescription: String? {
        switch self {
        case .unavailable: "Motion sensors are unavailable. Collect data on a physical Apple Watch."
        case .referenceFrameUnavailable: "The required motion reference frame is unavailable."
        }
      }
    }
  }
#endif
