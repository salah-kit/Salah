import Foundation
import SalahCore
import SalahWidgets
import WidgetKit

/// Saves Salah's settings where its extension reads them, and asks the system to draw the
/// widgets and controls again.
@MainActor struct IOSWidgetPublisher {
  /// The system's side of publishing, replaceable in tests.
  struct System {
    /// The settings the extension reads now.
    var load: () -> SalahSettings?
    /// Saves the settings; `false` when nothing changed.
    var save: (_ settings: SalahSettings) throws -> Bool
    /// Whether a size of the widget has run out. It's true for two openings of Salah each time one
    /// did, because iOS can stop the first reload.
    var claimRunOut: () -> Bool
    var reloadTimelines: (_ kind: String) -> Void
    var reloadAllTimelines: () -> Void
    var reloadControls: (_ kind: String) -> Void
    var reloadAllControls: () -> Void

    static var live: System {
      System(
        load: { SharedValue.settings.load() },
        save: { try SharedValue.settings.save($0) },
        claimRunOut: { SalahWidgetRunOut().claim() },
        reloadTimelines: { WidgetCenter.shared.reloadTimelines(ofKind: $0) },
        reloadAllTimelines: { WidgetCenter.shared.reloadAllTimelines() },
        reloadControls: { ControlCenter.shared.reloadControls(ofKind: $0) },
        reloadAllControls: { ControlCenter.shared.reloadAllControls() })
    }
  }

  var system: System = .live

  /// Publishes `settings`; `true` when they differ from the saved ones.
  ///
  /// A new language changes the words on every widget and control Salah has, on the Home
  /// Screen, the Lock Screen and in Control Center, so all of them reload at once rather
  /// than at their next scheduled refresh. Any other change a face shows reloads the prayer
  /// times widget: iOS draws every placed size again, which is most of what a widget costs.
  ///
  /// Without one it reloads only a widget that has run out, since that one asks the person to
  /// open Salah. So only the publication right `afterOpening` looks for one. iOS can turn down what
  /// Salah asks for in the background, and the widget would go on asking.
  @discardableResult
  func publish(
    _ settings: SalahSettings, afterOpening: Bool = false, at now: Date = .now
  ) throws -> Bool {
    let published = system.load()
    let languageChanged =
      published.map {
        $0.language != settings.language
          || $0.preferredLanguageIdentifier != settings.preferredLanguageIdentifier
      } ?? false
    let looksTheSame = published?.looksTheSame(as: settings, at: now) ?? false
    let changed = try system.save(settings)
    let hasRunOut = afterOpening && system.claimRunOut()
    if changed, languageChanged {
      system.reloadAllTimelines()
      system.reloadAllControls()
      return true
    }
    if !looksTheSame || hasRunOut {
      system.reloadTimelines(SalahWidgetConstants.prayerTimesWidgetKind)
    }
    if changed { system.reloadControls(IOSControlKind.muteSounds) }
    return changed
  }
}

/// Runs an action once the requests for it stop coming for a moment.
///
/// A new language and the place's name in it arrive a moment apart. Each publication draws
/// every placed widget again, so changes that belong together go out as one.
///
/// While Salah is open it covers the widgets, and someone may try out one calculation method after
/// another. So from one publication to the next it then waits longer, and `finish()` publishes as
/// soon as Salah leaves the foreground. The whole publication waits, not only the drawing: if Salah
/// ends before, its next start finds the difference and publishes it.
///
/// A control, a new time zone and a start for the alerts change settings while Salah isn't on
/// screen, where iOS may suspend it at any moment. So it holds iOS off until the action ran, and
/// doesn't wait when iOS gives it no time.
@MainActor final class IOSSettledAction {
  /// Keeps Salah running until the returned closure is called, or returns `nil` when iOS won't.
  /// Calls `expired` when iOS takes the time back early.
  typealias Hold =
    @MainActor (_ expired: @escaping @MainActor () -> Void) -> (
      @MainActor () -> Void
    )?

  private let delay: Duration
  private let interval: Duration
  private let isOpen: @MainActor () -> Bool
  private let hold: Hold
  private let action: @MainActor () -> Void
  private var lastRun: ContinuousClock.Instant?
  private var pending: Task<Void, Never>?
  private var release: (@MainActor () -> Void)?

  /// `interval` is the least time from one run to the next while `isOpen` says so.
  init(
    after delay: Duration = .seconds(1), atMostEvery interval: Duration = .seconds(20),
    whileOpen isOpen: @escaping @MainActor () -> Bool = { false },
    hold: @escaping Hold = IOSSettledAction.backgroundTime, action: @escaping @MainActor () -> Void
  ) {
    self.delay = delay
    self.interval = interval
    self.isOpen = isOpen
    self.hold = hold
    self.action = action
  }

  func request() {
    pending?.cancel()
    if release == nil { release = hold { [weak self] in self?.finish() } }
    guard release != nil else {
      pending = nil
      return run()
    }
    var wait = delay
    if isOpen(), let lastRun { wait = max(delay, interval - (.now - lastRun)) }
    pending = Task { [weak self, wait] in
      do { try await Task.sleep(for: wait) } catch { return }
      self?.finish()
    }
  }

  /// Runs a requested action now, before iOS can suspend the app.
  func finish() {
    guard let pending else { return }
    pending.cancel()
    self.pending = nil
    run()
    release?()
    release = nil
  }

  private func run() {
    lastRun = .now
    action()
  }

  static func backgroundTime(
    expired: @escaping @MainActor () -> Void
  ) -> (@MainActor () -> Void)? {
    let time = IOSBackgroundTime(for: "Publish settings", onExpiry: expired)
    guard time.isRunning else { return nil }
    return { time.end() }
  }
}
