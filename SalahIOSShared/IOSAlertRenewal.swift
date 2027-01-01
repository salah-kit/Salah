import Foundation
import SalahAlerts
import SalahWidgets
import Synchronization
@preconcurrency import UserNotifications

/// Renews the alerts from the widget extension.
///
/// iOS runs the extension for a widget's next timeline and after an update of Salah, whether or
/// not Salah is ever opened, and also after it was swiped away in the app switcher. So the
/// alerts keep coming on their own.
actor IOSAlertRenewal {
  /// Everything the alerts depend on, as the app saved it.
  nonisolated struct Saved: Equatable, Sendable {
    var preferences: IOSPreferences
    /// The language of a person who follows the device's, as the app last saw it.
    var systemLanguage: String?
    /// The sounds the app has prepared; `nil` when it hasn't said, as after an update.
    var clips: [String]?

    /// `nil` before a place is chosen, and when the settings can't be read, as before the first
    /// unlock after a restart.
    static func load(
      from store: IOSSharedPreferencesStore = .live,
      published: SharedValue<SalahSettings> = .settings,
      clips: SharedValue<[String]> = .notificationClips
    ) -> Saved? {
      guard let preferences = try? store.peek()?.normalized(), preferences.location != nil else {
        return nil
      }
      return Saved(
        preferences: preferences,
        systemLanguage: published.load()?.preferredLanguageIdentifier
          ?? Locale.preferredLanguages.first,
        clips: clips.load())
    }
  }

  static let system = IOSAlertRenewal(center: UNUserNotificationCenter.current())

  private let center: any IOSAlertCenter
  private let load: @Sendable () -> Saved?
  private let now: @Sendable () -> Date
  private let deviceTimeZone: @Sendable () -> TimeZone
  private let askForTime: AskForTime
  private var running: Task<Void, Never>?

  /// Asks iOS not to suspend the extension until the block returns. iOS runs the block again
  /// when the time is up.
  typealias AskForTime = @Sendable (_ block: @escaping @Sendable (_ expired: Bool) -> Void) -> Void

  init(
    center: any IOSAlertCenter, load: @escaping @Sendable () -> Saved? = { .load() },
    now: @escaping @Sendable () -> Date = { Date() },
    deviceTimeZone: @escaping @Sendable () -> TimeZone = { .autoupdatingCurrent },
    askForTime: @escaping AskForTime = {
      ProcessInfo.processInfo.performExpiringActivity(
        withReason: "Renew prayer alerts", using: $0)
    }
  ) {
    self.center = center
    self.load = load
    self.now = now
    self.deviceTimeZone = deviceTimeZone
    self.askForTime = askForTime
  }

  nonisolated func renewInBackground() { Task { await renewIfDue() } }

  /// Renews the alerts if there's anything to do, and returns once they're in place. Widgets
  /// that ask together share one renewal, and the others find nothing left to do.
  ///
  /// iOS suspends an extension as soon as that has delivered what it was started for. So each
  /// start asks for the time to finish, also one that finds a renewal iOS had suspended.
  func renewIfDue() async {
    let finished = DispatchSemaphore(value: 0)
    askForTime { expired in
      // The first call has to return too when the time is up.
      if expired { finished.signal() } else { finished.wait() }
    }
    if running == nil {
      running = Task {
        await renew()
        running = nil
      }
    }
    await running?.value
    finished.signal()
  }

  private func renew() async {
    var again = false
    for _ in 0..<5 {
      guard let saved = load(),
        IOSAlertInstaller.isAllowed(await center.authorizationStatus()),
        let schedule = saved.preferences.mirror?.schedule,
        let pending = try? await center.pendingNotificationRequests()
      else { return }
      let isDue = isDue(saved.preferences, pending)
      guard again || isDue else { return }
      let guarded = IOSRenewalCenter(center) { [load] in load() == saved }
      let installation = try? await IOSAlertInstaller(
        center: guarded, now: now, deviceTimeZone: deviceTimeZone
      ).install(
        saved.preferences, schedule: schedule,
        content: IOSPrayerNotificationContent(
          preferences: saved.preferences, systemLanguage: saved.systemLanguage),
        from: now(), isOpen: false, hasClip: { saved.clips?.contains($0) ?? true })
      // The settings changed meanwhile, and the app installs the new ones. One old alert may
      // have been on its way to iOS just then, so another round makes sure that none is left.
      // iOS can also have suspended the extension for days, until alerts of the plan were due.
      let first = installation?.plan.alerts.first
      again = guarded.refused || load() != saved || first.map { $0.fireDate <= now() } ?? false
      guard again else { return }
    }
  }

  /// Whether there's anything to do: an alert has arrived and left its place to the next one, the
  /// person has begun or ended a journey or hasn't heard of it yet, or not all alerts are the saved
  /// settings', because iOS or the person ended Salah before it had installed those.
  private func isDue(_ preferences: IOSPreferences, _ pending: [UNNotificationRequest]) -> Bool {
    let alerts = pending.filter { IOSAlertInstaller.owns($0.identifier) }.count
    guard preferences.hasEnabledAlerts else {
      let notices = IOSLastCall.identifiers
      return alerts > 0 || pending.contains { notices.contains($0.identifier) }
    }
    let clock = preferences.clockAway(at: now(), deviceTimeZone: deviceTimeZone())
    // Nothing prolongs the alerts of a place the person has left.
    if clock != nil, alerts == 0 { return false }
    guard let last = IOSAlertRecord(in: pending), let installed = last.installed,
      last.settings == preferences.fingerprint, last.clock == clock
    else { return true }
    // An installation that was cut off before it left its own record can have moved the last call,
    // and iOS can have turned it away.
    let lastCall = IOSAlertInstaller.date(of: IOSLastCall.identifier, in: pending) ?? .distantPast
    let expected = last.lastCall.flatMap { $0 > now() ? $0 : nil } ?? .distantPast
    let hasMoved = abs(lastCall.timeIntervalSince(expected)) > 1
    // With the clock set back, the installation lies ahead and says nothing.
    return hasMoved || installed > now() || alerts < last.alerts || last.owesNotice(at: now())
  }
}

/// iOS's notification center for one renewal, which leaves alone what Salah does meanwhile.
///
/// Once the saved settings are no longer the ones the renewal started with, it changes nothing
/// more. The app installs the new ones itself. An older alert added after that would stay, at a
/// time that's no longer right, because iOS can stop the extension before it takes the alert
/// back.
///
/// And it removes only what the installation found at its start or added itself. An open Salah can be
/// adding alerts that this renewal has no plan for: it doesn't prolong those of a place the person
/// has left.
nonisolated private final class IOSRenewalCenter: IOSAlertCenter {
  private let center: any IOSAlertCenter
  private let isUnchanged: @Sendable () -> Bool
  private let changed = Mutex(false)
  private let known = Mutex<Set<String>?>(nil)

  init(_ center: any IOSAlertCenter, while isUnchanged: @escaping @Sendable () -> Bool) {
    self.center = center
    self.isUnchanged = isUnchanged
  }

  /// Whether it turned a change away.
  var refused: Bool { changed.withLock { $0 } }

  private func allowsChange() -> Bool {
    changed.withLock { changed in
      if !changed { changed = !isUnchanged() }
      return !changed
    }
  }

  func add(_ request: UNNotificationRequest) async throws {
    guard allowsChange() else { throw CancellationError() }
    known.withLock { _ = $0?.insert(request.identifier) }
    try await center.add(request)
  }

  func removePendingNotificationRequests(withIdentifiers identifiers: [String]) async {
    let known = known.withLock { $0 } ?? []
    let identifiers = identifiers.filter(known.contains)
    guard !identifiers.isEmpty, allowsChange() else { return }
    await center.removePendingNotificationRequests(withIdentifiers: identifiers)
  }

  func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async {
    guard allowsChange() else { return }
    await center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }

  /// A button speaks the settings' language. An installation begins with this, also one that starts
  /// over, and then reads what iOS holds by now.
  func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
    guard allowsChange() else { return }
    known.withLock { $0 = nil }
    center.setNotificationCategories(categories)
  }

  func authorizationStatus() async -> UNAuthorizationStatus { await center.authorizationStatus() }
  func pendingNotificationRequests() async throws -> [UNNotificationRequest] {
    let pending = try await center.pendingNotificationRequests()
    known.withLock { if $0 == nil { $0 = Set(pending.map(\.identifier)) } }
    return pending
  }
  func deliveredNotificationRecords() async -> [DeliveredNotificationRecord] {
    await center.deliveredNotificationRecords()
  }
}

nonisolated extension SharedValue where Value == [String] {
  /// The notification sounds the app has prepared in its own container.
  static var notificationClips: Self {
    SharedValue(appGroup: SalahWidgetConstants.appGroupID, key: "SalahNotificationClips.v1")
  }
}
