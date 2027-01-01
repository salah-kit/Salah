import AppKit
import MapKit
import SwiftUI

struct LocationContent: View {
  @Bindable var prefs: Preferences
  @State private var locationSearch: LocationSearchService

  init(prefs: Preferences = .shared, locationSearch: LocationSearchService? = nil) {
    self.prefs = prefs
    _locationSearch = State(
      initialValue: locationSearch ?? LocationSearchService(preferences: prefs))
  }
  @FocusState private var isSearchFocused: Bool

  private let timeZoneChoices = TimeZone.knownTimeZoneIdentifiers
    .map(TimeZoneChoice.init(identifier:))
    .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

  var body: some View {
    @Bindable var search = locationSearch

    Section {
      SettingsDetailToggle(
        title: "settings.location.useCurrent", detail: Text("settings.location.useCurrent.detail"),
        isOn: $prefs.useCurrentLocation,
        last: FailureReporter.shared.currentNotice?.domain != .location)

      if let notice = FailureReporter.shared.currentNotice, notice.domain == .location {
        InlineNoticeLabel(message: notice.message)
        if notice.category == .terminal {
          Button("settings.location.openSystemSettings") {
            openLocationSystemSettings()
          }
          .settingsPushButton()
          .settingsRow(last: true)
        }
      }
    } header: {
      SettingsHeader("settings.location.detection", isFirst: true)
    }
    .onChange(of: prefs.useCurrentLocation) {
      if prefs.useCurrentLocation {
        locationSearch.cancel()
        isSearchFocused = false
      }
    }

    if !prefs.useCurrentLocation {
      Section {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.tertiary)
            .font(.system(size: 12))
            .accessibilityHidden(true)

          TextField(
            localizedString("settings.location.searchPlaceholder", locale: .app),
            text: $search.searchText
          )
          .textFieldStyle(.plain)
          .multilineTextAlignment(.leading)
          .focused($isSearchFocused)

          if locationSearch.isSearching || locationSearch.isResolving {
            ProgressView()
              .controlSize(.small)
          }
          if !locationSearch.searchText.isEmpty {
            Button {
              locationSearch.cancel()
              isSearchFocused = true
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(WindowPalette.labelSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("settings.location.clearSearch"))
          }
        }
        .contentShape(Rectangle())
        .onTapGesture { isSearchFocused = true }

        ForEach(locationSearch.completions.prefix(5), id: \.self) { completion in
          Button {
            locationSearch.selectCompletion(completion)
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(completion.title)
              if !completion.subtitle.isEmpty {
                Text(completion.subtitle)
                  .font(.caption)
                  .foregroundStyle(WindowPalette.smallText)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }

        if let error = locationSearch.errorMessage {
          Label(error, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(WindowPalette.warning)
        }
      } header: {
        SettingsHeader("settings.location.search")
      }
      .onDisappear { locationSearch.cancel() }
      .onChange(of: locationSearch.searchText) {
        locationSearch.updateCompleter()
      }
      // Drop a stale search error message when the language changes - it was
      // built against the old locale and would otherwise sit there frozen.
      .onChange(of: prefs.appLanguage) { locationSearch.errorMessage = nil }
    }

    Section {
      LabeledContent("settings.location.city") {
        Text(verbatim: prefs.placeCity(locale: .app)).foregroundStyle(WindowPalette.smallText)
      }
      .settingsRow()
      LabeledContent("settings.location.region") {
        Text(
          verbatim: LocationText.pair(
            prefs.placeRegion(locale: .app), prefs.placeCountry(locale: .app), locale: .app)
        )
        .foregroundStyle(WindowPalette.smallText)
      }
      .settingsRow()
      LabeledContent("settings.location.coordinates") {
        Text(
          verbatim: LocationText.coordinates(
            latitude: prefs.latitude, longitude: prefs.longitude, locale: .app)
        )
        .foregroundStyle(WindowPalette.smallText)
        // An element of its own: the form reads a row's text as it's shown, whatever its label.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
          Text(
            verbatim: LocationText.spokenCoordinates(
              latitude: prefs.latitude, longitude: prefs.longitude, locale: .app))
        )
        .accessibilityAddTraits(.isStaticText)
      }
      .settingsRow()
      LabeledContent("settings.location.timeZone") {
        if prefs.useCurrentLocation {
          Text(verbatim: LocationText.timeZone(prefs.storedTimeZone, locale: .app))
            .foregroundStyle(WindowPalette.smallText)
        } else {
          // Labelled for VoiceOver; the row's own label shows it.
          Picker("settings.location.timeZone", selection: $prefs.storedTimeZone) {
            ForEach(timeZoneChoices) { choice in
              Text(choice.title).tag(choice.identifier)
            }
          }
          .labelsHidden()
          .settingsPopUp()
          .environment(\.layoutDirection, .leftToRight)
        }
      }
      .settingsRow(last: true)
    } header: {
      SettingsHeader("settings.location.current")
    }
  }

  private func openLocationSystemSettings() {
    let urlStrings = [
      "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices",
      "x-apple.systempreferences:com.apple.preference.security",
    ]
    for urlString in urlStrings {
      guard let url = URL(string: urlString) else { continue }
      if NSWorkspace.shared.open(url) { return }
    }
  }
}

private struct TimeZoneChoice: Identifiable {
  let identifier: String
  let title: String

  nonisolated var id: String { identifier }

  nonisolated init(identifier: String) {
    self.identifier = identifier
    title =
      identifier
      .split(separator: "/")
      .last
      .map { $0.replacingOccurrences(of: "_", with: " ") }
      ?? identifier
  }
}

/// How the Location pane writes a place, in the language Salah shows.
enum LocationText {
  /// "Makkah, Saudi Arabia" / "مكة المكرمة، السعودية": two parts with the language's comma,
  /// or the one that isn't empty.
  static func pair(_ first: String, _ second: String, locale: Locale) -> String {
    if first.isEmpty || second.isEmpty { return first.isEmpty ? second : first }
    return String(
      format: localizedString("settings.location.pair", locale: locale), locale: locale, first,
      second)
  }

  /// "21.4167, 39.8167" / "٢١٫٤١٦٧، ٣٩٫٨١٦٧": four decimals in the language's digits.
  static func coordinates(latitude: Double, longitude: Double, locale: Locale) -> String {
    pair(
      decimals(latitude, locale: locale), decimals(longitude, locale: locale), locale: locale)
  }

  /// The coordinates for VoiceOver: "minus 22.9068, minus 43.1729". Without its minus, Rio de
  /// Janeiro is north of the equator.
  static func spokenCoordinates(latitude: Double, longitude: Double, locale: Locale) -> String {
    SalahText.spokenMinus(
      coordinates(latitude: latitude, longitude: longitude, locale: locale), locale: locale)
  }

  private static func decimals(_ value: Double, locale: Locale) -> String {
    let formatter = NumberFormatter()
    formatter.locale = locale
    formatter.numberStyle = .decimal
    formatter.usesGroupingSeparator = false
    formatter.minimumFractionDigits = 4
    formatter.maximumFractionDigits = 4
    return formatter.string(from: NSNumber(value: value)) ?? ""
  }

  /// The time zone: its identifier ("Asia/Riyadh") in a language written in Latin script,
  /// as macOS shows it, and in another script the zone's city in that language ("توقيت
  /// الرياض"), since an identifier in Latin letters doesn't read in it.
  static func timeZone(_ identifier: String, locale: Locale) -> String {
    guard locale.language.script != .latin, let zone = TimeZone(identifier: identifier) else {
      return identifier
    }
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = zone
    formatter.dateFormat = "VVV"
    let city = formatter.string(from: Date(timeIntervalSince1970: 0))
    return String(
      format: localizedString("settings.location.timeZone.city", locale: locale), locale: locale,
      city)
  }
}
