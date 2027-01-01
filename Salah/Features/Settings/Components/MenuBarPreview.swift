import SalahCore
import SwiftUI

struct MenuBarPreview: View {
  let language: AppLanguage
  @Bindable var prefs = Preferences.shared

  private var previewLocale: Locale {
    language.locale
  }

  var body: some View {
    HStack(alignment: .center, spacing: 8) {
      Text("settings.general.language.preview.label")
        .font(.caption2)
        .foregroundStyle(WindowPalette.smallText)
        .lineLimit(1)

      HStack(spacing: 4) {
        if prefs.displayIcon {
          Image(systemName: "moon.stars")
            .font(.system(size: 10))
        }
        if prefs.displayNextPrayer, !previewText.isEmpty {
          Text(previewText)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(Color(nsColor: .windowBackgroundColor))
          .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
              .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
          )
      )
      .environment(\.locale, previewLocale)
      .environment(\.layoutDirection, previewLocale.preferredLayoutDirection)
      // VoiceOver says what the item itself says, not the symbol's name and "0:34".
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: spokenPreview))
      .accessibilityAddTraits(.isStaticText)
      .accessibilityHidden(!prefs.displayIcon && !prefs.displayNextPrayer)
      .id(previewIdentity)
      .transition(.opacity.combined(with: .scale(scale: 0.97)))
    }
    .animation(.snappy(duration: 0.22), value: previewIdentity)
  }

  private var previewIdentity: String {
    "\(language.rawValue)|\(prefs.displayIcon)|\(prefs.displayNextPrayer)|\(prefs.nextPrayerDisplayName.rawValue)|\(prefs.nextPrayerDisplayType.rawValue)"
  }

  /// "Salah, Isha in 34 minutes", as `MenuBarItem` says it in the menu bar.
  private var spokenPreview: String {
    let now = Date()
    let isha = now.addingTimeInterval(TimeInterval(Self.previewMinutes * 60))
    let event = PrayerEvent(
      scheduleDay: CivilDay(containing: now, in: .current), kind: .isha, time: isha)
    return MenuBarItem(
      display: MenuBarItem.Display(
        showsIcon: prefs.displayIcon, showsNextPrayer: prefs.displayNextPrayer,
        name: prefs.nextPrayerDisplayName, time: prefs.nextPrayerDisplayType),
      moment: MenuBarItem.Moment(
        now: now, next: event, isApproaching: false, needsAttention: false),
      text: SalahText(locale: previewLocale, timeZone: .current),
      names: PrayerNames(locale: previewLocale),
      appName: MenuBarItem.appName(locale: previewLocale)
    ).accessibilityLabel
  }

  /// The minutes the preview has to go until Isha.
  private static let previewMinutes = 34

  private var previewText: String {
    let name = previewName
    let time = previewTime
    if name.isEmpty, time.isEmpty { return "" }
    if name.isEmpty { return time }
    if time.isEmpty { return name }
    return "\(name) \(time)"
  }

  private var previewName: String {
    switch prefs.nextPrayerDisplayName {
    case .full:
      return PrayerNames(locale: previewLocale).name(of: .isha)
    case .abbreviation:
      return PrayerNames(locale: previewLocale).abbreviation(of: .isha)
    case .none:
      return ""
    }
  }

  private var previewTime: String {
    switch prefs.nextPrayerDisplayType {
    case .timeUntil:
      return previewCountdown
    case .timeOfPrayer:
      return previewClockTime
    case .none:
      return ""
    }
  }

  private var previewCountdown: String {
    let h = 0.localizedDigits(locale: previewLocale)
    let m = Self.previewMinutes.localizedDigits(minDigits: 2, locale: previewLocale)
    return "\(h):\(m)".bidiIsolated
  }

  private var previewClockTime: String {
    var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    components.hour = 20
    components.minute = 34
    let date = Calendar.current.date(from: components) ?? Date()

    let formatter = DateFormatter()
    formatter.dateFormat = DateFormatter.dateFormat(
      fromTemplate: "j:mm a", options: 0, locale: previewLocale)
    formatter.locale = previewLocale

    let periodFormatter = DateFormatter()
    periodFormatter.dateFormat = "a"
    periodFormatter.locale = previewLocale

    let periodTrim = CharacterSet.whitespacesAndNewlines
      .union(CharacterSet(charactersIn: "\u{00A0}\u{202F}"))

    return formatter.string(from: date)
      .replacingOccurrences(of: periodFormatter.string(from: date), with: "")
      .trimmingCharacters(in: periodTrim)
      .bidiIsolated
  }
}
