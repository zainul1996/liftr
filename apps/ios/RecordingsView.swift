import LIFTRCore
import SwiftUI
import UIKit

struct ShareFiles: Identifiable {
  let id = UUID()
  let urls: [URL]
}
struct NativeShareSheet: UIViewControllerRepresentable {
  let urls: [URL]
  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
    controller.view.accessibilityIdentifier = "session.shareSheet"
    return controller
  }
  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct RecordingsView: View {
  @EnvironmentObject private var library: PhoneLibrary
  var body: some View {
    NavigationStack {
      List {
        Section {
          VStack(alignment: .leading, spacing: 12) {
            #if DEBUG && targetEnvironment(simulator)
              if SimulatorTestSupport.enabled {
                Text("SYNTHETIC UI TEST DATA").font(.caption.bold()).foregroundStyle(.orange)
                  .accessibilityIdentifier("test.syntheticBadge")
              }
            #endif
            Label(library.syncStatus, systemImage: "applewatch").font(.subheadline)
              .foregroundStyle(.secondary).accessibilityIdentifier("session.connection")
            if library.receivedCount > 0 {
              Label(
                "\(library.receivedCount) received while LIFTR is open",
                systemImage: "checkmark.circle"
              )
              .font(.caption).foregroundStyle(Color.liftrLime)
            }
            Text("Start on your Watch. Review and share here.").font(.headline)
              .fixedSize(horizontal: false, vertical: true)
            if library.damagedRecordingCount > 0 {
              Label(
                "\(library.damagedRecordingCount) recording file(s) need recovery. Other sessions remain available.",
                systemImage: "exclamationmark.triangle"
              ).font(.footnote).foregroundStyle(.orange)
            }
          }.padding(.vertical, 8).listRowBackground(Color.clear)
        }
        if library.sessions.isEmpty {
          Section {
            if library.isLoading {
              ProgressView("Loading sessions")
            } else {
              ContentUnavailableView(
                "Ready for your first session", systemImage: "applewatch",
                description: Text(
                  "Open LIFTR on your Watch and start a session. Saved motion and labels arrive here when your paired devices can connect."
                )
              )
              .accessibilityIdentifier("sessions.empty")
            }
          }.listRowBackground(Color.clear)
        } else {
          Section("On this iPhone · \(library.sessions.count)") {
            ForEach(library.sessions) { session in
              NavigationLink {
                SessionDetailView(sessionID: session.id)
              } label: {
                VStack(alignment: .leading, spacing: 8) {
                  Text(session.title).font(.headline).lineLimit(2)
                  Text(
                    session.startedAt,
                    format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour()
                      .minute()
                  )
                  .font(.caption).foregroundStyle(.secondary)
                  HStack(spacing: 12) {
                    Label(session.duration.sessionDuration, systemImage: "clock")
                    Text("\(session.setCount) labelled \(session.setCount == 1 ? "set" : "sets")")
                  }.font(.caption).foregroundStyle(.secondary)
                  if library.readySessionIDs.contains(session.id) {
                    Label("Saved on this iPhone", systemImage: "checkmark.circle.fill")
                      .font(.caption2).foregroundStyle(Color.liftrLime)
                  } else {
                    Label("Waiting for session details", systemImage: "arrow.triangle.2.circlepath")
                      .font(.caption2).foregroundStyle(.orange)
                  }
                  if session.hasInterruptedRecording {
                    Label(
                      "Interrupted · review before using", systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption2).foregroundStyle(.orange)
                  }
                }.padding(.vertical, 7)
              }.accessibilityIdentifier("session.row.\(session.id.uuidString)")
            }
          }
        }
      }.navigationTitle("Sessions")
        .refreshable { await library.refreshConnection() }
        .toolbar {
          ToolbarItem(placement: .topBarTrailing) {
            Button {
              Task { await library.refreshConnection() }
            } label: {
              if library.isLoading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
            }.accessibilityLabel("Refresh sessions").accessibilityIdentifier("sessions.refresh")
          }
        }
    }
  }
}

func exerciseName(_ id: String?) -> String {
  guard let id else { return "Unlabelled" }
  return ExerciseLibrary.find(id: id)?.name ?? id
}
extension TimeInterval {
  var sessionDuration: String {
    guard isFinite, self >= 0, self < Double(Int.max) else { return "Duration unknown" }
    let total = Int(self)
    if total >= 3600 { return "\(total / 3600)h \((total % 3600) / 60)m" }
    if total >= 60 { return "\(total / 60)m \(total % 60)s" }
    return "\(total)s"
  }
}
struct ExerciseListView: View {
  var body: some View {
    NavigationStack {
      List {
        Section {
          Text(
            "Choose the exercise you actually performed. App suggestions are experimental; every exercise supports manual labels."
          )
          .font(.subheadline).foregroundStyle(.secondary)
        }
        Section("Exercise library") {
          ForEach(ExerciseLibrary.all) { exercise in
            VStack(alignment: .leading, spacing: 5) {
              Text(exercise.name).font(.headline)
              Text(exercise.equipment).font(.caption).foregroundStyle(.secondary)
              Text("Manual labels available").font(.caption2).foregroundStyle(Color.liftrLime)
            }.padding(.vertical, 4)
          }
        }
      }.navigationTitle("Exercises")
    }
  }
}
struct PhoneSettingsView: View {
  @EnvironmentObject private var library: PhoneLibrary
  var body: some View {
    NavigationStack {
      List {
        Section("Apple Watch connection") {
          LabeledContent("Status", value: library.syncStatus)
          Button("Refresh sessions") { Task { await library.refreshConnection() } }
          Text(
            "Transfers need paired physical devices. Keep both apps installed. Your Watch keeps recording when the phone is disconnected."
          )
          .font(.footnote).foregroundStyle(.secondary)
        }
        Section("Private by default") {
          Text(
            "There is no account or backend. Session data stays in local app storage until you choose to export it."
          )
          Text(
            "Export one ZIP from a session. Choose Save to Files to keep a backup, or share it with a destination you trust."
          )
          Text(
            "Deleting a session removes this iPhone's copy and prevents automatic retries from restoring it. Watch copies, shared exports and system backups remain separate."
          )
        }.font(.subheadline)
        Section("Experimental tracking") {
          Text(
            "App suggestions can miss or add movements. Confirm the exercise and your actual reps when you know them. Leave uncertain counts unknown."
          )
          Text(
            "Raw motion covers the whole recorded session. Time outside your labelled sets stays unlabelled."
          )
        }.font(.subheadline).foregroundStyle(.secondary)
      }.navigationTitle("Settings")
    }
  }
}
