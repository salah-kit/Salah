import BackgroundTasks
import Foundation
import UIKit

/// iOS's side of background work, or a test's double.
@MainActor
protocol IOSBackgroundTaskCenter {
  /// The identifiers of the requests iOS holds.
  func waiting() async -> Set<String>
  func submit(_ request: BGTaskRequest) throws
}

struct IOSSystemBackgroundTasks: IOSBackgroundTaskCenter {
  func waiting() async -> Set<String> {
    await withCheckedContinuation { continuation in
      BGTaskScheduler.shared.getPendingTaskRequests { requests in
        continuation.resume(returning: Set(requests.map(\.identifier)))
      }
    }
  }

  func submit(_ request: BGTaskRequest) throws { try BGTaskScheduler.shared.submit(request) }
}

/// Asks iOS to run Salah in the background, where it renews the alerts.
///
/// iOS decides whether and when, so it's asked in two ways. A refresh follows how the person
/// uses Salah. A processing task waits for an idle device, and iOS tries to run it within two
/// days as long as Salah was used in the past week.
@MainActor
struct IOSBackgroundWork {
  static let refreshIdentifier = "com.omarkhaled.salah.iOS.refresh"
  static let processingIdentifier = "com.omarkhaled.salah.iOS.processing"
  static let identifiers = [refreshIdentifier, processingIdentifier]
  static let earliest: TimeInterval = 6 * 60 * 60

  var center: any IOSBackgroundTaskCenter = IOSSystemBackgroundTasks()
  var now: () -> Date = { Date() }

  /// Asks for what iOS isn't holding already. A new request replaces the waiting one and starts
  /// its time over, so Salah running often could keep iOS from ever getting to it.
  func submitMissing() async {
    let waiting = await center.waiting()
    submit(Self.identifiers.filter { !waiting.contains($0) })
  }

  /// Asks for each from now on, in place of the request iOS holds for it. The alerts already
  /// installed stay valid if it declines.
  func submit(_ identifiers: [String] = Self.identifiers) {
    for identifier in identifiers {
      let request: BGTaskRequest =
        identifier == Self.processingIdentifier
        ? BGProcessingTaskRequest(identifier: identifier)
        : BGAppRefreshTaskRequest(identifier: identifier)
      request.earliestBeginDate = now().addingTimeInterval(Self.earliest)
      try? center.submit(request)
    }
  }

  /// Registers `work` for both, before Salah finishes launching. It's told which one runs.
  func register(_ work: @escaping @MainActor (_ identifier: String) async -> Void) {
    for identifier in Self.identifiers {
      BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
        Task { @MainActor in
          let running = Task {
            await work(identifier)
            // An expired task was completed by its expiration handler.
            guard !Task.isCancelled else { return }
            task.setTaskCompleted(success: true)
          }
          // iOS expects the task to end promptly once it expires, not after the work finishes.
          task.expirationHandler = {
            running.cancel()
            task.setTaskCompleted(success: false)
          }
        }
      }
    }
  }
}

/// Keeps iOS from suspending Salah while it finishes something, for as long as iOS allows.
@MainActor
final class IOSBackgroundTime {
  private var identifier = UIBackgroundTaskIdentifier.invalid

  static func extend(for name: String, _ work: () async -> Void) async {
    let time = IOSBackgroundTime(for: name)
    await work()
    time.end()
  }

  /// Begins now. `onExpiry` runs when iOS takes the time back before ``end()``, with Salah about
  /// to be suspended.
  init(for name: String, onExpiry: @escaping @MainActor () -> Void = {}) {
    identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
      onExpiry()
      self.end()
    }
  }

  /// Whether iOS granted any.
  var isRunning: Bool { identifier != .invalid }

  func end() {
    guard identifier != .invalid else { return }
    UIApplication.shared.endBackgroundTask(identifier)
    identifier = .invalid
  }
}
