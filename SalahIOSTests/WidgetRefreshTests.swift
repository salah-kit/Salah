import BackgroundTasks
import Foundation
import SalahCore
import SalahWidgets
import Synchronization
import Testing
import WidgetKit

/// A widget that has run out of entries can only say "Open Salah to refresh". So opening Salah
/// has to reload it, and may not reload one that's still right: that would draw every placed size
/// again each time.
@Suite("Opening Salah refreshes the widget", .serialized)
@MainActor
struct WidgetRefreshTests {
  private let now = Date(timeIntervalSince1970: 1_780_272_000)

  private func preferences() throws -> IOSPreferences {
    var preferences = IOSPreferences()
    let london = PrayerLocation(
      latitude: 51.5074, longitude: -0.1278,
      timeZone: try #require(TimeZone(identifier: "Europe/London")), countryCode: "GB",
      name: "London")
    preferences.language = .english
    preferences.onboardingCompleted = true
    preferences.location = london
    preferences.setPlaceName("London", languageCode: "en", for: london)
    return preferences
  }

  /// Each size notes when its entries end, in the App Group.
  @Test func aSizeThatRanOutIsReportedAndThenOnceMore() throws {
    let suite = "com.omarkhaled.salah.tests.runout." + UUID().uuidString
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let sizes = SalahWidgetRunOut(value: SharedValue(appGroup: suite, key: "runsOut"))
    let settings = try #require(try preferences().mirror)
    #expect(!sizes.claim(at: now), "Salah never had a widget")

    let home = SalahWidgetTimeline.make(
      settings: settings, playback: nil, now: now, cadence: .homeScreen)
    let lock = SalahWidgetTimeline.make(
      settings: settings, playback: nil, now: now, cadence: .accessory)
    let homeEnds = try #require(home.runsOut)
    let lockEnds = try #require(lock.runsOut)
    #expect(lockEnds < homeEnds)
    sizes.record(home, for: "systemSmall")
    sizes.record(lock, for: "accessoryInline")
    #expect(!sizes.claim(at: lockEnds.addingTimeInterval(-1)))
    #expect(sizes.claim(at: lockEnds), "The Lock Screen's size says to open Salah now")
    #expect(!sizes.claim(at: lockEnds.addingTimeInterval(19)), "Salah was opened twice in a row")

    // iOS can stop that reload after it was planned. The size then notes a new end and goes on
    // asking for Salah, so opening Salah again reloads once more. A size removed since rests.
    sizes.record(home, for: "systemSmall")
    #expect(sizes.claim(at: lockEnds.addingTimeInterval(20)))
    #expect(!sizes.claim(at: lockEnds.addingTimeInterval(120)))
    #expect(!sizes.claim(at: homeEnds.addingTimeInterval(-1)))
    #expect(sizes.claim(at: homeEnds), "The second reload forgot no size")
    #expect(sizes.claim(at: homeEnds.addingTimeInterval(60)))
    #expect(!sizes.claim(at: homeEnds.addingTimeInterval(86_400)))

    // Any other reload can be stopped too, and the timeline before it stays on the screen. Some
    // sizes ask twice for each reload.
    sizes.record(lock, for: "accessoryInline")
    sizes.record(home, for: "accessoryInline")
    sizes.record(home, for: "accessoryInline")
    #expect(!sizes.claim(at: lockEnds.addingTimeInterval(-1)))
    #expect(sizes.claim(at: lockEnds), "The older timeline may still be the one in sight")
    #expect(sizes.claim(at: homeEnds))

    // A widget that waits for setup has no entries that end.
    sizes.record(
      SalahWidgetTimeline.make(settings: nil, playback: nil, now: now), for: "systemSmall")
    #expect(!sizes.claim(at: homeEnds.addingTimeInterval(86_400)))
  }

  /// A publication that can't save the settings doesn't use up what it learned about the widget.
  @Test func aWidgetThatRanOutIsReloadedOnceTheSettingsAreSaved() throws {
    let widget = PlacedWidget()
    let publisher = IOSWidgetPublisher(system: widget.system)
    let settings = try #require(try preferences().mirror)
    try publisher.publish(settings, at: now)
    #expect(widget.reloads == 1)
    try widget.runOut()
    widget.canBeSaved = false
    #expect(throws: CocoaError.self) {
      try publisher.publish(settings, afterOpening: true, at: now)
    }
    #expect(widget.reloads == 1)
    widget.canBeSaved = true
    try publisher.publish(settings, afterOpening: true, at: now)
    #expect(widget.reloads == 2)
  }

  /// What the extension hands to iOS is also what it notes, for each size.
  @Test(arguments: [WidgetFamily.systemMedium, .systemExtraLarge, .accessoryCircular])
  func everySizeNotesWhenItsEntriesEnd(family: WidgetFamily) throws {
    let suite = "com.omarkhaled.salah.tests.provider." + UUID().uuidString
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let settings = SharedValue<SalahSettings>(
      appGroup: suite, key: "settings", reloadTimelines: { _ in })
    try settings.save(try preferences().mirror)
    let runOut = SalahWidgetRunOut(value: SharedValue(appGroup: suite, key: "runsOut"))
    let provider = IOSPrayerWidgetProvider(
      renewal: IOSAlertRenewal(
        center: ServiceNotificationCenter(), load: { nil }, askForTime: { _ in }),
      settings: settings, runOut: runOut)
    let end = try #require(provider.timeline(for: family).entries.last).date
    #expect(end > .now.addingTimeInterval(8 * 3_600))
    #expect(!runOut.claim(at: end.addingTimeInterval(-1)))
    #expect(runOut.claim(at: end))
  }

  /// The first size is answered at once. One that has to wait is planned when its turn comes, so it
  /// shows what someone changed meanwhile.
  @Test func aSizeThatWaitsShowsWhatChangedMeanwhile() async throws {
    let suite = "com.omarkhaled.salah.tests.pace." + UUID().uuidString
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let settings = SharedValue<SalahSettings>(
      appGroup: suite, key: "settings", reloadTimelines: { _ in })
    var preferences = try preferences()
    try settings.save(preferences.mirror)
    preferences.language = .arabic
    let changed = try #require(preferences.mirror)
    let clock = PaceClock()
    let provider = IOSPrayerWidgetProvider(
      renewal: IOSAlertRenewal(
        center: ServiceNotificationCenter(), load: { nil }, askForTime: { _ in }),
      settings: settings,
      runOut: SalahWidgetRunOut(value: SharedValue(appGroup: suite, key: "runsOut")),
      pace: IOSWidgetPace(moment: { clock.now }) { wait in
        _ = try? settings.save(changed)
        clock.pass(wait)
      })

    let first = Mutex<SalahWidgetEntry?>(nil)
    provider.answer(for: .systemSmall) { timeline in
      let entry = timeline.entries.first
      first.withLock { $0 = entry }
    }
    #expect(try language(of: first.withLock { $0 }) == .english)
    clock.work(.seconds(10))
    let second = await withCheckedContinuation { answer in
      provider.answer(for: .systemLarge) { answer.resume(returning: $0.entries.first) }
    }
    #expect(try language(of: second) == .arabic)
    #expect(clock.passed > .seconds(10), "It waited")
  }

  private func language(of entry: SalahWidgetEntry?) throws -> AppLanguage? {
    guard case .schedule(let display) = try #require(entry).content else { return nil }
    return display.settings.language
  }

  /// Coming back to a Salah that was still running, with no setting changed.
  @Test func returningToSalahReloadsOnlyAWidgetThatRanOut() async throws {
    let widget = PlacedWidget()
    let runtime = runtime(StoredPreferences(try preferences()), widget)
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 1, "The widget's first settings")
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 1, "It's still right")
    try widget.runOut()
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 2)
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 3, "iOS can stop a reload, so the next opening asks once more")
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 3)
  }

  /// A widget has usually run out because iOS gave it no reloads, and iOS can turn down what Salah
  /// asks for in the background too. So that leaves the widget to the next opening.
  @Test func workInTheBackgroundLeavesAWidgetThatRanOutToTheNextOpening() async throws {
    let widget = PlacedWidget()
    let runtime = runtime(StoredPreferences(try preferences()), widget, publishesAtOnce: true)
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 1, "The widget's first settings")
    try widget.runOut()
    for identifier in IOSBackgroundWork.identifiers {
      await runtime.runBackgroundWork(identifier)
      widget.clock += 6 * 3_600
    }
    runtime.timeContextChanged()
    #expect(widget.reloads == 1)
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 2)
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 3)
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 3)
  }

  /// Salah can publish again while it stays open, as for a location fix. That's no second opening.
  @Test func oneOpeningReloadsAWidgetThatRanOutOnce() async throws {
    let widget = PlacedWidget()
    let runtime = runtime(StoredPreferences(try preferences()), widget, publishesAtOnce: true)
    await openAndLeave(runtime, widget)
    try widget.runOut()
    await runtime.activate()
    #expect(widget.reloads == 2)
    widget.clock += 21
    let saves = widget.saves
    runtime.store.updatePreferences { $0.duaEnabled.toggle() }
    #expect(widget.saves > saves, "Salah published again")
    #expect(widget.reloads == 2)
    runtime.deactivate()
    widget.clock += 60
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 3)
    await openAndLeave(runtime, widget)
    #expect(widget.reloads == 3)
  }

  /// Under Notification Center and on the Lock Screen the scene is only inactive, and widgets are
  /// in sight again.
  @Test func aChangeReachesTheWidgetOnceSalahIsCovered() async throws {
    let widget = PlacedWidget()
    let runtime = runtime(StoredPreferences(try preferences()), widget)
    await runtime.activate()
    runtime.deactivate(inBackground: false)
    await runtime.activate()
    runtime.store.updatePreferences { $0.appearance = .dark }
    runtime.store.updatePreferences { $0.hijriOffset = 1 }
    #expect(widget.reloads == 1, "Nobody sees a widget while Salah is open")
    runtime.deactivate(inBackground: false)
    #expect(widget.reloads == 2)
    #expect(widget.published?.appearance == .dark && widget.published?.hijriOffset == 1)
  }

  /// Someone tries out one setting after another. The first change goes out a second later, and the
  /// next ones wait until Salah no longer covers the widgets.
  @Test func changesInAnOpenSalahReachTheWidgetOnceInAWhile() async throws {
    let widget = PlacedWidget()
    let runtime = runtime(StoredPreferences(try preferences()), widget)
    await runtime.activate()
    runtime.store.updatePreferences { $0.appearance = .dark }
    for _ in 0..<100 where widget.reloads == 0 { try await Task.sleep(for: .milliseconds(100)) }
    #expect(widget.reloads == 1)
    runtime.store.updatePreferences { $0.appearance = .light }
    try await Task.sleep(for: .seconds(2))
    #expect(widget.reloads == 1)
    runtime.deactivate()
    #expect(widget.reloads == 2)
    #expect(widget.published?.appearance == .light)
  }

  /// A control or a new time zone changes Salah while it isn't open. iOS may suspend it at any
  /// moment then, so the widget learns of it within a second, however lately it was drawn.
  @Test func aChangeOutsideAnOpenSalahReachesTheWidgetAtOnce() async throws {
    let widget = PlacedWidget()
    let runtime = runtime(StoredPreferences(try preferences()), widget)
    await runtime.activate()
    runtime.deactivate()
    #expect(widget.reloads == 1)
    runtime.store.updatePreferences { $0.appearance = .dark }
    for _ in 0..<50 where widget.reloads == 1 { try await Task.sleep(for: .milliseconds(100)) }
    #expect(widget.reloads == 2)
    #expect(widget.published?.appearance == .dark)
  }

  /// A change that still waits when Salah ends isn't lost: the settings and the drawing go out
  /// together, so the next start finds the difference.
  @Test func aChangeThatWaitedWhenSalahEndedIsPublishedAtTheNextStart() async throws {
    let widget = PlacedWidget()
    let stored = StoredPreferences(try preferences())
    var ended: IOSAppRuntime? = runtime(stored, widget)
    await ended?.activate()
    ended?.deactivate()
    await ended?.activate()
    ended?.store.updatePreferences { $0.appearance = .dark }
    ended = nil
    #expect(widget.reloads == 1)
    #expect(widget.published?.appearance == .system)

    let next = runtime(stored, widget)
    await next.activate()
    next.deactivate()
    #expect(widget.reloads == 2)
    #expect(widget.published?.appearance == .dark)
  }

  /// Someone looks at Salah for a moment, and again a minute later.
  private func openAndLeave(_ runtime: IOSAppRuntime, _ widget: PlacedWidget) async {
    await runtime.activate()
    runtime.deactivate()
    widget.clock += 60
  }

  /// `publishesAtOnce` when iOS gives Salah no time to wait in.
  private func runtime(
    _ repository: StoredPreferences, _ widget: PlacedWidget, publishesAtOnce: Bool = false
  ) -> IOSAppRuntime {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let files = IOSAudioFiles(
      audioDirectory: directory.appendingPathComponent("Audio"),
      soundsDirectory: directory.appendingPathComponent("Sounds"))
    let now = now
    // iOS gives Salah time to wait in. A test's process has none, and would never wait.
    let hold: IOSSettledAction.Hold = { _ in
      if publishesAtOnce { return nil }
      return {}
    }
    return IOSAppRuntime(
      configuration: IOSLaunchConfiguration(stored: repository, at: now),
      notifications: IOSNotificationService(
        center: ServiceNotificationCenter(), files: files, now: { now }),
      activities: IOSActivityCoordinator(
        lifecycle: IOSActivityLifecycle(activities: { [] }, end: { _ in })),
      watch: IOSWatchSync(session: nil),
      backgroundWork: IOSBackgroundWork(center: NoBackgroundTasks()),
      widgets: IOSWidgetPublisher(system: widget.system), holdToPublish: hold)
  }
}

/// What iOS keeps for a widget while Salah starts and ends.
@MainActor final class PlacedWidget {
  var published: SalahSettings?
  var canBeSaved = true
  /// When Salah looks for a size that has run out.
  var clock = Date(timeIntervalSince1970: 1_780_272_000)
  private(set) var saves = 0
  private(set) var reloads = 0
  private let suite = "com.omarkhaled.salah.tests.widget." + UUID().uuidString
  private let sizes: SalahWidgetRunOut

  init() { sizes = SalahWidgetRunOut(value: SharedValue(appGroup: suite, key: "runsOut")) }

  deinit { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

  /// Its entries end now, and from here on it asks the person to open Salah.
  func runOut() throws { try noteEnd(at: clock) }

  private func noteEnd(at end: Date) throws {
    let settings = try #require(published)
    sizes.record(
      SalahWidgetTimeline(
        entries: [SalahWidgetEntry(date: end, content: .expired(settings))], reload: .never),
      for: "systemSmall")
  }

  /// iOS grants it, and the size notes its new end.
  private func reload() {
    reloads += 1
    try? noteEnd(at: clock.addingTimeInterval(12 * 3_600))
  }

  var system: IOSWidgetPublisher.System {
    IOSWidgetPublisher.System(
      load: { self.published },
      save: { settings in
        guard self.canBeSaved else { throw CocoaError(.fileWriteOutOfSpace) }
        defer { self.published = settings }
        self.saves += 1
        return settings != self.published
      },
      claimRunOut: { self.sizes.claim(at: self.clock) },
      reloadTimelines: { _ in self.reload() }, reloadAllTimelines: { self.reload() },
      reloadControls: { _ in }, reloadAllControls: {})
  }
}

@MainActor private final class NoBackgroundTasks: IOSBackgroundTaskCenter {
  func waiting() async -> Set<String> { [] }
  func submit(_ request: BGTaskRequest) throws {}
}

private final class StoredPreferences: IOSPreferencesRepository {
  private var value: IOSPreferences
  init(_ value: IOSPreferences) { self.value = value }
  func load() throws -> IOSPreferences? { value }
  func save(_ preferences: IOSPreferences) throws { value = preferences }
}

extension IOSLaunchConfiguration {
  fileprivate init(stored repository: any IOSPreferencesRepository, at now: Date) {
    self.repository = repository
    self.now = { now }
    isTesting = false
  }
}

/// The clocks of an extension's process, which only a test moves.
nonisolated private final class PaceClock: Sendable {
  private let launch = SuspendingClock.now
  private let moment: Mutex<IOSWidgetPace.Moment>

  init() { moment = Mutex(IOSWidgetPace.Moment(time: launch, used: .zero)) }

  var now: IOSWidgetPace.Moment { moment.withLock { $0 } }
  var passed: Duration { launch.duration(to: now.time) - now.used }
  func pass(_ duration: Duration) { moment.withLock { $0.time += duration } }
  func work(_ duration: Duration) {
    pass(duration)
    moment.withLock { $0.used += duration }
  }
}
