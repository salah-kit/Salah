import Foundation
import SalahAlerts
import UserNotifications

/// An instant that tests set by hand and any thread can read: the manual clock's time,
/// which the fake center also stamps its deliveries with.
nonisolated final class TestInstant: @unchecked Sendable {
  // @unchecked: every access to `stored` holds `lock`.
  private let lock = NSLock()
  private var stored: Date
  private var storedAtSchedulerStart: Date?

  init(_ date: Date) {
    stored = date
  }

  /// The current instant.
  var value: Date {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }

  /// The instant at which the scheduler begins with its next batch, when time passes until then.
  var atSchedulerStart: Date? {
    get { lock.withLock { storedAtSchedulerStart } }
    set { lock.withLock { storedAtSchedulerStart = newValue } }
  }

  /// The scheduler's reading of the time.
  func readByScheduler() -> Date {
    lock.withLock {
      if let start = storedAtSchedulerStart {
        stored = start
        storedAtSchedulerStart = nil
      }
      return stored
    }
  }
}

/// An alert clock that only moves when a test moves it, and keeps the wake-ups the
/// engine asks for instead of arming timers.
final class ManualAlertClock: AlertClock {
  /// The clock's time, shared with the fake center.
  let instant: TestInstant
  /// Every wake-up the engine asked for, in order; `nil` disarms.
  private(set) var wakes: [Date?] = []
  private var action: (@MainActor @Sendable () -> Void)?

  init(_ now: Date) {
    instant = TestInstant(now)
  }

  /// The current instant. Setting it moves time without firing the wake-up, as a sleep
  /// or a clock change does.
  var now: Date {
    get { instant.value }
    set { instant.value = newValue }
  }

  /// The wake-up armed last, if any.
  var armed: Date? { wakes.last ?? nil }

  /// Keeps the wake-up, replacing the one armed before.
  func wake(at date: Date?, perform action: @escaping @MainActor @Sendable () -> Void) {
    wakes.append(date)
    self.action = date == nil ? nil : action
  }

  /// Moves the clock to the armed instant and fires the wake-up, as a timer would.
  func fire() {
    guard let armed, let action else { return }
    now = armed
    self.action = nil
    action()
  }

  /// Fires the armed wake-up at the current instant, as `SystemAlertClock`'s timer does
  /// when the Mac wakes after sleeping through it: its clock counts time asleep.
  func fireLate() {
    guard armed != nil, let action else { return }
    self.action = nil
    action()
  }
}

/// An in-memory notification center that logs every call in order.
///
/// It holds its delegate weakly, as `UNUserNotificationCenter` does. Adding a request
/// whose identifier is pending replaces it; a request without a trigger, or whose time has
/// passed, is delivered at once, dated at the shared instant, and never becomes pending. Other
/// requests stay pending until a test delivers or drops them: the fake never fires a trigger
/// itself. A request that's added while macOS delivers one with the same identifier cancels that
/// delivery: `beginDelivery(_:)` says more.
///
/// It gives a request back as macOS does, not as it was asked for: `kept(_:timeSensitive:)`
/// has the rules. No test can switch them off, so an alert that asks for something macOS
/// doesn't keep stays unconfirmed here too, as it did on real Macs
/// (https://github.com/salah-kit/Salah/issues/43).
///
/// A class with a lock rather than an actor: `UNNotificationRequest` isn't `Sendable`,
/// so an actor couldn't take or return it across the protocol's nonisolated requirements.
nonisolated final class FakeNotificationCenter: PrayerNotificationCenter, @unchecked Sendable {
  // @unchecked: every stored property is read and written while holding `lock`, and the
  // requests it holds are immutable once created.

  /// One call the coordinator or its scheduler made.
  enum Call: Equatable, Sendable {
    case authorizationStatus
    case timeSensitiveSetting
    case requestAuthorization
    case pendingRequests
    case add(String)
    case removePending([String])
    case deliveredNotifications
    case removeDelivered([String])
  }

  private let lock = NSLock()
  private let time: TestInstant?
  private weak var storedDelegate: (any UNUserNotificationCenterDelegate)?
  private var storedStatus: UNAuthorizationStatus
  private var storedStatusAfterRequest: UNAuthorizationStatus
  private var pendingRequests: [UNNotificationRequest]
  /// What the system is delivering, each as the record that the delivery ends in.
  private var runningDeliveries: [DeliveredNotificationRecord] = []
  private var deliveredRecords: [DeliveredNotificationRecord] = []
  private var postedRequests: [UNNotificationRequest] = []
  private var registeredCategories: Set<UNNotificationCategory> = []
  private var log: [Call] = []
  private var storedFailingReads = 0
  private var storedTakesTimeToDeliver = false
  private var storedTimeSensitive: UNNotificationSetting
  private let rejectCalendarAdds: Bool
  private var storedAfterCalendarAdd: (@Sendable (String) async -> Void)?
  private var storedBeforeCall: (@Sendable (Call) async -> Void)?

  /// A center with `status`, which `requestAuthorization` turns into `statusAfterRequest`.
  /// Immediate deliveries are dated at `time`, or now without one. `pending` are requests
  /// added earlier, so macOS's rules apply to them too.
  init(
    status: UNAuthorizationStatus = .authorized,
    statusAfterRequest: UNAuthorizationStatus = .authorized,
    time: TestInstant? = nil, pending: [UNNotificationRequest] = [],
    timeSensitive: UNNotificationSetting = .enabled, rejectCalendarAdds: Bool = false
  ) {
    storedStatus = status
    storedStatusAfterRequest = statusAfterRequest
    self.time = time
    pendingRequests = pending.map { Self.kept($0, timeSensitive: timeSensitive) }
    storedTimeSensitive = timeSensitive
    self.rejectCalendarAdds = rejectCalendarAdds
  }

  /// What macOS keeps of a request. Measured on macOS 27.3, by scheduling requests and reading
  /// them back in an app without the Time Sensitive entitlement:
  /// - The relevance score always comes back as 0.
  /// - The target content identifier is dropped.
  /// - Time Sensitive and critical alerts become active ones. Salah has no critical alerts.
  /// - Everything else SalahAlerts compares comes back as it was asked for.
  ///
  /// Assumed, not measured yet: in an app with the entitlement, Time Sensitive stays, and
  /// becomes active once the person switches it off in System Settings.
  static func kept(
    _ request: UNNotificationRequest, timeSensitive: UNNotificationSetting
  ) -> UNNotificationRequest {
    let content = request.content.mutableCopy() as! UNMutableNotificationContent
    content.relevanceScore = 0
    content.targetContentIdentifier = nil
    switch content.interruptionLevel {
    case .passive, .active: break
    case .timeSensitive where timeSensitive == .enabled: break
    default: content.interruptionLevel = .active
    }
    return UNNotificationRequest(
      identifier: request.identifier, content: content, trigger: request.trigger)
  }

  /// What the system does right after it has accepted a calendar request with this identifier.
  var afterCalendarAdd: (@Sendable (String) async -> Void)? {
    get { lock.withLock { storedAfterCalendarAdd } }
    set { lock.withLock { storedAfterCalendarAdd = newValue } }
  }

  /// What happens just before the center handles a call.
  var beforeCall: (@Sendable (Call) async -> Void)? {
    get { lock.withLock { storedBeforeCall } }
    set { lock.withLock { storedBeforeCall = newValue } }
  }

  /// The center's delegate, held weakly.
  var delegate: (any UNUserNotificationCenterDelegate)? {
    get { lock.withLock { storedDelegate } }
    set { lock.withLock { storedDelegate = newValue } }
  }

  /// The app's authorization.
  var status: UNAuthorizationStatus {
    get { lock.withLock { storedStatus } }
    set { lock.withLock { storedStatus = newValue } }
  }

  /// Whether Salah may send Time Sensitive alerts: its entitlement, and the person's switch
  /// in System Settings. It applies to requests added from then on; what macOS does then with
  /// those already scheduled isn't measured yet.
  var timeSensitive: UNNotificationSetting {
    get { lock.withLock { storedTimeSensitive } }
    set { lock.withLock { storedTimeSensitive = newValue } }
  }

  /// How many of the next reads of the scheduled requests fail. Assumed, not measured: one that
  /// fails answers with an empty list, because the call has no error to give.
  var failingReads: Int {
    get { lock.withLock { storedFailingReads } }
    set { lock.withLock { storedFailingReads = newValue } }
  }

  /// Whether a request that's delivered at once is listed only when a test ends its delivery with
  /// `finishDelivery(_:)`. macOS 27.3 takes as long for such a request as for a scheduled one.
  var takesTimeToDeliver: Bool {
    get { lock.withLock { storedTakesTimeToDeliver } }
    set { lock.withLock { storedTakesTimeToDeliver = newValue } }
  }

  /// The pending requests, in the order they were added.
  var pending: [UNNotificationRequest] { lock.withLock { pendingRequests } }
  /// The delivered notifications.
  var delivered: [DeliveredNotificationRecord] { lock.withLock { deliveredRecords } }
  /// The immediate (nil-trigger) requests, in the order they were posted.
  var posted: [UNNotificationRequest] { lock.withLock { postedRequests } }
  /// Every call, in order.
  var calls: [Call] { lock.withLock { log } }
  /// The categories last registered, outside the call log.
  var categories: Set<UNNotificationCategory> { lock.withLock { registeredCategories } }

  /// The pending request with `identifier`, if any.
  func pendingRequest(_ identifier: String) -> UNNotificationRequest? {
    pending.first { $0.identifier == identifier }
  }

  /// Forgets the calls and the posted requests so far.
  func forgetCalls() {
    lock.withLock {
      log = []
      postedRequests = []
    }
  }

  /// Removes a pending request without a call, as when the system fires or loses it.
  func dropPending(_ identifier: String) {
    lock.withLock { pendingRequests.removeAll { $0.identifier == identifier } }
  }

  /// Begins to deliver a pending request without a call, as the system does when its time
  /// comes: it's scheduled no longer, and not listed as delivered yet. macOS 27.3 began 4 to 27 ms
  /// after the alert's time. As a rule it then took less than 3 seconds, and on a busy Mac up to 11,
  /// because it first waits up to ten seconds for Apple Intelligence.
  ///
  /// Until the delivery ends, macOS 27.3 cancels it when a request is added under the same
  /// identifier. A request for a later time then comes at its time. One without a trigger is
  /// dropped as well: in 16 tries, 15 showed neither, and one showed only the second, 15 seconds
  /// late. Withdrawing the request doesn't stop its delivery.
  ///
  /// Assumed, not measured yet: the system does the same when the Mac wakes after that time.
  func beginDelivery(_ identifier: String) {
    lock.withLock {
      guard let index = pendingRequests.firstIndex(where: { $0.identifier == identifier }),
        let date = Self.calendarDate(of: pendingRequests.remove(at: index))
      else { return }
      runningDeliveries.append(DeliveredNotificationRecord(identifier: identifier, date: date))
    }
  }

  /// Ends a delivery: the notification is listed as delivered, dated at the request's own time, or
  /// at the time of the post. macOS 27.3 lists it even when the person has switched Notification
  /// Center off for the app.
  func finishDelivery(_ identifier: String) {
    lock.withLock {
      guard let index = runningDeliveries.firstIndex(where: { $0.identifier == identifier })
      else { return }
      list(runningDeliveries.remove(at: index))
    }
  }

  /// Lists a notification as delivered. Called only while lock is held.
  private func list(_ record: DeliveredNotificationRecord) {
    deliveredRecords.removeAll { $0.identifier == record.identifier }
    deliveredRecords.append(record)
  }

  /// Takes a delivered notification off the list without a call: the person has cleared it.
  func clearDelivered(_ identifier: String) {
    lock.withLock { deliveredRecords.removeAll { $0.identifier == identifier } }
  }

  /// Changes a pending request without a call, as a macOS would that keeps less of it than the
  /// one that was measured.
  func changePending(
    _ identifier: String, trigger: UNNotificationTrigger? = nil,
    _ change: (UNMutableNotificationContent) -> Void = { _ in }
  ) {
    lock.withLock {
      guard let index = pendingRequests.firstIndex(where: { $0.identifier == identifier }) else {
        return
      }
      let request = pendingRequests[index]
      let content = request.content.mutableCopy() as! UNMutableNotificationContent
      change(content)
      pendingRequests[index] = UNNotificationRequest(
        identifier: identifier, content: content, trigger: trigger ?? request.trigger)
    }
  }

  private static func calendarDate(of request: UNNotificationRequest) -> Date? {
    (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents.date
  }

  // MARK: PrayerNotificationCenter

  func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
    lock.withLock { registeredCategories = categories }
  }

  func timeSensitiveSetting() async -> UNNotificationSetting {
    await beforeCall?(.timeSensitiveSetting)
    return lock.withLock {
      log.append(.timeSensitiveSetting)
      return storedTimeSensitive
    }
  }

  func authorizationStatus() async -> UNAuthorizationStatus {
    await beforeCall?(.authorizationStatus)
    return lock.withLock {
      log.append(.authorizationStatus)
      return storedStatus
    }
  }

  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
    await beforeCall?(.requestAuthorization)
    return lock.withLock {
      log.append(.requestAuthorization)
      storedStatus = storedStatusAfterRequest
      return storedStatus == .authorized
    }
  }

  func pendingNotificationRequests() async throws -> [UNNotificationRequest] {
    await beforeCall?(.pendingRequests)
    return lock.withLock {
      log.append(.pendingRequests)
      guard storedFailingReads == 0 else {
        storedFailingReads -= 1
        return []
      }
      return pendingRequests
    }
  }

  func add(_ request: UNNotificationRequest) async throws {
    await beforeCall?(.add(request.identifier))
    if request.trigger is UNCalendarNotificationTrigger, rejectCalendarAdds {
      throw CalendarAddRejected()
    }
    let stored = Self.kept(request, timeSensitive: timeSensitive)
    let date = time?.value ?? Date()
    let isPast = Self.calendarDate(of: request).map { $0 <= date } ?? false
    lock.withLock {
      log.append(.add(request.identifier))
      pendingRequests.removeAll { $0.identifier == request.identifier }
      let cancelsADelivery = runningDeliveries.contains { $0.identifier == request.identifier }
      runningDeliveries.removeAll { $0.identifier == request.identifier }
      if request.trigger == nil || isPast {
        if request.trigger == nil { postedRequests.append(stored) }
        let record = DeliveredNotificationRecord(identifier: request.identifier, date: date)
        if !cancelsADelivery {
          if storedTakesTimeToDeliver { runningDeliveries.append(record) } else { list(record) }
        }
      } else {
        pendingRequests.append(stored)
      }
    }
    if request.trigger is UNCalendarNotificationTrigger {
      await afterCalendarAdd?(request.identifier)
    }
  }

  private struct CalendarAddRejected: Error {}

  func removePendingNotificationRequests(withIdentifiers identifiers: [String]) async {
    await beforeCall?(.removePending(identifiers))
    lock.withLock {
      log.append(.removePending(identifiers))
      pendingRequests.removeAll { identifiers.contains($0.identifier) }
    }
  }

  func deliveredNotificationRecords() async -> [DeliveredNotificationRecord] {
    await beforeCall?(.deliveredNotifications)
    return lock.withLock {
      log.append(.deliveredNotifications)
      return deliveredRecords
    }
  }

  func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async {
    await beforeCall?(.removeDelivered(identifiers))
    lock.withLock {
      log.append(.removeDelivered(identifiers))
      deliveredRecords.removeAll { identifiers.contains($0.identifier) }
    }
  }
}

/// Records what the coordinator asks the audio player to do instead of playing it.
final class RecordingAudioPlayer: PrayerAlertAudioPlaying {
  /// One `play` call.
  struct Play {
    var request: AudioPlaybackRequest
    var followUp: AudioPlaybackRequest?
  }

  private(set) var plays: [Play] = []
  private(set) var stopCount = 0
  /// What `isPlaying` reports; tests set it.
  var isPlaying = false

  func play(_ request: AudioPlaybackRequest, followUp: AudioPlaybackRequest?) {
    plays.append(Play(request: request, followUp: followUp))
  }

  func stop() {
    stopCount += 1
  }
}

extension AudioPlaybackResource {
  /// The file a resource plays, or `nil` for in-memory data.
  var url: URL? {
    if case .url(let url) = self { return url }
    return nil
  }
}
