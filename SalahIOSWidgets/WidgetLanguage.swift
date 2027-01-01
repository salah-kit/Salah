import SwiftUI

/// Draws a widget's face in the language chosen in Salah, whatever the device is set to.
///
/// Salah's own words, times and dates are written out in that language before they get here
/// (`SalahDisplay`). What's left for the environment is the text that runs by itself, its digits
/// and how VoiceOver reads it, and the direction.
///
/// SwiftUI also looks up words of its own for every text it draws, such as the name of its color
/// for VoiceOver. In the locale the extension runs in, it has them at hand. In any other one, even
/// "en" on an iPhone set to "en_US", it reads them from disk again for each text, and that was
/// nearly half of what a widget's reload cost. So a face keeps the device's locale where that
/// writes and reads a countdown exactly as Salah's language does, and otherwise at least for
/// what's drawn but never read (`writtenOut()`).
struct WidgetLanguage: ViewModifier {
  /// Salah's language, or `nil` before setup, when only the device's is known.
  let chosen: Locale?
  @Environment(\.locale) private var device
  @Environment(\.layoutDirection) private var hostDirection

  func body(content: Content) -> some View {
    let locale = chosen ?? device
    content
      .environment(\.locale, locale.forLiveText(onDevice: device))
      .environment(\.deviceLocale, device)
      .environment(\.hostLayoutDirection, hostDirection)
      .environment(
        \.layoutDirection,
        locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight)
  }
}

nonisolated extension EnvironmentValues {
  /// The locale the system gave a widget, before its face took Salah's language.
  @Entry var deviceLocale: Locale?
  /// The direction the system gave it, which a bar or ring that runs by itself keeps.
  @Entry var hostLayoutDirection: LayoutDirection = .leftToRight
}

nonisolated extension View {
  /// Draws text in the device's locale, where SwiftUI has its own words at hand.
  ///
  /// Only for text that's written out in Salah's language already and sits in an element with a
  /// label of its own, which VoiceOver reads instead. A text that runs by itself takes its digits
  /// from the locale, and a label its voice, so both stay in the face's.
  func writtenOut() -> some View { modifier(WrittenOut()) }
}

nonisolated private struct WrittenOut: ViewModifier {
  @Environment(\.locale) private var locale
  @Environment(\.deviceLocale) private var device

  func body(content: Content) -> some View { content.environment(\.locale, device ?? locale) }
}

nonisolated extension Locale {
  /// The device's locale where it writes live text like this one, and otherwise this one.
  ///
  /// Language, script and digits decide that. An Arabic Salah keeps its own locale on an iPhone
  /// set to "ar_AE", which writes 2:16 in Latin digits.
  func forLiveText(onDevice device: Locale) -> Locale {
    let isAlike =
      language.languageCode == device.language.languageCode
      && language.script == device.language.script && numberingSystem == device.numberingSystem
    return isAlike ? device : self
  }
}
