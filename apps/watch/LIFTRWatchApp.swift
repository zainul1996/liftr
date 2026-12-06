import SwiftUI
import WatchKit

@main
struct LIFTRWatchApp: App {
  @WKApplicationDelegateAdaptor(WorkoutRecoveryDelegate.self) private var delegate
  var body: some Scene { WindowGroup { WatchStartupView() } }
}

private struct WatchStartupView: View {
  @State private var controller: RecordingController?
  @State private var storageError: String?

  var body: some View {
    Group {
      if let controller {
        RecordingHomeView(controller: controller)
      } else if let storageError {
        VStack(spacing: 12) {
          Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(.orange)
          Text("Storage unavailable").font(.headline)
          Text(storageError).font(.footnote)
          Button("Try again") { prepare() }
        }.padding()
      } else {
        ProgressView("Opening LIFTR")
      }
    }
    .task { if controller == nil { prepare() } }
    .onReceive(NotificationCenter.default.publisher(for: .liftrWorkoutRecovery)) { _ in
      recoverWorkoutIfRequested()
    }
  }

  private func prepare() {
    do {
      controller = try RecordingController()
      storageError = nil
      recoverWorkoutIfRequested()
    } catch { storageError = error.localizedDescription }
  }

  private func recoverWorkoutIfRequested() {
    guard let controller, WorkoutRecoveryDelegate.consumeRecoveryRequest() else { return }
    Task { await controller.handleWorkoutRecovery() }
  }
}

extension Notification.Name {
  fileprivate static let liftrWorkoutRecovery = Notification.Name(
    "app.liftr.active-workout-recovery")
}

@MainActor
final class WorkoutRecoveryDelegate: NSObject, WKApplicationDelegate {
  private static var requested = false
  func handleActiveWorkoutRecovery() {
    Self.requested = true
    NotificationCenter.default.post(name: .liftrWorkoutRecovery, object: nil)
  }
  static func consumeRecoveryRequest() -> Bool {
    let result = requested
    requested = false
    return result
  }
}
