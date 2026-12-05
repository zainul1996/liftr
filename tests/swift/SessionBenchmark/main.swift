import Foundation
import LIFTRCore
import LIFTRMotion
import LIFTRPersistence

// Optional local performance diagnostic. Generated values are synthetic, never training data.
let args = CommandLine.arguments
let destination = URL(
  fileURLWithPath: args.count > 1 ? args[1] : ".build/session-benchmark", isDirectory: true)
let count = min(
  270_001,
  max(
    501, Int(ProcessInfo.processInfo.environment["LIFTR_BENCHMARK_SAMPLES"] ?? "270001") ?? 270001))
let duration = Double(count - 1) / 50
let start = Date(timeIntervalSince1970: 1_800_000_000)
let metadata = RecordingMetadata(
  participantID: "synthetic-long-session-never-train", sessionID: UUID(),
  startedAt: start, endedAt: start.addingTimeInterval(duration), watchWrist: "synthetic",
  watchModel: "synthetic",
  watchOSVersion: "synthetic", schemaVersion: 2, mode: .continuous,
  sessionInfo: .init(
    title: "Synthetic long session benchmark", timeZoneIdentifier: "UTC",
    startedMonotonicTimestamp: 100, endedMonotonicTimestamp: 100 + duration, synthetic: true))
let writer = try StreamingRecordingWriter(
  directory: destination.appendingPathComponent("draft"), metadata: metadata)
let generationStart = Date()
for n in 0..<count {
  _ = try autoreleasepool {
    try writer.append(
      .init(
        timestamp: 100 + Double(n) / 50,
        userAcceleration: .init(
          x: sin(Double(n) * 0.1) * 0.1, y: cos(Double(n) * 0.05) * 0.1, z: 0.02),
        rotationRate: .init(x: 0.1, y: 0.2, z: 0.3), gravity: .init(x: 0, y: -1, z: 0),
        attitude: .init(x: 0, y: 0, z: 0, w: 1)))
  }
}
let raw = try writer.finish(metadata: metadata, annotations: [])
let generationSeconds = Date().timeIntervalSince(generationStart)
let store = try RecordingStore(directory: destination.appendingPathComponent("store"))
let importStart = Date()
_ = try await store.importFile(at: raw)
let importSeconds = Date().timeIntervalSince(importStart)
let labelStart = Date()
let number = min(100, Int(duration / 10))
for n in 0..<number {
  let first = 101 + Double(n) * 10
  let annotation = SetAnnotation(
    exerciseID: "other", startTimestamp: first, endTimestamp: first + 2,
    boundarySource: .manualTap, repCountSource: .unknown)
  try await store.appendEvent(
    .init(
      recordingID: metadata.id, sessionID: metadata.sessionID,
      createdAt: start.addingTimeInterval(first - 100 + 2), kind: .manualSetEnded,
      origin: "synthetic-benchmark", annotation: annotation))
}
let labelSeconds = Date().timeIntervalSince(labelStart)
_ = try await store.makeJournalSnapshot(recordingID: metadata.id)
let exportStart = Date()
let zip = try await store.exportSession(id: metadata.sessionID, to: destination)
let exportSeconds = Date().timeIntervalSince(exportStart)
let preview = try await store.loadPreview(id: metadata.id, maxPoints: 400)
let result: [String: Any] = [
  "synthetic": true, "sample_count": count, "simulated_duration_seconds": duration,
  "raw_bytes": try raw.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0,
  "zip_bytes": try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0,
  "generation_seconds": generationSeconds, "import_seconds": importSeconds,
  "annotation_event_count": number, "annotation_seconds": labelSeconds,
  "export_seconds": exportSeconds,
  "preview_points": preview.waveform.count, "archive": zip.path,
  "toolchain_note":
    "Run this optimized executable under /usr/bin/time -l for process peak resident memory. Not a Watch benchmark.",
]
let bytes = try JSONSerialization.data(
  withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
try bytes.write(to: destination.appendingPathComponent("benchmark-result.json"), options: .atomic)
FileHandle.standardOutput.write(bytes)
print()
