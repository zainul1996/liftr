import Foundation

public enum RepCountSource: String, Codable, Sendable {
  case humanEntered, acceptedEstimate, unknown
}
public enum AnnotationBoundarySource: String, Codable, Sendable {
  case manualTap, estimatedConfirmed, manualCorrection, legacyUnknown
}

/// Captured once at workout start. Later titles/corrections live in independent events.
public struct SessionInformation: Codable, Equatable, Sendable {
  public var title: String?
  public var timeZoneIdentifier: String
  public var startedMonotonicTimestamp: TimeInterval?
  public var endedMonotonicTimestamp: TimeInterval?
  public var appVersion: String
  public var detectorVersion: String?
  public var taxonomySnapshot: [ExerciseDefinition]
  public var pilotEnabled: Bool
  public var synthetic: Bool
  public var detectorConfiguration: [String: Double]?
  public var crownOrientation: String?
  public var sensorAvailability: [String: String]?
  public init(
    title: String? = nil, timeZoneIdentifier: String = TimeZone.current.identifier,
    startedMonotonicTimestamp: TimeInterval? = nil, endedMonotonicTimestamp: TimeInterval? = nil,
    appVersion: String = "0.2.0", detectorVersion: String? = nil,
    taxonomySnapshot: [ExerciseDefinition] = ExerciseLibrary.all, pilotEnabled: Bool = true,
    synthetic: Bool = false, detectorConfiguration: [String: Double]? = nil,
    crownOrientation: String? = nil, sensorAvailability: [String: String]? = nil
  ) {
    self.title = title
    self.timeZoneIdentifier = timeZoneIdentifier
    self.startedMonotonicTimestamp = startedMonotonicTimestamp
    self.endedMonotonicTimestamp = endedMonotonicTimestamp
    self.appVersion = appVersion
    self.detectorVersion = detectorVersion
    self.taxonomySnapshot = taxonomySnapshot
    self.pilotEnabled = pilotEnabled
    self.synthetic = synthetic
    self.detectorConfiguration = detectorConfiguration
    self.crownOrientation = crownOrientation
    self.sensorAvailability = sensorAvailability
  }
}

public enum ProposalCandidateProvenance: String, Codable, Sendable {
  case independent, confirmedContext, manualContext, unknown
}
public struct ExperimentalProposal: Codable, Identifiable, Equatable, Sendable {
  public var id: UUID
  public var startTimestamp: TimeInterval
  public var endTimestamp: TimeInterval
  public var estimatedReps: Int?
  public var candidateExerciseIDs: [String]
  public var methodVersion: String
  public var evidence: String
  public var lowMotion: Bool
  public var candidateProvenance: ProposalCandidateProvenance?
  public init(
    id: UUID = UUID(), startTimestamp: TimeInterval, endTimestamp: TimeInterval,
    estimatedReps: Int? = nil, candidateExerciseIDs: [String] = [],
    methodVersion: String, evidence: String, lowMotion: Bool = false,
    candidateProvenance: ProposalCandidateProvenance? = .unknown
  ) {
    self.id = id
    self.startTimestamp = startTimestamp
    self.endTimestamp = endTimestamp
    self.estimatedReps = estimatedReps
    self.candidateExerciseIDs = candidateExerciseIDs
    self.methodVersion = methodVersion
    self.evidence = evidence
    self.lowMotion = lowMotion
    self.candidateProvenance = candidateProvenance
  }
}

public enum SessionEventKind: String, Codable, Sendable {
  case sessionStarted, manualSetStarted, manualSetEnded, proposalCreated
  case proposalConfirmed, proposalRejected, annotationCorrected, exerciseContextChanged
  case sessionEnded, sessionRenamed, proposalCancelled, proposalContinued, note
}

/// Append-only evidence. Predictions never become human labels without a separate action.
public struct SessionEvent: Codable, Identifiable, Equatable, Sendable {
  public var id: UUID
  public var recordingID: UUID
  public var sessionID: UUID
  public var createdAt: Date
  public var monotonicTimestamp: TimeInterval?
  public var kind: SessionEventKind
  public var origin: String
  public var annotation: SetAnnotation?
  public var proposal: ExperimentalProposal?
  public var exerciseID: String?
  public var title: String?
  public var note: String?
  public var relatedProposalID: UUID?
  public init(
    id: UUID = UUID(), recordingID: UUID, sessionID: UUID,
    createdAt: Date = Date(), monotonicTimestamp: TimeInterval? = nil,
    kind: SessionEventKind, origin: String = "unknown", annotation: SetAnnotation? = nil,
    proposal: ExperimentalProposal? = nil, exerciseID: String? = nil, title: String? = nil,
    note: String? = nil, relatedProposalID: UUID? = nil
  ) {
    self.id = id
    self.recordingID = recordingID
    self.sessionID = sessionID
    self.createdAt = createdAt
    self.monotonicTimestamp = monotonicTimestamp
    self.kind = kind
    self.origin = origin
    self.annotation = annotation
    self.proposal = proposal
    self.relatedProposalID = relatedProposalID
    self.exerciseID = exerciseID
    self.title = title
    self.note = note
  }
}

public struct SessionSummary: Identifiable, Equatable, Sendable {
  public var id: UUID
  public var title: String
  public var startedAt: Date
  public var endedAt: Date?
  public var recordingIDs: [UUID]
  public var setCount: Int
  public var pendingTransferCount: Int
  public var hasInterruptedRecording: Bool
  public var duration: TimeInterval { max(0, (endedAt ?? startedAt).timeIntervalSince(startedAt)) }
  public init(
    id: UUID, title: String, startedAt: Date, endedAt: Date?, recordingIDs: [UUID],
    setCount: Int, pendingTransferCount: Int, hasInterruptedRecording: Bool
  ) {
    self.id = id
    self.title = title
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.recordingIDs = recordingIDs
    self.setCount = setCount
    self.pendingTransferCount = pendingTransferCount
    self.hasInterruptedRecording = hasInterruptedRecording
  }
}

public struct PreviewSample: Codable, Equatable, Sendable {
  public var timestamp: TimeInterval
  public var accelerationMagnitude: Double
  public var rotationMagnitude: Double
  public init(timestamp: TimeInterval, accelerationMagnitude: Double, rotationMagnitude: Double) {
    self.timestamp = timestamp
    self.accelerationMagnitude = accelerationMagnitude
    self.rotationMagnitude = rotationMagnitude
  }
}
public struct RecordingPreview: Codable, Sendable {
  public var metadata: RecordingMetadata
  public var annotations: [SetAnnotation]
  public var sampleCount: Int
  public var firstTimestamp: TimeInterval?
  public var lastTimestamp: TimeInterval?
  public var largestGap: TimeInterval
  public var waveform: [PreviewSample]
  public var duration: TimeInterval { max(0, (lastTimestamp ?? 0) - (firstTimestamp ?? 0)) }
  public var measuredHz: Double? { duration > 0 ? Double(max(0, sampleCount - 1)) / duration : nil }
  public init(
    metadata: RecordingMetadata, annotations: [SetAnnotation], sampleCount: Int,
    firstTimestamp: TimeInterval?, lastTimestamp: TimeInterval?, largestGap: TimeInterval,
    waveform: [PreviewSample]
  ) {
    self.metadata = metadata
    self.annotations = annotations
    self.sampleCount = sampleCount
    self.firstTimestamp = firstTimestamp
    self.lastTimestamp = lastTimestamp
    self.largestGap = largestGap
    self.waveform = waveform
  }
}

public enum SessionEventReducer {
  public static func annotations(original: [SetAnnotation], events: [SessionEvent])
    -> [SetAnnotation]
  {
    reduce(original: original, events: events).annotations
  }
  public static func reduce(original: [SetAnnotation], events: [SessionEvent])
    -> AnnotationReductionResult
  {
    var values: [UUID: SetAnnotation] = [:]
    var duplicates: [UUID] = []
    for item in original {
      if values[item.id] != nil { duplicates.append(item.id) } else { values[item.id] = item }
    }
    for event in events {
      if [.manualSetEnded, .proposalConfirmed, .annotationCorrected].contains(event.kind),
        let annotation = event.annotation
      {
        values[annotation.id] = annotation
      }
    }
    return .init(
      annotations: values.values.sorted { $0.startTimestamp < $1.startTimestamp },
      duplicateOriginalIDs: duplicates)
  }
}
public struct AnnotationReductionResult: Sendable {
  public var annotations: [SetAnnotation]
  public var duplicateOriginalIDs: [UUID]
}
public struct SessionJournal: Codable, Sendable {
  public var schemaVersion: Int
  public var metadata: RecordingMetadata
  public var events: [SessionEvent]
  public var rawSHA256: String?
  public init(metadata: RecordingMetadata, events: [SessionEvent], rawSHA256: String? = nil) {
    schemaVersion = 2
    self.metadata = metadata
    self.events = events
    self.rawSHA256 = rawSHA256
  }
}
