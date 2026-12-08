import CoreLocation
import OSLog

/// The part of `CLLocationManager` Salah uses. Test seam: tests pass a recorder.
nonisolated protocol LocationUpdating: AnyObject {
  var delegate: (any CLLocationManagerDelegate)? { get set }
  var desiredAccuracy: CLLocationAccuracy { get set }
  var distanceFilter: CLLocationDistance { get set }
  var authorizationStatus: CLAuthorizationStatus { get }
  func requestWhenInUseAuthorization()
  func startUpdatingLocation()
  func stopUpdatingLocation()
  func startMonitoringSignificantLocationChanges()
  func stopMonitoringSignificantLocationChanges()
}

extension CLLocationManager: LocationUpdating {}

/// The Mac's current location, while "Use current location" is on. With it off, Salah keeps
/// the place the user chose: it neither starts location updates nor applies a fix, even when
/// it has permission (macOS reports the permission to every new location manager).
@Observable
final class LocationManager: NSObject, CLLocationManagerDelegate {
  private let manager: any LocationUpdating
  private let preferences: Preferences
  private let failures: FailureReporter
  private var geocoding: Task<Void, Never>?
  private var latestFixDate: Date?
  var authorizationStatus: CLAuthorizationStatus = .notDetermined

  // Reachability-retry state (approach B): once a reverse-geocode succeeds we
  // have a real fix; if a geocode fails transiently we stash the coordinates and
  // re-run it when the network returns. `pendingFirstRunFix` covers being offline
  // before we ever obtained a fix at all.
  private var hasRealFix = false
  private var pendingGeocode: CLLocation?
  private var pendingFirstRunFix = false

  init(
    preferences: Preferences = .shared, manager: any LocationUpdating = CLLocationManager(),
    failures: FailureReporter = .shared
  ) {
    self.preferences = preferences
    self.manager = manager
    self.failures = failures
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
    manager.distanceFilter = kCLLocationAccuracyThreeKilometers
    authorizationStatus = manager.authorizationStatus
  }

  func startUpdating() {
    refreshAuthorizationStatus()
    guard preferences.useCurrentLocation else { return }
    #if DEBUG
      if UserDefaults.standard.bool(forKey: DebugOptions.withoutLocationUpdatesKey) { return }
    #endif
    if authorizationStatus == .notDetermined {
      manager.requestWhenInUseAuthorization()
    } else {
      handleAuthorizationStatus(authorizationStatus)
    }
  }

  func stopUpdating() {
    geocoding?.cancel()
    geocoding = nil
    latestFixDate = nil
    pendingGeocode = nil
    pendingFirstRunFix = false
    hasRealFix = false
    manager.stopUpdatingLocation()
    manager.stopMonitoringSignificantLocationChanges()
  }

  // MARK: - CLLocationManagerDelegate

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    Task { @MainActor in self.handleAuthorizationStatus(self.manager.authorizationStatus) }
  }

  nonisolated func locationManager(
    _ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]
  ) {
    guard let location = locations.last,
      location.horizontalAccuracy >= 0,
      location.horizontalAccuracy <= kCLLocationAccuracyThreeKilometers
    else { return }

    Task { @MainActor in
      if self.geocodeAndApply(location) != nil { self.manager.stopUpdatingLocation() }
    }
  }

  /// Only the newest automatic fix may update the place or queue a reconnect retry.
  @discardableResult
  func geocodeAndApply(
    _ location: CLLocation, receivedAt now: Date = .now,
    geocode: @escaping @MainActor (CLLocation) async throws -> [CLPlacemark] = {
      try await CLGeocoder().reverseGeocodeLocation($0)
    }
  ) -> Task<Void, Never>? {
    // Core Location timestamps use wall time. A fix from the former clock cannot
    // block fresh readings after the Mac corrects its clock backwards.
    let latestPlausibleTime = now.addingTimeInterval(5)
    guard preferences.useCurrentLocation, location.timestamp <= latestPlausibleTime else {
      return nil
    }
    if let latestFixDate, latestFixDate <= latestPlausibleTime, location.timestamp < latestFixDate {
      return nil
    }
    latestFixDate = location.timestamp
    geocoding?.cancel()
    pendingGeocode = nil
    let task = Task { [weak self] in
      do {
        guard let placemark = try await geocode(location).first else {
          throw CLError(.geocodeFoundNoResult)
        }
        guard let self, !Task.isCancelled, self.preferences.useCurrentLocation else { return }
        self.applyResolvedLocation(
          latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
          city: placemark.locality ?? placemark.subLocality ?? placemark.administrativeArea
            ?? placemark.country ?? "",
          state: placemark.administrativeArea ?? "", country: placemark.isoCountryCode ?? "",
          countryName: placemark.country ?? "",
          timeZone: placemark.timeZone?.identifier ?? TimeZone.current.identifier)
      } catch {
        guard let self, !Task.isCancelled, self.preferences.useCurrentLocation else { return }
        self.pendingGeocode = location
        self.failures.report(Self.locationFailure(for: error), waiting: false, domain: .location)
      }
    }
    geocoding = task
    return task
  }

  @MainActor
  func applyResolvedLocation(
    latitude: Double, longitude: Double, city: String, state: String,
    country: String, countryName: String, timeZone: String
  ) {
    // A fix that arrives after "Use current location" was turned off keeps the chosen place.
    guard preferences.useCurrentLocation else { return }
    preferences.updateLocation(
      latitude: latitude, longitude: longitude,
      city: city, state: state,
      country: country, countryName: countryName,
      timeZone: timeZone
    )
    hasRealFix = true
    pendingGeocode = nil
    pendingFirstRunFix = false
    NotificationCenter.default.post(name: .locationDidUpdate, object: nil)
  }

  /// Called on the main actor when the network returns (the reachability rising
  /// edge). Re-acquires a fix if we never got one, otherwise re-runs the single
  /// pending label geocode. A repeat failure simply re-arms `pendingGeocode` for
  /// the next reconnect - no polling, no hot loop.
  @MainActor
  func retryPendingGeocodeOnReconnect(at now: Date = .now) {
    guard preferences.useCurrentLocation else { return }

    if pendingFirstRunFix || !hasRealFix {
      startUpdating()
      return
    }

    guard let location = pendingGeocode else { return }
    if geocodeAndApply(location, receivedAt: now) == nil {
      // A clock correction can make the saved fix unusable. Ask Core Location again.
      pendingGeocode = nil
      startUpdating()
    }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    Task { @MainActor in
      guard self.preferences.useCurrentLocation else { return }
      self.refreshAuthorizationStatus()
      if self.authorizationStatus == .denied || self.authorizationStatus == .restricted {
        self.handleAuthorizationStatus(self.authorizationStatus)
        return
      }
      if !self.hasRealFix { self.pendingFirstRunFix = true }
      self.failures.report(Self.locationFailure(for: error), waiting: false, domain: .location)
    }
  }

  func refreshAuthorizationStatus() {
    recordAuthorization(manager.authorizationStatus)
  }

  private func recordAuthorization(_ status: CLAuthorizationStatus) {
    authorizationStatus = status
    if status != .denied && status != .restricted, failures.currentNotice?.category == .terminal {
      failures.clearNotice(.location)
    }
  }

  /// Re-resolves the city/state/country labels for the currently stored
  /// coordinates in the given locale. Used to refresh placemark strings when
  /// the user changes the app language, since the values returned by
  /// `CLGeocoder` are frozen at fetch-time language. Coordinates, ISO country
  /// code, and stored time zone are left untouched.
  @MainActor
  func refreshGeocodedLabels(
    in locale: Locale,
    geocode: (CLLocation, Locale) async throws -> [CLPlacemark] = { location, locale in
      try await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: locale)
    }
  ) async {
    #if DEBUG
      if UserDefaults.standard.bool(forKey: DebugOptions.withoutLocationUpdatesKey) { return }
    #endif
    let prefs = preferences
    let lat = prefs.latitude
    let lng = prefs.longitude
    guard lat != 0 || lng != 0 else { return }

    let location = CLLocation(latitude: lat, longitude: lng)
    let placemarks: [CLPlacemark]
    do {
      placemarks = try await geocode(location, locale)
    } catch {
      AppLog.location.notice(
        "Re-geocode for language change failed: \(error.localizedDescription, privacy: .public)")
      return
    }
    // A city choice, a new fix or another language change may have arrived during the lookup.
    guard prefs.latitude == lat, prefs.longitude == lng,
      prefs.appLanguage.locale.identifier == locale.identifier,
      let placemark = placemarks.first
    else { return }

    let newCity =
      placemark.locality
      ?? placemark.subLocality
      ?? placemark.administrativeArea
      ?? prefs.city
    let newState = placemark.administrativeArea ?? prefs.state
    let newCountryName = placemark.country ?? prefs.countryName

    prefs.batchUpdates {
      if newCity != prefs.city { prefs.city = newCity }
      if newState != prefs.state { prefs.state = newState }
      if newCountryName != prefs.countryName { prefs.countryName = newCountryName }
    }
  }

  /// Records the permission, and acts on it only while "Use current location" is on.
  func handleAuthorizationStatus(_ status: CLAuthorizationStatus) {
    recordAuthorization(status)
    guard preferences.useCurrentLocation else { return }
    #if DEBUG
      if UserDefaults.standard.bool(forKey: DebugOptions.withoutLocationUpdatesKey) { return }
    #endif
    if status == .authorized || status == .authorizedAlways {
      manager.startUpdatingLocation()
      manager.startMonitoringSignificantLocationChanges()
    } else if status == .denied {
      disableCurrentLocation(failure: .denied)
    } else if status == .restricted {
      disableCurrentLocation(failure: .restricted)
    }
  }

  private func disableCurrentLocation(failure: LocationFailure) {
    stopUpdating()
    preferences.useCurrentLocation = false
    failures.report(failure, waiting: false, domain: .location)
  }

  nonisolated private static func locationFailure(for error: Error?) -> LocationFailure {
    guard let error else { return .unavailable }
    guard let clError = error as? CLError else { return .unavailable }

    switch clError.code {
    // Only the manager's current authorization can report access denied.
    case .network:
      return .network
    default:
      return .unavailable
    }
  }
}
