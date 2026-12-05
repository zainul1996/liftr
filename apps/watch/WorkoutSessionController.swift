import Combine
import Foundation
import HealthKit

@MainActor
final class WorkoutSessionController: NSObject, ObservableObject, HKWorkoutSessionDelegate,
  HKLiveWorkoutBuilderDelegate
{
  @Published private(set) var isActive = false
  @Published private(set) var isPaused = false
  @Published private(set) var isFinishing = false
  @Published private(set) var recoveredNeedsFinish = false
  @Published private(set) var startedAt: Date?
  var onInterruption: ((String) -> Void)?
  private let healthStore = HKHealthStore()
  private var session: HKWorkoutSession?
  private var builder: HKLiveWorkoutBuilder?
  private var ending = false
  private var collectionEnded = false
  private var stopDate: Date?
  private var finishTask: Task<Void, Error>?
  private var stoppedContinuation: CheckedContinuation<Void, Error>?
  private var stopTimeout: Task<Void, Never>?
  private var recovering = false

  func start() async throws {
    guard !recovering else { throw WorkoutError.recoveryPending }
    guard !isFinishing && !recoveredNeedsFinish else { throw WorkoutError.finishPending }
    guard !isActive else { return }
    #if DEBUG && targetEnvironment(simulator)
      if SimulatorTestSupport.enabled {
        if ProcessInfo.processInfo.environment["LIFTR_UI_TEST_WORKOUT_FAILURE"] == "1" {
          throw WorkoutError.denied
        }
        startedAt = Date()
        isActive = true
        isPaused = false
        return
      }
    #endif
    guard HKHealthStore.isHealthDataAvailable() else { throw WorkoutError.unavailable }
    try await healthStore.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [])
    guard !recovering else { throw WorkoutError.recoveryPending }
    guard !isFinishing, !recoveredNeedsFinish, session == nil, !isActive else {
      throw WorkoutError.finishPending
    }
    guard healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
    else { throw WorkoutError.denied }
    let configuration = HKWorkoutConfiguration()
    configuration.activityType = .traditionalStrengthTraining
    configuration.locationType = .indoor
    let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
    let builder = session.associatedWorkoutBuilder()
    self.session = session
    self.builder = builder
    session.delegate = self
    builder.delegate = self
    // Core motion is captured separately. No heart-rate or energy samples are read/exported.
    ending = false
    collectionEnded = false
    stopDate = nil
    let date = Date()
    session.startActivity(with: date)
    do {
      try await builder.beginCollection(at: date)
      startedAt = date
      isActive = true
    } catch {
      ending = true
      session.end()
      builder.discardWorkout()
      self.session = nil
      self.builder = nil
      throw error
    }
  }

  func pause() {
    session?.pause()
    isPaused = true
  }
  func resume() {
    session?.resume()
    isPaused = false
  }

  /// Raw motion is already durably retained by the caller. HealthKit failure remains retryable.
  func finish() async throws {
    if let finishTask { return try await finishTask.value }
    #if DEBUG && targetEnvironment(simulator)
      if SimulatorTestSupport.enabled {
        isActive = false
        isPaused = false
        recoveredNeedsFinish = false
        return
      }
    #endif
    guard session != nil, builder != nil else { return }
    isFinishing = true
    let task = Task { try await self.finishSequence() }
    finishTask = task
    defer {
      finishTask = nil
      isFinishing = false
    }
    try await task.value
  }

  private func finishSequence() async throws {
    guard let session, let builder else { return }
    ending = true
    let end = stopDate ?? Date()
    stopDate = end
    if session.state != .stopped && session.state != .ended {
      session.stopActivity(with: end)
      try await waitForStopped(session)
    }
    if !collectionEnded {
      try await builder.endCollection(at: end)
      collectionEnded = true
    }
    guard try await builder.finishWorkout() != nil else { throw WorkoutError.saveFailed }
    // Apple's order: stop activity, await .stopped, end collection, save, then end session.
    session.end()
    self.session = nil
    self.builder = nil
    isActive = false
    isPaused = false
    recoveredNeedsFinish = false
  }

  private func waitForStopped(_ expected: HKWorkoutSession) async throws {
    if expected.state == .stopped || expected.state == .ended { return }
    try await withCheckedThrowingContinuation { continuation in
      stoppedContinuation = continuation
      stopTimeout?.cancel()
      stopTimeout = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        guard let self, self.session === expected, let continuation = self.stoppedContinuation
        else { return }
        self.stoppedContinuation = nil
        continuation.resume(throwing: WorkoutError.stopTimedOut)
      }
    }
  }

  /// A recovered HealthKit workout is explicitly ended, never silently attached to a new raw file.
  /// The old raw draft and human labels are recovered separately through the recording store.
  func recoverAfterCrash() async {
    guard session == nil, !recovering else { return }
    recovering = true
    defer { recovering = false }
    do {
      let recovered: HKWorkoutSession? = try await withCheckedThrowingContinuation { continuation in
        healthStore.recoverActiveWorkoutSession { session, error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume(returning: session)
          }
        }
      }
      guard session == nil, let recovered else { return }
      session = recovered
      builder = recovered.associatedWorkoutBuilder()
      recovered.delegate = self
      builder?.delegate = self
      startedAt = recovered.startDate
      isActive = true
      isPaused = recovered.state == .paused
      recoveredNeedsFinish = true
      onInterruption?(
        "An interrupted Health workout was recovered. End Session to save it, then recover the retained motion recording."
      )
    } catch {
      onInterruption?(
        "Health workout recovery failed. Your motion drafts remain on Watch. \(error.localizedDescription)"
      )
    }
  }

  nonisolated func workoutSession(
    _ workoutSession: HKWorkoutSession,
    didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date
  ) {
    Task { @MainActor in
      guard self.session === workoutSession else { return }
      self.isPaused = toState == .paused
      if toState == .stopped || toState == .ended {
        self.stopTimeout?.cancel()
        self.stopTimeout = nil
        let continuation = self.stoppedContinuation
        self.stoppedContinuation = nil
        continuation?.resume()
      }
      if toState == .ended, !self.ending {
        self.isActive = false
        self.onInterruption?(
          "The Health workout ended unexpectedly. Raw motion is retained for review.")
      }
    }
  }
  nonisolated func workoutSession(
    _ workoutSession: HKWorkoutSession, didFailWithError error: any Error
  ) {
    Task { @MainActor in
      guard self.session === workoutSession else { return }
      self.stopTimeout?.cancel()
      self.stopTimeout = nil
      let continuation = self.stoppedContinuation
      self.stoppedContinuation = nil
      continuation?.resume(throwing: error)
      if !self.ending { self.isActive = false }
      self.onInterruption?("Workout interrupted: \(error.localizedDescription)")
    }
  }
  nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
  nonisolated func workoutBuilder(
    _ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>
  ) {}

  enum WorkoutError: LocalizedError {
    case unavailable, denied, finishPending, recoveryPending, stopTimedOut, saveFailed
    var errorDescription: String? {
      switch self {
      case .unavailable: "HealthKit is unavailable on this device."
      case .denied: "Allow LIFTR to save workouts in Health permissions before recording."
      case .finishPending: "Finish the previous Health workout before starting another session."
      case .recoveryPending:
        "Checking for an interrupted Health workout. Wait a moment, then retry Start Session."
      case .stopTimedOut:
        "HealthKit has not stopped yet. Your motion is retained. Retry End Session."
      case .saveFailed:
        "HealthKit did not return a saved workout. Your motion is retained. Retry End Session."
      }
    }
  }
}
