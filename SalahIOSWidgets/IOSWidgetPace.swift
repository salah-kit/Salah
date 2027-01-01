import Foundation
import OSLog
import Synchronization

/// Lets the widgets wait when the extension has just worked too much.
///
/// iOS records an extension that uses 16 seconds of processor time within 20. One reload of every
/// size stays below that. But after a restart iOS reloads every size twice in a row, and on slow
/// cores, as in Low Power Mode, the two together don't.
///
/// A reload asks for one size after the other, and draws each before it asks for the next. So any
/// of them can wait. But iOS shows a reload only once all of its sizes are drawn. So they wait only
/// when there's no room left: after a restart that's in the second reload, which brings the same
/// faces as the first.
nonisolated final class IOSWidgetPace: Sendable {
  /// A moment, and the processor time the process had used by then, on all its threads.
  struct Moment: Sendable {
    var time: SuspendingClock.Instant
    var used: Duration

    static var now: Moment {
      Moment(time: .now, used: .nanoseconds(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)))
    }
  }

  static let system = IOSWidgetPace()

  private static let logger = Logger(subsystem: "com.omarkhaled.salah.Widgets", category: "pace")
  /// How far back iOS looks, and how much work within that time it records.
  private static let window = Duration.seconds(20)
  private static let recorded = Duration.seconds(16)
  /// What the sizes leave for everything else, such as the alerts, which this process renews.
  private static let reserve = Duration.seconds(2)

  private let moment: @Sendable () -> Moment
  private let sleep: @Sendable (Duration) async -> Void
  /// When the sizes of the last minute began.
  private let starts = Mutex<[Moment]>([])

  init(
    moment: @escaping @Sendable () -> Moment = { .now },
    sleep: @escaping @Sendable (Duration) async -> Void = {
      try? await Task.sleep(for: $0, clock: .suspending)
    }
  ) {
    self.moment = moment
    self.sleep = sleep
  }

  /// Runs `plan`, which answers iOS for one size: at once, or after a wait.
  func run(_ plan: @escaping @Sendable () -> Void) {
    let wait = wait()
    guard wait > .zero else {
      begin()
      return plan()
    }
    Self.logger.info("The next size waits \(wait, privacy: .public)")
    Task {
      await sleep(wait)
      begin()
      plan()
    }
  }

  /// How long the next size waits, until there's room for one more like the dearest of the last
  /// minute. None waits before the process has drawn one, or after it has rested. And the longest
  /// wait is as long as it takes to make that room, whatever the processor time says.
  func wait() -> Duration {
    let now = moment()
    return starts.withLock { starts in
      // No size takes a minute, so what came before is long over.
      starts.removeAll { $0.time + .seconds(60) <= now.time }
      let dearest = zip(starts, starts.dropFirst() + [now]).map { $1.used - $0.used }.max()
      let room = max(.zero, Self.recorded - Self.reserve - (dearest ?? .zero))
      // What the process has used since a size began, it has used after that moment.
      let calm = starts.firstIndex { now.used - $0.used <= room }
      guard !starts.isEmpty, calm != 0 else { return .zero }
      let ready = (calm.map { starts[$0].time } ?? now.time) + Self.window
      return max(.zero, min(now.time.duration(to: ready), Self.window - room))
    }
  }

  /// Notes that a size begins.
  func begin() {
    let now = moment()
    starts.withLock { $0.append(now) }
  }
}
