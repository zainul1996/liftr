import Foundation
import LIFTRCore
import LIFTRPersistence

#if canImport(WatchConnectivity)
  import WatchConnectivity
  import Combine

  @MainActor
  public final class RecordingTransfer: NSObject, ObservableObject, WCSessionDelegate {
    @Published public private(set) var status = "Not activated"
    @Published public private(set) var receivedCount = 0
    public var onReceive: (@MainActor () -> Void)?
    private let store: RecordingStore
    public init(store: RecordingStore) {
      self.store = store
      super.init()
    }
    private var isSyntheticUITest: Bool {
      #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("--liftr-ui-testing")
          && ProcessInfo.processInfo.environment["LIFTR_UI_TESTING"] == "1"
      #else
        return false
      #endif
    }
    public func activate() {
      if isSyntheticUITest {
        status = "Synthetic test transport disabled"
        return
      }
      guard WCSession.isSupported() else {
        status = "WatchConnectivity unavailable"
        return
      }
      WCSession.default.delegate = self
      WCSession.default.activate()
    }
    public func enqueue(fileURL: URL, recordingID: UUID) {
      if isSyntheticUITest {
        status = "Synthetic test file saved locally"
        return
      }
      #if os(watchOS)
        guard WCSession.default.activationState == .activated else {
          status = "Saved locally. Waiting for connection activation."
          return
        }
        guard
          !WCSession.default.outstandingFileTransfers.contains(where: {
            ($0.file.metadata?["recordingID"] as? String) == recordingID.uuidString
              && ($0.file.metadata?["kind"] as? String ?? "raw") == "raw"
          })
        else { return }
        WCSession.default.transferFile(
          fileURL, metadata: ["recordingID": recordingID.uuidString, "kind": "raw"])
        status = "Queued for iPhone"
      #endif
    }
    public func enqueueJournal(recordingID: UUID) async {
      do {
        let raw = await store.fileURL(id: recordingID)
        guard FileManager.default.fileExists(atPath: raw.path) else {
          status = "Active session details saved locally"
          return
        }
        let url = try await store.makeJournalSnapshot(recordingID: recordingID)
        if isSyntheticUITest {
          status = "Synthetic session details saved locally"
          return
        }
        #if os(watchOS)
          guard WCSession.default.activationState == .activated else {
            status = "Session details saved locally. Waiting for connection."
            return
          }
          let digest = try FileIntegrity.sha256(url)
          guard
            !WCSession.default.outstandingFileTransfers.contains(where: {
              $0.file.metadata?["recordingID"] as? String == recordingID.uuidString
                && $0.file.metadata?["journalSHA256"] as? String == digest
            })
          else { return }
          WCSession.default.transferFile(
            url,
            metadata: [
              "kind": "journal", "recordingID": recordingID.uuidString, "journalSHA256": digest,
            ])
          status = "Raw recording and session details queued"
        #endif
      } catch {
        status = "Session details retained locally. Retry transfer: \(error.localizedDescription)"
      }
    }
    /// Cancels queued copies where the system still permits it. Already delivered copies are separate.
    @discardableResult public func cancelPending(recordingID: UUID) -> Int {
      guard WCSession.isSupported() else { return 0 }
      let pending = WCSession.default.outstandingFileTransfers.filter {
        ($0.file.metadata?["recordingID"] as? String) == recordingID.uuidString
      }
      for transfer in pending { transfer.cancel() }
      return pending.count
    }
    public func retryPending() async {
      if isSyntheticUITest {
        status = "Synthetic test transport disabled"
        return
      }
      #if os(watchOS)
        do {
          for metadata in try await store.pendingTransfers() {
            enqueue(fileURL: await store.fileURL(id: metadata.id), recordingID: metadata.id)
            if metadata.schemaVersion >= 2 { await enqueueJournal(recordingID: metadata.id) }
          }
        } catch { status = "Unable to load pending recordings: \(error.localizedDescription)" }
      #else
        status = "Ready to receive from Apple Watch"
      #endif
    }
    nonisolated public func session(
      _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
      error: (any Error)?
    ) {
      let message =
        error?.localizedDescription ?? (activationState == .activated ? "Ready" : "Not connected")
      let activated = activationState == .activated
      Task { @MainActor in
        self.status = message
        if activated { await self.retryPending() }
      }
    }
    nonisolated public func session(_ session: WCSession, didReceive file: WCSessionFile) {
      // Apple deletes the temporary URL when this delegate callback returns.
      let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString + ".liftr.json")
      let declaredID = file.metadata?["recordingID"] as? String
      let kind = file.metadata?["kind"] as? String ?? "raw"
      let declaredDigest = file.metadata?["journalSHA256"] as? String
      do { try FileManager.default.copyItem(at: file.fileURL, to: temporary) } catch {
        let message = error.localizedDescription
        Task { @MainActor in self.status = "Receive failed: \(message)" }
        return
      }
      Task { @MainActor in
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
          let expectedID = declaredID.flatMap(UUID.init(uuidString:))
          guard declaredID == nil || expectedID != nil else {
            throw RecordingStore.StoreError.identityMismatch
          }
          let id: UUID
          if kind == "journal" {
            if let declaredDigest, try FileIntegrity.sha256(temporary) != declaredDigest {
              throw RecordingStore.StoreError.conflictingPayload
            }
            id = try await store.importJournal(at: temporary, expectedID: expectedID)
          } else if kind == "raw" {
            let imported = try await store.importFile(at: temporary, expectedID: expectedID)
            guard
              let parsed = UUID(
                uuidString: imported.deletingPathExtension().deletingPathExtension()
                  .lastPathComponent)
            else {
              throw RecordingStore.StoreError.identityMismatch
            }
            id = parsed
          } else {
            throw RecordingStore.StoreError.unsupportedSchema
          }
          let complete = try await store.isRecordingComplete(id: id)
          if complete, WCSession.default.activationState == .activated {
            var ack: [String: Any] = [
              "kind": "recordingAcknowledged", "recordingID": id.uuidString,
            ]
            if let digest = try await store.journalDigest(recordingID: id) {
              ack["journalSHA256"] = digest
            }
            WCSession.default.transferUserInfo(ack)
          }
          receivedCount += 1
          status = complete ? "Session safely received" : "Waiting for session details"
          onReceive?()
        } catch RecordingStore.StoreError.deleted {
          if let declaredID, WCSession.default.activationState == .activated {
            WCSession.default.transferUserInfo([
              "kind": "recordingRejectedDeleted", "recordingID": declaredID,
            ])
          }
          status = "A deleted iPhone copy was not restored"
          onReceive?()
        } catch { status = "Import failed: \(error.localizedDescription)" }
      }
    }
    nonisolated public func session(
      _ session: WCSession, didReceiveUserInfo userInfo: [String: Any]
    ) {
      guard let kind = userInfo["kind"] as? String,
        ["recordingAcknowledged", "recordingRejectedDeleted"].contains(kind),
        let raw = userInfo["recordingID"] as? String, let id = UUID(uuidString: raw)
      else { return }
      let digest = userInfo["journalSHA256"] as? String
      Task { @MainActor in
        do {
          if kind == "recordingRejectedDeleted" {
            try await store.acknowledgeTransfer(id: id)
            try await store.acknowledgeDeletedReceipt(id: id)
            status = "iPhone deletion respected. Watch copy kept locally."
          } else if try await store.acknowledgeEvidence(id: id, journalSHA256: digest) {
            status = "Raw recording and session details saved on iPhone"
          } else {
            status = "Older acknowledgement ignored; latest details still pending"
          }
          onReceive?()
        } catch { status = "Acknowledgement could not be saved. Retry remains available." }
      }
    }
    nonisolated public func session(
      _ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: (any Error)?
    ) {
      let message =
        error.map { "Transfer failed: \($0.localizedDescription). Retry from settings." }
        ?? "Delivered. Waiting for iPhone import confirmation."
      let id = fileTransfer.file.metadata?["recordingID"] as? String
      Task { @MainActor in
        if let raw = id, let id = UUID(uuidString: raw),
          let pending = try? await store.pendingTransfers(),
          !pending.contains(where: { $0.id == id })
        {
          return
        }
        self.status = message
      }
    }
    #if os(iOS)
      nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {}
      nonisolated public func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    #endif
  }
#endif
