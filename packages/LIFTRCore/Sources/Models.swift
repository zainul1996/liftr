import Foundation

public enum TrackingCapability: String, Codable, Sendable { case automatic, assisted, manual }
public struct ExerciseDefinition: Codable, Identifiable, Equatable, Sendable {
  public var id: String
  public var name: String
  public var equipment: String
  public var capability: TrackingCapability
  public init(id: String, name: String, equipment: String, capability: TrackingCapability = .manual)
  {
    self.id = id
    self.name = name
    self.equipment = equipment
    self.capability = capability
  }
}
public enum ExerciseLibrary {
  public static let taxonomyVersion = 2
  public static let all: [ExerciseDefinition] = [
    .init(
      id: "machine_chest_press", name: "Machine Chest Press",
      equipment: "Seated chest press machine"),
    .init(
      id: "machine_shoulder_press", name: "Machine Shoulder Press",
      equipment: "Seated shoulder press machine"),
    .init(id: "cable_fly_high_low", name: "High-to-Low Chest Fly", equipment: "Cable machine"),
    .init(id: "cable_fly_mid", name: "Mid-Height Chest Fly", equipment: "Cable machine"),
    .init(id: "cable_fly_low_high", name: "Low-to-High Chest Fly", equipment: "Cable machine"),
    .init(id: "dumbbell_bicep_curl", name: "Dumbbell Bicep Curl", equipment: "Dumbbells"),
    .init(
      id: "machine_triceps_extension", name: "Machine Triceps Extension",
      equipment: "Seated supported-arm machine"),
    .init(
      id: "seated_leg_extension", name: "Seated Leg Extension",
      equipment: "Leg extension machine, provisional"),
    .init(
      id: "seated_leg_curl", name: "Seated Leg Curl",
      equipment: "Seated leg curl machine, provisional"),
    .init(
      id: "machine_lateral_raise", name: "Machine Lateral Raise",
      equipment: "Seated arm-pad machine"),
    .init(id: "machine_pec_fly", name: "Pec Deck Fly", equipment: "Seated pec fly machine"),
    .init(id: "machine_rear_delt", name: "Rear Delt Fly", equipment: "Seated rear delt machine"),
    .init(id: "seated_row", name: "Seated Row", equipment: "Seated row machine"),
    .init(
      id: "machine_lat_pulldown", name: "Machine Pulldown", equipment: "Fixed pulldown machine"),
    .init(id: "other", name: "Other / Manual", equipment: "User-described exercise"),
  ]
  public static func find(id: String) -> ExerciseDefinition? { all.first { $0.id == id } }
}
public struct Vector3: Codable, Equatable, Sendable {
  public var x: Double
  public var y: Double
  public var z: Double
  public init(x: Double, y: Double, z: Double) {
    self.x = x
    self.y = y
    self.z = z
  }
}
public struct Quaternion: Codable, Equatable, Sendable {
  public var x: Double
  public var y: Double
  public var z: Double
  public var w: Double
  public init(x: Double, y: Double, z: Double, w: Double) {
    self.x = x
    self.y = y
    self.z = z
    self.w = w
  }
}
public struct MotionSample: Codable, Equatable, Sendable {
  /// Core Motion monotonic seconds since boot, never wall-clock seconds.
  public var timestamp: TimeInterval
  public var userAcceleration: Vector3
  public var rotationRate: Vector3
  public var gravity: Vector3
  public var attitude: Quaternion
  public init(
    timestamp: TimeInterval, userAcceleration: Vector3, rotationRate: Vector3, gravity: Vector3,
    attitude: Quaternion
  ) {
    self.timestamp = timestamp
    self.userAcceleration = userAcceleration
    self.rotationRate = rotationRate
    self.gravity = gravity
    self.attitude = attitude
  }
}
public struct SensorConfiguration: Codable, Equatable, Sendable {
  public var targetHz: Double = 50
  public var accelerationUnit: String = "g"
  public var rotationRateUnit: String = "rad/s"
  public var timestampUnit: String = "seconds_since_boot"
  public var coordinateFrame: String =
    "CMDeviceMotion device axes, xArbitraryZVertical reference frame"
  public init(targetHz: Double = 50) { self.targetHz = targetHz }
}
public enum LabelReviewStatus: String, Codable, Sendable { case unreviewed, reviewed, corrected }
public enum RecordingMode: String, Codable, Sendable { case set, continuous }
public enum RecordingStatus: String, Codable, Sendable { case complete, interrupted }
public struct RecordingMetadata: Codable, Identifiable, Equatable, Sendable {
  public var id: UUID
  public var participantID: String
  public var sessionID: UUID
  public var exerciseID: String?
  public var equipment: String?
  public var weightKG: Double?
  public var actualReps: Int?
  public var startedAt: Date
  public var endedAt: Date?
  public var watchWrist: String
  public var watchModel: String
  public var watchOSVersion: String
  public var sensorConfiguration: SensorConfiguration
  public var schemaVersion: Int
  public var taxonomyVersion: Int
  public var labelReviewStatus: LabelReviewStatus
  public var mode: RecordingMode
  public var status: RecordingStatus
  public var sessionInfo: SessionInformation?
  public init(
    id: UUID = UUID(), participantID: String, sessionID: UUID, exerciseID: String? = nil,
    equipment: String? = nil, weightKG: Double? = nil, actualReps: Int? = nil,
    startedAt: Date = Date(), endedAt: Date? = nil, watchWrist: String, watchModel: String,
    watchOSVersion: String, sensorConfiguration: SensorConfiguration = .init(),
    schemaVersion: Int = 1, taxonomyVersion: Int? = nil,
    labelReviewStatus: LabelReviewStatus = .unreviewed, mode: RecordingMode = .set,
    status: RecordingStatus = .complete, sessionInfo: SessionInformation? = nil
  ) {
    self.id = id
    self.participantID = participantID
    self.sessionID = sessionID
    self.exerciseID = exerciseID
    self.equipment = equipment
    self.weightKG = weightKG
    self.actualReps = actualReps
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.watchWrist = watchWrist
    self.watchModel = watchModel
    self.watchOSVersion = watchOSVersion
    self.sensorConfiguration = sensorConfiguration
    self.schemaVersion = schemaVersion
    self.taxonomyVersion =
      taxonomyVersion ?? (schemaVersion >= 2 ? ExerciseLibrary.taxonomyVersion : 1)
    self.labelReviewStatus = labelReviewStatus
    self.mode = mode
    self.status = status
    self.sessionInfo = sessionInfo
  }
}
public struct SetAnnotation: Codable, Identifiable, Equatable, Sendable {
  public var id: UUID
  public var exerciseID: String
  public var startTimestamp: TimeInterval
  public var endTimestamp: TimeInterval
  public var actualReps: Int?
  public var weightKG: Double?
  public var repBoundaries: [TimeInterval]?
  public var equipment: String?
  public var boundarySource: AnnotationBoundarySource?
  public var startTapTimestamp: TimeInterval?
  public var endTapTimestamp: TimeInterval?
  public var confirmedAt: Date?
  public var proposalID: UUID?
  public var repCountSource: RepCountSource?
  public init(
    id: UUID = UUID(), exerciseID: String, startTimestamp: TimeInterval, endTimestamp: TimeInterval,
    actualReps: Int? = nil, weightKG: Double? = nil, repBoundaries: [TimeInterval]? = nil,
    equipment: String? = nil, boundarySource: AnnotationBoundarySource? = nil,
    startTapTimestamp: TimeInterval? = nil, endTapTimestamp: TimeInterval? = nil,
    confirmedAt: Date? = nil, proposalID: UUID? = nil, repCountSource: RepCountSource? = nil
  ) {
    self.id = id
    self.exerciseID = exerciseID
    self.startTimestamp = startTimestamp
    self.endTimestamp = endTimestamp
    self.actualReps = actualReps
    self.weightKG = weightKG
    self.repBoundaries = repBoundaries
    self.equipment = equipment
    self.boundarySource = boundarySource
    self.startTapTimestamp = startTapTimestamp
    self.endTapTimestamp = endTapTimestamp
    self.confirmedAt = confirmedAt
    self.proposalID = proposalID
    self.repCountSource = repCountSource
  }
}
public struct Recording: Codable, Identifiable, Equatable, Sendable {
  public var metadata: RecordingMetadata
  public var samples: [MotionSample]
  public var annotations: [SetAnnotation]
  public var id: UUID { metadata.id }
  public init(
    metadata: RecordingMetadata, samples: [MotionSample], annotations: [SetAnnotation] = []
  ) {
    self.metadata = metadata
    self.samples = samples
    self.annotations = annotations
  }
}
public enum RecordingJSON {
  private static let fractionalDate = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  private static let legacyDate = Date.ISO8601FormatStyle()
  public static func encoder() -> JSONEncoder {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .custom { date, encoder in
      var container = encoder.singleValueContainer()
      let milliseconds = (date.timeIntervalSince1970 * 1000).rounded()
      guard milliseconds.isFinite, abs(milliseconds) < 253_402_300_800_000 else {
        throw EncodingError.invalidValue(
          date, .init(codingPath: encoder.codingPath, debugDescription: "Invalid wall-clock date"))
      }
      let seconds = floor(milliseconds / 1000)
      let fraction = Int(milliseconds - seconds * 1000)
      let whole = legacyDate.format(Date(timeIntervalSince1970: seconds))
      try container.encode(String(whole.dropLast()) + String(format: ".%03dZ", fraction))
    }
    e.outputFormatting = [.sortedKeys]
    return e
  }
  public static func decoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .custom { decoder in
      let container = try decoder.singleValueContainer()
      let value = try container.decode(String.self)
      if let date = try? fractionalDate.parse(value) { return date }
      if let date = try? legacyDate.parse(value) { return date }
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "Expected ISO 8601 wall-clock date")
    }
    return d
  }
}

public struct RecordingReview: Codable, Identifiable, Equatable, Sendable {
  public var id: UUID
  public var reviewedAt: Date
  public var exerciseID: String
  public var actualReps: Int?
  public var weightKG: Double?
  public init(
    id: UUID = UUID(), reviewedAt: Date = Date(), exerciseID: String, actualReps: Int?,
    weightKG: Double?
  ) {
    self.id = id
    self.reviewedAt = reviewedAt
    self.exerciseID = exerciseID
    self.actualReps = actualReps
    self.weightKG = weightKG
  }
}
