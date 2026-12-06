import Combine
import Foundation
import LIFTRCore
import LIFTRPersistence
import LIFTRSync

struct PhoneSet: Identifiable {
  let recordingID: UUID
  let annotation: SetAnnotation
  let original: SetAnnotation?
  let corrections: [SessionEvent]
  let firstTimestamp: TimeInterval?
  var id: UUID { annotation.id }
}
struct PhoneSuggestion: Identifiable {
  let recordingID: UUID
  let proposal: ExperimentalProposal
  let decision: SessionEventKind?
  let firstTimestamp: TimeInterval?
  let overlapsSavedLabel: Bool
  var id: UUID { proposal.id }
  var isConfirmed: Bool { decision == .proposalConfirmed }
  var isRejected: Bool { decision == .proposalRejected }
  var canReview: Bool { decision == nil && !overlapsSavedLabel }
  var status: String {
    switch decision {
    case .proposalConfirmed: return "Reviewed"
    case .proposalRejected: return "Not a set"
    case .proposalCancelled: return "Cancelled after movement resumed"
    case .proposalContinued: return "Still exercising"
    default: return overlapsSavedLabel ? "Covered by your saved label" : "Needs your review"
    }
  }
}
struct PhoneSessionDetail {
  let recordings: [RecordingPreview]
  let sets: [PhoneSet]
  let suggestions: [PhoneSuggestion]
  let events: [SessionEvent]
}

@MainActor
final class PhoneLibrary: ObservableObject {
  @Published private(set) var sessions: [SessionSummary] = []
  @Published private(set) var readySessionIDs: Set<UUID> = []
  @Published private(set) var recordings: [RecordingMetadata] = []
  @Published private(set) var reviews: [String: [RecordingReview]] = [:]
  @Published private(set) var syncStatus = "Connecting to Apple Watch"
  @Published private(set) var receivedCount = 0
  @Published private(set) var isLoading = false
  @Published private(set) var damagedRecordingCount = 0
  @Published var errorMessage: String?
  private var store: RecordingStore?
  private var transfer: RecordingTransfer?
  private var statusSubscription: AnyCancellable?
  private var receivedSubscription: AnyCancellable?
  private var refreshGeneration = 0
  #if DEBUG && targetEnvironment(simulator)
    private var didPrepareFixtures = false
    private var fixtureTask: Task<Void, Error>?
  #endif

  init() {
    do {
      let directory = try RecordingStore.defaultDirectory()
      #if DEBUG && targetEnvironment(simulator)
        try SimulatorTestSupport.prepare(directory: directory)
        try Self.prepareLegacyPhoneFixture(directory: directory)
      #endif
      let store = try RecordingStore(directory: directory)
      self.store = store
      let transfer = RecordingTransfer(store: store)
      self.transfer = transfer
      statusSubscription = transfer.$status.sink { [weak self] in self?.syncStatus = $0 }
      receivedSubscription = transfer.$receivedCount.sink { [weak self] in self?.receivedCount = $0
      }
      transfer.onReceive = { [weak self] in Task { await self?.refresh() } }
      transfer.activate()
    } catch { errorMessage = "Could not open local sessions: \(error.localizedDescription)" }
  }

  func refresh() async {
    guard let store else { return }
    refreshGeneration += 1
    let generation = refreshGeneration
    isLoading = true
    defer { if generation == refreshGeneration { isLoading = false } }
    do {
      #if DEBUG && targetEnvironment(simulator)
        if fixtureTask == nil {
          fixtureTask = Task { try await self.preparePhoneFixturesIfNeeded(store: store) }
        }
        try await fixtureTask?.value
      #endif
      let newSessions = try await store.sessions()
      var readyIDs = Set<UUID>()
      for session in newSessions {
        if try await store.isSessionComplete(id: session.id) { readyIDs.insert(session.id) }
      }
      let newRecordings = try await store.list()
      let newReviews = try await store.loadReviews()
      let warnings = await store.takePersistenceWarnings()
      let damaged = await store.damagedRecordingCount
      guard generation == refreshGeneration else { return }
      sessions = newSessions
      recordings = newRecordings
      reviews = newReviews
      readySessionIDs = readyIDs
      damagedRecordingCount = damaged
      if !warnings.isEmpty { errorMessage = warnings.joined(separator: " ") }
    } catch {
      if generation == refreshGeneration {
        errorMessage = "Could not load sessions: \(error.localizedDescription)"
      }
    }
  }
  func refreshConnection() async {
    await transfer?.retryPending()
    await refresh()
  }
  func session(_ id: UUID) -> SessionSummary? { sessions.first { $0.id == id } }
  func canReview(_ id: UUID) async throws -> Bool {
    guard let store else { throw LibraryError.unavailable }
    return try await store.isSessionComplete(id: id)
  }

  /// Only bounded previews cross to the main actor. Raw motion stays in the store.
  func detail(for sessionID: UUID) async throws -> PhoneSessionDetail {
    guard let store, let summary = session(sessionID) else { throw LibraryError.unavailable }
    let events = try await store.sessionEvents(sessionID: sessionID)
    let maximumPoints = max(24, min(400, 800 / max(1, summary.recordingIDs.count)))
    var previews: [RecordingPreview] = []
    var sets: [PhoneSet] = []
    var suggestions: [PhoneSuggestion] = []
    for id in summary.recordingIDs {
      let preview = try await store.loadPreview(id: id, maxPoints: maximumPoints)
      previews.append(preview)
      let effective = try await store.effectiveAnnotations(recordingID: id)
      let localEvents = events.filter { $0.recordingID == id }
      for annotation in effective {
        sets.append(
          .init(
            recordingID: id, annotation: annotation,
            original: preview.annotations.first { $0.id == annotation.id },
            corrections: localEvents.filter {
              $0.kind == .annotationCorrected && $0.annotation?.id == annotation.id
            },
            firstTimestamp: preview.firstTimestamp))
      }
      var seen = Set<UUID>()
      for event in localEvents where event.kind == .proposalCreated {
        guard let proposal = event.proposal, seen.insert(proposal.id).inserted else { continue }
        let decisions = localEvents.filter {
          [.proposalConfirmed, .proposalRejected, .proposalCancelled, .proposalContinued].contains(
            $0.kind)
            && ($0.relatedProposalID == proposal.id || $0.proposal?.id == proposal.id
              || $0.annotation?.proposalID == proposal.id)
        }
        let overlap = effective.contains {
          $0.proposalID != proposal.id
            && max($0.startTimestamp, proposal.startTimestamp)
              < min($0.endTimestamp, proposal.endTimestamp)
        }
        suggestions.append(
          .init(
            recordingID: id, proposal: proposal,
            decision: decisions.last?.kind, firstTimestamp: preview.firstTimestamp,
            overlapsSavedLabel: overlap))
      }
    }
    return .init(
      recordings: previews.sorted { $0.metadata.startedAt < $1.metadata.startedAt },
      sets: sets.sorted { $0.annotation.startTimestamp < $1.annotation.startTimestamp },
      suggestions: suggestions.sorted { $0.proposal.startTimestamp < $1.proposal.startTimestamp },
      events: events)
  }

  func renameSession(_ id: UUID, title: String) async throws {
    guard let store else { throw LibraryError.unavailable }
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.count <= 120 else { throw LibraryError.invalidTitle }
    try await store.renameSession(id: id, title: name)
    await refresh()
  }
  func saveLabel(
    _ annotation: SetAnnotation, recordingID: UUID, sessionID: UUID,
    confirming proposal: ExperimentalProposal? = nil
  ) async throws {
    guard let store, !annotation.exerciseID.isEmpty,
      annotation.actualReps.map({ $0 >= 0 }) ?? true,
      annotation.weightKG.map({ $0.isFinite && $0 >= 0 }) ?? true
    else { throw LibraryError.invalidLabel }
    try await store.appendEvent(
      .init(
        recordingID: recordingID, sessionID: sessionID,
        kind: proposal == nil ? .annotationCorrected : .proposalConfirmed,
        origin: proposal == nil ? "iphone_manual_review" : "iphone_manual_confirmation",
        annotation: annotation, proposal: proposal,
        note: proposal == nil
          ? "Human label correction; original boundary timestamps retained."
          : "Human reviewed an experimental suggestion; its boundaries remain estimates."))
    await refresh()
  }
  func reject(_ suggestion: PhoneSuggestion, sessionID: UUID) async throws {
    guard let store else { throw LibraryError.unavailable }
    try await store.appendEvent(
      .init(
        recordingID: suggestion.recordingID, sessionID: sessionID,
        kind: .proposalRejected, origin: "iphone_manual_review", proposal: suggestion.proposal,
        note: "Not a set"))
    await refresh()
  }
  func exportSession(_ id: UUID) async throws -> URL {
    guard let store else { throw LibraryError.unavailable }
    return try await store.exportSession(id: id, to: RecordingStore.exportDirectory())
  }
  @discardableResult func deleteSession(_ id: UUID) async -> Bool {
    guard let store else { return false }
    do {
      try await store.deleteSession(id: id)
      await refresh()
      return !sessions.contains { $0.id == id }
    } catch {
      await refresh()
      errorMessage = "Session deletion could not complete: \(error.localizedDescription)"
      return !sessions.contains { $0.id == id }
    }
  }
  func legacyReviews(for id: UUID) -> [RecordingReview] { reviews[id.uuidString] ?? [] }
  func exerciseDefinitions(recordingID: UUID) -> [ExerciseDefinition] {
    let snapshot = recordings.first { $0.id == recordingID }?.sessionInfo?.taxonomySnapshot ?? []
    let currentIDs = Set(ExerciseLibrary.all.map(\.id))
    return ExerciseLibrary.all + snapshot.filter { !currentIDs.contains($0.id) }
  }
  func exerciseName(_ id: String, recordingID: UUID) -> String {
    exerciseDefinitions(recordingID: recordingID).first { $0.id == id }?.name ?? id
  }
  enum LibraryError: LocalizedError {
    case unavailable, invalidLabel, invalidTitle
    var errorDescription: String? {
      switch self {
      case .unavailable: "The session is unavailable. Refresh the list and try again."
      case .invalidLabel: "Enter nonnegative reps and weight, or leave them unknown."
      case .invalidTitle: "Use a session name between 1 and 120 characters."
      }
    }
  }
}
#if DEBUG && targetEnvironment(simulator)
  extension PhoneLibrary {
    private static func prepareLegacyPhoneFixture(directory: URL) throws {
      guard SimulatorTestSupport.enabled,
        ProcessInfo.processInfo.environment["LIFTR_UI_TEST_FIXTURE"] == "legacy-review",
        ProcessInfo.processInfo.environment["LIFTR_UI_TEST_RESET"] == "1",
        directory.deletingLastPathComponent().lastPathComponent == "LIFTR-UI-Tests"
      else { return }
      let recording = SimulatorTestSupport.recording()
      try RecordingJSON.encoder().encode(recording).write(
        to: directory.appendingPathComponent(recording.id.uuidString + ".liftr.json"),
        options: .atomic)
      let reviews = [
        recording.id.uuidString: [
          RecordingReview(
            exerciseID: "dumbbell_bicep_curl",
            actualReps: 12, weightKG: 17.5)
        ]
      ]
      try RecordingJSON.encoder().encode(reviews).write(
        to: directory.deletingLastPathComponent().appendingPathComponent("reviews.json"),
        options: .atomic)
    }
    private func preparePhoneFixturesIfNeeded(store: RecordingStore) async throws {
      guard SimulatorTestSupport.enabled, !didPrepareFixtures else { return }
      didPrepareFixtures = true
      let env = ProcessInfo.processInfo.environment
      guard ["session", "pending"].contains(env["LIFTR_UI_TEST_FIXTURE"] ?? "") else { return }
      let directory = try RecordingStore.defaultDirectory()
      guard directory.deletingLastPathComponent().lastPathComponent == "LIFTR-UI-Tests" else {
        return
      }
      let retryDirectory = directory.deletingLastPathComponent().appendingPathComponent(
        "SyntheticRetry")
      if env["LIFTR_UI_TEST_CLEAR_EXPORT_FAILURE"] == "1" {
        let cache = RecordingStore.exportDirectory()
        if cache.lastPathComponent == "LIFTR-UI-Tests-Exports",
          (try? cache.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        {
          try FileManager.default.removeItem(at: cache)
        }
      }
      if env["LIFTR_UI_TEST_REIMPORT"] == "1" {
        // Exact saved synthetic copies exercise real tombstone rejection. Never touch user data.
        let raw = retryDirectory.appendingPathComponent("retry.liftr.json")
        let journal = retryDirectory.appendingPathComponent("retry.events.json")
        guard FileManager.default.fileExists(atPath: raw.path),
          FileManager.default.fileExists(atPath: journal.path)
        else { throw FixtureError.missingRetryCopy }
        do {
          _ = try await store.importFile(at: raw)
          throw FixtureError.importWasNotRejected
        } catch RecordingStore.StoreError.deleted {}
        do {
          _ = try await store.importJournal(at: journal)
          throw FixtureError.importWasNotRejected
        } catch RecordingStore.StoreError.deleted {}
        return
      }
      guard env["LIFTR_UI_TEST_RESET"] == "1" else { return }
      let item = Self.syntheticSession()
      let raw = try await store.save(item)
      for event in Self.syntheticEvents(recording: item) { try await store.appendEvent(event) }
      if env["LIFTR_UI_TEST_FIXTURE"] == "pending" {
        if env["LIFTR_UI_TEST_DELAYED_JOURNAL"] == "1" {
          Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            do {
              _ = try await store.makeJournalSnapshot(recordingID: item.id)
              await self?.refresh()
            } catch {
              self?.errorMessage = "Synthetic journal fixture failed: \(error.localizedDescription)"
            }
          }
        }
        return
      }
      let journal = try await store.makeJournalSnapshot(recordingID: item.id)
      try FileManager.default.createDirectory(at: retryDirectory, withIntermediateDirectories: true)
      try FileManager.default.copyItem(
        at: raw, to: retryDirectory.appendingPathComponent("retry.liftr.json"))
      try FileManager.default.copyItem(
        at: journal, to: retryDirectory.appendingPathComponent("retry.events.json"))
    }

    private static func syntheticSession() -> Recording {
      let start = Date(timeIntervalSince1970: 1_700_000_000)
      var first = SetAnnotation(
        id: UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!,
        exerciseID: "machine_lateral_raise", startTimestamp: 101, endTimestamp: 103,
        actualReps: 5, weightKG: 10, equipment: "Synthetic padded-arm variant",
        boundarySource: .manualTap, startTapTimestamp: 101, endTapTimestamp: 103,
        repCountSource: .humanEntered)
      let second = SetAnnotation(
        id: UUID(uuidString: "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC")!,
        exerciseID: "seated_leg_curl", startTimestamp: 106, endTimestamp: 108,
        actualReps: nil, weightKG: 15, boundarySource: .manualTap,
        startTapTimestamp: 106, endTapTimestamp: 108, repCountSource: .unknown)
      var metadata = RecordingMetadata(
        id: UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!,
        participantID: "synthetic-ui-test-never-train",
        sessionID: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!,
        startedAt: start, endedAt: start.addingTimeInterval(10), watchWrist: "synthetic",
        watchModel: "synthetic-ui-test", watchOSVersion: "synthetic-ui-test",
        schemaVersion: 2, taxonomyVersion: ExerciseLibrary.taxonomyVersion, mode: .continuous)
      metadata.sessionInfo = .init(
        title: "Synthetic strength session", timeZoneIdentifier: "Asia/Singapore",
        startedMonotonicTimestamp: 100, endedMonotonicTimestamp: 110,
        appVersion: "synthetic-ui-test", synthetic: true)
      if ProcessInfo.processInfo.environment["LIFTR_UI_TEST_SNAPSHOT_EXERCISE"] == "1" {
        first.exerciseID = "snapshot_only_press"
        metadata.sessionInfo?.taxonomySnapshot.append(
          .init(
            id: "snapshot_only_press",
            name: "Snapshot-only Press", equipment: "Synthetic historic machine"))
      }
      let samples = (0...500).map { index in
        MotionSample(
          timestamp: 100 + Double(index) / 50,
          userAcceleration: .init(x: 0.1 * sin(Double(index) / 10), y: 0, z: 0),
          rotationRate: .init(x: 0, y: 0, z: 0.2 * sin(Double(index) / 10)),
          gravity: .init(x: 0, y: -1, z: 0), attitude: .init(x: 0, y: 0, z: 0, w: 1))
      }
      return .init(metadata: metadata, samples: samples, annotations: [first, second])
    }

    private static func syntheticEvents(recording: Recording) -> [SessionEvent] {
      let metadata = recording.metadata
      var events = recording.annotations.map { annotation in
        SessionEvent(
          recordingID: metadata.id, sessionID: metadata.sessionID,
          createdAt: metadata.startedAt.addingTimeInterval(annotation.endTimestamp - 100),
          monotonicTimestamp: annotation.endTimestamp, kind: .manualSetEnded,
          origin: "synthetic-ui-test-never-train", annotation: annotation)
      }
      let proposal = ExperimentalProposal(
        id: UUID(uuidString: "DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD")!,
        startTimestamp: 108.2, endTimestamp: 109.8, estimatedReps: 3,
        candidateExerciseIDs: ["machine_shoulder_press", "other"],
        methodVersion: "synthetic-ui-test-never-train", evidence: "Explicit synthetic UI fixture",
        candidateProvenance: .manualContext)
      events.append(
        .init(
          recordingID: metadata.id, sessionID: metadata.sessionID,
          createdAt: metadata.startedAt.addingTimeInterval(9.8),
          monotonicTimestamp: 109.8, kind: .proposalCreated,
          origin: "synthetic-ui-test-never-train", proposal: proposal))
      if ProcessInfo.processInfo.environment["LIFTR_UI_TEST_RESOLVED_PROPOSALS"] == "1" {
        // Lifecycle decisions refer to the original proposal without fabricating a human set.
        let examples: [(String, Double, Double, SessionEventKind?)] = [
          ("EEEEEEEE-EEEE-4EEE-8EEE-EEEEEEEEEEEE", 104, 104.6, .proposalCancelled),
          ("FFFFFFFF-FFFF-4FFF-8FFF-FFFFFFFFFFFF", 104.7, 105.3, .proposalContinued),
          ("99999999-9999-4999-8999-999999999999", 101.2, 102.5, nil),
        ]
        for (id, start, end, decision) in examples {
          let item = ExperimentalProposal(
            id: UUID(uuidString: id)!, startTimestamp: start,
            endTimestamp: end, estimatedReps: 2, candidateExerciseIDs: ["other"],
            methodVersion: "synthetic-ui-test-never-train", evidence: "Synthetic lifecycle fixture")
          events.append(
            .init(
              recordingID: metadata.id, sessionID: metadata.sessionID,
              createdAt: metadata.startedAt.addingTimeInterval(end - 100), monotonicTimestamp: end,
              kind: .proposalCreated, origin: "synthetic-ui-test-never-train", proposal: item))
          if let decision {
            var event = SessionEvent(
              recordingID: metadata.id, sessionID: metadata.sessionID,
              createdAt: metadata.startedAt.addingTimeInterval(end - 100 + 0.01),
              monotonicTimestamp: end + 0.01, kind: decision,
              origin: "synthetic-ui-test-never-train")
            event.relatedProposalID = item.id
            events.append(event)
          }
        }
      }
      return events
    }
    private enum FixtureError: Error { case missingRetryCopy, importWasNotRejected }
  }
#endif
