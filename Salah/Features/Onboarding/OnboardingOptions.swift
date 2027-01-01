import SalahUI
import SwiftUI

extension String {
  /// The sentence so that it reads in its language's direction. Persian and Urdu write Salah's
  /// name in Latin letters, and a sentence that starts with it would run left to right, its
  /// name at the wrong end, without the mark in front.
  func directed(in locale: Locale) -> String {
    locale.language.characterDirection == .rightToLeft ? "\u{200F}" + self : self
  }
}

extension Text {
  /// A sentence in the app's language, in that language's direction.
  init(_ sentence: String, in locale: Locale) { self.init(verbatim: sentence.directed(in: locale)) }
}

/// A group of rows, as Today draws its cards.
struct OptionCard<Content: View>: View {
  @ViewBuilder var content: Content
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let palette = SalahPalette(isDark: scheme == .dark, increasedContrast: contrast == .increased)
    VStack(spacing: 0) { content }
      .background(palette.formGroup.color, in: RoundedRectangle(cornerRadius: 12))
  }
}

/// A row of an `OptionCard`: its symbol, its title with a detail below, and a checkmark when
/// it's the one chosen.
struct OptionRow: View {
  var symbol: String?
  let title: String
  /// Beside the title, such as Suggested.
  var badge: String?
  var detail: String?
  /// What VoiceOver says instead of `detail` when given.
  var spokenDetail: String?
  var isSelected = false

  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let palette = SalahPalette(isDark: scheme == .dark, increasedContrast: contrast == .increased)
    HStack(spacing: OptionMetrics.spacing) {
      if let symbol {
        Image(systemName: symbol)
          .font(.system(size: 15))
          .foregroundStyle(palette.accent.color)
          .frame(width: OptionMetrics.symbolWidth)
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(title, in: locale).foregroundStyle(palette.labelPrimary.color)
          if let badge {
            Text(verbatim: badge)
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(palette.accentText.color)
              .padding(.horizontal, 6)
              .padding(.vertical, 1)
              .background(palette.accentSubtle.color, in: Capsule())
              .fixedSize()
          }
        }
        if let detail {
          Text(detail, in: locale).font(.subheadline).foregroundStyle(palette.smallText.color)
            .accessibilityLabel(Text(spokenDetail ?? detail, in: locale))
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "checkmark")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(palette.accentText.color)
        .opacity(isSelected ? 1 : 0)
        .accessibilityHidden(true)
    }
    .padding(.horizontal, OptionMetrics.inset)
    .padding(.vertical, 7)
    .frame(minHeight: 46)
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
  }
}

/// A row to choose by clicking it. VoiceOver reads it as a toggle button, whose value says
/// whether it's the one chosen.
struct OptionButton: View {
  let row: OptionRow
  let identifier: String
  let action: () -> Void

  var body: some View {
    Button(action: action) { row }
      .buttonStyle(.plain)
      .accessibilityAddTraits(row.isSelected ? [.isToggle, .isSelected] : .isToggle)
      .accessibilityIdentifier(identifier)
  }
}

/// Between two rows, from where their text starts.
struct OptionDivider: View {
  let hasSymbol: Bool

  var body: some View {
    Divider().padding(
      .leading,
      OptionMetrics.inset + (hasSymbol ? OptionMetrics.symbolWidth + OptionMetrics.spacing : 0))
  }
}

private enum OptionMetrics {
  static let inset: CGFloat = 14
  static let spacing: CGFloat = 12
  static let symbolWidth: CGFloat = 20
}
