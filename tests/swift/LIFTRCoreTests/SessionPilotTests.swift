import Foundation
import LIFTRCore
import SQLite3
import XCTest

@testable import LIFTRPersistence

final class SessionPilotTests: XCTestCase {
  private func root() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "liftr-synthetic-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
  private func recording(schema: Int = 2, count: Int = 501) -> Recording {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let duration = Double(max(0, count - 1)) / 50
    let metadata = RecordingMetadata(
      participantID: "synthetic-session-test-never-train", sessionID: UUID(),
      startedAt: start, endedAt: start.addingTimeInterval(duration), watchWrist: "left",
      watchModel: "synthetic",
      watchOSVersion: "synthetic", schemaVersion: schema, mode: .continuous,
      sessionInfo: schema == 2
        ? .init(
          title: "Synthetic visit", timeZoneIdentifier: "Asia/Singapore",
          startedMonotonicTimestamp: 100, endedMonotonicTimestamp: 100 + duration, synthetic: true)
        : nil)
    return .init(
      metadata: metadata,
      samples: (0..<count).map { n in
        .init(
          timestamp: 100 + Double(n) / 50,
          userAcceleration: .init(x: sin(Double(n) / 10) * 0.1, y: 0, z: 0),
          rotationRate: .init(x: 0, y: 0, z: 0.2),
          gravity: .init(x: 0, y: -1, z: 0), attitude: .init(x: 0, y: 0, z: 0, w: 1))
      })
  }
  private func annotation(_ r: Recording, reps: Int? = nil) -> SetAnnotation {
    .init(
      exerciseID: "machine_chest_press", startTimestamp: 101, endTimestamp: 104, actualReps: reps,
      boundarySource: .manualTap, startTapTimestamp: 100.99, endTapTimestamp: 104.01,
      repCountSource: reps == nil ? .unknown : .humanEntered)
  }
  private func event(_ r: Recording, _ a: SetAnnotation) -> SessionEvent {
    .init(
      recordingID: r.id, sessionID: r.metadata.sessionID,
      createdAt: Date(timeIntervalSince1970: 1_800_000_005),
      monotonicTimestamp: 104.01, kind: .manualSetEnded, origin: "synthetic-test", annotation: a)
  }
  func testBothArrivalOrdersAndRestartRequireMatchingJournalBeforeComplete() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let source = try RecordingStore(directory: base.appendingPathComponent("source"))
    let raw = try await source.save(r)
    try await source.appendEvent(event(r, annotation(r)))
    let journal = try await source.makeJournalSnapshot(recordingID: r.id)
    for journalFirst in [false, true] {
      let dir = base.appendingPathComponent(journalFirst ? "journal-first" : "raw-first")
      let first = try RecordingStore(directory: dir)
      if journalFirst {
        _ = try await first.importJournal(at: journal)
      } else {
        _ = try await first.importFile(at: raw)
      }
      let incomplete = try await first.isSessionComplete(id: r.metadata.sessionID)
      XCTAssertFalse(incomplete)
      let reopened = try RecordingStore(directory: dir)
      if journalFirst {
        _ = try await reopened.importFile(at: raw)
      } else {
        _ = try await reopened.importJournal(at: journal)
      }
      let complete = try await reopened.isSessionComplete(id: r.metadata.sessionID)
      XCTAssertTrue(complete)
      let labels = try await reopened.effectiveAnnotations(recordingID: r.id)
      XCTAssertEqual(labels.count, 1)
      XCTAssertNil(labels[0].actualReps)
      _ = try await reopened.importFile(at: raw)
      _ = try await reopened.importJournal(at: journal)
      let events = try await reopened.events(recordingID: r.id)
      XCTAssertEqual(events.count, 1)
    }
  }
  func testConflictingRawAndJournalIdentityNeverOverwriteCanonical() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base.appendingPathComponent("store"))
    let raw = try await store.save(r)
    let hash = try FileIntegrity.sha256(raw)
    var conflict = r
    conflict.samples[1].userAcceleration.x = 99
    let incoming = base.appendingPathComponent("conflict.json")
    try RecordingJSON.encoder().encode(conflict).write(to: incoming)
    do {
      _ = try await store.importFile(at: incoming)
      XCTFail("conflicting same UUID accepted")
    } catch RecordingStore.StoreError.conflictingPayload {}
    XCTAssertEqual(try FileIntegrity.sha256(raw), hash)
    let journal = SessionJournal(
      metadata: r.metadata, events: [], rawSHA256: String(repeating: "0", count: 64))
    try RecordingJSON.encoder().encode(journal).write(to: incoming)
    do {
      _ = try await store.importJournal(at: incoming)
      XCTFail("wrong raw hash accepted")
    } catch RecordingStore.StoreError.conflictingPayload {}
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: base.appendingPathComponent("store/" + r.id.uuidString + ".journal.json").path))
  }
  func testStaleDigestACKIgnoredAndNewEvidenceRetries() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base)
    _ = try await store.save(r)
    let first = try await store.makeJournalSnapshot(recordingID: r.id)
    let old = try FileIntegrity.sha256(first)
    let accepted = try await store.acknowledgeEvidence(id: r.id, journalSHA256: old)
    XCTAssertTrue(accepted)
    try await store.appendEvent(event(r, annotation(r)))
    let second = try await store.makeJournalSnapshot(recordingID: r.id)
    XCTAssertNotEqual(try FileIntegrity.sha256(second), old)
    XCTAssertEqual(try FileIntegrity.sha256(first), old, "outstanding snapshot must stay immutable")
    let stale = try await store.acknowledgeEvidence(id: r.id, journalSHA256: old)
    XCTAssertFalse(stale)
    let pending = try await store.pendingTransfers()
    XCTAssertEqual(pending.map(\.id), [r.id])
    try await store.acknowledgeDeletedReceipt(id: r.id)
    let after = try await store.pendingTransfers()
    XCTAssertTrue(after.isEmpty)
    let retained = await store.fileURL(id: r.id)
    XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
  }
  func testDeleteDuringEitherPendingHalfPreventsResurrectionAndIndexRebuild() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let source = try RecordingStore(directory: base.appendingPathComponent("source"))
    let raw = try await source.save(r)
    let journal = try await source.makeJournalSnapshot(recordingID: r.id)
    for journalFirst in [false, true] {
      let dir = base.appendingPathComponent(journalFirst ? "jf" : "rf")
      let store = try RecordingStore(directory: dir)
      if journalFirst {
        _ = try await store.importJournal(at: journal)
      } else {
        _ = try await store.importFile(at: raw)
      }
      try await store.deleteSession(id: r.metadata.sessionID)
      let reopened = try RecordingStore(directory: dir)
      for file in [raw, journal] {
        do {
          if file == raw {
            _ = try await reopened.importFile(at: file)
          } else {
            _ = try await reopened.importJournal(at: file)
          }
          XCTFail("deleted session resurrected")
        } catch RecordingStore.StoreError.deleted {}
      }
      // Rebuilding an empty index cannot remove independent durable deletion evidence.
      let marker = dir.appendingPathComponent(r.id.uuidString + ".deleted.json")
      XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
      let empty = try await reopened.list()
      XCTAssertTrue(empty.isEmpty)
    }
  }
  func testUnknownRepsCorrectionsKeepOriginalAndRejectOverlapOrWrongSession() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base)
    let raw = try await store.save(r)
    let originalHash = try FileIntegrity.sha256(raw)
    var a = annotation(r, reps: 7)
    try await store.appendEvent(event(r, a))
    a.actualReps = nil
    a.weightKG = nil
    a.repCountSource = .unknown
    try await store.appendEvent(
      .init(
        recordingID: r.id, sessionID: r.metadata.sessionID, kind: .annotationCorrected,
        origin: "iPhone", annotation: a))
    let effective = try await store.effectiveAnnotations(recordingID: r.id)
    XCTAssertNil(effective.first?.actualReps)
    let evidence = try await store.events(recordingID: r.id)
    XCTAssertEqual(evidence.first?.annotation?.actualReps, 7)
    XCTAssertEqual(try FileIntegrity.sha256(raw), originalHash)
    var overlap = annotation(r, reps: 2)
    overlap.startTimestamp = 103
    overlap.endTimestamp = 105
    do {
      try await store.appendEvent(event(r, overlap))
      XCTFail("overlap accepted")
    } catch RecordingStore.StoreError.invalidAnnotation {}
    var wrong = event(r, a)
    wrong.sessionID = UUID()
    do {
      try await store.appendEvent(wrong)
      XCTFail("wrong session accepted")
    } catch RecordingStore.StoreError.identityMismatch {}
  }
  func testTornEventTailAndDatabaseLossRecoverCompleteOriginalLines() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base)
    _ = try await store.save(r)
    let e = event(r, annotation(r))
    try await store.appendEvent(e)
    let log = base.appendingPathComponent(r.id.uuidString + ".events.jsonl")
    let h = try FileHandle(forWritingTo: log)
    try h.seekToEnd()
    try h.write(contentsOf: Data("{\"id\":\"torn".utf8))
    try h.close()
    let next = SessionEvent(
      recordingID: r.id, sessionID: r.metadata.sessionID, kind: .note, origin: "synthetic",
      note: "after crash")
    let reopened = try RecordingStore(directory: base)
    try await reopened.appendEvent(next)
    let all = try await reopened.events(recordingID: r.id)
    XCTAssertEqual(all.map(\.id), [e.id, next.id])
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: base.path).filter {
        $0.hasSuffix(".torn")
      }.count, 1)
  }
  func testPreparedJournalReplaysBeforeReadinessAfterRestart() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base)
    let raw = try await store.save(r)
    let e = event(r, annotation(r, reps: 3))
    let prepared = SessionJournal(
      metadata: r.metadata, events: [e], rawSHA256: try FileIntegrity.sha256(raw))
    try RecordingJSON.encoder().encode(prepared).write(
      to: base.appendingPathComponent(r.id.uuidString + ".journal.json"))
    let reopened = try RecordingStore(directory: base)
    let complete = try await reopened.isRecordingComplete(id: r.id)
    XCTAssertTrue(complete)
    let restored = try await reopened.events(recordingID: r.id)
    XCTAssertEqual(restored.map(\.id), [e.id])
    let index = try SQLiteRecordingIndex(url: base.appendingPathComponent("recording-index.sqlite"))
    XCTAssertNotNil(try index.state("journal-committed:" + r.id.uuidString))
  }
  func testStreamParserRejectsMalformedTruncatedDuplicateAndReversedWallTimes() throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let url = base.appendingPathComponent("incoming")
    let good = try RecordingJSON.encoder().encode(r)
    var reversed = r
    reversed.metadata.endedAt = r.metadata.startedAt.addingTimeInterval(-1)
    var duplicate = String(data: good, encoding: .utf8)!
    duplicate.removeLast()
    duplicate += ",\"samples\":[]}"
    let bad = [
      Data(good.dropLast()), Data(duplicate.utf8), try RecordingJSON.encoder().encode(reversed),
      Data("{\"samples\":[BROKEN]}".utf8), try RecordingJSON.encoder().encode(recording(count: 1)),
    ]
    for bytes in bad {
      try bytes.write(to: url)
      XCTAssertThrowsError(try StreamingRecordingReader.scan(url))
    }
  }
  func testTaxonomySnapshotAcceptsCustomStableIDAndRejectsUnknown() throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    var r = recording()
    let url = base.appendingPathComponent("incoming")
    r.metadata.exerciseID = "custom_variant"
    try RecordingJSON.encoder().encode(r).write(to: url)
    XCTAssertThrowsError(try StreamingRecordingReader.scan(url))
    r.metadata.sessionInfo?.taxonomySnapshot.append(
      .init(id: "custom_variant", name: "Synthetic custom", equipment: "Synthetic"))
    try RecordingJSON.encoder().encode(r).write(to: url)
    XCTAssertEqual(try StreamingRecordingReader.scan(url).metadata.exerciseID, "custom_variant")
  }
  func testStreamingZIPChecksumsAndPreviousCacheSurvivesFailedRetry() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base.appendingPathComponent("store"))
    _ = try await store.save(r)
    try await store.appendEvent(event(r, annotation(r)))
    _ = try await store.makeJournalSnapshot(recordingID: r.id)
    let output = base.appendingPathComponent("exports")
    let archive = try await store.exportSession(id: r.metadata.sessionID, to: output)
    let hash = try FileIntegrity.sha256(archive)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [
      "-c",
      "import zipfile,json,hashlib,sys;z=zipfile.ZipFile(sys.argv[1]);assert z.testzip() is None;m=json.loads(z.read('manifest.json'));assert m['synthetic'];assert all(hashlib.sha256(z.read(x['path'])).hexdigest()==x['sha256'] and len(z.read(x['path']))==x['size'] for x in m['files']);assert len(m['recordings'])==1",
      archive.path,
    ]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    // A later incomplete journal must fail export before replacing the prior good cache.
    try FileManager.default.removeItem(
      at: base.appendingPathComponent("store/" + r.id.uuidString + ".journal.json"))
    do {
      _ = try await store.exportSession(id: r.metadata.sessionID, to: output)
      XCTFail("incomplete export accepted")
    } catch RecordingStore.StoreError.incompleteSession {}
    XCTAssertEqual(try FileIntegrity.sha256(archive), hash)
  }
  func testBoundedPreviewAndLegacyContinuousSetSummary() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    var r = recording(schema: 1, count: 10_001)
    r.annotations = [annotation(r, reps: 2)]
    let store = try RecordingStore(directory: base)
    _ = try await store.save(r)
    let preview = try await store.loadPreview(id: r.id, maxPoints: 100)
    XCTAssertLessThanOrEqual(preview.waveform.count, 100)
    XCTAssertEqual(preview.sampleCount, 10_001)
    let sessions = try await store.sessions()
    XCTAssertEqual(sessions.first?.setCount, 1)
    let cached = try await store.loadPreview(id: r.id, maxPoints: 100)
    XCTAssertEqual(cached.waveform, preview.waveform)
  }
}

extension SessionPilotTests {
  func testUncommittedJournalCannotCompleteWhileEventCommitFailsThenRecovers() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base)
    let raw = try await store.save(r)
    let e = event(r, annotation(r))
    let journal = SessionJournal(
      metadata: r.metadata, events: [e], rawSHA256: try FileIntegrity.sha256(raw))
    let incoming = base.appendingPathComponent("incoming-journal")
    try RecordingJSON.encoder().encode(journal).write(to: incoming)
    var db: OpaquePointer?
    XCTAssertEqual(
      sqlite3_open(base.appendingPathComponent("recording-index.sqlite").path, &db), SQLITE_OK)
    defer { sqlite3_close(db) }
    XCTAssertEqual(
      sqlite3_exec(
        db,
        "CREATE TRIGGER fail_event BEFORE INSERT ON session_events BEGIN SELECT RAISE(ABORT,'synthetic storage failure'); END",
        nil, nil, nil), SQLITE_OK)
    do {
      _ = try await store.importJournal(at: incoming)
      XCTFail("event commit should fail")
    } catch {}
    let index = try SQLiteRecordingIndex(url: base.appendingPathComponent("recording-index.sqlite"))
    XCTAssertNil(try index.state("journal-committed:" + r.id.uuidString))
    do {
      _ = try await store.isRecordingComplete(id: r.id)
      XCTFail("prepared file alone must not count as complete")
    } catch {}
    XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER fail_event", nil, nil, nil), SQLITE_OK)
    let reopened = try RecordingStore(directory: base)
    let recovered = try await reopened.isRecordingComplete(id: r.id)
    XCTAssertTrue(recovered)
    let events = try await reopened.events(recordingID: r.id)
    XCTAssertEqual(events.map(\.id), [e.id])
  }
  func testSessionDeleteBusyDatabaseRollsBackAllCopiesAndCanRetry() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    var a = recording(schema: 1)
    var b = recording(schema: 1)
    b.metadata.sessionID = a.metadata.sessionID
    let store = try RecordingStore(directory: base)
    let rawA = try await store.save(a)
    let rawB = try await store.save(b)
    var db: OpaquePointer?
    XCTAssertEqual(
      sqlite3_open(base.appendingPathComponent("recording-index.sqlite").path, &db), SQLITE_OK)
    defer { sqlite3_close(db) }
    XCTAssertEqual(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
    do {
      try await store.deleteSession(id: a.metadata.sessionID)
      XCTFail("locked session delete succeeded")
    } catch {}
    XCTAssertTrue(FileManager.default.fileExists(atPath: rawA.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: rawB.path))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: base.appendingPathComponent(
          a.metadata.sessionID.uuidString + ".session-deleted.json"
        ).path))
    XCTAssertEqual(sqlite3_exec(db, "ROLLBACK", nil, nil, nil), SQLITE_OK)
    try await store.deleteSession(id: a.metadata.sessionID)
    XCTAssertFalse(FileManager.default.fileExists(atPath: rawA.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: rawB.path))
    a.metadata.id = UUID()  // same session, different recording must still be rejected.
    do {
      _ = try await store.save(a)
      XCTFail("session tombstone bypassed with new recording UUID")
    } catch RecordingStore.StoreError.deleted {}
  }
  func testDurableTombstoneSurvivesLostDatabaseAndRestoredOldRaw() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base)
    let raw = try await store.save(r)
    let bytes = try Data(contentsOf: raw)
    try await store.deleteSession(id: r.metadata.sessionID)
    for suffix in ["", "-wal", "-shm"] {
      try? FileManager.default.removeItem(
        atPath: base.appendingPathComponent("recording-index.sqlite" + suffix).path)
    }
    try bytes.write(to: raw)
    let rebuilt = try RecordingStore(directory: base)
    let visible = try await rebuilt.list()
    XCTAssertTrue(visible.isEmpty)
    do {
      _ = try await rebuilt.importFile(at: raw)
      XCTFail("lost SQLite index removed tombstone protection")
    } catch RecordingStore.StoreError.deleted {}
  }
  func testCancelledProposalCannotBecomeConfirmedLabelAndCountSourceRemainsSeparate() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base)
    _ = try await store.save(r)
    let p = ExperimentalProposal(
      startTimestamp: 101, endTimestamp: 104, estimatedReps: 8, methodVersion: "synthetic",
      evidence: "synthetic", candidateProvenance: .confirmedContext)
    try await store.appendEvent(
      .init(
        recordingID: r.id, sessionID: r.metadata.sessionID, kind: .proposalCreated,
        origin: "synthetic", proposal: p))
    try await store.appendEvent(
      .init(
        recordingID: r.id, sessionID: r.metadata.sessionID, kind: .proposalContinued,
        origin: "Watch", relatedProposalID: p.id))
    var a = annotation(r, reps: 8)
    a.proposalID = p.id
    a.repCountSource = .acceptedEstimate
    do {
      try await store.appendEvent(
        .init(
          recordingID: r.id, sessionID: r.metadata.sessionID, kind: .proposalConfirmed,
          origin: "Watch", annotation: a))
      XCTFail("stale resumed candidate confirmed")
    } catch RecordingStore.StoreError.invalidEvent {}
    let labels = try await store.effectiveAnnotations(recordingID: r.id)
    XCTAssertTrue(labels.isEmpty)
    let original = try await store.events(recordingID: r.id)
    XCTAssertEqual(original.first?.proposal?.estimatedReps, 8)
    XCTAssertEqual(original.last?.relatedProposalID, p.id)
  }
  func testLegacyVariantSeedsBeforeCorrectionAndExplicitClearPersists() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    var r = recording(schema: 1)
    r.metadata.mode = .set
    r.metadata.equipment = "Synthetic custom handle"
    r.annotations = [annotation(r, reps: 2)]
    let store = try RecordingStore(directory: base)
    _ = try await store.save(r)
    var effective = try await store.effectiveAnnotations(recordingID: r.id)
    XCTAssertEqual(effective.first?.equipment, "Synthetic custom handle")
    var a = effective[0]
    a.equipment = nil
    try await store.appendEvent(
      .init(
        recordingID: r.id, sessionID: r.metadata.sessionID, kind: .annotationCorrected,
        origin: "iPhone", annotation: a))
    effective = try await store.effectiveAnnotations(recordingID: r.id)
    XCTAssertNil(effective.first?.equipment)
    let original = try await store.loadPreview(id: r.id)
    XCTAssertNil(original.annotations.first?.equipment)
  }
}

extension SessionPilotTests {
  func testWallClockMillisecondsPreservedAndLegacyWholeSecondsDecode() throws {
    var m = recording().metadata
    m.startedAt = Date(timeIntervalSince1970: 1_800_000_000.123)
    let bytes = try RecordingJSON.encoder().encode(m)
    let decoded = try RecordingJSON.decoder().decode(RecordingMetadata.self, from: bytes)
    XCTAssertEqual(
      decoded.startedAt.timeIntervalSince1970, m.startedAt.timeIntervalSince1970, accuracy: 0.001)
    let legacy = String(data: bytes, encoding: .utf8)!.replacingOccurrences(of: ".123Z", with: "Z")
    let old = try RecordingJSON.decoder().decode(RecordingMetadata.self, from: Data(legacy.utf8))
    XCTAssertEqual(old.startedAt, Date(timeIntervalSince1970: 1_800_000_000))
    for index in 0..<100 {
      m.startedAt = Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 0.009_876)
      let first = try RecordingJSON.encoder().encode(m)
      let parsed = try RecordingJSON.decoder().decode(RecordingMetadata.self, from: first)
      XCTAssertEqual(
        try RecordingJSON.encoder().encode(parsed), first,
        "Canonical milliseconds must survive journaling/retry")
    }
  }
}

extension SessionPilotTests {
  func testStoredZIPUTF8NamesCRCAndDuplicatePathRejection() throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let zip = base.appendingPathComponent("unicode.zip")
    let writer = try StoredZIPWriter(url: zip)
    _ = try writer.add(path: "sensor/évidence.json", data: Data("synthetic".utf8))
    XCTAssertThrowsError(try writer.add(path: "../unsafe", data: Data()))
    XCTAssertThrowsError(try writer.add(path: "sensor/évidence.json", data: Data()))
    try writer.finish()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [
      "-c",
      "import zipfile,sys;z=zipfile.ZipFile(sys.argv[1]);assert z.testzip() is None;assert z.read('sensor/\\u00e9vidence.json')==b'synthetic'",
      zip.path,
    ]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
  }
}

extension SessionPilotTests {
  func testWholeSecondLegacyEventReplayIsIdempotentWithoutRewritingOriginalBytes() async throws {
    let base = try root()
    defer { try? FileManager.default.removeItem(at: base) }
    let r = recording()
    let store = try RecordingStore(directory: base)
    _ = try await store.save(r)
    let e = event(r, annotation(r))
    try await store.appendEvent(e)
    let old = Data(
      String(data: try RecordingJSON.encoder().encode(e), encoding: .utf8)!.replacingOccurrences(
        of: ".000Z", with: "Z"
      ).utf8)
    let log = base.appendingPathComponent(r.id.uuidString + ".events.jsonl")
    try (old + Data([10])).write(to: log)
    var db: OpaquePointer?
    XCTAssertEqual(
      sqlite3_open(base.appendingPathComponent("recording-index.sqlite").path, &db), SQLITE_OK)
    defer { sqlite3_close(db) }
    var statement: OpaquePointer?
    XCTAssertEqual(
      sqlite3_prepare_v2(db, "UPDATE session_events SET payload=? WHERE id=?", -1, &statement, nil),
      SQLITE_OK)
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    _ = old.withUnsafeBytes {
      sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32(old.count), transient)
    }
    sqlite3_bind_text(statement, 2, e.id.uuidString, -1, transient)
    XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
    sqlite3_finalize(statement)
    let reopened = try RecordingStore(directory: base)
    let recovered = try await reopened.events(recordingID: r.id)
    XCTAssertEqual(recovered.map(\.id), [e.id])
    XCTAssertEqual(try Data(contentsOf: log), old + Data([10]))
    try await reopened.appendEvent(e)
    var near = e
    near.createdAt = e.createdAt.addingTimeInterval(0.001)
    do {
      try await reopened.appendEvent(near)
      XCTFail("Distinct millisecond event accepted as duplicate")
    } catch RecordingStore.StoreError.conflictingPayload {}
    var conflict = e
    conflict.note = "different payload with the same UUID"
    do {
      try await reopened.appendEvent(conflict)
      XCTFail("real conflicting event accepted")
    } catch RecordingStore.StoreError.conflictingPayload {}
  }
}
