import AVFoundation
import CoreLocation
import Foundation
import MediaPlayer
import SalahCore
import SalahTimes
import Testing

@Suite("Apple TV launch, storage and sound", .serialized)
@MainActor
struct TVServicesTests {
  init() { TVTestResources.use() }

  @Test func productionUsesTheRealClockAndItsOwnDefaults() {
    let configuration = TVLaunchConfiguration(arguments: ["SalahTV"])
    #expect(!configuration.isTesting)
    #expect(configuration.route == nil)
    #expect(configuration.clock.start == nil)
    #expect(abs(configuration.clock.now().timeIntervalSinceNow) < 1)
  }

  @Test func journeysStartFromAFixtureInTheirOwnSuite() throws {
    let suite = "unit-" + UUID().uuidString
    defer {
      UserDefaults(suiteName: "com.omarkhaled.salah.tvOS.tests." + suite)?
        .removePersistentDomain(forName: "com.omarkhaled.salah.tvOS.tests." + suite)
    }
    let configuration = TVLaunchConfiguration(arguments: [
      "SalahTV", "-salah.tv.testSuite", suite, "-salah.tv.reset", "true",
      "-salah.tv.fixture", "makkah", "-salah.tv.language", "ar", "-salah.tv.skipOnboarding",
      "true", "-salah.tv.now", "2026-06-02T13:19:00+03:00", "-salah.tv.frozen", "true",
      "-salah.tv.route", "room",
    ])
    #expect(configuration.isTesting)
    #expect(configuration.route == .roomDisplay)
    #expect(configuration.clock.now() == TVFixtures.date("2026-06-02T13:19:00+03:00"))
    let preferences = try #require(try configuration.repository.load())
    #expect(preferences.location?.name == "مكة المكرمة")
    #expect(preferences.language == .arabic)
    #expect(preferences.onboardingCompleted)
  }

  @Test func anUnsafeSuiteNameFallsBackToProduction() {
    let configuration = TVLaunchConfiguration(arguments: [
      "SalahTV", "-salah.tv.testSuite", "../escape",
    ])
    #expect(!configuration.isTesting)
  }

  @Test func aStartedClockRunsUnlessFrozen() {
    let launch = Date(timeIntervalSince1970: 1_000)
    let start = TVFixtures.date("2026-06-02T18:59:57+03:00")
    let running = TVClock(start: start, launch: launch)
    #expect(running.now(at: launch.addingTimeInterval(5)) == start.addingTimeInterval(5))
    let frozen = TVClock(start: start, launch: launch, frozen: true)
    #expect(frozen.now(at: launch.addingTimeInterval(5)) == start)
    // Without a start there's nothing to freeze.
    #expect(!TVClock(frozen: true).frozen)
  }

  @Test func preferencesSurviveAReloadOfTheStore() {
    let repository = TVFixtures.repository(TVFixtures.preferences())
    let store = IOSAppStore(repository: repository, now: { Date() })
    store.updatePreferences { $0.madhab = .hanafi }
    let reloaded = IOSAppStore(repository: repository, now: { Date() })
    #expect(reloaded.preferences.madhab == .hanafi)
    #expect(!reloaded.needsOnboarding)
  }

  @Test func aRequestWithoutAUsableFixEnds() {
    let manager = StubLocationManager()
    let location = TVLocationService(manager: manager)
    let makkah = CLLocationCoordinate2D(latitude: 21.4225, longitude: 39.8262)
    let stale = CLLocation(
      coordinate: makkah, altitude: 0, horizontalAccuracy: 50, verticalAccuracy: -1,
      timestamp: Date().addingTimeInterval(-600))
    let inaccurate = CLLocation(
      coordinate: makkah, altitude: 0, horizontalAccuracy: 20_000, verticalAccuracy: -1,
      timestamp: Date())
    for (index, fix) in [stale, inaccurate].enumerated() {
      location.requestLocation()
      #expect(location.isLocating)
      #expect(manager.locationRequests == index + 1)
      location.locationManager(manager, didUpdateLocations: [fix])
      #expect(!location.isLocating)
      location.refreshAuthorization()
      #expect(location.errorMessage == .noFix)
    }
  }

  @Test func returningFromSettingsClearsOnlyTheLocationAccessWarning() {
    let manager = StubLocationManager()
    manager.permission = .denied
    let service = TVLocationService(manager: manager)
    service.requestLocation()
    #expect(service.errorMessage == .accessOff)

    manager.permission = .authorizedWhenInUse
    service.refreshAuthorization()
    #expect(service.errorMessage == nil)
    #expect(!service.isLocating)
    #expect(manager.locationRequests == 0)
  }

  @Test func openingManualSearchDiscardsThePendingTVLocation() {
    let suite = UUID().uuidString
    let configuration = TVLaunchConfiguration(arguments: ["SalahTV", "-salah.tv.testSuite", suite])
    defer {
      configuration.defaults.removePersistentDomain(
        forName: "com.omarkhaled.salah.tvOS.tests." + suite)
    }
    let manager = StubLocationManager()
    let location = TVLocationService(manager: manager)
    let runtime = TVAppRuntime(configuration: configuration, location: location)
    runtime.useCurrentLocation()
    #expect(location.isLocating)
    runtime.openCitySearch()
    #expect(!location.isLocating)
    let lateFix = CLLocation(
      coordinate: .init(latitude: 30, longitude: 31), altitude: 0,
      horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: Date())
    location.locationManager(manager, didUpdateLocations: [lateFix])
    #expect(
      !location.isLocating && location.errorMessage == nil
        && runtime.store.preferences.location == nil)
    #expect(runtime.navigation.onboardingPath == [.citySearch] && runtime.store.needsOnboarding)
  }

  /// An approximate fix counts when approximate location is what the person allowed: it's
  /// enough for prayer times.
  @Test func anApproximateFixIsUsableOnlyWithApproximateLocation() {
    #expect(TVLocationService.isUsableFix(accuracy: 6_000, age: 900, reducedAccuracy: true))
    #expect(!TVLocationService.isUsableFix(accuracy: 6_000, age: 900, reducedAccuracy: false))
    #expect(!TVLocationService.isUsableFix(accuracy: 30_000, age: 60, reducedAccuracy: true))
    #expect(!TVLocationService.isUsableFix(accuracy: 50, age: 1_500, reducedAccuracy: true))
  }

  /// With approximate location allowed, the service accepts an approximate fix and goes on to
  /// resolve it, instead of ending the request.
  @Test func approximateLocationAcceptsAnApproximateFix() {
    let manager = StubLocationManager()
    manager.accuracy = .reducedAccuracy
    let location = TVLocationService(manager: manager)
    let makkah = CLLocationCoordinate2D(latitude: 21.4225, longitude: 39.8262)
    let approximate = CLLocation(
      coordinate: makkah, altitude: 0, horizontalAccuracy: 6_000, verticalAccuracy: -1,
      timestamp: Date().addingTimeInterval(-900))
    location.requestLocation()
    location.locationManager(manager, didUpdateLocations: [approximate])
    #expect(location.isLocating)
    #expect(location.errorMessage == nil)
    location.cancelLocation()
  }

  @Test func theTVOffersOnlySoundsItCanPlay() {
    #expect(TVAudioService.sounds == [.fajrAdhan, .adhan, .adhan2, .softTone, .none])
  }

  @Test func playsAndStopsASound() {
    let audio = TVAudioService()
    var changes: [Bool] = []
    audio.onPlaybackChanged = { changes.append($0) }
    #expect(!audio.play(.none, volume: 0.5, locale: Locale(identifier: "en")))
    #expect(audio.play(.softTone, volume: 0.5, locale: Locale(identifier: "en")))
    #expect(audio.isPlaying)
    #expect(!audio.hasQueuedDua)
    audio.stop()
    #expect(!audio.isPlaying)
    #expect(changes == [true, false])
  }

  /// The system can take minutes to find the du'a's voice. The app goes on meanwhile: it says
  /// what plays, Stop works, and an answer that comes later starts nothing
  /// (https://github.com/salah-kit/Salah/issues/101).
  @Test(.timeLimit(.minutes(1))) func aVoiceLookupThatHangsHoldsUpNothing() async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    let audio = TVAudioService(session: unusedSession)
    defer { audio.stop() }
    #expect(audio.play(.adhan, volume: 0, duaAfter: true, locale: Locale(identifier: "en")))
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
    let audio = TVAudioService(
      session: unusedSession, longestSilence: foundInTime ? .seconds(60) : .milliseconds(20))
    defer { audio.stop() }
    var phases: [String] = []
    audio.onPlaybackChanged = { [unowned audio] _ in phases.append(phase(of: audio)) }
    #expect(audio.play(.adhan, volume: 0, duaAfter: true, locale: Locale(identifier: "en")))
    audio.audioPlayerDidFinishPlaying(try #require(audio.player), successfully: true)
    #expect(audio.isPlaying && audio.hasQueuedDua && !audio.isPlayingDua)
    #expect(nowPlayingTitle == "Adhan")
    if foundInTime { lookup.answer() }
    #expect(await eventually { phases.count > 1 })
    #expect(
      phases.prefix(2) == ["Adhan, then the du'a", foundInTime ? "Du’a after adhan" : "nothing"])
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
    let audio = TVAudioService(session: unusedSession)
    defer { audio.stop() }
    var phases: [String] = []
    audio.onPlaybackChanged = { [unowned audio] _ in phases.append(phase(of: audio)) }
    #expect(audio.play(.adhan, volume: 0, duaAfter: true, locale: Locale(identifier: "en")))
    try await lookup.answerAndSettle()
    if !hasVoice { #expect(await eventually { phases.count > 1 }) }
    #expect(phases == ["Adhan, then the du'a"] + (hasVoice ? [] : ["Adhan"]))
    #expect(audio.isPlaying && !audio.isPlayingDua)
    audio.audioPlayerDidFinishPlaying(try #require(audio.player), successfully: true)
    let changes = hasVoice ? 2 : 3
    #expect(await eventually { phases.count >= changes })
    #expect(phases.prefix(changes).last == (hasVoice ? "Du’a after adhan" : "nothing"))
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
    let audio = TVAudioService(session: unusedSession, longestSilence: .seconds(60))
    defer { audio.stop() }
    #expect(audio.play(.adhan, volume: 0, duaAfter: true, locale: Locale(identifier: "en")))
    if inTheSilence {
      audio.audioPlayerDidFinishPlaying(try #require(audio.player), successfully: true)
    }
    #expect(audio.isPlaying && audio.hasQueuedDua)
    switch cancellation {
    case .stop: audio.stop()
    case .anotherAdhan: #expect(audio.play(.fajrAdhan, volume: 0, locale: Locale(identifier: "en")))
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
    let audio = TVAudioService(session: session)
    #expect(audio.play(.adhan, volume: 0, duaAfter: true, locale: Locale(identifier: "en")))
    audio.stop()
    #expect(!audio.isPlaying)
    // The session is ending now, and won't finish until the test does.
    var onMainThread = endings.makeAsyncIterator()
    #expect(await onMainThread.next() == false)
    audio.stop()
  }

  private var nowPlayingTitle: String? {
    MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String
  }

  /// What plays. The tests note it at each change, because their voice speaks for a moment only.
  private func phase(of audio: TVAudioService) -> String {
    let title = nowPlayingTitle ?? "nothing"
    return audio.hasQueuedDua ? title + ", then the du'a" : title
  }

  /// An audio session that stays as it is. Ending the real one has taken over a minute on a
  /// hosted simulator, and the next test would wait for it.
  private var unusedSession: IOSAudioSessionGate {
    IOSAudioSessionGate(setActive: { _ in }, later: { $0() })
  }

  @Test func theBundledAdhansAreFound() {
    let files = TVAudioService.cachedFiles
    #expect(files.playbackURL(for: .adhan) != nil)
    #expect(files.playbackURL(for: .adhan2) != nil)
    #expect(files.playbackURL(for: .fajrAdhan) != nil)
  }
}
