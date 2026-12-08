import CoreLocation
import Foundation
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

  @Test func theBundledAdhansAreFound() {
    let files = TVAudioService.cachedFiles
    #expect(files.playbackURL(for: .adhan) != nil)
    #expect(files.playbackURL(for: .adhan2) != nil)
    #expect(files.playbackURL(for: .fajrAdhan) != nil)
  }
}
