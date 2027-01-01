import AVFoundation
import Foundation
import SalahAlerts
import SalahCore
import SalahUI
import SalahWidgets
import Testing

@Suite("The adhan while Salah is open on the watch", .serialized)
@MainActor
struct WatchAdhanTests {
  private func coordinator(at text: String, defaults: UserDefaults = WatchFixtures.defaults())
    -> (WatchAdhanCoordinator, ManualAlertClock)
  {
    let clock = ManualAlertClock(now: WatchFixtures.date(text))
    return (WatchAdhanCoordinator(clock: clock, defaults: defaults), clock)
  }

  @Test func plansEachPrayerWithASoundAndNotSunrise() {
    let (adhan, _) = coordinator(at: "2026-10-12T12:19:00Z")
    let preferences = WatchFixtures.preferences()
    adhan.update(
      schedule: preferences.mirror?.schedule, preferences: preferences, catchingUp: true)
    let alerts = adhan.schedule?.alerts ?? []
    #expect(alerts.first?.event.kind == .asr)
    #expect(alerts.allSatisfy { $0.kind == .atTime })
    #expect(!alerts.contains { $0.event.kind == .sunrise })
  }

  @Test func followsTheIPhonesAlertsAndMute() {
    let (adhan, _) = coordinator(at: "2026-10-12T12:19:00Z")
    var preferences = WatchFixtures.preferences()
    preferences.notifications[.maghrib]?.atTime = false
    adhan.update(
      schedule: preferences.mirror?.schedule, preferences: preferences, catchingUp: true)
    let kinds = Set((adhan.schedule?.alerts ?? []).map(\.event.kind))
    #expect(!kinds.contains(.maghrib))
    #expect(kinds.contains(.isha))

    preferences.muteSounds = true
    adhan.update(
      schedule: preferences.mirror?.schedule, preferences: preferences, catchingUp: true)
    #expect(adhan.schedule?.alerts.isEmpty == true)
  }

  /// A system sound or an imported recording on the iPhone plays the tone on the watch.
  @Test func playsWhatTheWatchHas() {
    var preferences = WatchFixtures.preferences()
    preferences.notifications[.asr]?.sound = .custom("recording.m4a")
    preferences.notifications[.isha]?.sound = .system
    preferences.notifications[.dhuhr]?.sound = .adhan2
    #expect(preferences.watchSound(for: .asr) == .softTone)
    #expect(preferences.watchSound(for: .isha) == .softTone)
    #expect(preferences.watchSound(for: .dhuhr) == .adhan2)
    #expect(preferences.watchSound(for: .fajr) == .fajrAdhan)
    #expect(preferences.watchSound(for: .sunrise) == .none)
  }

  @Test func reportsAnAdhanOnceWhenItComesDue() {
    let (adhan, clock) = coordinator(at: "2026-10-12T17:13:50Z")
    var due: [PrayerEvent] = []
    adhan.onDue = { due.append($0) }
    let preferences = WatchFixtures.preferences()
    adhan.update(
      schedule: preferences.mirror?.schedule, preferences: preferences, catchingUp: true)
    #expect(due.isEmpty)
    clock.advance(to: WatchFixtures.date("2026-10-12T17:14:00.2Z"))
    #expect(due.map(\.kind) == [.maghrib])
    adhan.resync()
    adhan.update(
      schedule: preferences.mirror?.schedule, preferences: preferences, catchingUp: true)
    #expect(due.map(\.kind) == [.maghrib])
  }

  /// Coming back to Salah within five minutes of a prayer plays it once; a relaunch after it
  /// played doesn't play it again.
  @Test func catchesUpOnceAcrossRelaunches() {
    let defaults = WatchFixtures.defaults()
    let preferences = WatchFixtures.preferences()
    var due: [PrayerEvent] = []
    let (first, _) = coordinator(at: "2026-10-12T17:16:00Z", defaults: defaults)
    first.onDue = { due.append($0) }
    first.update(
      schedule: preferences.mirror?.schedule, preferences: preferences, catchingUp: true)
    first.resync()
    #expect(due.map(\.kind) == [.maghrib])
    let (relaunched, _) = coordinator(at: "2026-10-12T17:17:00Z", defaults: defaults)
    relaunched.onDue = { due.append($0) }
    relaunched.update(
      schedule: preferences.mirror?.schedule, preferences: preferences, catchingUp: true)
    relaunched.resync()
    #expect(due.map(\.kind) == [.maghrib])
  }

  /// Preferences that arrive after a prayer began don't start its adhan.
  @Test func preferencesFromTheIPhoneDontStartABegunPrayer() {
    let (adhan, _) = coordinator(at: "2026-10-12T17:16:00Z")
    var due: [PrayerEvent] = []
    adhan.onDue = { due.append($0) }
    let preferences = WatchFixtures.preferences()
    adhan.update(
      schedule: preferences.mirror?.schedule, preferences: preferences, catchingUp: false)
    adhan.resync()
    #expect(due.isEmpty)
  }
}

@Suite("The watch app's composition", .serialized)
@MainActor
struct WatchRuntimeTests {
  init() { WatchTestResources.use() }

  private func runtime(
    _ preferences: IOSPreferences?, at text: String, reloads: RecordingReloads = .init(),
    value: SharedValue<SalahSettings>? = nil, claimRunOut: @escaping () -> Bool = { false }
  ) -> WatchAppRuntime {
    let configuration = WatchLaunchConfiguration(
      repository: WatchFixtures.repository(preferences),
      clock: WatchClock(start: WatchFixtures.date(text), frozen: true))
    return WatchAppRuntime(
      configuration: configuration,
      receiver: WatchPreferencesReceiver(session: nil, defaults: WatchFixtures.defaults()),
      complications: WatchComplicationPublisher(
        value: value ?? reloads.value(), claimRunOut: claimRunOut,
        reload: { reloads.record([$0]) }),
      notificationCenter: nil)
  }

  @Test func waitsForTheIPhoneOnAFreshInstall() {
    let reloads = RecordingReloads()
    let runtime = runtime(nil, at: "2026-10-12T12:19:00Z", reloads: reloads)
    #expect(runtime.store.display == nil)
    #expect(reloads.reloads.isEmpty)
  }

  @Test func preferencesFromTheIPhoneReachTheScreensAndTheComplications() {
    let reloads = RecordingReloads()
    let value = reloads.value()
    let runtime = runtime(nil, at: "2026-10-12T12:19:00Z", reloads: reloads, value: value)
    runtime.activate()
    runtime.receiver.receive(
      WatchFixtures.context(WatchFixtures.preferences(), sentAt: "2026-10-12T12:00:00Z"))
    #expect(runtime.store.display?.focus?.event.kind == .asr)
    #expect(value.load()?.location.name == "London")
    #expect(reloads.reloads == [[WatchComplicationKind.prayer]])
    // The same preferences again change nothing and reload nothing.
    runtime.receiver.receive(
      WatchFixtures.context(WatchFixtures.preferences(), sentAt: "2026-10-12T12:05:00Z"))
    #expect(reloads.reloads.count == 1)
  }

  /// "Open Salah to refresh the times" is all a complication can say once it has run out. Opening
  /// Salah reloads it then, also when Salah was still running and nothing else has changed. A start
  /// in the background doesn't, because watchOS can turn down what Salah asks for there. Neither
  /// does a second publication while Salah stays open.
  @Test func onlyOpeningSalahReloadsComplicationsThatRanOut() throws {
    let suite = "com.omarkhaled.salah.watchOS.unit.runout." + UUID().uuidString
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let sizes = SalahWidgetRunOut(value: SharedValue(appGroup: suite, key: "runsOut"))
    var clock = WatchFixtures.date("2026-10-12T12:19:00Z")
    let preferences = WatchFixtures.preferences()
    let settings = try #require(preferences.mirror)
    let reloads = RecordingReloads()
    let value = reloads.value()
    func start() -> WatchAppRuntime {
      self.runtime(
        preferences, at: "2026-10-12T12:19:00Z", reloads: reloads, value: value,
        claimRunOut: { sizes.claim(at: clock) })
    }
    func leave(_ runtime: WatchAppRuntime) {
      runtime.deactivate()
      clock += 60
    }

    _ = start()
    #expect(reloads.reloads.count == 1, "The complications' first settings")
    sizes.record(
      SalahWidgetTimeline(
        entries: [SalahWidgetEntry(date: clock, content: .expired(settings))], reload: .never),
      for: "accessoryCorner")
    for _ in 1...2 {
      _ = start()
      clock += 3_600
    }
    #expect(reloads.reloads.count == 1)

    let runtime = start()
    runtime.activate()
    #expect(reloads.reloads == Array(repeating: [WatchComplicationKind.prayer], count: 2))
    clock += 21
    runtime.receiver.receive(
      WatchFixtures.context(
        WatchFixtures.preferences { $0.duaEnabled.toggle() }, sentAt: "2026-10-12T14:20:00Z"))
    #expect(runtime.store.preferences.duaEnabled != preferences.duaEnabled, "It published again")
    #expect(reloads.reloads.count == 2)
    leave(runtime)
    runtime.activate()
    #expect(reloads.reloads.count == 3, "watchOS can stop a reload, so it's asked once more")
    leave(runtime)
    runtime.activate()
    #expect(reloads.reloads.count == 3)
  }

  /// A reload draws every placed complication again, and none shows an alert.
  @Test func aChangedAlertReloadsNoComplication() throws {
    let reloads = RecordingReloads()
    let value = reloads.value()
    let publisher = WatchComplicationPublisher(
      value: value, claimRunOut: { false }, reload: { reloads.record([$0]) })
    let now = WatchFixtures.date("2026-10-12T12:19:00Z")
    var settings = try #require(WatchFixtures.preferences().mirror)
    #expect(try publisher.publish(settings, at: now))
    #expect(reloads.reloads.count == 1)

    settings.alerts[.asr] = PrayerAlerts(alert: true, beforeMinutes: 25)
    #expect(try publisher.publish(settings, at: now))
    #expect(value.load() == settings)
    #expect(reloads.reloads.count == 1)

    settings.hijriOffset += 1
    #expect(try publisher.publish(settings, at: now))
    #expect(reloads.reloads.count == 2)

    #expect(try publisher.publish(nil, at: now))
    #expect(reloads.reloads.count == 3, "Without settings the complications ask for the iPhone")
  }

  @Test func aDueAdhanPlaysOnTheFirstPage() throws {
    let runtime = runtime(WatchFixtures.preferences(), at: "2026-10-12T17:14:00Z")
    runtime.activate()
    runtime.navigation.tab = .qibla
    let maghrib = try #require(
      runtime.store.display?.listedDay?.events.first { $0.kind == .maghrib })
    runtime.adhan.onDue?(maghrib)
    #expect(runtime.store.playback?.event == maghrib)
    #expect(runtime.audio.isPlaying)
    #expect(runtime.navigation.tab == .now)
    runtime.stopAdhan()
    #expect(runtime.store.playback == nil)
    #expect(!runtime.audio.isPlaying)
  }

  @Test func leavingSalahStopsTheAdhanAndPlansNothing() throws {
    let runtime = runtime(WatchFixtures.preferences(), at: "2026-10-12T17:14:00Z")
    runtime.activate()
    let maghrib = try #require(
      runtime.store.display?.listedDay?.events.first { $0.kind == .maghrib })
    runtime.adhan.onDue?(maghrib)
    runtime.deactivate()
    #expect(!runtime.audio.isPlaying)
    #expect(runtime.store.playback == nil)
    #expect(runtime.adhan.schedule?.alerts.isEmpty == true)
    // Nothing plays while Salah is away, even if the engine reported a prayer.
    runtime.adhan.onDue?(maghrib)
    #expect(!runtime.audio.isPlaying)
  }

  @Test func muteFromTheIPhoneStopsTheAdhan() throws {
    let runtime = runtime(WatchFixtures.preferences(), at: "2026-10-12T17:14:00Z")
    runtime.activate()
    let maghrib = try #require(
      runtime.store.display?.listedDay?.events.first { $0.kind == .maghrib })
    runtime.adhan.onDue?(maghrib)
    runtime.receiver.receive(
      WatchFixtures.context(
        WatchFixtures.preferences { $0.muteSounds = true }, sentAt: "2026-10-12T17:14:10Z"))
    #expect(!runtime.audio.isPlaying)
    #expect(runtime.store.playback == nil)
  }

  /// The system can take minutes to find the du'a's voice. The app goes on meanwhile: it says
  /// what plays, Stop works, and an answer that comes later starts nothing
  /// (https://github.com/salah-kit/Salah/issues/101).
  @Test(.timeLimit(.minutes(1))) func aVoiceLookupThatHangsHoldsUpNothing() async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    let audio = WatchAudioService(session: unusedSession)
    defer { audio.stop() }
    #expect(audio.play(.adhan, volume: 0, duaAfter: true))
    #expect(await eventually { !lookup.languages.isEmpty })
    #expect(lookup.mainThreadLookups == 0)
    #expect(audio.isPlaying && audio.hasQueuedDua && !audio.isPlayingDua)
    audio.stop()
    #expect(!audio.isPlaying && !audio.hasQueuedDua)
    try await lookup.answerAndSettle()
    #expect(!audio.isPlaying && !audio.hasQueuedDua && !audio.isPlayingDua)
  }

  /// The adhan ends before the voice is found: the du'a waits for it, and not for long.
  @Test(.timeLimit(.minutes(1)), arguments: [true, false])
  func theDuaWaitsForItsVoiceForAShortTime(foundInTime: Bool) async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    let audio = WatchAudioService(
      session: unusedSession, longestSilence: foundInTime ? .seconds(60) : .milliseconds(20))
    defer { audio.stop() }
    var phases: [String] = []
    audio.onPlaybackChanged = { [unowned audio] _ in phases.append(phase(of: audio)) }
    #expect(audio.play(.adhan, volume: 0, duaAfter: true))
    audio.audioPlayerDidFinishPlaying(try #require(audio.player), successfully: true)
    #expect(audio.isPlaying && audio.hasQueuedDua && !audio.isPlayingDua)
    if foundInTime { lookup.answer() }
    #expect(await eventually { phases.count > 1 })
    #expect(phases.prefix(2) == ["adhan, then the du'a", foundInTime ? "du'a" : "nothing"])
    if !foundInTime {
      try await lookup.answerAndSettle()
      #expect(!audio.isPlaying && !audio.hasQueuedDua && !audio.isPlayingDua)
    }
    #expect(lookup.speech == (foundInTime ? ["speak"] : []))
  }

  /// A voice that's found early waits for the adhan to end. Without one the adhan plays on, and
  /// nothing says any longer that a du'a follows.
  @Test(.timeLimit(.minutes(1)), arguments: [true, false])
  func theAdhanPlaysToItsEndBeforeTheDua(hasVoice: Bool) async throws {
    let lookup = try HeldVoiceLookup(voices: hasVoice ? ["ar-SA"] : [])
    defer { lookup.end() }
    let audio = WatchAudioService(session: unusedSession)
    defer { audio.stop() }
    var phases: [String] = []
    audio.onPlaybackChanged = { [unowned audio] _ in phases.append(phase(of: audio)) }
    #expect(audio.play(.adhan, volume: 0, duaAfter: true))
    try await lookup.answerAndSettle()
    if !hasVoice { #expect(await eventually { phases.count > 1 }) }
    #expect(phases == ["adhan, then the du'a"] + (hasVoice ? [] : ["adhan"]))
    #expect(audio.isPlaying && !audio.isPlayingDua)
    audio.audioPlayerDidFinishPlaying(try #require(audio.player), successfully: true)
    let changes = hasVoice ? 2 : 3
    #expect(await eventually { phases.count >= changes })
    #expect(phases.prefix(changes).last == (hasVoice ? "du'a" : "nothing"))
    #expect(lookup.speech == (hasVoice ? ["speak"] : []))
  }

  enum DuaCancellation: CaseIterable { case stop, anotherAdhan, interruption }

  /// Whatever ends the playback cancels its du'a, also in the silence when only the du'a is left.
  @Test(.timeLimit(.minutes(1)), arguments: DuaCancellation.allCases, [true, false])
  func aVoiceFoundTooLateStartsNothing(
    after cancellation: DuaCancellation, inTheSilence: Bool
  ) async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    let audio = WatchAudioService(session: unusedSession, longestSilence: .seconds(60))
    defer { audio.stop() }
    #expect(audio.play(.adhan, volume: 0, duaAfter: true))
    if inTheSilence {
      audio.audioPlayerDidFinishPlaying(try #require(audio.player), successfully: true)
    }
    #expect(audio.isPlaying && audio.hasQueuedDua)
    switch cancellation {
    case .stop: audio.stop()
    case .anotherAdhan: #expect(audio.play(.fajrAdhan, volume: 0))
    case .interruption:
      NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil)
      #expect(await eventually { !audio.isPlaying })
    }
    try await lookup.answerAndSettle()
    #expect(audio.isPlaying == (cancellation == .anotherAdhan))
    #expect(!audio.hasQueuedDua && !audio.isPlayingDua)
    if let player = audio.player {
      // The other adhan has no du'a of its own.
      audio.audioPlayerDidFinishPlaying(player, successfully: true)
      #expect(!audio.isPlaying && !audio.isPlayingDua)
    }
    #expect(lookup.speech.isEmpty)
  }

  /// Ending the audio session has taken seconds on iPhone, and Stop waited for it
  /// (https://github.com/salah-kit/Salah/issues/88). Here too it ends behind Stop's back.
  @Test(.timeLimit(.minutes(1))) func stopNeverWaitsForTheAudioSessionToEnd() async throws {
    let (endings, ending) = AsyncStream<Bool>.makeStream()
    let release = DispatchSemaphore(value: 0)
    let queue = DispatchQueue(label: "Tests.audio-session")
    let session = IOSAudioSessionGate(
      setActive: { active in
        if active { return }
        ending.yield(Thread.isMainThread)
        // On the main thread this would hang the test instead of failing it.
        if !Thread.isMainThread { release.wait() }
      },
      later: { work in queue.async(execute: work) })
    defer { release.signal() }
    let audio = WatchAudioService(session: session)
    #expect(audio.play(.adhan, volume: 0, duaAfter: true))
    audio.stop()
    #expect(!audio.isPlaying)
    // The session is ending now, and won't finish until the test does.
    var onMainThread = endings.makeAsyncIterator()
    #expect(await onMainThread.next() == false)
    audio.stop()
  }

  /// What plays. The tests note it at each change, because their voice speaks for a moment only.
  private func phase(of audio: WatchAudioService) -> String {
    let sound = !audio.isPlaying ? "nothing" : audio.isPlayingDua ? "du'a" : "adhan"
    return audio.hasQueuedDua ? sound + ", then the du'a" : sound
  }

  /// An audio session that stays as it is. Ending the real one has taken over a minute on a
  /// hosted simulator, and the next test would wait for it.
  private var unusedSession: IOSAudioSessionGate {
    IOSAudioSessionGate(setActive: { _ in }, later: { $0() })
  }

  @Test func complicationLinksOpenTheirPage() {
    let navigation = WatchNavigation()
    navigation.open(URL(string: "salah://qibla")!)
    #expect(navigation.tab == .qibla)
    navigation.open(URL(string: "salah://now")!)
    #expect(navigation.tab == .now)
    navigation.open(URL(string: "other://today")!)
    navigation.open(URL(string: "salah://settings")!)
    #expect(navigation.tab == .now)
  }
}
