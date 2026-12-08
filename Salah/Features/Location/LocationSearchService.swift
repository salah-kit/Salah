import CoreLocation
import MapKit

@MainActor @Observable
final class LocationSearchService: NSObject, MKLocalSearchCompleterDelegate {
  var searchText = ""
  var completions: [MKLocalSearchCompletion] = []
  var isSearching = false
  var isResolving = false
  var errorMessage: String?

  private let completer = MKLocalSearchCompleter()
  private let preferences: Preferences
  private let lookup: @MainActor (MKLocalSearchCompletion) async throws -> MKMapItem?
  private let timeZoneAt: @MainActor (CLLocation) async throws -> TimeZone?
  private var selection: Task<Void, Never>?

  init(
    preferences: Preferences = .shared,
    lookup: @escaping @MainActor (MKLocalSearchCompletion) async throws -> MKMapItem? = {
      let request = MKLocalSearch.Request(completion: $0)
      request.resultTypes = .address
      return try await MKLocalSearch(request: request).start().mapItems.first
    },
    timeZoneAt: @escaping @MainActor (CLLocation) async throws -> TimeZone? = {
      try await CLGeocoder().reverseGeocodeLocation($0).first?.timeZone
    }
  ) {
    self.preferences = preferences
    self.lookup = lookup
    self.timeZoneAt = timeZoneAt
    super.init()
    completer.resultTypes = .address
    completer.delegate = self
  }

  func updateCompleter() {
    cancelSelection()
    errorMessage = nil
    if searchText.isEmpty {
      completions = []
      completer.queryFragment = ""
      isSearching = false
    } else {
      isSearching = true
      completer.queryFragment = searchText
    }
  }

  @discardableResult
  func selectCompletion(_ completion: MKLocalSearchCompletion) -> Task<Void, Never> {
    selection?.cancel()
    isResolving = true
    let task = Task { await resolve(completion) }
    selection = task
    return task
  }

  private func resolve(_ completion: MKLocalSearchCompletion) async {
    defer { if !Task.isCancelled { isResolving = false } }
    do {
      guard !Task.isCancelled, !preferences.useCurrentLocation else { return }
      let item = try await lookup(completion)
      guard !Task.isCancelled, !preferences.useCurrentLocation else { return }
      guard let item else {
        errorMessage = localizedString("settings.location.searchError.resolve", locale: .app)
        return
      }

      let coordinate = item.placemark.coordinate
      let city =
        item.placemark.locality
        ?? item.placemark.subLocality
        ?? item.placemark.administrativeArea
        ?? completion.title
      let state = item.placemark.administrativeArea ?? ""
      let country = item.placemark.isoCountryCode ?? ""
      let countryName = item.placemark.country ?? ""

      let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
      let zone = try? await timeZoneAt(location)
      guard !Task.isCancelled, !preferences.useCurrentLocation else { return }
      let timeZone =
        zone?.identifier
        ?? item.placemark.timeZone?.identifier
        ?? TimeZone.current.identifier

      preferences.updateLocation(
        latitude: coordinate.latitude,
        longitude: coordinate.longitude,
        city: city,
        state: state,
        country: country,
        countryName: countryName,
        timeZone: timeZone
      )
      NotificationCenter.default.post(name: .locationDidUpdate, object: nil)

      searchText = ""
      completions = []
    } catch {
      guard !Task.isCancelled, !preferences.useCurrentLocation else { return }
      errorMessage = localizedString(
        "settings.location.searchError.resolveTryAnother", locale: .app)
    }
  }

  func cancel() {
    searchText = ""
    completions = []
    errorMessage = nil
    isSearching = false
    cancelSelection()
    completer.cancel()
    completer.queryFragment = ""
  }

  private func cancelSelection() {
    selection?.cancel()
    selection = nil
    isResolving = false
  }

  // MARK: - MKLocalSearchCompleterDelegate

  nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
    Task { @MainActor in
      guard !self.searchText.isEmpty, !self.preferences.useCurrentLocation else { return }
      self.completions = self.completer.results
      self.isSearching = false
    }
  }

  nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: any Error)
  {
    Task { @MainActor in
      self.completions = []
      self.isSearching = false
      if !self.searchText.isEmpty {
        self.errorMessage = localizedString(
          "settings.location.searchError.connection", locale: .app)
      }
    }
  }
}
