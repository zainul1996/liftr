import LIFTRCore
import LIFTRSync
import SwiftUI

struct RecordingHomeView: View {
  @ObservedObject var controller: RecordingController
  @State private var showingExercises = false
  @State private var showingRecordings = false
  @State private var showingReps = false
  @State private var showingWeight = false
  @State private var showingVariant = false
  @State private var confirmingEnd = false
  @State private var reviewRevision = 0
  @State private var recordingToDelete: RecordingMetadata?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 10) {
          if controller.sessionStartedAt != nil { sessionTimer }
          switch controller.phase {
          case .preparing, .saving:
            ProgressView(controller.phase == .saving ? "Saving label" : "Preparing session")
          case .recording: recording
          case .review: review
          case .ready, .rest: ready
          }
        }.padding(.horizontal, 4)
      }
      .id("\(controller.phase)-\(reviewRevision)")
      .navigationTitle(navigationTitle)
      .navigationBarTitleDisplayMode(.inline)
      .sheet(isPresented: $showingExercises, onDismiss: resetReviewScroll) { exercises }
      .sheet(isPresented: $showingRecordings) { recordings }
      .sheet(isPresented: $showingReps, onDismiss: resetReviewScroll) {
        RepsEntryView(controller: controller)
      }
      .sheet(isPresented: $showingWeight, onDismiss: resetReviewScroll) {
        WeightEntryView(controller: controller)
      }
      .sheet(isPresented: $showingVariant) {
        NavigationStack {
          VStack {
            TextField("Machine variant", text: $controller.equipmentVariant)
            Button("Done") { showingVariant = false }
          }.navigationTitle("Variant")
        }
      }
      .alert(
        "Session notice",
        isPresented: Binding(
          get: { controller.errorMessage != nil },
          set: { if !$0 { controller.errorMessage = nil } })
      ) {
        Button("OK") { controller.errorMessage = nil }
      } message: {
        Text(controller.errorMessage ?? "")
      }
      .confirmationDialog(
        "End this session?", isPresented: $confirmingEnd, titleVisibility: .visible
      ) {
        Button("End Session") { Task { await controller.finishWorkout() } }.accessibilityIdentifier(
          "watch.confirmEnd")
        Button("Keep recording", role: .cancel) {}
      } message: {
        Text(
          "Raw motion will be saved. If a set needs a label, review it first or leave it unlabelled."
        )
      }
    }.tint(.green)
  }
  private func resetReviewScroll() {
    if controller.phase == .review { reviewRevision += 1 }
  }
  private var navigationTitle: String {
    #if DEBUG && targetEnvironment(simulator)
      if SimulatorTestSupport.enabled { return "SYNTHETIC" }
    #endif
    return "LIFTR"
  }
  private var sessionTimer: some View {
    HStack {
      Circle().fill(controller.continuousCaptureStopped ? .orange : .red).frame(width: 6, height: 6)
      Text("Session").font(.caption2)
      Spacer(minLength: 2)
      if let date = controller.sessionStartedAt {
        if let end = controller.sessionStoppedAt {
          let seconds = Int(max(0, end.timeIntervalSince(date)))
          Text("\(seconds / 60):\(String(format: "%02d", seconds % 60))").monospacedDigit().font(
            .caption)
        } else {
          Text(date, style: .timer).monospacedDigit().font(.caption)
        }
      }
    }.accessibilityIdentifier("watch.sessionTimer")
  }
  private var exerciseButton: some View {
    Button {
      showingExercises = true
    } label: {
      VStack(spacing: 3) {
        Text(controller.selectedExercise?.name ?? "Choose exercise").font(.caption)
          .multilineTextAlignment(.center)
        Text("Change exercise").font(.caption2).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity).padding(.vertical, 4)
    }.buttonStyle(.plain).accessibilityIdentifier("watch.exercise")
      .disabled(controller.labelsLockedForSaveRetry)
  }
  private var ready: some View {
    VStack(spacing: 10) {
      if controller.isContinuousRecording {
        Button("Start set") {
          if controller.selectedExercise == nil {
            showingExercises = true
          } else {
            Task { await controller.startSet() }
          }
        }
        .buttonStyle(.borderedProminent).foregroundStyle(.black)
        .accessibilityIdentifier("watch.startSet")
        .disabled(controller.continuousCaptureStopped)
        exerciseButton
        if controller.continuousCaptureStopped {
          Text("Capture stopped. Retry End Session to save.").font(.caption2).foregroundStyle(
            .orange)
        } else {
          Text(controller.activityState).font(.caption2).foregroundStyle(.secondary)
          Text("Raw capture continues through rest.").font(.caption2).foregroundStyle(.secondary)
          Text("\(controller.annotatedSetCount) labelled sets").font(.caption2)
        }
        if let rest = controller.restStartedAt {
          HStack {
            Text("Rest")
            Spacer()
            Text(rest, style: .timer).monospacedDigit()
          }.font(.caption2).foregroundStyle(.secondary)
        }
      } else if controller.workout.isActive {
        Text("Motion is retained. Finish the Health workout below.").font(.caption)
      } else {
        Button("Start Session") { Task { await controller.startSession() } }
          .buttonStyle(.borderedProminent).foregroundStyle(.black)
          .accessibilityIdentifier("watch.start")
        Text("Records the whole session, including rest.").font(.caption2).foregroundStyle(
          .secondary)
        Toggle("Experimental prompts", isOn: $controller.pilotEnabled).font(.caption2)
          .accessibilityIdentifier("watch.pilot")
        Text("Prompts can be wrong. Mark and label sets manually at any time.").font(.caption2)
          .foregroundStyle(.secondary)
        exerciseButton
      }
      if controller.isContinuousRecording || controller.workout.isActive {
        Button("End Session") { confirmingEnd = true }.tint(.gray)
          .accessibilityIdentifier("watch.endWorkout")
      }
      if controller.isContinuousRecording {
        sensorStatus
      }
      Button("Recordings · \(controller.recentRecordings.count)") { showingRecordings = true }
        .font(.caption).accessibilityIdentifier("watch.recordings")
      SyncStatusView(transfer: controller.transfer)
      if controller.pendingDraftCount > 0 {
        Text("\(controller.pendingDraftCount) unfinished recording(s) retained.").font(.caption2)
          .foregroundStyle(.orange)
        Button("Recover recordings") { Task { await controller.recoverDrafts() } }
          .font(.caption2).disabled(controller.isContinuousRecording).accessibilityIdentifier(
            "watch.recover")
      }
    }
  }
  private var sensorStatus: some View {
    VStack(spacing: 3) {
      Text("\(controller.quality.sampleCount) samples").font(.caption2)
        .accessibilityIdentifier("watch.samples")
      if let rate = controller.quality.measuredHz {
        Text("\(rate, specifier: "%.1f") Hz measured").font(.caption2)
      }
      if controller.quality.gapCount > 0 || controller.quality.rejectedSamples > 0 {
        Text("\(controller.quality.gapCount) gaps · \(controller.quality.rejectedSamples) rejected")
          .font(.caption2).foregroundStyle(.orange)
      }
    }.foregroundStyle(.secondary)
  }
  private var recording: some View {
    VStack(spacing: 8) {
      Button("Done") { controller.endSet() }.buttonStyle(.borderedProminent).tint(.red)
        .accessibilityIdentifier("watch.endSet")
      Text(controller.selectedExercise?.name ?? "Manual set").font(.caption).multilineTextAlignment(
        .center)
      if let date = controller.recordingStartedAt {
        Text(date, style: .timer).font(.title3).monospacedDigit()
      }
      Text("Manual set marker active").font(.caption2).foregroundStyle(.secondary)
      if let reps = controller.experimentalReps {
        Text("Experimental count · \(reps)").font(.caption2).foregroundStyle(.orange)
      } else {
        Text("Reps unknown").font(.caption2).foregroundStyle(.secondary)
      }
      Text("A prompt may appear after motion stops. Raw capture keeps running.").font(.caption2)
        .foregroundStyle(.secondary)
      sensorStatus
      Button("End Session") { confirmingEnd = true }.font(.caption).tint(.gray)
        .accessibilityIdentifier("watch.endWorkout")
    }
  }
  private var review: some View {
    VStack(spacing: 8) {
      Text(controller.pendingProposal == nil ? "Label set" : "Set finished?").font(.headline)
        .accessibilityIdentifier("watch.reviewTitle")
      if controller.endingRequested {
        Text("Save or leave unlabelled to finish.").font(.caption2).foregroundStyle(.orange)
      }
      if let proposal = controller.pendingProposal {
        Text(controller.reviewEstimatedReps.map { "Estimate · \($0) reps" } ?? "Reps unknown")
          .font(.caption2).foregroundStyle(.orange).accessibilityIdentifier("watch.estimate")
        if proposal.lowMotion
          && proposal.candidateExerciseIDs.contains(where: { $0.hasPrefix("seated_leg_") })
        {
          Text("From your leg-machine context").font(.caption2).foregroundStyle(.secondary)
          Button("Leg extension") {
            if let e = ExerciseLibrary.find(id: "seated_leg_extension") {
              controller.selectExercise(e)
            }
          }
          .font(.caption).accessibilityIdentifier("watch.quickLegExtension")
          Button("Leg curl") {
            if let e = ExerciseLibrary.find(id: "seated_leg_curl") { controller.selectExercise(e) }
          }
          .font(.caption).accessibilityIdentifier("watch.quickLegCurl")
        }
      }
      exerciseButton
      Button {
        showingReps = true
      } label: {
        Text(
          controller.actualReps == 0
            ? "Actual reps · unknown" : "Actual reps · \(controller.actualReps)")
      }.disabled(controller.labelsLockedForSaveRetry).accessibilityIdentifier("watch.repsEntry")
      Button(
        controller.weightKnown
          ? "Weight · \(controller.weightKG.formatted(.number.precision(.fractionLength(0...1)))) kg"
          : "Weight · unknown"
      ) {
        showingWeight = true
      }.buttonStyle(.plain).font(.caption2).foregroundStyle(.secondary)
        .disabled(controller.labelsLockedForSaveRetry).accessibilityIdentifier("watch.weight")
      if controller.actualReps > 0 || controller.labelsLockedForSaveRetry {
        Button(controller.labelsLockedForSaveRetry ? "Retry label save" : "Save actual count") {
          Task { await controller.saveSet() }
        }.buttonStyle(.borderedProminent).foregroundStyle(.black)
          .disabled(controller.selectedExercise == nil).accessibilityIdentifier("watch.save")
      }
      if !controller.labelsLockedForSaveRetry {
        Button("Save reps unknown") { Task { await controller.saveSet(unknownReps: true) } }
          .buttonStyle(.borderedProminent).foregroundStyle(.black)
          .disabled(controller.selectedExercise == nil).accessibilityIdentifier("watch.saveUnknown")
        Button("Machine variant") { showingVariant = true }.font(.caption2).accessibilityIdentifier(
          "watch.variant")
        Button("Still exercising") { Task { await controller.stillExercising() } }.font(.caption)
          .disabled(controller.continuousCaptureStopped).accessibilityIdentifier(
            "watch.stillExercising")
        Button(controller.pendingProposal == nil ? "Leave unlabelled" : "Not a set") {
          Task { await controller.leaveIntervalUnlabelled() }
        }.font(.caption).tint(.gray).accessibilityIdentifier("watch.reject")
        Button("End Session") { confirmingEnd = true }.font(.caption).tint(.gray)
          .accessibilityIdentifier("watch.endWorkout")
      } else {
        Text(
          controller.continuousCaptureStopped
            ? "Capture stopped. Label frozen for retry."
            : "Label frozen for retry. Raw capture continues."
        )
        .font(.caption2).foregroundStyle(.orange)
        if !controller.continuousCaptureStopped {
          Button("Stop capture, keep draft") {
            Task { await controller.stopCaptureForLabelRetry() }
          }
          .font(.caption2).tint(.gray).accessibilityIdentifier("watch.stopForRetry")
        }
      }
    }
  }
  private var exercises: some View {
    NavigationStack {
      List(ExerciseLibrary.all) { exercise in
        Button {
          let startsSet =
            controller.phase == .rest && controller.isContinuousRecording
            && !controller.continuousCaptureStopped
          controller.selectExercise(exercise)
          showingExercises = false
          if startsSet { Task { await controller.startSet() } }
        } label: {
          VStack(alignment: .leading, spacing: 3) {
            Text(exercise.name)
            Text(exercise.equipment).font(.caption2).foregroundStyle(.secondary)
          }
        }.accessibilityIdentifier("exercise." + exercise.id)
      }.navigationTitle("Exercise")
    }
  }
  private var recordings: some View {
    NavigationStack {
      List {
        if controller.recentRecordings.isEmpty {
          Text("Your saved sessions will appear here.").foregroundStyle(.secondary)
        }
        ForEach(controller.recentRecordings) { metadata in
          VStack(alignment: .leading, spacing: 4) {
            Text(
              metadata.mode == .continuous
                ? "Session"
                : (ExerciseLibrary.find(id: metadata.exerciseID ?? "")?.name ?? "Recording")
            ).font(.headline)
            Text(metadata.startedAt, style: .date).font(.caption2)
            Text(metadata.startedAt, style: .time).font(.caption2).foregroundStyle(.secondary)
            if metadata.status == .interrupted {
              Text("Interrupted").font(.caption2).foregroundStyle(.orange)
            }
            Button("Delete Watch copy", role: .destructive) { recordingToDelete = metadata }
              .font(.caption2).accessibilityIdentifier("watch.delete." + metadata.id.uuidString)
          }
        }
        Button("Retry iPhone transfer") { Task { await controller.retryTransfers() } }
      }.navigationTitle("Recordings")
        .task { await controller.refreshRecordings() }
        .confirmationDialog(
          "Delete this Watch copy?",
          isPresented: Binding(
            get: { recordingToDelete != nil }, set: { if !$0 { recordingToDelete = nil } }),
          titleVisibility: .visible
        ) {
          if let selected = recordingToDelete {
            Button("Delete Watch copy", role: .destructive) {
              recordingToDelete = nil
              Task { await controller.deleteSavedRecording(id: selected.id) }
            }.accessibilityIdentifier("watch.confirmDelete")
          }
          Button("Keep recording", role: .cancel) { recordingToDelete = nil }
        } message: {
          Text(
            "Unsent motion may be lost. Queued transfers are cancelled where possible. iPhone copies and exports are separate."
          )
        }
    }
  }
}
private struct SyncStatusView: View {
  @ObservedObject var transfer: RecordingTransfer
  var body: some View {
    Text(transfer.status).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(
      .center)
  }
}

private struct RepsEntryView: View {
  @ObservedObject var controller: RecordingController
  @Environment(\.dismiss) private var dismiss
  @State private var value = 0
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 8) {
          LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
            ForEach([5, 8, 10, 12], id: \.self) { reps in
              Button("\(reps)") {
                controller.enterActualReps(reps)
                dismiss()
              }
              .accessibilityIdentifier("watch.repsQuick.\(reps)")
            }
          }
          Stepper("\(value) reps", value: $value, in: 0...200).accessibilityIdentifier(
            "watch.repsFine")
          Button("Use \(value) reps") {
            controller.enterActualReps(value)
            dismiss()
          }
          .disabled(value == 0).accessibilityIdentifier("watch.repsUse")
          if let estimate = controller.reviewEstimatedReps {
            Button("Use estimate · \(estimate)") {
              controller.useEstimatedReps()
              dismiss()
            }
            .accessibilityIdentifier("watch.useEstimate")
          }
          Button("Reps unknown") {
            controller.enterActualReps(0)
            dismiss()
          }
        }
      }.navigationTitle("Actual reps")
        .onAppear { value = controller.actualReps }
    }
  }
}

private struct WeightEntryView: View {
  @ObservedObject var controller: RecordingController
  @Environment(\.dismiss) private var dismiss
  @State private var value = 0.0
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 8) {
          LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
            ForEach([10.0, 15, 20, 40], id: \.self) { weight in
              Button("\(weight, specifier: "%g") kg") {
                controller.enterWeight(weight)
                dismiss()
              }
              .accessibilityIdentifier("watch.weightQuick.\(Int(weight))")
            }
          }
          Stepper(value: $value, in: 0...500, step: 0.5) {
            Text("\(value, specifier: "%g") kg").focusable()
              .digitalCrownRotation(
                $value, from: 0, through: 500, by: 0.5, sensitivity: .high, isContinuous: false,
                isHapticFeedbackEnabled: true)
          }.accessibilityIdentifier("watch.weightFine")
          Button("Use \(value, specifier: "%g") kg") {
            controller.enterWeight(value)
            dismiss()
          }
          .accessibilityIdentifier("watch.weightUse")
          Button("Weight unknown") {
            controller.enterWeight(nil)
            dismiss()
          }
        }
      }.navigationTitle("Weight")
        .onAppear { value = controller.weightKG }
    }
  }
}
