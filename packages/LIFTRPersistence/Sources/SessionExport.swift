import Foundation
import LIFTRCore

extension RecordingStore {
  /// Runs on the persistence actor, streams immutable raw members, and never builds a session-sized Data.
  public func exportSession(id: UUID, to output: URL) throws -> URL {
    guard try isSessionComplete(id: id) else { throw StoreError.incompleteSession }
    guard let summary = try sessions().first(where: { $0.id == id }) else {
      throw StoreError.missingRecording
    }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let temporary = output.appendingPathComponent(UUID().uuidString + ".exporting")
    defer { try? FileManager.default.removeItem(at: temporary) }
    let writer = try StoredZIPWriter(url: temporary)
    var members: [StoredZIPWriter.Member] = []
    var records: [ExportRecord] = []
    let encoder = RecordingJSON.encoder()
    var synthetic = false
    for recordingID in summary.recordingIDs {
      let preview = try loadPreview(id: recordingID)
      let metadata = preview.metadata
      let events = try events(recordingID: recordingID)
      let base = "recordings/" + recordingID.uuidString + "/"
      let rawPath = base + "original.liftr.json"
      let raw = try writer.add(path: rawPath, file: fileURL(id: recordingID))
      members.append(raw)
      let eventPath = base + "events.json"
      let originalPath = base + "original-annotations.json"
      let effectivePath = base + "effective-annotations.json"
      let metadataPath = base + "sensor-metadata.json"
      let reviewsPath = base + "legacy-reviews.json"
      let qualityPath = base + "quality-summary.json"
      members.append(
        try writer.add(
          path: qualityPath,
          data: encoder.encode(
            ExportQuality(
              sampleCount: preview.sampleCount,
              firstTimestamp: preview.firstTimestamp, lastTimestamp: preview.lastTimestamp,
              measuredHz: preview.measuredHz,
              largestGapSeconds: preview.largestGap, discardedSamples: nil))))
      let effective = try effectiveAnnotations(recordingID: recordingID)
      members.append(try writer.add(path: eventPath, data: encoder.encode(events)))
      members.append(try writer.add(path: originalPath, data: encoder.encode(preview.annotations)))
      members.append(try writer.add(path: effectivePath, data: encoder.encode(effective)))
      members.append(try writer.add(path: metadataPath, data: encoder.encode(metadata)))
      members.append(
        try writer.add(
          path: reviewsPath, data: encoder.encode(try loadReviews()[recordingID.uuidString] ?? [])))
      var journalPath: String?
      if metadata.schemaVersion >= 2 {
        let url = directory.appendingPathComponent(recordingID.uuidString + ".journal.json")
        journalPath = base + "received-journal.json"
        members.append(try writer.add(path: journalPath!, file: url))
      }
      let lines = directory.appendingPathComponent(recordingID.uuidString + ".events.jsonl")
      if FileManager.default.fileExists(atPath: lines.path) {
        members.append(try writer.add(path: base + "original-event-journal.jsonl", file: lines))
      }
      synthetic =
        synthetic || metadata.sessionInfo?.synthetic == true
        || metadata.participantID.hasPrefix("synthetic")
      records.append(
        .init(
          id: recordingID, schemaVersion: metadata.schemaVersion, rawPath: rawPath,
          journalPath: journalPath, metadataPath: metadataPath, eventsPath: eventPath,
          originalAnnotationsPath: originalPath, effectiveAnnotationsPath: effectivePath,
          reviewsPath: reviewsPath, rawSHA256: raw.sha256, sampleCount: preview.sampleCount))
    }
    let manifest = SessionExportManifest(
      format: "liftr-session", schemaVersion: 2, sessionID: id, title: summary.title,
      createdAt: Date(), synthetic: synthetic, recordings: records, files: members)
    members.append(try writer.add(path: "manifest.json", data: encoder.encode(manifest)))
    // checksums covers all payloads and manifest; it cannot include its own digest.
    let checksums = members.map { "\($0.sha256)  \($0.path)" }.joined(separator: "\n") + "\n"
    _ = try writer.add(path: "checksums.sha256", data: Data(checksums.utf8))
    try writer.finish()
    let destination = output.appendingPathComponent(id.uuidString + ".liftr.zip")
    // POSIX rename atomically replaces an older disposable export cache on the same filesystem.
    guard rename(temporary.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    return destination
  }
}
private struct ExportRecord: Codable {
  var id: UUID
  var schemaVersion: Int
  var rawPath: String
  var journalPath: String?
  var metadataPath: String
  var eventsPath: String
  var originalAnnotationsPath: String
  var effectiveAnnotationsPath: String
  var reviewsPath: String
  var rawSHA256: String
  var sampleCount: Int
}
private struct SessionExportManifest: Codable {
  var format: String
  var schemaVersion: Int
  var sessionID: UUID
  var title: String
  var createdAt: Date
  var synthetic: Bool
  var recordings: [ExportRecord]
  var files: [StoredZIPWriter.Member]
}

private struct ExportQuality: Codable {
  var sampleCount: Int
  var firstTimestamp: Double?
  var lastTimestamp: Double?
  var measuredHz: Double?
  var largestGapSeconds: Double
  var discardedSamples: Int?
}
