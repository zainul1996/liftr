import Charts
import LIFTRCore
import SwiftUI

private struct SetEditorRequest: Identifiable {
  let id = UUID()
  let recordingID: UUID
  let annotation: SetAnnotation
  let proposal: ExperimentalProposal?
}

struct SessionDetailView: View {
  let sessionID: UUID
  @EnvironmentObject private var library: PhoneLibrary
  @Environment(\.dismiss) private var dismiss
  @State private var detail: PhoneSessionDetail?
  @State private var isReady = false
  @State private var isLoading = false
  @State private var loadGeneration = 0
  @State private var loadError: String?
  @State private var showRename = false
  @State private var showDelete = false
  @State private var isDeleting = false
  @State private var isPreparing = false
  @State private var exportError: String?
  @State private var share: ShareFiles?
  @State private var editor: SetEditorRequest?
  @State private var previewID: UUID?
  private var summary: SessionSummary? { library.session(sessionID) }
  private var busy: Bool { isPreparing || isDeleting }
  private var preview: RecordingPreview? {
    detail?.recordings.first { $0.metadata.id == previewID } ?? detail?.recordings.first
  }

  var body: some View {
    List {
      if let summary { header(summary) }
      if !isReady && loadError == nil {
        Section {
          Label("Waiting for session details", systemImage: "arrow.triangle.2.circlepath")
            .font(.headline).accessibilityIdentifier("session.waiting")
          Text(
            "Motion has arrived. Labels and app suggestions are still transferring from your Watch. Editing and export will become available when both are saved."
          )
          .font(.footnote).foregroundStyle(.secondary)
          Button("Check again") {
            Task {
              await library.refreshConnection()
              await load()
            }
          }
        }
      }
      if let loadError {
        Section {
          Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
          Button("Try again") { Task { await load() } }.accessibilityIdentifier(
            "session.load.retry")
        }
      } else if isLoading && detail == nil && isReady {
        Section { ProgressView("Preparing session preview") }
      }
      if let detail {
        labelSection(detail)
        suggestionSection(detail)
        motionSection(detail)
        diagnosticsSection(detail)
      }
      exportSection
      Section {
        Button("Delete from iPhone", role: .destructive) { showDelete = true }
          .disabled(busy).accessibilityIdentifier("session.delete")
      }
    }
    .navigationTitle("Session").navigationBarTitleDisplayMode(.inline)
    .task { await load() }
    .onChange(of: library.receivedCount) { _, _ in Task { await load() } }
    .onChange(of: library.readySessionIDs) { _, _ in Task { await load() } }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button("Rename", systemImage: "pencil") { showRename = true }
          .disabled(!isReady || busy).accessibilityIdentifier("session.rename")
      }
    }
    .sheet(item: $share) { NativeShareSheet(urls: $0.urls) }
    .sheet(isPresented: $showRename) {
      RenameSessionView(title: summary?.title ?? "Session") { title in
        try await library.renameSession(sessionID, title: title)
      }
    }
    .sheet(item: $editor) { request in
      ReviewSetView(
        annotation: request.annotation, proposal: request.proposal,
        exercises: library.exerciseDefinitions(recordingID: request.recordingID)
      ) { annotation in
        try await library.saveLabel(
          annotation, recordingID: request.recordingID,
          sessionID: sessionID, confirming: request.proposal)
        await load()
      }
    }
    .confirmationDialog(
      "Delete this iPhone session?", isPresented: $showDelete,
      titleVisibility: .visible
    ) {
      Button("Delete from iPhone", role: .destructive) {
        isDeleting = true
        Task {
          defer { isDeleting = false }
          if await library.deleteSession(sessionID) { dismiss() }
        }
      }.accessibilityIdentifier("session.confirmDelete")
      Button("Cancel", role: .cancel) {}.accessibilityIdentifier("session.cancelDelete")
    } message: {
      Text(
        "This removes this iPhone's motion files, labels, review history and cached ZIP. Automatic Watch retries will not restore it. Watch copies, previously shared files and system backups are separate."
      )
    }
  }

  private func header(_ summary: SessionSummary) -> some View {
    Section {
      VStack(alignment: .leading, spacing: 12) {
        Text(summary.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("session.title")
        Text(summary.startedAt, format: .dateTime.weekday(.wide).month().day().hour().minute())
          .foregroundStyle(.secondary)
        HStack(spacing: 20) {
          Label(summary.duration.sessionDuration, systemImage: "clock")
          Text("\(summary.setCount) labelled \(summary.setCount == 1 ? "set" : "sets")")
        }.font(.subheadline)
        Label(isReady ? "Saved on this iPhone" : "Motion received", systemImage: "iphone")
          .font(.caption).foregroundStyle(isReady ? Color.liftrLime : .secondary)
        if summary.hasInterruptedRecording {
          Label(
            "Interrupted recording · some motion may be missing",
            systemImage: "exclamationmark.triangle"
          )
          .font(.caption).foregroundStyle(.orange)
        }
      }.padding(.vertical, 8)
    }
  }

  @ViewBuilder private func labelSection(_ detail: PhoneSessionDetail) -> some View {
    Section {
      if detail.sets.isEmpty {
        Text("No labelled sets yet.").font(.headline)
        Text(
          "Your raw motion is still saved. Review an app suggestion when it matches what you did, or mark sets on your Watch next time."
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(detail.sets) { set in
        VStack(alignment: .leading, spacing: 9) {
          HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
              Text(library.exerciseName(set.annotation.exerciseID, recordingID: set.recordingID))
                .font(.headline)
              Text(labelSummary(set.annotation)).font(.subheadline).foregroundStyle(Color.liftrLime)
            }
            Spacer(minLength: 8)
            Button("Edit") {
              editor = .init(
                recordingID: set.recordingID, annotation: set.annotation, proposal: nil)
            }.buttonStyle(.bordered).disabled(!isReady || busy)
              .accessibilityIdentifier("set.edit.\(set.annotation.id.uuidString)")
          }
          if let equipment = set.annotation.equipment, !equipment.isEmpty {
            Text(equipment).font(.caption).foregroundStyle(.secondary)
          }
          Text(
            interval(
              set.annotation.startTimestamp, set.annotation.endTimestamp, first: set.firstTimestamp)
          )
          .font(.caption).foregroundStyle(.secondary)
          if set.annotation.boundarySource == .estimatedConfirmed {
            Label(
              "You confirmed this suggestion. Its start and end remain estimates.",
              systemImage: "wand.and.stars"
            )
            .font(.caption).foregroundStyle(.orange)
          }
          if set.annotation.repCountSource == .acceptedEstimate {
            Text("Count accepted from an app estimate · not a manually counted total")
              .font(.caption).foregroundStyle(.orange)
          }
          let legacy = library.legacyReviews(for: set.recordingID)
          if !set.corrections.isEmpty || !legacy.isEmpty {
            DisclosureGroup("Review history · \(set.corrections.count + legacy.count)") {
              if let original = set.original {
                historyRow("Original label", annotation: original)
              }
              ForEach(legacy) { review in
                VStack(alignment: .leading, spacing: 4) {
                  Text(review.reviewedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                  Text(exerciseName(review.exerciseID))
                  Text(review.actualReps.map { "\($0) reps" } ?? "Reps unknown").font(.caption)
                  if let weight = review.weightKG {
                    Text("\(weight.formatted()) kg").font(.caption)
                  }
                }
              }
              ForEach(set.corrections) { event in
                if let annotation = event.annotation {
                  historyRow(
                    event.createdAt.formatted(date: .abbreviated, time: .shortened),
                    annotation: annotation)
                }
              }
            }.font(.caption).accessibilityIdentifier("set.history.\(set.id.uuidString)")
          }
        }.padding(.vertical, 7)
      }
    } header: {
      Text("Your labels")
    } footer: {
      Text(
        "Only your saved labels are treated as confirmed. Time outside these intervals stays unlabelled; the complete recording is retained."
      )
    }
  }

  @ViewBuilder private func suggestionSection(_ detail: PhoneSessionDetail) -> some View {
    Section {
      Text(
        "Experimental suggestions can miss or add sets. A count is a proposal, not your actual rep label."
      )
      .font(.footnote).foregroundStyle(.secondary)
      if detail.suggestions.isEmpty {
        Text("No app suggestions were saved.").foregroundStyle(.secondary)
      }
      ForEach(detail.suggestions) { suggestion in
        VStack(alignment: .leading, spacing: 9) {
          HStack {
            Label(
              suggestion.status,
              systemImage: suggestion.isConfirmed ? "checkmark.circle" : "sparkle"
            )
            .font(.caption.bold()).foregroundStyle(.orange)
            Spacer()
            Text(suggestion.proposal.estimatedReps.map { "\($0) proposed reps" } ?? "Reps unknown")
              .font(.caption.bold())
          }
          Text(
            suggestion.proposal.candidateExerciseIDs.isEmpty
              ? "Exercise unknown"
              : suggestion.proposal.candidateExerciseIDs.map {
                library.exerciseName($0, recordingID: suggestion.recordingID)
              }.joined(separator: " · ")
          )
          .font(.subheadline).fixedSize(horizontal: false, vertical: true)
          Text(candidateContext(suggestion.proposal))
            .font(.caption).foregroundStyle(.secondary)
          Text(
            interval(
              suggestion.proposal.startTimestamp, suggestion.proposal.endTimestamp,
              first: suggestion.firstTimestamp)
          ).font(.caption).foregroundStyle(.secondary)
          if suggestion.proposal.lowMotion {
            Text("Low wrist motion · manual review recommended").font(.caption).foregroundStyle(
              .orange)
          }
          if suggestion.canReview {
            HStack {
              Button("Review") { review(suggestion) }.buttonStyle(.bordered)
                .accessibilityIdentifier("suggestion.review.\(suggestion.id.uuidString)")
              Button("Not a set") {
                Task {
                  do {
                    try await library.reject(suggestion, sessionID: sessionID)
                    await load()
                  } catch { library.errorMessage = error.localizedDescription }
                }
              }.buttonStyle(.borderless).accessibilityIdentifier(
                "suggestion.reject.\(suggestion.id.uuidString)")
            }.disabled(!isReady || busy)
          }
        }.padding(.vertical, 7)
      }
    } header: {
      Text("App suggestions")
    }
  }

  @ViewBuilder private func motionSection(_ detail: PhoneSessionDetail) -> some View {
    Section("Motion preview") {
      if detail.recordings.count > 1 {
        Picker("Recording", selection: $previewID) {
          ForEach(detail.recordings, id: \.metadata.id) { item in
            Text(item.metadata.startedAt, format: .dateTime.hour().minute().second()).tag(
              Optional(item.metadata.id))
          }
        }.accessibilityIdentifier("session.preview.recording")
      }
      if let preview, let first = preview.firstTimestamp, !preview.waveform.isEmpty {
        Chart(preview.waveform, id: \.timestamp) { point in
          LineMark(
            x: .value("Seconds", point.timestamp - first),
            y: .value("Acceleration, g", point.accelerationMagnitude)
          )
          .foregroundStyle(Color.liftrLime)
        }.frame(height: 150).chartXAxisLabel("Seconds from first motion sample")
          .chartYAxisLabel("User acceleration, g").accessibilityLabel(
            "Bounded acceleration preview")
        Text(
          "The preview uses fewer points. The session ZIP retains every raw motion sample, including unlabelled time."
        )
        .font(.caption).foregroundStyle(.secondary)
      } else {
        Text("No preview samples available.").foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private func diagnosticsSection(_ detail: PhoneSessionDetail) -> some View {
    Section {
      DisclosureGroup("Recording details") {
        ForEach(detail.recordings, id: \.metadata.id) { recording in
          VStack(alignment: .leading, spacing: 5) {
            LabeledContent("Samples", value: "\(recording.sampleCount)")
              .accessibilityIdentifier("quality.samples.\(recording.metadata.id.uuidString)")
              .accessibilityValue("\(recording.sampleCount)")
            if let rate = recording.measuredHz {
              LabeledContent(
                "Observed rate",
                value: "\(rate.formatted(.number.precision(.fractionLength(1)))) Hz")
            }
            LabeledContent(
              "Largest sample gap",
              value: "\(recording.largestGap.formatted(.number.precision(.fractionLength(3)))) s")
            LabeledContent("Watch", value: recording.metadata.watchModel)
            LabeledContent("Wrist", value: recording.metadata.watchWrist)
            Text("Recording \(recording.metadata.id.uuidString)").font(.caption.monospaced())
              .textSelection(.enabled)
          }.font(.caption).padding(.vertical, 5)
        }
        Text("Session \(sessionID.uuidString)").font(.caption.monospaced()).textSelection(.enabled)
        Text("\(detail.events.count) preserved session events").font(.caption)
      }.accessibilityIdentifier("session.diagnostics")
    }
  }

  private var exportSection: some View {
    Section {
      Button {
        Task { await export() }
      } label: {
        if isPreparing {
          HStack {
            ProgressView()
            Text("Preparing session ZIP…")
          }
        } else {
          Label("Export session ZIP", systemImage: "square.and.arrow.up")
        }
      }.disabled(!isReady || busy).accessibilityIdentifier("session.export")
      if let exportError {
        Text(exportError).font(.footnote).foregroundStyle(.orange)
        Button("Try export again") { Task { await export() } }
          .disabled(!isReady || busy).accessibilityIdentifier("session.export.retry")
      }
      Text(
        "One ZIP with this session's motion, original labels, your reviews and app suggestions. Save to Files or share it after preparation."
      )
      .font(.footnote).foregroundStyle(.secondary)
    }
  }

  private func historyRow(_ title: String, annotation: SetAnnotation) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).foregroundStyle(.secondary)
      Text(exerciseName(annotation.exerciseID))
      Text(labelSummary(annotation))
      if let equipment = annotation.equipment { Text(equipment).foregroundStyle(.secondary) }
    }.padding(.vertical, 3)
  }
  private func candidateContext(_ proposal: ExperimentalProposal) -> String {
    switch proposal.candidateProvenance {
    case .independent: "Exercise proposed from motion · experimental"
    case .confirmedContext: "Exercise carried forward from your confirmed set"
    case .manualContext: "Exercise follows your manual selection"
    case .unknown, nil: "Exercise source was not recorded"
    }
  }
  private func labelSummary(_ annotation: SetAnnotation) -> String {
    let count = annotation.actualReps.map { "\($0) reps" } ?? "Reps unknown"
    return count + (annotation.weightKG.map { " · \($0.formatted()) kg" } ?? "")
  }
  private func interval(_ start: TimeInterval, _ end: TimeInterval, first: TimeInterval?) -> String
  {
    guard let first else { return "Saved interval" }
    return
      "\(max(0, start - first).sessionDuration)–\(max(0, end - first).sessionDuration) into recording"
  }
  private func review(_ suggestion: PhoneSuggestion) {
    let proposal = suggestion.proposal
    let annotation = SetAnnotation(
      exerciseID: proposal.candidateExerciseIDs.first ?? "other",
      startTimestamp: proposal.startTimestamp, endTimestamp: proposal.endTimestamp,
      actualReps: nil, weightKG: nil, boundarySource: .estimatedConfirmed,
      confirmedAt: Date(), proposalID: proposal.id, repCountSource: .unknown)
    editor = .init(recordingID: suggestion.recordingID, annotation: annotation, proposal: proposal)
  }
  private func load() async {
    loadGeneration += 1
    let generation = loadGeneration
    isLoading = true
    loadError = nil
    defer { if generation == loadGeneration { isLoading = false } }
    do {
      let ready = try await library.canReview(sessionID)
      guard generation == loadGeneration else { return }
      isReady = ready
      guard ready else {
        detail = nil
        return
      }
      let loaded = try await library.detail(for: sessionID)
      guard generation == loadGeneration else { return }
      detail = loaded
      if !loaded.recordings.contains(where: { $0.metadata.id == previewID }) {
        previewID = loaded.recordings.first?.metadata.id
      }
    } catch {
      if generation == loadGeneration {
        loadError = "Could not read session: \(error.localizedDescription)"
      }
    }
  }
  private func export() async {
    isPreparing = true
    exportError = nil
    defer { isPreparing = false }
    do { share = ShareFiles(urls: [try await library.exportSession(sessionID)]) } catch {
      exportError = "Could not prepare the ZIP. \(error.localizedDescription)"
    }
  }
}

private struct RenameSessionView: View {
  let save: (String) async throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var title: String
  @State private var isSaving = false
  @State private var error: String?
  init(title: String, save: @escaping (String) async throws -> Void) {
    _title = State(initialValue: title)
    self.save = save
  }
  var body: some View {
    NavigationStack {
      Form {
        Section("Session name") {
          TextField("Session name", text: $title).accessibilityIdentifier("session.rename.field")
          Text("Your name changes. The session and its data stay together.").font(.footnote)
            .foregroundStyle(.secondary)
        }
        if let error { Text(error).foregroundStyle(.orange) }
      }.navigationTitle("Rename session").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }.disabled(isSaving)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              isSaving = true
              Task {
                defer { isSaving = false }
                do {
                  try await save(title)
                  dismiss()
                } catch { self.error = error.localizedDescription }
              }
            }.disabled(
              isSaving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || title.count > 120
            )
            .accessibilityIdentifier("session.rename.save")
          }
        }
    }
  }
}

private struct ReviewSetView: View {
  let annotation: SetAnnotation
  let proposal: ExperimentalProposal?
  let exercises: [ExerciseDefinition]
  let save: (SetAnnotation) async throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var exerciseID: String
  @State private var reps: String
  @State private var knownReps: Bool
  @State private var weight: String
  @State private var equipment: String
  @State private var error: String?
  @State private var isSaving = false
  init(
    annotation: SetAnnotation, proposal: ExperimentalProposal?, exercises: [ExerciseDefinition],
    save: @escaping (SetAnnotation) async throws -> Void
  ) {
    self.annotation = annotation
    self.proposal = proposal
    self.exercises = exercises
    self.save = save
    _exerciseID = State(initialValue: annotation.exerciseID)
    _reps = State(initialValue: annotation.actualReps.map(String.init) ?? "")
    _knownReps = State(initialValue: annotation.actualReps != nil)
    _weight = State(initialValue: annotation.weightKG.map { String($0) } ?? "")
    _equipment = State(initialValue: annotation.equipment ?? "")
  }
  private var parsedWeight: Double? { Double(weight.replacingOccurrences(of: ",", with: ".")) }
  private var valid: Bool {
    (!knownReps || Int(reps).map { $0 >= 0 } == true)
      && (weight.isEmpty || parsedWeight.map { $0.isFinite && $0 >= 0 } == true)
  }
  var body: some View {
    NavigationStack {
      Form {
        if let proposal {
          Section {
            Label("Experimental suggestion", systemImage: "sparkle").foregroundStyle(.orange)
            Text(
              proposal.estimatedReps.map {
                "App suggestion: \($0) reps. Enter your own count below, or leave it unknown."
              }
                ?? "The app did not provide a count. Leave it unknown if you are not sure."
            )
            .font(.footnote).foregroundStyle(.secondary)
            Text("Start and end times remain estimates.").font(.footnote).foregroundStyle(
              .secondary)
          }
        }
        Section("Your label") {
          Picker("Exercise", selection: $exerciseID) {
            if !exercises.contains(where: { $0.id == exerciseID }) {
              Text(exerciseID).tag(exerciseID)
            }
            ForEach(exercises) { Text($0.name).tag($0.id) }
          }.pickerStyle(.menu).accessibilityIdentifier("review.exercise")
          TextField("Machine or variant, optional", text: $equipment).accessibilityIdentifier(
            "review.equipment")
        }
        Section("Repetitions") {
          Toggle("Actual reps known", isOn: $knownReps).accessibilityIdentifier("review.repsKnown")
          if knownReps {
            TextField("Actual repetitions", text: $reps).keyboardType(.numberPad)
              .accessibilityIdentifier("review.reps")
          } else {
            Text("Reps unknown").foregroundStyle(.secondary)
          }
        }
        Section("Weight") {
          TextField("Weight in kg, optional", text: $weight).keyboardType(.decimalPad)
            .accessibilityIdentifier("review.weight")
        }
        Section {
          Text("Saving keeps the original motion and labels. Your review is recorded separately.")
            .font(.footnote).foregroundStyle(.secondary)
          if let error { Text(error).foregroundStyle(.orange) }
        }
      }.navigationTitle(proposal == nil ? "Review set" : "Confirm suggestion")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }.disabled(isSaving)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              guard valid else { return }
              var updated = annotation
              updated.exerciseID = exerciseID
              updated.actualReps = knownReps ? Int(reps) : nil
              if !knownReps {
                updated.repCountSource = .unknown
              } else if updated.actualReps != annotation.actualReps {
                updated.repCountSource = .humanEntered
              }
              updated.weightKG = weight.isEmpty ? nil : parsedWeight
              let variant = equipment.trimmingCharacters(in: .whitespacesAndNewlines)
              updated.equipment = variant.isEmpty ? nil : variant
              updated.confirmedAt = Date()
              isSaving = true
              Task {
                defer { isSaving = false }
                do {
                  try await save(updated)
                  dismiss()
                } catch { self.error = error.localizedDescription }
              }
            }.disabled(!valid || isSaving).accessibilityIdentifier("review.save")
          }
        }
    }.tint(.liftrLime)
  }
}
