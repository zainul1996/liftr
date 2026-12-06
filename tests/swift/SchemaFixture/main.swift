import Foundation
import LIFTRCore
import LIFTRPersistence

// This is an integration fixture, never real gym data or a training example.
let started = Date(timeIntervalSince1970: 1_799_999_000)
let metadata = RecordingMetadata(
  participantID: "synthetic-schema-test-only", sessionID: UUID(),
  exerciseID: "machine_chest_press", equipment: "Synthetic schema fixture",
  weightKG: 40, actualReps: 2, startedAt: started,
  endedAt: started.addingTimeInterval(2), watchWrist: "left",
  watchModel: "synthetic-test", watchOSVersion: "synthetic-test", labelReviewStatus: .reviewed
)
let samples = (0...100).map { index in
  MotionSample(
    timestamp: 100 + Double(index) / 50,
    userAcceleration: .init(x: 0, y: 0.1, z: 0), rotationRate: .init(x: 0, y: 0, z: 0),
    gravity: .init(x: 0, y: -1, z: 0), attitude: .init(x: 0, y: 0, z: 0, w: 1))
}
let annotation = SetAnnotation(
  exerciseID: "machine_chest_press", startTimestamp: 100,
  endTimestamp: 102, actualReps: 2, weightKG: 40, repBoundaries: [100.1, 101.1])
let data = try RecordingJSON.encoder().encode(
  Recording(metadata: metadata, samples: samples, annotations: [annotation]))
if CommandLine.arguments.contains("--session") {
  let path = CommandLine.arguments.last!
  let output = URL(fileURLWithPath: path, isDirectory: true)
  let store = try RecordingStore(directory: output.appendingPathComponent("synthetic-store"))
  var sessionMetadata = metadata
  sessionMetadata.schemaVersion = 2
  sessionMetadata.taxonomyVersion = ExerciseLibrary.taxonomyVersion
  sessionMetadata.mode = .continuous
  sessionMetadata.exerciseID = nil
  sessionMetadata.actualReps = nil
  sessionMetadata.sessionInfo = .init(
    title: "Synthetic session export", timeZoneIdentifier: "UTC",
    startedMonotonicTimestamp: 100, endedMonotonicTimestamp: 102, synthetic: true)
  let raw = Recording(metadata: sessionMetadata, samples: samples)
  _ = try await store.save(raw)
  var confirmed = annotation
  confirmed.boundarySource = .manualTap
  confirmed.repCountSource = .humanEntered
  confirmed.startTapTimestamp = 99.99
  confirmed.endTapTimestamp = 102.01
  try await store.appendEvent(
    .init(
      recordingID: raw.id, sessionID: sessionMetadata.sessionID,
      createdAt: started.addingTimeInterval(2), monotonicTimestamp: 102.01, kind: .manualSetEnded,
      origin: "synthetic-schema-test", annotation: confirmed))
  _ = try await store.makeJournalSnapshot(recordingID: raw.id)
  let archive = try await store.exportSession(id: sessionMetadata.sessionID, to: output)
  print(archive.path)
} else if CommandLine.arguments.count > 1 {
  try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
} else {
  FileHandle.standardOutput.write(data)
}
