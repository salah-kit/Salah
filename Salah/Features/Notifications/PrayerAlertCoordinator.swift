import Foundation
import OSLog
import SalahAlerts
import SalahCore
// Requests copy their content and remain immutable across the scheduler/center boundary.
// The wrapper never mutates either; its separate receipt state is protected by its lock.
@preconcurrency import UserNotifications

/// Salah's prayer alerts, on SalahAlerts.
///
/// One `AlertPlanner` schedule covers every enabled alert from six minutes ago (the
/// catch-up window) to two weeks ahead. The OS gets the budgeted `NotificationPlan`
/// through the app's one `NotificationScheduler`; the `InProcessAlertEngine`, which an
/// always-running menu-bar app can keep, follows the whole schedule and reports each
/// alert when it comes due, reminders the plan left out included. When alerts come
/// due, the scheduler posts the ones the system won't deliver itself, and the app plays
/// the preferred one's sound, with the du'a after an adhan.
///
/// What stays Salah's: the settings each prayer gets (Friday's Dhuhr takes the Jumu'ah
/// settings while the override is on), the wording, threads, category and interruption
/// levels, asking for permission, playing the sounds, and what a tapped notification does:
/// it stops what's playing, or opens Today when nothing is.
@MainActor
final class PrayerAlertCoordinator: NSObject, UNUserNotificationCenterDelegate {
  /// Every request identifier starts with the app's bundle identifier.
  nonisolated static let identifierPrefix = "com.omarkhaled.salah."
  /// The one namespace Salah's prayer alerts use.
  nonisolated static let namespace = "prayers"
  /// The start of every prayer alert's thread: each prayer day has its own thread,
  /// ``threadIdentifier(for:)``.
  nonisolated static let threadPrefix = "salah-prayers"
  /// The category every prayer alert has: no actions, and the title stays visible when
  /// previews are hidden.
  nonisolated static let categoryIdentifier = "salah-prayer"
  /// How far ahead the plan looks: SalahAlerts' default budget horizon.
  static let horizon: TimeInterval = 14 * 86_400
  /// How long after the end of its grace Salah may still post an alert it has caught up: it
  /// waits for macOS first, or for the answer to the permission question.
  private static let postingAllowance: Duration = .seconds(60)
  /// How far back the engine's schedule starts: the longest grace and `postingAllowance`, so
  /// that an alert due just before a replan is still caught up, and still posted.
  static let catchUpWindow: TimeInterval = 6 * 60
  /// How long after an alert's fire date the engine's wake-up reports it on a Mac that's
  /// awake: the engine arms it 0.15 seconds after the fire date, and `SystemAlertClock`
  /// wakes within 0.75 seconds of that. A later report catches up, after a sleep or a busy
  /// moment. A sleep that ends within this second looks like an on-time report.
  static let onTimeReportDelay: TimeInterval = 1
  /// How long macOS has to deliver an alert that Salah reports late, counted from that report while
  /// the Mac is awake. After that, Salah posts the alert itself. As a rule macOS takes less than 3
  /// seconds. But macOS 27.3 first asks Apple Intelligence about the notification and waits up to
  /// ten seconds for the answer, so on a busy Mac it has taken 11.
  nonisolated static let deliveryLimit: Duration = .seconds(30)
  /// After this time, Salah withdraws such an alert if macOS still has it scheduled, so that macOS
  /// can't begin with it any more. What macOS began with before is delivered by the end of
  /// `deliveryLimit`. Salah mustn't post an alert that macOS is delivering: macOS 27.3 drops both
  /// then, and no banner comes.
  nonisolated static let withdrawalLimit: Duration = .seconds(15)
  /// How often Salah looks where macOS has the alert.
  nonisolated static let deliveryLookInterval: Duration = .milliseconds(500)
  private static let catchUpPolicy = CatchUpPolicy()

  private let preferences: Preferences
  private let center: any PrayerNotificationCenter
  private let audio: any PrayerAlertAudioPlaying
  private let openToday: @MainActor () -> Void
  private let clock: any AlertClock
  /// The clock's time for the scheduler, whose actor can't read the main-actor clock.
  private let schedulerTime: SchedulerTime
  private let scheduler: NotificationScheduler
  private let handoffCenter: NotificationHandoffCenter
  /// Tests can hold queued due work before it decides whether native delivery owns it.
  private let beforeDueDecision: (@Sendable () async -> Void)?
  /// Waits between two looks at where macOS has an alert, and returns how long the Mac was awake
  /// meanwhile. Tests don't wait.
  private let pause: @Sendable (Duration) async -> Duration
  private let planner = AlertPlanner()
  private var engine: InProcessAlertEngine!
  private var authorizationRequest: Task<UNAuthorizationStatus, Never>?

  /// The latest plan's installation. Readable so tests can await it.
  private(set) var installation: Task<NotificationApplyReport?, Never>?
  private var installationHandoff: Task<NotificationHandoff, Never>?
  private var installationGeneration: UInt64 = 0
  /// The latest posting of due alerts. Readable so tests can await it.
  private(set) var delivery: Task<Void, Never>?
  /// The latest installation's alerts that macOS doesn't confirm, as the log names them; `nil`
  /// when there are none. Readable so tests can check it.
  private(set) var unconfirmed: UnconfirmedAlerts?
  /// The latest alert schedule, the engine's and the plan's.
  private(set) var alertSchedule: AlertSchedule?
  /// The prayer schedule the latest plan came from, so a late report can replan from it.
  private var plannedSchedule: PrayerSchedule?
  /// Set while `update(schedule:)` or `catchUp(schedule:)` runs: an alert reported then is
  /// posted after the installation they start, which is planned from the current instant.
  private var replanning = false
  /// The alerts the engine has reported in the last minutes, also for a time that has changed since.
  /// An accepted request stays with macOS across later unchanged refreshes, even when the report
  /// came a little early or the clock is set back, so that its time lies ahead.
  private var reported: Set<AlertOccurrenceID> = []
  /// Set by `withdraw()` when Salah quits: nothing is planned or posted again.
  private var isWithdrawn = false

  /// The defaults are the app's wiring; tests inject the preferences, a fake
  /// notification center, a recording audio player, what opening Today does and a
  /// manual clock.
  init(
    preferences: Preferences = .shared,
    center: any PrayerNotificationCenter = UNUserNotificationCenter.current(),
    audio: any PrayerAlertAudioPlaying,
    openToday: @escaping @MainActor () -> Void = { AppWindowCoordinator.shared.open(.today) },
    clock: any AlertClock = SystemAlertClock(),
    schedulerNow: (@Sendable () -> Date)? = nil,
    beforeDueDecision: (@Sendable () async -> Void)? = nil,
    pause: @escaping @Sendable (Duration) async -> Duration = PrayerAlertCoordinator.pause
  ) {
    self.preferences = preferences
    self.center = center
    self.audio = audio
    self.openToday = openToday
    self.clock = clock
    self.beforeDueDecision = beforeDueDecision
    self.pause = pause
    // The scheduler drops alerts that fired before its batch starts and dates its report by
    // its own clock, so it follows the injected clock too, not the wall clock.
    let schedulerTime = SchedulerTime()
    self.schedulerTime = schedulerTime
    let now = schedulerNow ?? { schedulerTime.now }
    let handoffCenter = NotificationHandoffCenter(center: center, now: now)
    self.handoffCenter = handoffCenter
    // No scheduler-wide thread: the content sets each prayer day's own.
    scheduler = NotificationScheduler(
      identifierPrefix: Self.identifierPrefix, namespace: Self.namespace,
      threadIdentifier: nil, center: handoffCenter, now: now)
    super.init()
    engine = InProcessAlertEngine(catchUp: Self.catchUpPolicy, clock: clock) { [weak self] due in
      self?.handleDue(due)
    }
    center.delegate = self
    center.setNotificationCategories([Self.category])
  }

  /// The prayer alerts' category: no actions, and with previews hidden the banner still
  /// shows the prayer's name.
  nonisolated static var category: UNNotificationCategory {
    UNNotificationCategory(
      identifier: categoryIdentifier, actions: [], intentIdentifiers: [],
      options: .hiddenPreviewsShowTitle)
  }

  /// The thread of a prayer day's alerts, such as `salah-prayers-2026-06-02`: the day the
  /// prayer belongs to in the location's time zone, so a prayer's reminder, adhan and
  /// after-reminder stay together even when one of them falls on the other side of
  /// midnight.
  nonisolated static func threadIdentifier(for day: CivilDay) -> String {
    "\(threadPrefix)-\(day)"
  }

  /// Waits, and returns how long the Mac was awake meanwhile: it can sleep during the pause, and
  /// macOS can stretch the pauses of an app in the background.
  nonisolated static func pause(for length: Duration) async -> Duration {
    let start = SuspendingClock.now
    try? await Task.sleep(for: length)
    return SuspendingClock.now - start
  }

  // MARK: - Planning

  /// Plans every alert of `schedule` from the clock's current instant: the engine gets
  /// the whole schedule, the system the budgeted plan. Call it on launch and whenever
  /// the schedule, the alert settings or the language change, and after a wake or a
  /// clock change. The coordinator also replans from the latest schedule itself when the
  /// engine reports an alert late, which it can do before the app sees a wake.
  func update(schedule: PrayerSchedule) {
    guard !isWithdrawn else { return }
    let wasReplanning = replanning
    replanning = true
    defer { replanning = wasReplanning }
    plannedSchedule = schedule
    let now = clock.now
    schedulerTime.follow(now)
    let alerts: AlertSchedule
    do {
      alerts = try planner.schedule(
        schedule, namespace: Self.namespace, from: now.addingTimeInterval(-Self.catchUpWindow),
        to: now.addingTimeInterval(Self.horizon), settings: alertSettings(for:))
    } catch {
      // Salah's offsets are clamped to 1...120 minutes, inside the planner's two-hour
      // bound, and its namespace is valid, so this doesn't happen; plan nothing rather
      // than guess.
      AppLog.notifications.error(
        "Couldn't plan alerts: \(String(describing: error), privacy: .public)")
      return
    }
    alertSchedule = alerts
    AppLog.notifications.notice(
      "planned alerts=\(alerts.alerts.count, privacy: .public) gaps=\(alerts.gaps.count, privacy: .public)"
    )
    let exclusions = engine.notificationExclusions(at: now)
    reported = reported.filter { now.timeIntervalSince($0.fireDate) <= Self.catchUpWindow }
    // The installation first: alerts the engine reports due at once are posted after it.
    install(
      planner.notificationPlan(alerts, from: now, excluding: exclusions),
      retaining: alerts.alerts)
    engine.update(alerts)
  }

  /// After a wake, a clock change or the app becoming active: replans from the clock's
  /// instant, then reports what's due. An overdue request that macOS has accepted stays with
  /// it, unchanged, while the alert is still caught up: macOS may be delivering it right now.
  func catchUp(schedule: PrayerSchedule, afterClockChange: Bool = false) {
    // After a clock change, the plans leave out the alerts that the engine has reported, even
    // where their time lies ahead again. Marked before the replan, which can report more. That
    // says nothing about a request macOS still has: nobody has seen that alert, so it stays.
    if afterClockChange { engine.excludeHandledOccurrencesFromNotifications() }
    let wasReplanning = replanning
    replanning = true
    defer { replanning = wasReplanning }
    update(schedule: schedule)
    resync()
  }

  /// Reports what's due now and re-arms the engine's wake-up.
  func resync() {
    engine.resync()
  }

  /// Quit Salah turns everything off: after the installation in flight, removes every
  /// request Salah left pending, and plans and posts nothing more, so nothing alerts until
  /// Salah opens again. Notifications already delivered stay in Notification Center.
  func withdraw() async {
    isWithdrawn = true
    _ = await installation?.value
    let pending = (try? await center.pendingNotificationRequests()) ?? []
    let identifiers = pending.map(\.identifier).filter { $0.hasPrefix(Self.identifierPrefix) }
    if !identifiers.isEmpty {
      await center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
    // The system's removal returns before the notification service has it; reading the
    // pending requests back waits until it does, before the process ends.
    let remaining = ((try? await center.pendingNotificationRequests()) ?? [])
      .filter { $0.identifier.hasPrefix(Self.identifierPrefix) }.count
    AppLog.notifications.notice(
      "withdrew requests=\(identifiers.count, privacy: .public) remaining=\(remaining, privacy: .public)"
    )
    // An alert that Salah is posting still gets to macOS. This comes last, because the app waits
    // for two seconds at most, and a report can be in a pause that macOS stretches.
    await delivery?.value
  }

  /// The alert settings of a prayer: Friday's Dhuhr takes the Jumu'ah settings while the
  /// override is on. Silent mode keeps every alert and drops its sound.
  func alertSettings(for subject: AlertSubject) -> AlertSettings? {
    let config =
      subject.observance == .jumuah && preferences.jumuahOverrideEnabled
      ? preferences.jumuahConfig : preferences.config(for: subject.prayer)
    guard config.alertEnabled || config.preReminderEnabled || config.postReminderEnabled else {
      return nil
    }
    func sound(_ sound: AdhanSound) -> AlertSound {
      preferences.silentMode ? .none : sound.alertSound
    }
    return AlertSettings(
      atTime: config.alertEnabled,
      before: config.preReminderEnabled ? .seconds(config.preReminderOffset * 60) : nil,
      after: config.postReminderEnabled ? .seconds(config.postReminderOffset * 60) : nil,
      sound: sound(config.alertSound), beforeSound: sound(config.preReminderSound),
      afterSound: sound(config.postReminderSound))
  }

  /// Whether it isn't too late for `alert` at `now`: its grace, and an `allowance` after it,
  /// aren't over, and a before-reminder's prayer hasn't begun.
  private static func isWithinCatchUpRange(
    _ alert: PlannedAlert, at now: Date, allowance: Duration = .zero
  ) -> Bool {
    let grace = alert.kind == .atTime ? catchUpPolicy.atTimeGrace : catchUpPolicy.reminderGrace
    return Duration.seconds(now.timeIntervalSince(alert.fireDate)) <= max(.zero, grace) + allowance
      && (alert.kind != .before || now < alert.event.time)
  }

  private func install(_ plan: NotificationPlan, retaining retainable: [PlannedAlert]) {
    installationGeneration &+= 1
    let baseContent = PrayerAlertContent(preferences: preferences)
    let wantsAlerts = !plan.alerts.isEmpty
    let previous = installationHandoff
    let handoffCenter = handoffCenter
    let handoff = Task { [weak self, scheduler, handoffCenter] in
      let preceding = await previous?.value
      guard let self else { return NotificationHandoff() }
      if wantsAlerts {
        await self.requestAuthorizationIfUndetermined()
      }
      var content = baseContent
      content.allowTimeSensitive = await self.center.timeSensitiveSetting() == .enabled
      var followsAnEarlierLaunch = false
      if preceding == nil { followsAnEarlierLaunch = await self.hasAlertsFromAnEarlierLaunch() }
      // update() queues this task before the engine can make its first early report.
      // Observe reports after that update and any wait, without retaining unreported
      // future requests that the budget dropped or reports whose grace has expired. An alert
      // whose time comes while this installation runs, so within a second, is macOS's too.
      let retentionNow = self.clock.now
      let soon = retentionNow.addingTimeInterval(1)
      let retained = retainable.filter {
        Self.isWithinCatchUpRange($0, at: retentionNow)
          && ($0.fireDate <= soon || self.reported.contains($0.occurrenceID))
      }
      // A refresh may land before or after the report's task finishes. macOS keeps what it
      // has accepted, as long as the alert is still in the schedule.
      let accepted = preceding?.handedOff ?? [:]
      let current = Set(retainable.map(\.occurrenceID))
      var carried = accepted.filter { current.contains($0.key) }
      // Salah can't always tell whether macOS has an alert, or is delivering something else under
      // its identifier. Such an alert counts as accepted too, but Salah doesn't rely on it. After
      // an earlier launch, whose requests aren't known one by one, that's every alert that's due
      // or planned. Later it's a due one that has just got another time, for a new place: macOS may
      // still be delivering it for the old time.
      let earlier = self.reported.union(accepted.keys)
      let unknown =
        followsAnEarlierLaunch
        ? retained + plan.alerts
        : retained.filter { alert in
          preceding?.schedule.contains(alert.occurrenceID) != true
            && earlier.contains { $0.notification == alert.id && $0 != alert.occurrenceID }
        }
      for alert in unknown { carried[alert.occurrenceID] = content.make(alert) }
      let assumed = (preceding?.assumed ?? []).intersection(current)
        .union(unknown.map(\.occurrenceID))
      let scope = handoffCenter.begin(
        plan, carrying: carried, assuming: assumed, retaining: retained, content: content)
      do {
        let report = try await scheduler.apply(plan, content: content.make)
        let (handedOff, assumed, scheduled) = handoffCenter.finish(scope)
        AppLog.notifications.notice(
          "installed requests=\(plan.alerts.count, privacy: .public) confirmed=\(report.confirmed.count, privacy: .public) superseded=\(report.superseded, privacy: .public)"
        )
        for (identity, failure) in report.failures {
          if case .addFailed(let reason) = failure {
            AppLog.notifications.error(
              "Failed to schedule \(identity.requestIdentifier(prefix: Self.identifierPrefix), privacy: .public): \(reason, privacy: .public)"
            )
          }
        }
        self.unconfirmed = UnconfirmedAlerts(
          report, of: plan, scheduled: scheduled, content: content)
        if let unconfirmed = self.unconfirmed {
          AppLog.notifications.error("\(unconfirmed, privacy: .public)")
        }
        return NotificationHandoff(
          report: report, schedule: current, handedOff: handedOff, assumed: assumed)
      } catch {
        _ = handoffCenter.finish(scope)
        self.unconfirmed = nil
        AppLog.notifications.error(
          "Refused plan: \(String(describing: error), privacy: .public)")
        return NotificationHandoff()
      }
    }
    installationHandoff = handoff
    installation = Task { await handoff.value.report }
  }

  /// Whether macOS has alerts that an earlier launch of Salah left scheduled. Quit Salah leaves
  /// none.
  private func hasAlertsFromAnEarlierLaunch() async -> Bool {
    let scheduled = (try? await center.scheduledRequests()) ?? []
    return scheduled.contains { Self.isPrayerAlert($0.identifier) }
  }

  /// Asks once for permission when there is something to schedule and the user hasn't
  /// answered yet. Salah asks; SalahAlerts never does.
  private func requestAuthorizationIfUndetermined() async {
    #if DEBUG
      // The real-app tests must never bring up a consent prompt.
      if preferences.defaults.bool(forKey: DebugOptions.withoutSystemPromptsKey) { return }
    #endif
    // The welcome asks on its own page, and its Not Now holds off asking here: the
    // Notifications pane asks when it's opened.
    guard preferences.onboardingCompleted, !preferences.notificationPromptDeferred else { return }
    guard await center.authorizationStatus() == .notDetermined else { return }
    if let authorizationRequest {
      _ = await authorizationRequest.value
      return
    }
    let task = Task { [center] in
      do {
        _ = try await center.requestAuthorization(options: [.alert, .sound])
      } catch {
        AppLog.notifications.error(
          "Failed to request notification authorization: \(error.localizedDescription, privacy: .public)"
        )
      }
      return await center.authorizationStatus()
    }
    authorizationRequest = task
    _ = await task.value
    authorizationRequest = nil
  }

  // MARK: - Due alerts

  /// Posts the due alerts the system won't deliver itself, and plays the preferred
  /// app-played sound among them.
  private func handleDue(_ due: [PlannedAlert]) {
    guard !isWithdrawn else { return }
    let now = clock.now
    let late = Set(
      due.filter { now.timeIntervalSince($0.fireDate) > Self.onTimeReportDelay }
        .map(\.occurrenceID))
    reported.formUnion(due.map(\.occurrenceID))
    for alert in due {
      AppLog.notifications.notice(
        "due \(alert.id.requestIdentifier(prefix: ""), privacy: .public) late=\(Int(now.timeIntervalSince(alert.fireDate)), privacy: .public)s"
      )
    }
    // The engine's wake-up waits on a clock that counts time asleep, so at the end of a
    // sleep it can report an overdue alert before the app sees the wake. Replanning first, as
    // the wake will, decides below by what the settings ask for now and by what macOS still
    // has.
    if !replanning, let plannedSchedule, !late.isEmpty {
      AppLog.notifications.notice("replanning before a late report")
      update(schedule: plannedSchedule)
    }
    let previous = delivery
    let beforeDueDecision = beforeDueDecision
    delivery = Task { [weak self] in
      await beforeDueDecision?()
      await self?.postWhatMacOSDoesNotDeliver(due, late: late)
      // Quit waits for every report. A report doesn't wait for the one before it, which can take
      // `deliveryLimit`.
      await previous?.value
    }
    let played = due.filter { $0.sound.isPlayedByApp }
    if let alert = InProcessAlertEngine.preferredAlert(among: played) {
      play(alert)
    }
  }

  /// Posts the due alerts that macOS doesn't deliver: the ones it never accepted or a refresh
  /// withdrew, at once, and later also a late one that it has accepted but doesn't deliver. One
  /// that Salah only assumes macOS has accepted counts as late, however early the report comes.
  ///
  /// When the Mac wakes after an alert's time, macOS can deliver the alert just as Salah catches
  /// up. On its way, the alert is neither scheduled nor listed as delivered. If Salah posts it then,
  /// macOS drops both, and no banner comes. So Salah looks where macOS has it, and posts it only
  /// when macOS hasn't delivered it after `deliveryLimit`. The Mac can sleep again within seconds.
  /// That time doesn't count, and Salah leaves an alert for which it's too late by then.
  private func postWhatMacOSDoesNotDeliver(
    _ due: [PlannedAlert], late: Set<AlertOccurrenceID>
  ) async {
    var due = due
    var waited = Duration.zero
    while true {
      // A refresh can withdraw the native request while an installation or this wait is
      // suspended. Observe the latest installation, including one that replaces it during the
      // await, before deciding who owns an occurrence.
      let generation = installationGeneration
      let handoff = await installationHandoff?.value ?? NotificationHandoff()
      guard generation == installationGeneration else { continue }
      let (handedOff, late) = (handoff.handedOff, late.union(handoff.assumed))
      await post(due.filter { handedOff[$0.occurrenceID] == nil })
      due.removeAll { handedOff[$0.occurrenceID] == nil || !late.contains($0.occurrenceID) }
      due = await stillWithMacOS(due, after: &waited, generation: generation)
      guard !due.isEmpty else { return }

      waited += await pause(Self.deliveryLookInterval)
      guard !isWithdrawn else { return }
    }
  }

  /// Looks where macOS has these late alerts, and returns the ones to look at again. After
  /// `withdrawalLimit` it withdraws those that macOS still has scheduled, unless it could then be too
  /// late to post them. After `deliveryLimit` it posts those that macOS neither has scheduled nor has
  /// delivered.
  ///
  /// macOS lists a delivered alert even when the person has switched Notification Center off for
  /// Salah. One that the person clears before Salah has seen it in that list comes a second time.
  private func stillWithMacOS(
    _ late: [PlannedAlert], after waited: inout Duration, generation: UInt64
  ) async -> [PlannedAlert] {
    guard !late.isEmpty else { return [] }
    let scheduled = Set(
      ((try? await center.pendingNotificationRequests()) ?? []).map(\.identifier))
    let delivered = await center.deliveredNotificationRecords()
    // A refresh that began meanwhile may have replaced a request by one for a changed time, under
    // the same identifier. Salah looks again then, rather than withdraw that one.
    guard generation == installationGeneration else { return late }
    let now = clock.now
    let undelivered = late.filter { alert in
      // Once the clock is set back, the alert's time can lie ahead again. macOS waits for it then,
      // unless Salah has withdrawn it.
      (alert.fireDate <= now || !scheduled.contains(alert.requestIdentifier))
        && Self.isWithinCatchUpRange(alert, at: now, allowance: Self.postingAllowance)
        // An earlier one under this identifier is from before the alert's time changed.
        && !delivered.contains {
          $0.identifier == alert.requestIdentifier
            && $0.date > alert.fireDate.addingTimeInterval(-1)
        }
    }
    // Salah posts what it withdraws after the rest of `deliveryLimit`, and a little later, because
    // the looks take time as well.
    let latestPosting = now.addingTimeInterval(
      (Self.deliveryLimit - Self.withdrawalLimit + .seconds(5)) / .seconds(1))
    let stillScheduled = undelivered.filter {
      scheduled.contains($0.requestIdentifier)
        && Self.isWithinCatchUpRange($0, at: latestPosting, allowance: Self.postingAllowance)
    }
    if waited >= Self.withdrawalLimit, !stillScheduled.isEmpty {
      for alert in stillScheduled {
        AppLog.notifications.error(
          "macOS hasn't begun to deliver \(alert.id.requestIdentifier(prefix: ""), privacy: .public); withdrawing it"
        )
      }
      await center.removePendingNotificationRequests(
        withIdentifiers: stillScheduled.map(\.requestIdentifier))
      // macOS can have begun with one of them just before. It gets the rest of the time in full,
      // even when the last pause was a long one.
      waited = Self.withdrawalLimit
      return undelivered
    }
    guard waited >= Self.deliveryLimit else { return undelivered }
    let lost = undelivered.filter { !scheduled.contains($0.requestIdentifier) }
    for alert in lost {
      AppLog.notifications.error(
        "macOS hasn't delivered \(alert.id.requestIdentifier(prefix: ""), privacy: .public); posting it"
      )
    }
    await post(lost)
    return []
  }

  /// Posts due alerts at once. A disabled or retimed occurrence must not return as fallback
  /// after a withdrawal, and both wording and sound can change while the decision waits. So
  /// this resolves the latest exact occurrence and content together, immediately before
  /// submission. By then Salah may have quit, or it may be too late for the alert: the Mac can
  /// have slept during the wait.
  private func post(_ due: [PlannedAlert]) async {
    guard !due.isEmpty else { return }
    let allowTimeSensitive = await center.timeSensitiveSetting() == .enabled
    guard !isWithdrawn else { return }
    let now = clock.now
    let occurrences = Set(due.map(\.occurrenceID))
    let alerts = (alertSchedule?.alerts ?? []).filter {
      occurrences.contains($0.occurrenceID)
        && Self.isWithinCatchUpRange($0, at: now, allowance: Self.postingAllowance)
    }
    guard !alerts.isEmpty else { return }
    let content = PrayerAlertContent(
      preferences: preferences, allowTimeSensitive: allowTimeSensitive)
    _ = try? await scheduler.deliver(alerts, content: content.make)
  }

  private func play(_ alert: PlannedAlert) {
    let slot = PrayerNotificationSoundSlot(alert.kind)
    let sound = config(for: alert).sound(for: slot)
    guard
      let resource = sound.audioPlaybackResource(refreshCustomFile: { [weak self] refreshed in
        self?.updateCustomSound(refreshed, replacing: sound, for: alert)
      })
    else { return }

    let offset = alert.kind == .atTime ? nil : alert.offsetMinutes
    audio.play(
      AudioPlaybackRequest(
        resource: resource, volume: alertVolume,
        context: AudioPlaybackContext(
          source: .prayerAlert, slot: slot, event: alert.event, prayerAlertOffsetMinutes: offset)),
      followUp: duaRequest(after: alert, offset: offset))
  }

  /// The settings an alert's sound comes from, read when it plays.
  private func config(for alert: PlannedAlert) -> PrayerNotificationConfig {
    alert.event.observance == .jumuah && preferences.jumuahOverrideEnabled
      ? preferences.jumuahConfig : preferences.config(for: alert.event.kind)
  }

  /// Keeps a custom sound's refreshed bookmark, unless the setting changed meanwhile.
  private func updateCustomSound(
    _ file: CustomAdhanFile, replacing sound: AdhanSound, for alert: PlannedAlert
  ) {
    let slot = PrayerNotificationSoundSlot(alert.kind)
    var config = config(for: alert)
    guard config.sound(for: slot) == sound else { return }
    config.setSound(.custom(file), for: slot)
    if alert.event.observance == .jumuah, preferences.jumuahOverrideEnabled {
      preferences.setJumuahConfig(config)
    } else {
      preferences.setConfig(config, for: alert.event.kind)
    }
  }

  /// The du'a after an adhan, when it's on (Salah's policy: never after a reminder, nor
  /// after a tone). Spoken via the system speech synthesizer in Arabic.
  private func duaRequest(after alert: PlannedAlert, offset: Int?) -> AudioPlaybackRequest? {
    let sound = config(for: alert).sound(for: .alert)
    if case .builtIn(let builtIn) = sound, !builtIn.isAdhan { return nil }
    guard alert.kind == .atTime, !preferences.silentMode, preferences.duaEnabled else { return nil }
    return AudioPlaybackRequest(
      speechText: AudioPlaybackController.duaText, language: "ar-SA", volume: alertVolume,
      context: AudioPlaybackContext(
        source: .dua, slot: .alert, event: alert.event, prayerAlertOffsetMinutes: offset))
  }

  private var alertVolume: Float {
    Float(max(0, min(preferences.alertVolume, 100))) / 100.0
  }

  // MARK: - UNUserNotificationCenterDelegate

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    // A menu-bar app is always in the foreground: show every banner. A prayer alert
    // arriving is also a moment to catch up on what's due.
    if Self.isPrayerAlert(notification.request.identifier) {
      Task { @MainActor in self.resync() }
    }
    completionHandler([.banner, .list, .sound])
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let identifier = response.notification.request.identifier
    guard Self.isPrayerAlert(identifier),
      response.actionIdentifier == UNNotificationDefaultActionIdentifier
    else {
      completionHandler()
      return
    }
    Task { @MainActor in await self.didTapAlert(identifier) }
    completionHandler()
  }

  /// A tap on a prayer alert's banner stops what's playing, so one click hushes a long
  /// adhan, or opens Today when nothing is. Either way the notification leaves
  /// Notification Center. After Quit Salah, a tap does nothing: the app is closing.
  func didTapAlert(_ identifier: String) async {
    guard !isWithdrawn else { return }
    if audio.isPlaying {
      audio.stop()
    } else {
      openToday()
    }
    await center.removeDeliveredNotifications(withIdentifiers: [identifier])
  }

  /// Whether a request identifier is one of Salah's prayer alerts.
  nonisolated static func isPrayerAlert(_ identifier: String) -> Bool {
    NotificationIdentity(requestIdentifier: identifier, prefix: identifierPrefix)?.namespace
      == namespace
  }
}

/// What an installation left with macOS.
nonisolated private struct NotificationHandoff: Sendable {
  var report: NotificationApplyReport?
  /// Every alert of the schedule that the installation was for.
  var schedule: Set<AlertOccurrenceID> = []
  /// The alerts macOS has accepted and not lost, each with the content Salah asked for.
  var handedOff: [AlertOccurrenceID: UNNotificationContent] = [:]
  /// Those of them that macOS may not have: Salah only assumes that it has accepted them, and waits
  /// for them as it does for late ones.
  var assumed: Set<AlertOccurrenceID> = []
}

/// Records the native handoff separately from full content verification: an accepted request
/// is macOS's to deliver, even if it comes back changed and isn't confirmed. Each receipt
/// belongs to one installation and stores the original full occurrence, never just its
/// stable identifier, with the content Salah asked for.
nonisolated private final class NotificationHandoffCenter: AlertNotificationCenter,
  @unchecked Sendable
{
  // @unchecked: every receipt field is protected by lock; the underlying center is Sendable.
  private let center: any PrayerNotificationCenter
  private let now: @Sendable () -> Date
  private let lock = NSLock()
  private var scope: UUID?
  private var expected: [String: PlannedAlert] = [:]
  private var handedOff: [AlertOccurrenceID: UNNotificationContent] = [:]
  private var assumed: Set<AlertOccurrenceID> = []
  /// The identifiers of accepted requests that an installation doesn't withdraw, although its
  /// future-only plan no longer has them: macOS is about to deliver them.
  private var retained: Set<String> = []
  private var retentionAuthorized = false
  /// The scheduled requests as the scheduler last read them.
  private var scheduled: [UNNotificationRequest] = []

  init(center: any PrayerNotificationCenter, now: @escaping @Sendable () -> Date) {
    self.center = center
    self.now = now
  }

  /// Starts an installation. Of the `alerts` whose time has come, or that Salah has reported,
  /// macOS keeps those that are still what Salah would ask for.
  ///
  /// That compares what Salah asked for then with what it would ask for now, and not with what
  /// macOS gives back: a field macOS changes mustn't withdraw an alert that it's about to
  /// deliver. Nor does the interruption level count, because the person can switch Time
  /// Sensitive at any time.
  func begin(
    _ plan: NotificationPlan, carrying handedOff: [AlertOccurrenceID: UNNotificationContent],
    assuming assumed: Set<AlertOccurrenceID>, retaining alerts: [PlannedAlert],
    content: PrayerAlertContent
  ) -> UUID {
    lock.withLock {
      let token = UUID()
      reset()
      scope = token
      self.handedOff = handedOff
      self.assumed = assumed
      for alert in plan.alerts {
        expected[alert.requestIdentifier] = alert
      }
      for alert in alerts {
        guard let asked = handedOff[alert.occurrenceID] else { continue }
        if asked.changedFields(from: content.make(alert)).isSubset(of: ["interruptionLevel"]) {
          retained.insert(alert.requestIdentifier)
        }
      }
      return token
    }
  }

  /// Ends an installation: what macOS has accepted, which of it Salah only assumes, and the
  /// scheduled requests as the scheduler read them back.
  func finish(
    _ token: UUID
  ) -> (
    handedOff: [AlertOccurrenceID: UNNotificationContent], assumed: Set<AlertOccurrenceID>,
    scheduled: [UNNotificationRequest]
  ) {
    lock.withLock {
      guard scope == token else { return ([:], [], []) }
      defer { reset() }
      return (handedOff, assumed.intersection(handedOff.keys), scheduled)
    }
  }

  /// Called only while lock is held.
  private func reset() {
    scope = nil
    expected = [:]
    handedOff = [:]
    assumed = []
    retained = []
    retentionAuthorized = false
    scheduled = []
  }

  func authorizationStatus() async -> UNAuthorizationStatus {
    let token = lock.withLock { scope }
    let status = await center.authorizationStatus()
    lock.withLock {
      if let token, token == scope {
        retentionAuthorized = status == .authorized || status == .provisional
      }
    }
    return status
  }

  func pendingNotificationRequests() async throws -> [UNNotificationRequest] {
    let token = lock.withLock { scope }
    let requests = try await center.scheduledRequests()
    let now = now()
    lock.withLock {
      guard let token, token == scope else { return }
      scheduled = requests
      // macOS doesn't have an assumed alert whose identifier it lists with another time. Nor does it
      // deliver anything under that identifier then.
      for request in requests {
        guard let occurrence = assumed.first(where: { $0.requestIdentifier == request.identifier }),
          !request.fires(at: occurrence.fireDate)
        else { continue }
        assumed.remove(occurrence)
        handedOff[occurrence] = nil
        retained.remove(request.identifier)
      }
      // Before an alert's time, the list tells whether macOS has it. macOS has lost one that isn't
      // listed. It's added again then, and if that fails, Salah posts it. Or the clock was set back
      // while macOS delivers it. The request that's added then replaces that delivery.
      let identifiers = Set(requests.map(\.identifier))
      for (identifier, alert) in expected where now < alert.fireDate {
        if !identifiers.contains(identifier) { handedOff[alert.occurrenceID] = nil }
        assumed.remove(alert.occurrenceID)
      }
      for request in requests {
        // A request without a receipt is from before this launch.
        guard let occurrence = occurrence(of: request), handedOff[occurrence] == nil
        else { continue }
        handedOff[occurrence] = request.content
      }
    }
    return requests
  }

  func add(_ request: UNNotificationRequest) async throws {
    let now = now()
    let (token, occurrence, isOverdue) = lock.withLock {
      let occurrence = occurrence(of: request)
      let isOverdue = occurrence.map { handedOff[$0] != nil && $0.fireDate <= now } ?? false
      return (scope, occurrence, isOverdue)
    }
    // The time of an accepted alert came while this installation ran, so macOS has taken it off
    // the scheduled ones. Adding it again could cancel its delivery.
    if isOverdue { return }
    // A failed replacement does not remove an existing native request or its receipt.
    try await center.add(request)
    lock.withLock {
      guard let token, token == scope, let occurrence else { return }
      handedOff[occurrence] = request.content
    }
  }

  func removePendingNotificationRequests(withIdentifiers identifiers: [String]) async {
    let withdrawn = lock.withLock {
      // Applying the future-only plan must not cancel an unchanged request that the system
      // still owns, even after its engine callback has already completed.
      let withdrawn = identifiers.filter { !retentionAuthorized || !retained.contains($0) }
      let removed = handedOff.keys.filter { withdrawn.contains($0.requestIdentifier) }
      for occurrence in removed { handedOff[occurrence] = nil }
      return withdrawn
    }
    if !withdrawn.isEmpty {
      await center.removePendingNotificationRequests(withIdentifiers: withdrawn)
    }
  }

  func deliveredNotificationRecords() async -> [DeliveredNotificationRecord] {
    await center.deliveredNotificationRecords()
  }

  func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async {
    await center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }

  /// The plan's alert that a request is for. Called only while lock is held.
  private func occurrence(of request: UNNotificationRequest) -> AlertOccurrenceID? {
    guard let alert = expected[request.identifier], request.fires(at: alert.fireDate)
    else { return nil }
    return alert.occurrenceID
  }
}

/// The scheduled alerts of a plan that macOS doesn't confirm: it gives them back changed, or
/// doesn't list them. A changed one still fires, but every refresh adds it again, which only the
/// log shows (https://github.com/salah-kit/Salah/issues/43).
nonisolated struct UnconfirmedAlerts: Equatable, Sendable, CustomStringConvertible {
  /// How many there are, of how many the plan has.
  var count: Int
  var total: Int
  /// The names of what macOS changed in them: fields of the content, or the trigger.
  var changed: Set<String>
  /// How many of them macOS doesn't list.
  var missing: Int

  var description: String {
    "\(count) of \(total) scheduled alerts aren't confirmed: changed=\(changed.sorted().joined(separator: ",")) missing=\(missing)"
  }
}

extension UnconfirmedAlerts {
  /// `nil` when macOS confirms every alert it accepted. `scheduled` are the requests that the
  /// report's read-back found.
  nonisolated init?(
    _ report: NotificationApplyReport, of plan: NotificationPlan,
    scheduled: [UNNotificationRequest], content: PrayerAlertContent
  ) {
    let unconfirmed = plan.alerts.filter { report.failures[$0.id] == .unconfirmed }
    guard !unconfirmed.isEmpty else { return nil }
    self.init(count: unconfirmed.count, total: plan.alerts.count, changed: [], missing: 0)
    for alert in unconfirmed {
      guard let request = scheduled.first(where: { $0.identifier == alert.requestIdentifier })
      else {
        missing += 1
        continue
      }
      changed.formUnion(request.content.changedFields(from: content.make(alert)))
      if !request.fires(at: alert.fireDate) { changed.insert("trigger") }
    }
  }
}

// MARK: - The scheduler's time

/// The coordinator's clock as the scheduler's actor reads it: the system's time moved by
/// the clock's offset from it, recorded at each plan. With the system clock the offset is
/// about zero; with a test's manual clock, the scheduler sees the test's instant.
nonisolated private final class SchedulerTime: @unchecked Sendable {
  // @unchecked: `offset` is only read and written while holding `lock`.
  private let lock = NSLock()
  private var offset: TimeInterval = 0

  /// Records the clock's current instant.
  func follow(_ instant: Date) {
    let offset = instant.timeIntervalSinceNow
    lock.withLock { self.offset = offset }
  }

  /// The clock's time now.
  var now: Date {
    Date().addingTimeInterval(lock.withLock { offset })
  }
}

// MARK: - Content

/// The notification content of Salah's prayer alerts, built from values the coordinator
/// reads on the main actor, so the scheduler's actor can call it.
nonisolated struct PrayerAlertContent: Sendable {
  let names: PrayerNames
  let text: SalahText
  /// The place the times are for, as the dropdown names it; empty without one.
  let place: String
  let bundle: LocalizedStringResource.BundleDescription
  /// The locale the bodies are looked up in: the app's, or English when the app's language
  /// is one Salah doesn't ship, so the fallback text also takes English plural forms.
  let bodyLocale: Locale
  /// Whether macOS lets Salah send Time Sensitive alerts. When it doesn't, it turns their
  /// level into `.active`, so the content asks for that.
  var allowTimeSensitive: Bool

  @MainActor
  init(preferences: Preferences, allowTimeSensitive: Bool = true) {
    let locale = preferences.appLanguage.locale
    names = PrayerNames(locale: locale)
    text = SalahText(
      locale: locale, timeZone: TimeZone(identifier: preferences.storedTimeZone) ?? .current)
    place = preferences.prayerLocation.name ?? ""
    bundle = AppResources.localizationBundle
    bodyLocale = Self.bodyLocale(for: locale)
    self.allowTimeSensitive = allowTimeSensitive
  }

  /// `locale` when Salah ships its language; English otherwise.
  static func bodyLocale(for locale: Locale) -> Locale {
    let shipped = AppLanguage.concreteCases.compactMap(\.languageCode)
    guard let code = locale.language.languageCode?.identifier, shipped.contains(code) else {
      return Locale(identifier: "en")
    }
    return locale
  }

  /// The content of one alert: the prayer's name as the title, the place as the
  /// subtitle, the body for its kind, the prayer day's thread, Salah's category, and
  /// Salah's interruption level. A sound the app plays itself gives the notification no
  /// sound.
  ///
  /// It asks only for what macOS keeps. The scheduler confirms a request only when it comes
  /// back exactly as it was asked for, and adds it again at every refresh otherwise. On macOS
  /// 27.3 every request came back with a relevance score of 0 and without a target content
  /// identifier, so the content sets neither (https://github.com/salah-kit/Salah/issues/43).
  func make(_ alert: PlannedAlert) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    let name = names.name(of: alert.event)
    let offset = alert.offsetMinutes
    content.title = name
    content.subtitle = place
    content.body = body(of: alert, name: name, offset: offset)
    content.threadIdentifier = PrayerAlertCoordinator.threadIdentifier(
      for: alert.event.scheduleDay)
    content.categoryIdentifier = PrayerAlertCoordinator.categoryIdentifier
    content.userInfo = [
      "prayer": alert.event.kind.rawValue,
      "kind": alert.kind.legacyName,
      "offsetMinutes": alert.kind == .atTime ? 0 : offset,
    ]
    // Only the prayer time is time-sensitive, when macOS allows it, so it can break through
    // Focus. Reminders before and after are standard notifications.
    content.interruptionLevel =
      alert.kind == .atTime && allowTimeSensitive ? .timeSensitive : .active
    if alert.sound == .system {
      content.sound = .default
    }
    return content
  }

  /// "It’s time for Maghrib (7:00 PM).", "Maghrib in 10 minutes, at 7:00 PM." or "Maghrib
  /// began 5 minutes ago.". The minutes go in as a number, so each language picks its
  /// plural form and writes the number in its own digits. In a right-to-left language,
  /// Foundation isolates each argument.
  private func body(of alert: PlannedAlert, name: String, offset: Int) -> String {
    let locale = bodyLocale
    let time = text.clockTime(alert.event.time)
    let resource: LocalizedStringResource
    switch alert.kind {
    case .atTime:
      resource = LocalizedStringResource(
        "notification.atTime", defaultValue: "It’s time for \(name) (\(time)).", locale: locale,
        bundle: bundle)
    case .before:
      resource = LocalizedStringResource(
        "notification.before", defaultValue: "\(name) in \(offset) minutes, at \(time).",
        locale: locale, bundle: bundle)
    case .after:
      resource = LocalizedStringResource(
        "notification.after", defaultValue: "\(name) began \(offset) minutes ago.",
        locale: locale, bundle: bundle)
    }
    return String(localized: resource)
  }
}

// MARK: - Seams and mappings

/// The part of `UNUserNotificationCenter` the coordinator uses beyond what the scheduler
/// does: the delegate, the categories, asking for permission and the Time Sensitive setting.
/// Test seam: tests pass a fake.
nonisolated protocol PrayerNotificationCenter: AlertNotificationCenter {
  var delegate: (any UNUserNotificationCenterDelegate)? { get set }
  func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
  /// Whether macOS lets the app send Time Sensitive alerts: `.enabled` needs the app's
  /// entitlement and the person's switch in System Settings.
  func timeSensitiveSetting() async -> UNNotificationSetting
}

extension PrayerNotificationCenter {
  /// A center that doesn't say has no Time Sensitive alerts.
  nonisolated func timeSensitiveSetting() async -> UNNotificationSetting { .notSupported }

  /// The scheduled requests, asked for a second time when there are none: the call has no error to
  /// give, so an empty list could also be a read that failed.
  nonisolated fileprivate func scheduledRequests() async throws -> [UNNotificationRequest] {
    let requests = try await pendingNotificationRequests()
    return requests.isEmpty ? try await pendingNotificationRequests() : requests
  }
}

extension UNUserNotificationCenter: PrayerNotificationCenter {
  nonisolated func timeSensitiveSetting() async -> UNNotificationSetting {
    await notificationSettings().timeSensitiveSetting
  }
}

/// The part of `AudioPlaybackController` the coordinator uses. Test seam: tests record
/// the requests instead of playing them.
protocol PrayerAlertAudioPlaying: AnyObject {
  /// Whether something plays: an adhan, a reminder's sound or the du'a.
  var isPlaying: Bool { get }
  func play(_ request: AudioPlaybackRequest, followUp: AudioPlaybackRequest?)
  func stop()
}

extension AudioPlaybackController: PrayerAlertAudioPlaying {
  var isPlaying: Bool { state != .idle }
}

extension AdhanSound {
  /// The alert sound SalahAlerts plans with: the system sound or none as they are, and a
  /// sound the app plays itself named by its kind and file.
  var alertSound: AlertSound {
    switch self {
    case .system: .system
    case .none: .none
    case .builtIn(let sound): .named("builtIn/\(sound.rawValue)")
    case .custom(let file): .named("custom/\(file.fileName)")
    }
  }
}

extension AlertOccurrenceID {
  /// The identifier of the alert's request.
  nonisolated var requestIdentifier: String {
    notification.requestIdentifier(prefix: PrayerAlertCoordinator.identifierPrefix)
  }
}

extension PlannedAlert {
  /// The identifier of the alert's request.
  nonisolated var requestIdentifier: String { occurrenceID.requestIdentifier }

  /// A reminder's offset from its prayer, in whole minutes; 0 for an at-time alert.
  nonisolated var offsetMinutes: Int {
    Int((fireDate.timeIntervalSince(event.time) / 60).magnitude.rounded())
  }
}

extension AlertSound {
  /// Whether the app plays the sound itself, rather than the system or nobody.
  nonisolated var isPlayedByApp: Bool {
    if case .named = self { return true }
    return false
  }
}

extension AlertKind {
  /// The kind's name in a notification's `userInfo`, as Salah has always written it.
  nonisolated var legacyName: String {
    switch self {
    case .atTime: "prayerTime"
    case .before: "preReminder"
    case .after: "postReminder"
    }
  }
}

extension PrayerNotificationSoundSlot {
  init(_ kind: AlertKind) {
    switch kind {
    case .atTime: self = .alert
    case .before: self = .preReminder
    case .after: self = .postReminder
    }
  }
}

extension UNNotificationRequest {
  /// Whether it fires once, at an alert's fire date, which SalahAlerts rounds up to a whole
  /// second unless it's within a millisecond of one.
  nonisolated fileprivate func fires(at fireDate: Date) -> Bool {
    guard let trigger = trigger as? UNCalendarNotificationTrigger, !trigger.repeats,
      var calendar = trigger.dateComponents.calendar, let zone = trigger.dateComponents.timeZone
    else { return false }
    calendar.timeZone = zone
    var components = trigger.dateComponents
    components.calendar = nil
    components.timeZone = nil
    let seconds = (fireDate.timeIntervalSinceReferenceDate - 0.001).rounded(.up)
    return calendar.date(from: components) == Date(timeIntervalSinceReferenceDate: seconds)
  }
}

extension UNNotificationContent {
  /// The names of the fields in which it differs from the content asked for, of those the
  /// scheduler compares (RFC 0003 §4.5, Matching).
  nonisolated fileprivate func changedFields(from asked: UNNotificationContent) -> Set<String> {
    let same = [
      "title": title == asked.title,
      "subtitle": subtitle == asked.subtitle,
      "body": body == asked.body,
      "sound": sound == asked.sound,
      "badge": badge == asked.badge,
      "threadIdentifier": threadIdentifier == asked.threadIdentifier,
      "categoryIdentifier": categoryIdentifier == asked.categoryIdentifier,
      "userInfo": NSDictionary(dictionary: userInfo).isEqual(to: asked.userInfo),
      "interruptionLevel": interruptionLevel == asked.interruptionLevel,
      "relevanceScore": relevanceScore == asked.relevanceScore,
      "targetContentIdentifier": targetContentIdentifier == asked.targetContentIdentifier,
      "filterCriteria": filterCriteria == asked.filterCriteria,
    ]
    return Set(same.filter { !$0.value }.keys)
  }
}
