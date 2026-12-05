import Combine
import CoreMotion
import Darwin
import Foundation
import LIFTRCore
import LIFTRMotion
import LIFTRPersistence
import LIFTRSync
import WatchKit

@MainActor
final class RecordingController: ObservableObject {
  enum Phase: Hashable { case ready, preparing, recording, review, saving, rest }
  @Published private(set) var phase: Phase = .ready
  @Published var selectedExercise: ExerciseDefinition?
  @Published var actualReps = 0
  @Published var weightKG = 0.0
  @Published var weightKnown = false
  @Published var equipmentVariant = ""
  @Published var pilotEnabled = true
  @Published private(set) var isContinuousRecording = false
  @Published private(set) var continuousCaptureStopped = false
  @Published private(set) var annotatedSetCount = 0
  @Published private(set) var labelsLockedForSaveRetry = false
  @Published var errorMessage: String?
  @Published private(set) var quality = MotionQuality()
  @Published private(set) var sessionStartedAt: Date?
  @Published private(set) var sessionStoppedAt: Date?
  @Published private(set) var recordingStartedAt: Date?
  @Published private(set) var restStartedAt: Date?
  @Published private(set) var savedCount = 0
  @Published private(set) var recentRecordings: [RecordingMetadata] = []
  @Published private(set) var pendingDraftCount = 0
  @Published private(set) var pendingProposal: ExperimentalProposal?
  @Published private(set) var activityState = "Waiting for movement"
  @Published private(set) var experimentalReps: Int?
  @Published private(set) var endingRequested = false
  @Published private(set) var walkingContext = "Walking context not yet available"
  let workout = WorkoutSessionController()
  let store: RecordingStore
  let transfer: RecordingTransfer
  private let recorder = DeviceMotionRecorder()
  private var metadata: RecordingMetadata?
  private var sessionID = UUID()
  private var pendingFinishedFile: URL?
  private var setStartTimestamp: TimeInterval?
  private var setEndTimestamp: TimeInterval?
  private var endTapTimestamp: TimeInterval?
  private var activeSetExercise: ExerciseDefinition?
  private var annotations: [SetAnnotation] = []
  private var pendingLabelEvent: SessionEvent?
  private var pendingEndEvent: SessionEvent?
  private var interruptionEvent: SessionEvent?
  private var annotationID = UUID()
  private var automaticReview = false
  private var sessionRegistered = false
  private var lastConfirmedExercise: ExerciseDefinition?
  private var lastConfirmedAt: TimeInterval?
  private var analysisDropped = 0
  private var acceptedEstimatedCount = false
  private var injectedLabelFailure = false
  private let draftDirectory: URL
  private lazy var analysis = LiveMotionPipeline {
    [weak self] recordingID, events, snapshot, dropped in
    Task { @MainActor in
      guard let self, self.metadata?.id == recordingID, !self.continuousCaptureStopped else {
        return
      }
      await self.receiveAnalysis(events, snapshot: snapshot, dropped: dropped)
    }
  }

  init() throws {
    let directory = try RecordingStore.defaultDirectory()
    #if DEBUG && targetEnvironment(simulator)
      try SimulatorTestSupport.prepare(directory: directory)
    #endif
    store = try RecordingStore(directory: directory)
    transfer = RecordingTransfer(store: store)
    draftDirectory = directory.deletingLastPathComponent().appendingPathComponent(
      "Drafts", isDirectory: true)
    if let previous = UserDefaults.standard.string(forKey: "liftr.lastExercise") {
      selectedExercise = ExerciseLibrary.find(id: previous)
      if let weight = UserDefaults.standard.dictionary(forKey: "liftr.exerciseWeights")?[previous]
        as? Double,
        weight.isFinite, weight >= 0
      {
        weightKG = weight
        weightKnown = true
      }
    }
    #if DEBUG && targetEnvironment(simulator)
      if SimulatorTestSupport.enabled { selectedExercise = nil }
    #endif
    let analysis = self.analysis
    recorder.onAcceptedSample = { recordingID, sample in
      // No main-actor hop at the sensor rate. The mailbox coalesces bounded analysis work.
      analysis.accept(recordingID: recordingID, sample: sample)
    }
    recorder.onUpdate = { [weak self] recordingID, quality in
      Task { @MainActor in
        guard let self, self.metadata?.id == recordingID, !self.continuousCaptureStopped,
          quality.sampleCount >= self.quality.sampleCount
        else { return }
        self.quality = quality
      }
    }
    recorder.onActivityContext = { [weak self] recordingID, isWalking, note, timestamp in
      analysis.setWalking(
        recordingID: recordingID, isWalking: isWalking ?? false, timestamp: timestamp)
      Task { @MainActor in
        guard let self, self.metadata?.id == recordingID, !self.continuousCaptureStopped else {
          return
        }
        self.walkingContext = note
        if self.sessionRegistered {
          try? await self.append(
            kind: .note, origin: "systemActivityContext", timestamp: timestamp, note: note)
        }
      }
    }
    recorder.onFailure = { [weak self] recordingID, message in
      Task { @MainActor in
        guard self?.metadata?.id == recordingID else { return }
        self?.interrupt(message)
      }
    }
    workout.onInterruption = { [weak self] message in self?.interrupt(message) }
    transfer.activate()
    Task { await refreshRecordings() }
  }

  func startSession() async {
    guard metadata == nil, phase == .ready || phase == .rest else { return }
    guard !workout.isActive else {
      errorMessage = "Finish the previous Health workout with End Session before starting another."
      return
    }
    phase = .preparing
    errorMessage = nil
    var startedWorkout = false
    do {
      try await workout.start()
      startedWorkout = true
      sessionID = UUID()
      lastConfirmedExercise = nil
      lastConfirmedAt = nil
      let device = WKInterfaceDevice.current()
      let anchor = ProcessInfo.processInfo.systemUptime
      let wall = Date()
      var machine = utsname()
      uname(&machine)
      var hardware = withUnsafeBytes(of: &machine.machine) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
      var participant = Self.participantID()
      var wrist = device.wristLocation == .left ? "left" : "right"
      var synthetic = false
      #if DEBUG && targetEnvironment(simulator)
        if SimulatorTestSupport.enabled {
          hardware = "synthetic-ui-test"
          participant = "synthetic-ui-test-never-train"
          wrist = "synthetic"
          synthetic = true
        }
      #endif
      var info = SessionInformation(
        startedMonotonicTimestamp: anchor,
        appVersion: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
          as? String ?? "unknown")
          + " ("
          + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")
          + ")",
        detectorVersion: pilotEnabled ? ExperimentalActivityDetector.version : nil,
        pilotEnabled: pilotEnabled, synthetic: synthetic)
      info.crownOrientation = device.crownOrientation == .left ? "left" : "right"
      info.detectorConfiguration =
        pilotEnabled ? ExperimentalActivityDetector.defaultParameterSnapshot : nil
      info.sensorAvailability = [
        "deviceMotion": synthetic ? "synthetic" : "requested",
        "gyroAccelerationGravityQuaternion": synthetic ? "synthetic" : "CMDeviceMotion",
        "walkingContext": CMMotionActivityManager.isActivityAvailable()
          ? "optional system context" : "unavailable",
        "heartRate": "not collected by LIFTR", "relativeAltitude": "not collected",
      ]
      let new = RecordingMetadata(
        participantID: participant, sessionID: sessionID,
        startedAt: wall, watchWrist: wrist, watchModel: hardware,
        watchOSVersion: device.systemVersion,
        schemaVersion: 2, taxonomyVersion: ExerciseLibrary.taxonomyVersion, mode: .continuous,
        sessionInfo: info)
      metadata = new
      sessionStartedAt = wall
      sessionStoppedAt = nil
      annotations = []
      annotatedSetCount = 0
      quality = .init()
      analysisDropped = 0
      continuousCaptureStopped = false
      pendingFinishedFile = nil
      pendingEndEvent = nil
      interruptionEvent = nil
      if pilotEnabled { analysis.start(recordingID: new.id) }
      try recorder.start(directory: draftDirectory, metadata: new)
      try await store.registerRecording(new)
      sessionRegistered = true
      try await append(
        kind: .sessionStarted, origin: "manual", timestamp: anchor,
        note: "Continuous raw capture. Unmarked time is unknown. Experimental prompts need review.")
      isContinuousRecording = true
      restStartedAt = wall
      phase = .rest
    } catch {
      if let metadata { analysis.stop(recordingID: metadata.id) }
      recorder.preserveDraft()
      metadata = nil
      sessionRegistered = false
      isContinuousRecording = false
      if startedWorkout { try? await workout.finish() }
      phase = .ready
      errorMessage =
        "Session could not start. Any draft remains on Watch. \(error.localizedDescription)"
      await refreshRecordings()
    }
  }

  func selectExercise(_ exercise: ExerciseDefinition) {
    selectedExercise = exercise
    equipmentVariant = ""
    let remembered =
      UserDefaults.standard.dictionary(forKey: "liftr.exerciseWeights")?[exercise.id] as? Double
    weightKnown = remembered.map { $0.isFinite && $0 >= 0 } ?? false
    weightKG = weightKnown ? (remembered ?? 0) : 0
    lastConfirmedExercise = nil
    lastConfirmedAt = nil
    if metadata != nil {
      Task {
        try? await append(
          kind: .exerciseContextChanged, origin: "manualSelection",
          timestamp: ProcessInfo.processInfo.systemUptime, exerciseID: exercise.id,
          note: "Manual context, not an automatic exercise prediction.")
      }
    }
  }

  func startSet() async {
    guard phase == .rest, isContinuousRecording, !continuousCaptureStopped else { return }
    guard let selectedExercise else {
      errorMessage = "Choose an exercise before marking a set."
      return
    }
    let tap = ProcessInfo.processInfo.systemUptime
    guard let recordingID = metadata?.id else { return }
    phase = .preparing
    do {
      try await append(
        kind: .manualSetStarted, origin: "manualTap", timestamp: tap,
        exerciseID: selectedExercise.id,
        note: "User start marker. It is not a verified first-rep boundary.")
      guard metadata?.id == recordingID, !continuousCaptureStopped else { return }
      setStartTimestamp = tap
      setEndTimestamp = nil
      endTapTimestamp = nil
      activeSetExercise = selectedExercise
      actualReps = 0
      pendingLabelEvent = nil
      labelsLockedForSaveRetry = false
      annotationID = UUID()
      automaticReview = false
      recordingStartedAt = Date()
      phase = .recording
    } catch {
      guard metadata?.id == recordingID else { return }
      phase = .rest
      errorMessage =
        "Start marker could not be saved. Raw capture continues. \(error.localizedDescription)"
    }
  }

  func endSet() {
    guard phase == .recording else { return }
    quality = recorder.snapshot()
    endTapTimestamp = ProcessInfo.processInfo.systemUptime
    setEndTimestamp = quality.lastTimestamp.map { min($0, endTapTimestamp!) }
    automaticReview = false
    actualReps = 0
    annotationID = UUID()
    phase = .review
  }

  var reviewEstimatedReps: Int? {
    guard let proposal = pendingProposal else { return nil }
    if let start = setStartTimestamp, start > proposal.startTimestamp + 0.25 { return nil }
    return proposal.estimatedReps
  }
  func useEstimatedReps() {
    guard !labelsLockedForSaveRetry, let estimate = reviewEstimatedReps, estimate > 0 else {
      return
    }
    actualReps = estimate
    acceptedEstimatedCount = true
  }

  func enterActualReps(_ reps: Int) {
    actualReps = reps
    acceptedEstimatedCount = false
  }
  func enterWeight(_ weight: Double?) {
    guard !labelsLockedForSaveRetry else { return }
    weightKnown = weight.map { $0.isFinite && $0 >= 0 } ?? false
    weightKG = weightKnown ? (weight ?? 0) : 0
    if let selectedExercise, weightKnown {
      var values = UserDefaults.standard.dictionary(forKey: "liftr.exerciseWeights") ?? [:]
      values[selectedExercise.id] = weightKG
      UserDefaults.standard.set(values, forKey: "liftr.exerciseWeights")
    }
  }

  func saveSet(unknownReps: Bool = false) async {
    guard phase == .review, let metadata, let exercise = selectedExercise ?? activeSetExercise
    else { return }
    guard unknownReps || actualReps > 0 || pendingLabelEvent != nil else { return }
    phase = .saving
    errorMessage = nil
    do {
      if pendingLabelEvent == nil {
        quality = recorder.snapshot()
        guard let first = quality.firstTimestamp, let last = quality.lastTimestamp,
          let requestedStart = setStartTimestamp ?? pendingProposal?.startTimestamp,
          let requestedEnd = setEndTimestamp ?? pendingProposal?.endTimestamp
        else { throw LabelError.noSamples }
        let start = max(first, requestedStart)
        let end = min(last, requestedEnd)
        guard end > start else { throw LabelError.noSamples }
        let annotation = SetAnnotation(
          id: annotationID, exerciseID: exercise.id,
          startTimestamp: start, endTimestamp: end, actualReps: unknownReps ? nil : actualReps,
          weightKG: weightKnown ? weightKG : nil,
          equipment: equipmentVariant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? exercise.equipment : equipmentVariant,
          boundarySource: automaticReview ? .estimatedConfirmed : .manualTap,
          startTapTimestamp: setStartTimestamp, endTapTimestamp: endTapTimestamp,
          confirmedAt: Date(), proposalID: pendingProposal?.id,
          repCountSource: unknownReps
            ? .unknown : (acceptedEstimatedCount ? .acceptedEstimate : .humanEntered))
        pendingLabelEvent = SessionEvent(
          recordingID: metadata.id, sessionID: sessionID,
          monotonicTimestamp: ProcessInfo.processInfo.systemUptime,
          kind: automaticReview ? .proposalConfirmed : .manualSetEnded,
          origin: automaticReview ? "humanConfirmedExperimentalProposal" : "humanManualLabel",
          annotation: annotation, proposal: pendingProposal, exerciseID: exercise.id,
          note:
            "Human exercise/set label. Reps \(unknownReps ? "unknown" : "explicitly confirmed"). Estimated boundary remains separate from tap and response times."
        )
        labelsLockedForSaveRetry = true
      }
      guard let event = pendingLabelEvent, let annotation = event.annotation else {
        throw LabelError.noSamples
      }
      // The same event/annotation IDs are retried. A checkpoint failure cannot alter an already-durable label.
      #if DEBUG && targetEnvironment(simulator)
        if SimulatorTestSupport.enabled,
          ProcessInfo.processInfo.environment["LIFTR_UI_TEST_LABEL_FAILURE_ONCE"] == "1",
          !injectedLabelFailure
        {
          injectedLabelFailure = true
          throw LabelError.syntheticPersistenceFailure
        }
      #endif
      try await store.appendEvent(event)
      guard self.metadata?.id == metadata.id else { return }
      let next = annotations.filter { $0.id != annotation.id } + [annotation]
      try recorder.checkpoint(annotations: next)
      annotations = next
      annotatedSetCount = next.count
      savedCount += 1
      lastConfirmedExercise = exercise
      lastConfirmedAt = event.monotonicTimestamp
      UserDefaults.standard.set(exercise.id, forKey: "liftr.lastExercise")
      if let pendingProposal {
        analysis.resolve(
          recordingID: metadata.id, proposalID: pendingProposal.id, stillExercising: false)
      }
      clearSetReview()
      restStartedAt = wallDate(for: annotation.endTimestamp)
      phase = .rest
      if endingRequested { await finishWorkout() }
    } catch {
      guard self.metadata?.id == metadata.id else { return }
      phase = .review
      errorMessage =
        "Label save failed. Raw motion is retained. Retry the same label. \(error.localizedDescription)"
    }
  }

  func stillExercising() async {
    guard phase == .review, !labelsLockedForSaveRetry, let metadata else { return }
    guard !continuousCaptureStopped else {
      errorMessage =
        "Capture has stopped. Save this label or leave it unlabelled, then End Session."
      return
    }
    phase = .saving
    if let pendingProposal {
      do {
        try await append(
          kind: .proposalContinued, origin: "humanStillExercising",
          timestamp: ProcessInfo.processInfo.systemUptime, relatedProposalID: pendingProposal.id,
          note:
            "Prompt dismissed. Manual start remains; suppress another prompt until fresh exercise-cycle evidence."
        )
      } catch {
        guard self.metadata?.id == metadata.id else { return }
        phase = .review
        errorMessage =
          "Response could not be saved. Raw capture continues. \(error.localizedDescription)"
        return
      }
      guard self.metadata?.id == metadata.id, !continuousCaptureStopped else { return }
      analysis.resolve(
        recordingID: metadata.id, proposalID: pendingProposal.id, stillExercising: true)
    }
    pendingProposal = nil
    setEndTimestamp = nil
    endTapTimestamp = nil
    automaticReview = false
    endingRequested = false
    phase = setStartTimestamp == nil ? .rest : .recording
  }

  func leaveIntervalUnlabelled() async {
    guard phase == .review, !labelsLockedForSaveRetry, let metadata else { return }
    phase = .saving
    do {
      try await append(
        kind: pendingProposal == nil ? .note : .proposalRejected, origin: "humanRejected",
        timestamp: ProcessInfo.processInfo.systemUptime, proposal: pendingProposal,
        relatedProposalID: pendingProposal?.id,
        note:
          "User left this interval unlabelled. Do not use it as a confirmed exercise or negative example."
      )
      guard self.metadata?.id == metadata.id else { return }
      if let pendingProposal {
        analysis.resolve(
          recordingID: metadata.id, proposalID: pendingProposal.id, stillExercising: false)
      }
      clearSetReview()
      restStartedAt = Date()
      phase = .rest
      if endingRequested { await finishWorkout() }
    } catch {
      guard self.metadata?.id == metadata.id else { return }
      phase = .review
      errorMessage =
        "Response could not be saved. Raw capture continues. \(error.localizedDescription)"
    }
  }

  func stopCaptureForLabelRetry() async {
    guard labelsLockedForSaveRetry, let metadata, !continuousCaptureStopped else { return }
    quality = recorder.stop()
    analysis.stop(recordingID: metadata.id)
    continuousCaptureStopped = true
    sessionStoppedAt = Date()
    self.metadata?.endedAt = sessionStoppedAt
    self.metadata?.status = .interrupted
    self.metadata?.sessionInfo?.endedMonotonicTimestamp = quality.lastTimestamp
    endingRequested = true
    do { try await workout.finish() } catch {
      errorMessage =
        "Raw capture stopped and is retained. Health finish needs retry. \(error.localizedDescription)"
    }
  }

  func keepInterruptedDraft() { Task { await leaveIntervalUnlabelled() } }

  func finishWorkout() async {
    guard phase != .preparing && phase != .saving else { return }
    if phase == .recording {
      endingRequested = true
      endSet()
      return
    }
    if phase == .review {
      endingRequested = true
      return
    }
    phase = .preparing
    errorMessage = nil
    do {
      if var metadata {
        if !continuousCaptureStopped {
          quality = recorder.stop()
          analysis.stop(recordingID: metadata.id)
          continuousCaptureStopped = true
          metadata.endedAt = Date()
          sessionStoppedAt = metadata.endedAt
          metadata.sessionInfo?.endedMonotonicTimestamp = quality.lastTimestamp
          self.metadata = metadata
        }
        if let interruptionEvent { try await store.appendEvent(interruptionEvent) }
        if pendingEndEvent == nil {
          pendingEndEvent = SessionEvent(
            recordingID: metadata.id, sessionID: sessionID,
            monotonicTimestamp: quality.lastTimestamp, kind: .sessionEnded, origin: "manual",
            note: "Raw capture stopped by user. Unmarked time remains unknown.")
        }
        if let pendingEndEvent { try await store.appendEvent(pendingEndEvent) }
        if quality.sampleCount > 1 {
          let source: URL
          if let pendingFinishedFile {
            source = pendingFinishedFile
          } else {
            source = try recorder.finish(metadata: metadata, annotations: annotations)
            pendingFinishedFile = source
          }
          let destination = try await store.importFile(at: source, metadata: metadata)
          transfer.enqueue(fileURL: destination, recordingID: metadata.id)
          await transfer.enqueueJournal(recordingID: metadata.id)
          if source != destination { try? FileManager.default.removeItem(at: source) }
        } else {
          recorder.preserveDraft()
        }
        self.metadata = nil
        pendingFinishedFile = nil
        pendingEndEvent = nil
        isContinuousRecording = false
        sessionRegistered = false
      }
      try await workout.finish()
      sessionStartedAt = nil
      endingRequested = false
      clearSetReview()
      phase = .ready
      lastConfirmedExercise = nil
      lastConfirmedAt = nil
      await refreshRecordings()
    } catch {
      phase = .rest
      errorMessage =
        "Session finish needs retry. Raw motion and saved labels remain on Watch. Retry End Session. \(error.localizedDescription)"
    }
  }

  private func clearSetReview() {
    setStartTimestamp = nil
    setEndTimestamp = nil
    endTapTimestamp = nil
    activeSetExercise = nil
    pendingProposal = nil
    pendingLabelEvent = nil
    labelsLockedForSaveRetry = false
    automaticReview = false
    actualReps = 0
    acceptedEstimatedCount = false
  }

  private func append(
    kind: SessionEventKind, origin: String, timestamp: TimeInterval?,
    annotation: SetAnnotation? = nil, proposal: ExperimentalProposal? = nil,
    exerciseID: String? = nil, relatedProposalID: UUID? = nil, note: String? = nil
  ) async throws {
    guard let metadata, !continuousCaptureStopped || origin == "humanRejected" else { return }
    let event = SessionEvent(
      recordingID: metadata.id, sessionID: sessionID,
      monotonicTimestamp: timestamp, kind: kind, origin: origin, annotation: annotation,
      proposal: proposal, exerciseID: exerciseID, note: note, relatedProposalID: relatedProposalID)
    try await store.appendEvent(event)
  }
  func deleteSavedRecording(id: UUID) async {
    guard metadata?.id != id, recentRecordings.contains(where: { $0.id == id }) else {
      errorMessage = "An active recording or unfinished draft cannot be deleted here."
      return
    }
    transfer.cancelPending(recordingID: id)
    do {
      try await store.delete(id: id)
      await refreshRecordings()
    } catch {
      errorMessage = "The Watch copy could not be deleted: \(error.localizedDescription)"
    }
  }

  func retryTransfers() async {
    for recording in recentRecordings { await transfer.enqueueJournal(recordingID: recording.id) }
    await transfer.retryPending()
  }

  func recoverDrafts() async {
    guard phase == .ready || phase == .rest, !isContinuousRecording, metadata == nil else { return }
    phase = .preparing
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: draftDirectory, includingPropertiesForKeys: nil)) ?? []
    var recoveredCount = 0
    var failures = 0
    var finalizedIDs = Set<UUID>()
    for completed in files where completed.lastPathComponent.hasSuffix(".liftr.json") {
      do {
        let recovered = try await store.recoverFinalizedDraft(at: completed)
        transfer.enqueue(fileURL: recovered.fileURL, recordingID: recovered.metadata.id)
        await transfer.enqueueJournal(recordingID: recovered.metadata.id)
        finalizedIDs.insert(recovered.metadata.id)
        try DraftRecovery.removeStaleSidecars(
          recordingID: recovered.metadata.id, directory: draftDirectory)
        if completed != recovered.fileURL { try FileManager.default.removeItem(at: completed) }
        recoveredCount += 1
      } catch { failures += 1 }
    }
    for metadataURL in files where metadataURL.lastPathComponent.hasSuffix(".draft.json") {
      let stem = metadataURL.deletingPathExtension().deletingPathExtension().lastPathComponent
      if let id = UUID(uuidString: stem), finalizedIDs.contains(id) { continue }
      let output = draftDirectory.appendingPathComponent(
        "Recovery-" + UUID().uuidString, isDirectory: true)
      do {
        let recovered = try await Task.detached(priority: .utility) {
          try DraftRecovery.recover(metadataURL: metadataURL, outputDirectory: output)
        }.value
        let destination = try await store.importFile(
          at: recovered.fileURL, metadata: recovered.metadata)
        transfer.enqueue(fileURL: destination, recordingID: recovered.metadata.id)
        await transfer.enqueueJournal(recordingID: recovered.metadata.id)
        let partial = metadataURL.deletingPathExtension().deletingPathExtension()
          .appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partial)
        try? FileManager.default.removeItem(at: metadataURL)
        try? FileManager.default.removeItem(
          at: metadataURL.deletingPathExtension().deletingPathExtension().appendingPathExtension(
            "annotations.json"))
        try? FileManager.default.removeItem(at: output)
        recoveredCount += 1
      } catch {
        try? FileManager.default.removeItem(at: output)
        failures += 1
      }
    }
    phase = .rest
    restStartedAt = restStartedAt ?? Date()
    await refreshRecordings()
    errorMessage =
      "Recovered \(recoveredCount) saved or interrupted recording(s). \(failures > 0 ? "\(failures) draft(s) could not be recovered and remain on Watch." : "Review labels on iPhone.")"
  }

  func refreshRecordings() async {
    let warnings = await store.takePersistenceWarnings()
    if !warnings.isEmpty { errorMessage = warnings.joined(separator: " ") }
    do { recentRecordings = try await store.list() } catch {
      errorMessage = "Recording list could not be loaded: \(error.localizedDescription)"
    }
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: draftDirectory, includingPropertiesForKeys: nil)) ?? []
    pendingDraftCount =
      files.filter {
        $0.pathExtension == "partial" || $0.lastPathComponent.hasSuffix(".liftr.json")
      }.count
  }

  private func interrupt(_ message: String) {
    if let metadata, !continuousCaptureStopped {
      quality = recorder.stop()
      analysis.stop(recordingID: metadata.id)
      self.metadata?.endedAt = Date()
      sessionStoppedAt = self.metadata?.endedAt
      self.metadata?.status = .interrupted
      self.metadata?.sessionInfo?.endedMonotonicTimestamp = quality.lastTimestamp
      continuousCaptureStopped = true
      if phase == .recording {
        setEndTimestamp = quality.lastTimestamp
        phase = .review
      } else if phase == .preparing {
        phase = .rest
      }
      let event = SessionEvent(
        recordingID: metadata.id, sessionID: metadata.sessionID,
        monotonicTimestamp: quality.lastTimestamp, kind: .note, origin: "interruption",
        note: message)
      interruptionEvent = event
      Task { try? await store.appendEvent(event) }
    }
    errorMessage = message
  }

  private func receiveAnalysis(
    _ events: [ExperimentalActivityDetector.Event],
    snapshot: ExperimentalActivityDetector.Snapshot, dropped: Int
  ) async {
    guard let metadata, pilotEnabled, sessionRegistered else { return }
    experimentalReps = snapshot.estimatedReps
    activityState =
      switch snapshot.state {
      case .resting: "Waiting for movement"
      case .possibleActivity: "Possible activity"
      case .active: "Repetitive motion"
      case .possibleEnd: "Waiting for set end"
      case .awaitingReview: "Possible set"
      }
    if dropped > analysisDropped {
      analysisDropped = dropped
      try? await append(
        kind: .note, origin: "analysisBackpressure", timestamp: snapshot.lastSampleTimestamp,
        note:
          "\(dropped) analysis samples skipped. Raw capture continues; automatic count continuity invalidated."
      )
      guard self.metadata?.id == metadata.id, !continuousCaptureStopped else { return }
      if automaticReview && !labelsLockedForSaveRetry {
        pendingProposal = nil
        phase = setStartTimestamp == nil ? .rest : .recording
      }
    }
    for event in events {
      guard self.metadata?.id == metadata.id, !continuousCaptureStopped else { break }
      switch event {
      case .proposed(let candidate):
        var proposal = ExperimentalProposal(
          id: candidate.id, startTimestamp: candidate.startTimestamp,
          endTimestamp: candidate.endTimestamp, estimatedReps: candidate.estimatedReps,
          methodVersion: ExperimentalActivityDetector.version,
          evidence: candidate.evidence.rawValue + "; "
            + candidate.limitations.joined(separator: " "),
          lowMotion: candidate.evidence == .lowMotionPeriodicity)
        if candidate.proposedAtTimestamp - (lastConfirmedAt ?? -.infinity) >= 600 {
          lastConfirmedExercise = nil
          lastConfirmedAt = nil
        }
        if let activeSetExercise {
          proposal.candidateExerciseIDs = [activeSetExercise.id]
          proposal.candidateProvenance = .manualContext
        } else if let lastConfirmedExercise {
          proposal.candidateExerciseIDs = [lastConfirmedExercise.id]
          proposal.candidateProvenance = .confirmedContext
        } else {
          proposal.candidateProvenance = .unknown
        }
        do {
          try await append(
            kind: .proposalCreated, origin: "independentMotionDetector",
            timestamp: candidate.proposedAtTimestamp, proposal: proposal,
            note:
              "Estimated motion boundaries and count, not human labels. Candidate exercise names, if any, come only from disclosed context."
          )
        } catch {
          guard self.metadata?.id == metadata.id, !continuousCaptureStopped else { continue }
          errorMessage =
            "A proposal could not be journalled. Raw capture continues. \(error.localizedDescription)"
          continue
        }
        guard self.metadata?.id == metadata.id, !continuousCaptureStopped else { continue }
        if ProposalReviewPolicy.overlapsSavedLabel(
          startTimestamp: candidate.startTimestamp, endTimestamp: candidate.endTimestamp,
          annotations: annotations)
        {
          try? await append(
            kind: .proposalCancelled, origin: "policyCoveredByHumanLabel",
            timestamp: candidate.proposedAtTimestamp, relatedProposalID: candidate.id,
            note:
              "Independent candidate overlaps an already-saved human set interval and was not presented again. Original proposal remains evidence; this is not a human rejection or a negative label."
          )
          analysis.resolve(
            recordingID: metadata.id, proposalID: candidate.id, stillExercising: false)
          continue
        }
        let recentLegContext =
          lastConfirmedExercise?.id.hasPrefix("seated_leg_") == true
          && candidate.proposedAtTimestamp - (lastConfirmedAt ?? -.infinity) < 600
        if candidate.evidence == .lowMotionPeriodicity && setStartTimestamp == nil
          && !recentLegContext
        {
          try? await append(
            kind: .proposalCancelled, origin: "policySuppressedInsufficientContext",
            timestamp: candidate.proposedAtTimestamp, relatedProposalID: candidate.id,
            note:
              "Low-motion candidate was not presented. No manual set or recent confirmed leg context. This is not a human rejection or a negative label."
          )
          analysis.resolve(
            recordingID: metadata.id, proposalID: candidate.id, stillExercising: false)
          continue
        }
        if let manualStart = setStartTimestamp, candidate.endTimestamp <= manualStart {
          try? await append(
            kind: .proposalCancelled, origin: "policyPredatesManualMarker",
            timestamp: candidate.proposedAtTimestamp, relatedProposalID: candidate.id,
            note:
              "Old candidate ended before the current manual start marker. Do not attach it to the new set."
          )
          analysis.resolve(
            recordingID: metadata.id, proposalID: candidate.id, stillExercising: false)
          continue
        }
        guard phase == .rest || phase == .recording else {
          try? await append(
            kind: .proposalCancelled, origin: "policySuppressedDuringReview",
            timestamp: candidate.proposedAtTimestamp, relatedProposalID: candidate.id,
            note:
              "Candidate was not presented while another label was being reviewed. Raw evidence remains; no human negative label."
          )
          analysis.resolve(
            recordingID: metadata.id, proposalID: candidate.id, stillExercising: false)
          continue
        }
        pendingProposal = proposal
        automaticReview = true
        annotationID = UUID()
        setEndTimestamp = candidate.endTimestamp
        actualReps = 0
        if selectedExercise == nil, let id = proposal.candidateExerciseIDs.first {
          selectedExercise = ExerciseLibrary.find(id: id)
        }
        phase = .review
        WKInterfaceDevice.current().play(.notification)
      case .cancelled(let id, let time), .superseded(let id, let time):
        try? await append(
          kind: .proposalCancelled, origin: "detectorProposalCancelled", timestamp: time,
          relatedProposalID: id,
          note:
            "Superseded by resumed/new motion or walking context. Original proposal remains in journal. This is not a human rejection or negative label."
        )
        guard self.metadata?.id == metadata.id, !continuousCaptureStopped else { continue }
        if pendingProposal?.id == id, automaticReview, !labelsLockedForSaveRetry, actualReps == 0 {
          pendingProposal = nil
          setEndTimestamp = nil
          phase = setStartTimestamp == nil ? .rest : .recording
        }
      case .sampleGap(let time):
        try? await append(
          kind: .note, origin: "sensorGap", timestamp: time,
          note:
            "Sensor gap invalidated automatic episode continuity. No repetitions are inferred across missing samples."
        )
        guard self.metadata?.id == metadata.id, !continuousCaptureStopped else { continue }
        if automaticReview && !labelsLockedForSaveRetry {
          pendingProposal = nil
          phase = setStartTimestamp == nil ? .rest : .recording
        }
      case .walkingContextChanged(let isWalking, let time):
        try? await append(
          kind: .note, origin: "systemWalkingVeto", timestamp: time,
          note: isWalking
            ? "High-confidence system walking/running suppresses automatic set proposals. Manual labels and raw capture continue."
            : "System walking veto cleared. This does not prove exercise.")
      case .stateChanged: break
      }
    }
  }
  private func wallDate(for monotonic: TimeInterval) -> Date {
    guard let metadata, let anchor = metadata.sessionInfo?.startedMonotonicTimestamp else {
      return Date()
    }
    return metadata.startedAt.addingTimeInterval(max(0, monotonic - anchor))
  }

  func handleWorkoutRecovery() async { await workout.recoverAfterCrash() }

  private static func participantID() -> String {
    let key = "liftr.participantID"
    if let existing = UserDefaults.standard.string(forKey: key) { return existing }
    let id = UUID().uuidString
    UserDefaults.standard.set(id, forKey: key)
    return id
  }
  private enum LabelError: LocalizedError {
    case noSamples, syntheticPersistenceFailure
    var errorDescription: String? {
      switch self {
      case .noSamples:
        "No distinct sensor interval is available for this label. Raw motion stays retained."
      case .syntheticPersistenceFailure: "Synthetic UI-test label persistence failure."
      }
    }
  }
}
