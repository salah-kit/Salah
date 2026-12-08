import AppKit
import Contacts
import CoreLocation
import Foundation
import MapKit
import SwiftUI
import Testing

/// "Use current location" decides whether Salah follows the Mac's location: with it off,
/// the permission macOS reports to every new location manager neither starts updates nor
/// moves the chosen place, and a fix that arrives late is dropped.
///
/// Regression: with the permission granted, every launch started location updates and
/// applied the fix whatever the setting, so the place a user (or a test launch) chose was
/// replaced by the Mac's own a moment after launch.
@Suite("LocationManager")
struct LocationManagerTests {
  init() { TestEnvironment.configure() }

  /// A location manager that records what it's asked to do.
  nonisolated final class RecordingLocationUpdater: LocationUpdating, @unchecked Sendable {
    // @unchecked: the tests use it on the main actor only.
    weak var delegate: (any CLLocationManagerDelegate)?
    var desiredAccuracy: CLLocationAccuracy = 0
    var distanceFilter: CLLocationDistance = 0
    var authorizationStatus: CLAuthorizationStatus = .authorized
    private(set) var calls: [String] = []

    func requestWhenInUseAuthorization() { calls.append("requestAuthorization") }
    func startUpdatingLocation() { calls.append("startUpdating") }
    func stopUpdatingLocation() { calls.append("stopUpdating") }
    func startMonitoringSignificantLocationChanges() { calls.append("startMonitoring") }
    func stopMonitoringSignificantLocationChanges() { calls.append("stopMonitoring") }
  }

  /// Preferences in Makkah, with "Use current location" as given.
  static func preferences(_ scratch: ScratchDefaults, useCurrentLocation: Bool) -> Preferences {
    let preferences = Preferences.scratch(scratch)
    preferences.updateLocation(
      latitude: 21.4167, longitude: 39.8167, city: "Makkah", state: "Makkah", country: "SA",
      countryName: "Saudi Arabia", timeZone: "Asia/Riyadh")
    preferences.useCurrentLocation = useCurrentLocation
    return preferences
  }

  /// Applies a fix in Sheikh Zayed, as a reverse geocode resolves it.
  static func applyFix(to manager: LocationManager) {
    manager.applyResolvedLocation(
      latitude: 30.0533, longitude: 31.0191, city: "Sheikh Zayed", state: "Giza",
      country: "EG", countryName: "Egypt", timeZone: "Africa/Cairo")
  }

  @Test func withCurrentLocationOffThePermissionStartsNothing() {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: false)
    let updater = RecordingLocationUpdater()
    let manager = LocationManager(preferences: preferences, manager: updater)

    manager.handleAuthorizationStatus(.authorized)

    #expect(manager.authorizationStatus == .authorized)
    #expect(updater.calls.isEmpty)
    #expect(preferences.useCurrentLocation == false)
  }

  @Test func withCurrentLocationOffAFixKeepsTheChosenPlace() {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: false)
    let manager = LocationManager(preferences: preferences, manager: RecordingLocationUpdater())

    Self.applyFix(to: manager)

    #expect(preferences.city == "Makkah")
    #expect(preferences.latitude == 21.4167)
    #expect(preferences.storedTimeZone == "Asia/Riyadh")
  }

  enum LabelChange: CaseIterable {
    case none, place, language
  }

  @Test(arguments: LabelChange.allCases)
  func translatedLabelsBelongToTheRequestedPlaceAndLanguage(_ change: LabelChange) async {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: true)
    preferences.appLanguage = .english
    let manager = LocationManager(preferences: preferences, manager: RecordingLocationUpdater())

    await manager.refreshGeocodedLabels(in: preferences.appLanguage.locale) { location, _ in
      switch change {
      case .place: Self.applyFix(to: manager)
      case .language: preferences.appLanguage = .arabic
      case .none: break
      }
      let address = CNMutablePostalAddress()
      address.city = "Mecca"
      address.state = "Makkah Province"
      address.country = "Saudi Arabia"
      return [MKPlacemark(coordinate: location.coordinate, postalAddress: address)]
    }

    switch change {
    case .place:
      #expect(preferences.city == "Sheikh Zayed")
      #expect(preferences.state == "Giza")
      #expect(preferences.countryName == "Egypt")
    case .language:
      #expect(preferences.city == "Makkah")
      #expect(preferences.state == "Makkah")
    case .none:
      #expect(preferences.city == "Mecca")
      #expect(preferences.state == "Makkah Province")
    }
  }

  @Test func withCurrentLocationOnThePermissionStartsUpdatesAndAFixMovesThePlace() {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: true)
    let updater = RecordingLocationUpdater()
    let manager = LocationManager(preferences: preferences, manager: updater)

    manager.handleAuthorizationStatus(.authorized)
    #expect(updater.calls == ["startUpdating", "startMonitoring"])

    Self.applyFix(to: manager)
    #expect(preferences.city == "Sheikh Zayed")
    #expect(preferences.latitude == 30.0533)
    #expect(preferences.storedTimeZone == "Africa/Cairo")
  }

  /// A denied permission turns "Use current location" off only while it's on; with it
  /// already off, nothing changes.
  @Test func aDeniedPermissionMattersOnlyWhileCurrentLocationIsOn() {
    let scratch = ScratchDefaults()
    let off = Self.preferences(scratch, useCurrentLocation: false)
    let offUpdater = RecordingLocationUpdater()
    LocationManager(preferences: off, manager: offUpdater).handleAuthorizationStatus(.denied)
    #expect(offUpdater.calls.isEmpty)

    let otherScratch = ScratchDefaults()
    let on = Self.preferences(otherScratch, useCurrentLocation: true)
    let onUpdater = RecordingLocationUpdater()
    LocationManager(preferences: on, manager: onUpdater).handleAuthorizationStatus(.denied)
    #expect(on.useCurrentLocation == false)
    #expect(onUpdater.calls == ["stopUpdating", "stopMonitoring"])
  }
  @Test(arguments: [CLAuthorizationStatus.authorized, .notDetermined])
  func aQueuedStartRespectsTheCurrentOptIn(_ status: CLAuthorizationStatus) {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: false)
    let updater = RecordingLocationUpdater()
    updater.authorizationStatus = status
    let manager = LocationManager(preferences: preferences, manager: updater)
    manager.startUpdating()
    #expect(updater.calls.isEmpty)
    #expect(preferences.city == "Makkah")
  }

  @Test func aGrantInSettingsClearsTheDeniedNoticeWithoutSwitchingBackToGPS() {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: true)
    let updater = RecordingLocationUpdater()
    let failures = FailureReporter()
    let manager = LocationManager(preferences: preferences, manager: updater, failures: failures)
    updater.authorizationStatus = .denied
    manager.handleAuthorizationStatus(.denied)
    #expect(failures.currentNotice?.domain == .location && !preferences.useCurrentLocation)
    let calls = updater.calls
    updater.authorizationStatus = .authorized
    manager.refreshAuthorizationStatus()
    #expect(failures.currentNotice == nil && manager.authorizationStatus == .authorized)
    #expect(
      updater.calls == calls && !preferences.useCurrentLocation && preferences.city == "Makkah")
  }

  @Test(arguments: [false, true])
  func anOlderGeocodeCannotReplaceANewerFixOrReportAStaleFailure(_ failsLate: Bool) async throws {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: true)
    let failures = FailureReporter()
    let manager = LocationManager(
      preferences: preferences, manager: RecordingLocationUpdater(), failures: failures)
    let old = CLLocation(latitude: 10, longitude: 20)
    let new = CLLocation(latitude: 30, longitude: 40)
    let first = try #require(
      manager.geocodeAndApply(old) { location in
        let next = manager.geocodeAndApply(new) { [new] _ in
          [MKPlacemark(coordinate: new.coordinate)]
        }
        await next?.value
        if failsLate { throw CLError(.denied) }
        return [MKPlacemark(coordinate: location.coordinate)]
      })
    await first.value
    #expect(preferences.latitude == 30 && preferences.longitude == 40)
    #expect(failures.currentNotice == nil)
  }

  @Test func correctedClockAcceptsFreshLocationsAndRejectsOldClockReadings() async throws {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: true)
    let manager = LocationManager(preferences: preferences, manager: RecordingLocationUpdater())
    let corrected = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let initial = corrected.addingTimeInterval(3_600)
    func fix(_ latitude: Double, at timestamp: Date) -> CLLocation {
      CLLocation(
        coordinate: .init(latitude: latitude, longitude: 30), altitude: 0,
        horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: timestamp)
    }
    for (latitude, now) in [(20.0, initial), (21.0, corrected)] {
      let task = try #require(
        manager.geocodeAndApply(fix(latitude, at: now), receivedAt: now) {
          [MKPlacemark(coordinate: $0.coordinate)]
        })
      await task.value
      #expect(preferences.latitude == latitude)
    }
    #expect(manager.geocodeAndApply(fix(20, at: initial), receivedAt: corrected) == nil)
    #expect(
      manager.geocodeAndApply(
        fix(19, at: corrected.addingTimeInterval(-1)),
        receivedAt: corrected) == nil)
  }

  @Test func reconnectWithAPreviousClockReadingRequestsAFreshFix() async throws {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: true)
    let updater = RecordingLocationUpdater()
    let manager = LocationManager(
      preferences: preferences, manager: updater, failures: FailureReporter())
    Self.applyFix(to: manager)
    let oldClock = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let saved = CLLocation(
      coordinate: .init(latitude: 20, longitude: 30), altitude: 0,
      horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: oldClock)
    let offline = try #require(
      manager.geocodeAndApply(saved, receivedAt: oldClock) { _ in
        throw CLError(.network)
      })
    await offline.value
    manager.retryPendingGeocodeOnReconnect(at: oldClock.addingTimeInterval(-3_600))
    #expect(updater.calls == ["startUpdating", "startMonitoring"])
    #expect(preferences.city == "Sheikh Zayed")
  }

  @Test func leavingTheLocationPaneDiscardsItsUnfinishedCitySelection() async throws {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: false)
    let host = NSHostingController(rootView: AnyView(EmptyView()))
    let window = NSWindow(contentViewController: host)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    var appeared = false
    var disappeared = false
    let service = LocationSearchService(
      preferences: preferences,
      lookup: { _ in
        MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 48.86, longitude: 2.35)))
      },
      timeZoneAt: { _ in
        host.rootView = AnyView(EmptyView())
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !disappeared && ContinuousClock.now < deadline { await Task.yield() }
        return TimeZone(identifier: "Europe/Paris")
      })
    host.rootView = AnyView(
      Form { LocationContent(prefs: preferences, locationSearch: service) }
        .onAppear { appeared = true }.onDisappear { disappeared = true })
    window.orderFront(nil)
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !appeared && ContinuousClock.now < deadline { await Task.yield() }
    try #require(appeared)
    await service.selectCompletion(MKLocalSearchCompletion()).value
    #expect(disappeared && !service.isResolving)
    #expect(preferences.city == "Makkah" && preferences.storedTimeZone == "Asia/Riyadh")
  }

  @Test(arguments: [false, true])
  func aCancelledCitySelectionCannotOverwriteTheCurrentPlace(_ returnsToGPS: Bool) async {
    let scratch = ScratchDefaults()
    let preferences = Self.preferences(scratch, useCurrentLocation: false)
    final class Selection {
      weak var service: LocationSearchService?
    }
    let selection = Selection()
    let service = LocationSearchService(
      preferences: preferences,
      lookup: { _ in
        let address = CNMutablePostalAddress()
        address.city = "Paris"
        return MKMapItem(
          placemark: MKPlacemark(
            coordinate: CLLocationCoordinate2D(latitude: 48.86, longitude: 2.35),
            postalAddress: address))
      },
      timeZoneAt: { _ in
        if returnsToGPS { preferences.useCurrentLocation = true }
        selection.service?.cancel()
        return TimeZone(identifier: "Europe/Paris")
      })
    selection.service = service
    await service.selectCompletion(MKLocalSearchCompletion()).value
    #expect(preferences.city == "Makkah" && preferences.storedTimeZone == "Asia/Riyadh")
    #expect(!service.isResolving && service.errorMessage == nil)
  }

}
