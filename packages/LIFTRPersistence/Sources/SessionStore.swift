import Foundation
import LIFTRCore

struct DeletionMarker: Codable {
  var recordingID: UUID
  var sessionID: UUID?
}

extension RecordingStore {
  func deletionURL(id: UUID) -> URL {
    directory.appendingPathComponent(id.uuidString + ".deleted.json")
  }
  func sessionDeletionURL(id: UUID) -> URL {
    directory.appendingPathComponent(id.uuidString + ".session-deleted.json")
  }
  public func isDeleted(recordingID: UUID) throws -> Bool {
    if FileManager.default.fileExists(atPath: deletionURL(id: recordingID).path) { return true }
    return try index.deletionCommitted(id: recordingID)
  }
  func rejectDeleted(_ metadata: RecordingMetadata) throws {
    guard try !isDeleted(recordingID: metadata.id),
      !FileManager.default.fileExists(atPath: sessionDeletionURL(id: metadata.sessionID).path)
    else { throw StoreError.deleted }
  }
  func cleanupDeletedFiles(id: UUID) throws {
    previewCache.removeValue(forKey: id)
    for url in try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    where url.lastPathComponent.hasPrefix(id.uuidString + ".")
      && url.pathExtension == "transfer-journal"
    {
      try FileManager.default.removeItem(at: url)
    }
    for suffix in [
      ".liftr.json", ".metadata.json", ".events.jsonl", ".registered.json", ".journal.json",
      ".liftr-deleting", ".metadata-deleting",
    ] {
      let url = directory.appendingPathComponent(id.uuidString + suffix)
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    }
    let cache = Self.exportDirectory().appendingPathComponent(id.uuidString + ".liftr.json")
    if FileManager.default.fileExists(atPath: cache.path) {
      try FileManager.default.removeItem(at: cache)
    }
  }
  public func registerRecording(_ metadata: RecordingMetadata) throws {
    try validate(metadata: metadata)
    try rejectDeleted(metadata)
    if let previous = try index.metadata(id: metadata.id) {
      guard previous.sessionID == metadata.sessionID,
        previous.participantID == metadata.participantID,
        abs(previous.startedAt.timeIntervalSince(metadata.startedAt)) < 0.001
      else { throw StoreError.identityMismatch }
    }
    try FileIntegrity.durableWrite(
      try RecordingJSON.encoder().encode(metadata),
      to: directory.appendingPathComponent(metadata.id.uuidString + ".registered.json"))
    try index.saveMetadata(metadata)
  }
  private func registeredMetadata(id: UUID) throws -> RecordingMetadata {
    if let metadata = try index.metadata(id: id) {
      try rejectDeleted(metadata)
      return metadata
    }
    let registration = directory.appendingPathComponent(id.uuidString + ".registered.json")
    let metadata = try RecordingJSON.decoder().decode(
      RecordingMetadata.self, from: Data(contentsOf: registration))
    guard metadata.id == id else { throw StoreError.identityMismatch }
    try rejectDeleted(metadata)
    try index.saveMetadata(metadata)
    return metadata
  }
  public func events(recordingID: UUID) throws -> [SessionEvent] {
    guard try !isDeleted(recordingID: recordingID) else { throw StoreError.deleted }
    // Recover completed event lines after a crash between append/fsync and the SQLite commit.
    let url = directory.appendingPathComponent(recordingID.uuidString + ".events.jsonl")
    if FileManager.default.fileExists(atPath: url.path) {
      let metadata = try registeredMetadata(id: recordingID)
      try EventLines.read(url) { event in
        guard event.recordingID == recordingID, event.sessionID == metadata.sessionID else {
          throw StoreError.identityMismatch
        }
        try index.insertEvent(event)
      }
    }
    return try index.events(recordingID: recordingID)
  }
  public func sessionEvents(sessionID: UUID) throws -> [SessionEvent] {
    let records = try sessionMetadata(id: sessionID)
    for metadata in records { _ = try events(recordingID: metadata.id) }
    return try index.events(sessionID: sessionID)
  }
  public func appendEvent(_ event: SessionEvent) throws {
    let metadata = try registeredMetadata(id: event.recordingID)
    guard metadata.sessionID == event.sessionID else { throw StoreError.identityMismatch }
    let previous = try events(recordingID: event.recordingID)
    if let old = previous.first(where: { $0.id == event.id }) {
      guard try RecordingJSON.encoder().encode(old) == RecordingJSON.encoder().encode(event) else {
        throw StoreError.conflictingPayload
      }
      return
    }
    try validateEvent(event, metadata: metadata, previous: previous)
    let url = directory.appendingPathComponent(event.recordingID.uuidString + ".events.jsonl")
    if !FileManager.default.fileExists(atPath: url.path) {
      try Data().write(to: url, options: .atomic)
    }
    // A torn final line is quarantined before appending, so later evidence never joins it.
    try EventLines.repairTail(url)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: RecordingJSON.encoder().encode(event))
    try handle.write(contentsOf: Data([10]))
    try handle.synchronize()
    try index.insertEvent(event)
  }
  private func validateEvent(
    _ event: SessionEvent, metadata: RecordingMetadata, previous: [SessionEvent]
  ) throws {
    guard event.createdAt.timeIntervalSince1970.isFinite,
      event.monotonicTimestamp.map({ $0.isFinite && $0 >= 0 }) ?? true,
      !event.origin.isEmpty, event.origin.count <= 128, (event.note?.count ?? 0) <= 8192,
      (event.title?.count ?? 0) <= 160
    else { throw StoreError.invalidEvent }
    let known = Set((metadata.sessionInfo?.taxonomySnapshot ?? ExerciseLibrary.all).map(\.id))
      .union(ExerciseLibrary.all.map(\.id))
    if let id = event.exerciseID, !known.contains(id) { throw StoreError.invalidEvent }
    if let proposal = event.proposal {
      guard proposal.startTimestamp.isFinite, proposal.endTimestamp.isFinite,
        proposal.endTimestamp > proposal.startTimestamp,
        proposal.estimatedReps.map({ $0 >= 0 }) ?? true,
        proposal.candidateExerciseIDs.allSatisfy({ known.contains($0) }),
        !proposal.methodVersion.isEmpty,
        proposal.evidence.count <= 8192
      else { throw StoreError.invalidEvent }
    }
    if [.proposalCancelled, .proposalContinued].contains(event.kind) {
      guard let id = event.relatedProposalID,
        previous.contains(where: { $0.kind == .proposalCreated && $0.proposal?.id == id })
      else { throw StoreError.invalidEvent }
    }
    if event.kind == .proposalCreated, event.proposal == nil { throw StoreError.invalidEvent }
    if [.manualSetEnded, .proposalConfirmed, .annotationCorrected].contains(event.kind),
      event.annotation == nil
    {
      throw StoreError.invalidEvent
    }
    if let a = event.annotation {
      guard known.contains(a.exerciseID), a.startTimestamp.isFinite, a.endTimestamp.isFinite,
        a.startTimestamp >= 0, a.endTimestamp > a.startTimestamp,
        a.actualReps.map({ $0 >= 0 }) ?? true, a.weightKG.map({ $0.isFinite && $0 >= 0 }) ?? true,
        a.startTapTimestamp.map(\.isFinite) ?? true, a.endTapTimestamp.map(\.isFinite) ?? true
      else { throw StoreError.invalidAnnotation }
      var originals: [SetAnnotation] = []
      if FileManager.default.fileExists(atPath: fileURL(id: metadata.id).path) {
        let preview = try loadPreview(id: metadata.id, maxPoints: 16)
        originals = preview.annotations
        if metadata.status != .interrupted {
          guard let first = preview.firstTimestamp, let last = preview.lastTimestamp,
            a.startTimestamp >= first - 0.001, a.endTimestamp <= last + 0.001
          else { throw StoreError.invalidAnnotation }
        }
      } else if let info = metadata.sessionInfo {
        if let first = info.startedMonotonicTimestamp, a.startTimestamp < first - 0.001 {
          throw StoreError.invalidAnnotation
        }
        if let last = info.endedMonotonicTimestamp, a.endTimestamp > last + 0.001 {
          throw StoreError.invalidAnnotation
        }
      }
      let reduced = SessionEventReducer.annotations(original: originals, events: previous)
      for other in reduced where other.id != a.id {
        guard a.endTimestamp <= other.startTimestamp || a.startTimestamp >= other.endTimestamp
        else { throw StoreError.invalidAnnotation }
      }
      if event.kind == .annotationCorrected, !reduced.contains(where: { $0.id == a.id }) {
        throw StoreError.invalidAnnotation
      }
      if event.kind == .proposalConfirmed {
        guard let proposalID = a.proposalID,
          previous.contains(where: { $0.kind == .proposalCreated && $0.proposal?.id == proposalID }
          ),
          !previous.contains(where: { prior in
            ([SessionEventKind.proposalCancelled, .proposalContinued, .proposalRejected].contains(
              prior.kind)
              && (prior.relatedProposalID == proposalID || prior.proposal?.id == proposalID))
              || (prior.kind == .proposalConfirmed && prior.annotation?.proposalID == proposalID)
          })
        else { throw StoreError.invalidEvent }
      }
    }
  }
  public func loadPreview(id: UUID, maxPoints: Int = 400) throws -> RecordingPreview {
    guard try !isDeleted(recordingID: id) else { throw StoreError.deleted }
    let fingerprint = try previewFingerprint(id: id)
    var preview: RecordingPreview
    if let cached = previewCache[id], cached.fingerprint == fingerprint {
      preview = cached.preview
    } else {
      preview = try StreamingRecordingReader.scan(fileURL(id: id), maxPoints: 2000)
      try cachePreview(preview)
    }
    guard preview.metadata.id == id else { throw StoreError.identityMismatch }
    if let registered = try index.metadata(id: id),
      registered.sessionID != preview.metadata.sessionID
    {
      throw StoreError.identityMismatch
    }
    let limit = max(16, min(maxPoints, 2000))
    if preview.waveform.count > limit {
      let step = Int(ceil(Double(preview.waveform.count) / Double(limit)))
      preview.waveform = preview.waveform.enumerated().compactMap {
        $0.offset.isMultiple(of: step) ? $0.element : nil
      }
    }
    return preview
  }
  public func effectiveAnnotations(recordingID: UUID) throws -> [SetAnnotation] {
    let preview = try loadPreview(id: recordingID, maxPoints: 16)
    var originals = preview.annotations
    if preview.metadata.schemaVersion == 1, preview.metadata.mode == .set, originals.count == 1,
      originals[0].equipment == nil
    {
      originals[0].equipment = preview.metadata.equipment
    }
    if preview.metadata.mode == .set, let review = try index.reviews()[recordingID.uuidString]?.last
    {
      if originals.isEmpty, let first = preview.firstTimestamp, let last = preview.lastTimestamp,
        last > first
      {
        originals = [
          .init(
            id: recordingID, exerciseID: review.exerciseID, startTimestamp: first,
            endTimestamp: last,
            actualReps: review.actualReps, weightKG: review.weightKG, boundarySource: .legacyUnknown
          )
        ]
      } else if originals.count == 1 {
        if originals[0].exerciseID != review.exerciseID {
          originals[0].equipment = ExerciseLibrary.find(id: review.exerciseID)?.equipment
        }
        originals[0].exerciseID = review.exerciseID
        originals[0].actualReps = review.actualReps
        originals[0].weightKG = review.weightKG
      }
    }
    let reduced = SessionEventReducer.annotations(
      original: originals, events: try events(recordingID: recordingID))
    guard let first = preview.firstTimestamp, let last = preview.lastTimestamp else { return [] }
    // Incomplete recovered tails remain in original evidence, never become valid labels for missing samples.
    return reduced.filter { $0.startTimestamp >= first - 0.001 && $0.endTimestamp <= last + 0.001 }
  }
  private func sessionMetadata(id: UUID) throws -> [RecordingMetadata] {
    _ = try list()  // restore raw indexes without reading sample arrays
    let values = try index.allMetadata().filter { $0.sessionID == id }
    return try values.filter { try !isDeleted(recordingID: $0.id) }
  }
  public func sessions() throws -> [SessionSummary] {
    let local = try list()
    let groups = Dictionary(grouping: local, by: \.sessionID)
    let ack = try index.acknowledgedIDs()
    return try groups.map { id, records in
      let ordered = records.sorted { $0.startedAt < $1.startedAt }
      let events = try sessionEvents(sessionID: id)
      let base = ordered.first!
      let title =
        events.last(where: { $0.kind == .sessionRenamed })?.title
        ?? base.sessionInfo?.title
        ?? "Workout \(base.startedAt.formatted(date:.abbreviated,time:.shortened))"
      var count = 0
      for record in ordered {
        let effective = try effectiveAnnotations(recordingID: record.id)
        count += effective.isEmpty && record.mode == .set ? 1 : effective.count
      }
      #if os(watchOS)
        let pending = records.filter { !ack.contains($0.id) }.count
      #else
        let pending = 0
        _ = ack
      #endif
      return SessionSummary(
        id: id, title: title, startedAt: base.startedAt,
        endedAt: ordered.compactMap(\.endedAt).max(), recordingIDs: ordered.map(\.id),
        setCount: count,
        pendingTransferCount: pending,
        hasInterruptedRecording: records.contains { $0.status == .interrupted })
    }.sorted { $0.startedAt > $1.startedAt }
  }
  public func renameSession(id: UUID, title: String) throws {
    guard try isSessionComplete(id: id) else { throw StoreError.incompleteSession }
    let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty, clean.count <= 160, let record = try sessionMetadata(id: id).first else {
      throw StoreError.invalidMetadata
    }
    try appendEvent(
      .init(
        recordingID: record.id, sessionID: id, kind: .sessionRenamed, origin: "iPhone", title: clean
      ))
  }
  public func deleteSession(id: UUID) throws {
    // One SQLite transaction stages every member, so a failed member cannot half-delete a session.
    let records = try sessionMetadata(id: id)
    let sessionMarker = sessionDeletionURL(id: id)
    let hadMarker = FileManager.default.fileExists(atPath: sessionMarker.path)
    var moved: [(URL, URL)] = []
    var newMarkers: [URL] = []
    do {
      try index.deleteMany(ids: records.map(\.id)) {
        try FileIntegrity.durableWrite(Data(id.uuidString.utf8), to: sessionMarker)
        for record in records {
          let marker = deletionURL(id: record.id)
          if !FileManager.default.fileExists(atPath: marker.path) {
            try FileIntegrity.durableWrite(
              try RecordingJSON.encoder().encode(
                DeletionMarker(recordingID: record.id, sessionID: id)), to: marker)
            newMarkers.append(marker)
          }
          for suffix in [".liftr.json", ".metadata.json"] {
            let original = directory.appendingPathComponent(record.id.uuidString + suffix)
            let staged = directory.appendingPathComponent(
              record.id.uuidString
                + (suffix == ".liftr.json" ? ".liftr-deleting" : ".metadata-deleting"))
            if FileManager.default.fileExists(atPath: original.path) {
              try FileManager.default.moveItem(at: original, to: staged)
              moved.append((original, staged))
            }
          }
        }
      }
    } catch {
      for marker in newMarkers { try? FileManager.default.removeItem(at: marker) }
      if !hadMarker { try? FileManager.default.removeItem(at: sessionMarker) }
      for (original, staged) in moved.reversed() {
        try? FileManager.default.moveItem(at: staged, to: original)
      }
      throw error
    }
    for record in records { try cleanupDeletedFiles(id: record.id) }
    let cache = Self.exportDirectory().appendingPathComponent(id.uuidString + ".liftr.zip")
    if FileManager.default.fileExists(atPath: cache.path) {
      try FileManager.default.removeItem(at: cache)
    }
  }
  public func isSessionComplete(id: UUID) throws -> Bool {
    let records = try sessionMetadata(id: id)
    guard !records.isEmpty else { return false }
    for record in records { if try !isRecordingComplete(id: record.id) { return false } }
    return true
  }
  public func isRecordingComplete(id: UUID) throws -> Bool {
    guard try !isDeleted(recordingID: id),
      FileManager.default.fileExists(atPath: fileURL(id: id).path)
    else { return false }
    let metadata = try registeredMetadata(id: id)
    if metadata.schemaVersion == 1 { return true }
    guard let journal = try receivedJournal(recordingID: id), let expected = journal.rawSHA256
    else { return false }
    let digest = try journalDigest(recordingID: id)!
    if try index.state("journal-committed:" + id.uuidString) != Data(digest.utf8) {
      // A canonical journal is only prepared evidence until every event is durable.
      _ = try importJournal(
        at: directory.appendingPathComponent(id.uuidString + ".journal.json"), expectedID: id)
    }
    return try index.state("journal-committed:" + id.uuidString) == Data(digest.utf8)
      && rawHash(id: id) == expected
  }
  func previewFingerprint(id: UUID) throws -> String {
    let attrs = try FileManager.default.attributesOfItem(atPath: fileURL(id: id).path)
    return "\(attrs[.size] ?? 0)-\((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
  }
  func cachePreview(_ preview: RecordingPreview) throws {
    if previewCache.count >= 8 { previewCache.removeAll(keepingCapacity: true) }
    previewCache[preview.metadata.id] = CachedPreview(
      fingerprint: try previewFingerprint(id: preview.metadata.id), preview: preview)
  }
  func rawHash(id: UUID) throws -> String {
    let fingerprint = try previewFingerprint(id: id)
    if let data = try index.state("raw-fingerprint:" + id.uuidString),
      data == Data(fingerprint.utf8),
      let hash = try index.state("raw-hash:" + id.uuidString),
      let string = String(data: hash, encoding: .utf8)
    {
      return string
    }
    let hash = try FileIntegrity.sha256(fileURL(id: id))
    try index.setState("raw-hash:" + id.uuidString, Data(hash.utf8))
    try index.setState("raw-fingerprint:" + id.uuidString, Data(fingerprint.utf8))
    return hash
  }
  func receivedJournal(recordingID: UUID) throws -> SessionJournal? {
    let url = directory.appendingPathComponent(recordingID.uuidString + ".journal.json")
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard (attributes[.size] as? NSNumber)?.intValue ?? 0 <= 16_777_216 else {
      throw StoreError.invalidEvent
    }
    return try RecordingJSON.decoder().decode(SessionJournal.self, from: Data(contentsOf: url))
  }
  public func makeJournalSnapshot(recordingID: UUID) throws -> URL {
    let metadata = try registeredMetadata(id: recordingID)
    let hash =
      FileManager.default.fileExists(atPath: fileURL(id: recordingID).path)
      ? try rawHash(id: recordingID) : nil
    let journal = SessionJournal(
      metadata: metadata, events: try events(recordingID: recordingID), rawSHA256: hash)
    let url = directory.appendingPathComponent(recordingID.uuidString + ".journal.json")
    try FileIntegrity.durableWrite(RecordingJSON.encoder().encode(journal), to: url)
    let digest = try FileIntegrity.sha256(url)
    try index.setState("journal-committed:" + recordingID.uuidString, Data(digest.utf8))
    let immutable = directory.appendingPathComponent(
      recordingID.uuidString + "." + digest + ".transfer-journal")
    if !FileManager.default.fileExists(atPath: immutable.path) {
      try FileIntegrity.durableWrite(RecordingJSON.encoder().encode(journal), to: immutable)
    }
    return immutable
  }
  @discardableResult public func importJournal(at source: URL, expectedID: UUID? = nil) throws
    -> UUID
  {
    guard (try source.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0 <= 16_777_216 else {
      throw StoreError.invalidEvent
    }
    let bytes = try Data(contentsOf: source)
    let journal = try RecordingJSON.decoder().decode(SessionJournal.self, from: bytes)
    let m = journal.metadata
    guard journal.schemaVersion == 2, m.schemaVersion == 2, expectedID.map({ $0 == m.id }) ?? true,
      let hash = journal.rawSHA256, hash.count == 64, hash.allSatisfy({ $0.isHexDigit })
    else { throw StoreError.invalidMetadata }
    try validate(metadata: m)
    try rejectDeleted(m)
    if FileManager.default.fileExists(atPath: fileURL(id: m.id).path) {
      let raw = try RecordingMetadataReader.read(from: fileURL(id: m.id))
      guard raw == m, try FileIntegrity.sha256(fileURL(id: m.id)) == hash else {
        throw StoreError.conflictingPayload
      }
    }
    let existing = try index.events(recordingID: m.id)
    var checked: [SessionEvent] = []
    var ids = Set<UUID>()
    for event in journal.events {
      guard event.recordingID == m.id, event.sessionID == m.sessionID, ids.insert(event.id).inserted
      else { throw StoreError.identityMismatch }
      try validateEvent(event, metadata: m, previous: checked)
      checked.append(event)
      if let old = existing.first(where: { $0.id == event.id }),
        try RecordingJSON.encoder().encode(old) != RecordingJSON.encoder().encode(event)
      {
        throw StoreError.conflictingPayload
      }
    }
    // A retry may extend the journal, but cannot erase or rewrite prior Watch evidence.
    if let previous = try receivedJournal(recordingID: m.id) {
      guard previous.rawSHA256 == hash,
        previous.events.allSatisfy({ old in journal.events.contains(old) })
      else { throw StoreError.conflictingPayload }
    }
    try registerRecording(m)
    let destination = directory.appendingPathComponent(m.id.uuidString + ".journal.json")
    if source.standardizedFileURL != destination.standardizedFileURL {
      try FileIntegrity.durableWrite(bytes, to: destination)
    }
    for event in journal.events { try appendEvent(event) }
    try index.setState(
      "journal-committed:" + m.id.uuidString, Data(FileIntegrity.sha256(bytes).utf8))
    return m.id
  }
  public func journalDigest(recordingID: UUID) throws -> String? {
    let url = directory.appendingPathComponent(recordingID.uuidString + ".journal.json")
    return FileManager.default.fileExists(atPath: url.path) ? try FileIntegrity.sha256(url) : nil
  }
  public func acknowledgeDeletedReceipt(id: UUID) throws {
    try index.setState("phone-deleted:" + id.uuidString, Data("durably-rejected".utf8))
  }
  public func acknowledgeEvidence(id: UUID, journalSHA256: String?) throws -> Bool {
    let m = try registeredMetadata(id: id)
    if m.schemaVersion >= 2 {
      guard let journalSHA256, journalSHA256 == (try journalDigest(recordingID: id)) else {
        return false
      }
    }
    try index.acknowledge(id: id)
    if let journalSHA256 {
      try index.setState("ack-journal:" + id.uuidString, Data(journalSHA256.utf8))
    }
    return true
  }
}

/// Complete lines only; a crash-truncated last line remains evidence until an append quarantines it.
private enum EventLines {
  static func read(_ url: URL, consume: (SessionEvent) throws -> Void) throws {
    let h = try FileHandle(forReadingFrom: url)
    defer { try? h.close() }
    var pending = Data()
    while let chunk = try h.read(upToCount: 65_536), !chunk.isEmpty {
      pending.append(chunk)
      while let newline = pending.firstIndex(of: 10) {
        let line = pending.prefix(upTo: newline)
        if !line.isEmpty {
          try consume(RecordingJSON.decoder().decode(SessionEvent.self, from: line))
        }
        pending.removeSubrange(...newline)
      }
      guard pending.count <= 1_048_576 else { throw RecordingStore.StoreError.invalidEvent }
    }
  }
  static func repairTail(_ url: URL) throws {
    let h = try FileHandle(forUpdating: url)
    defer { try? h.close() }
    let size = try h.seekToEnd()
    guard size > 0 else { return }
    try h.seek(toOffset: size - 1)
    if try h.read(upToCount: 1) == Data([10]) { return }
    let start = size > 1_048_576 ? size - 1_048_576 : 0
    try h.seek(toOffset: start)
    let tail = try h.readToEnd() ?? Data()
    let keep = tail.lastIndex(of: 10).map { start + UInt64($0) + 1 } ?? start
    let torn = tail.suffix(Int(size - keep))
    try FileIntegrity.durableWrite(
      Data(torn),
      to: url.deletingPathExtension().appendingPathExtension(UUID().uuidString + ".torn"))
    try h.truncate(atOffset: keep)
    try h.synchronize()
  }
}

struct CachedPreview {
  var fingerprint: String
  var preview: RecordingPreview
}
