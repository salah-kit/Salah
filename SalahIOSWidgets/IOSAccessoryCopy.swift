import Foundation
import SalahCore
import SalahUI
import SwiftUI

/// How much of the time from the previous prayer to the next has passed, for the rings and bars of
/// the Lock Screen and the watch.
nonisolated enum IOSAccessoryProgress: Equatable {
  /// The system fills it by itself over this time, so it needs no entry of its own to move.
  case running(ClosedRange<Date>)
  /// It stays at this share: on a face that stands still, as in the gallery, and while no next
  /// prayer is known.
  case still(Double)

  init(of display: SalahDisplay, pause: Date?) {
    guard let state = display.prayerState, let next = state.next?.time else {
      self = .still(0)
      return
    }
    let start = state.previous?.time ?? display.date
    guard start < next else {
      self = .still(0)
      return
    }
    if pause == nil, display.date < next {
      self = .running(start...next)
    } else {
      let passed = display.date.timeIntervalSince(start) / next.timeIntervalSince(start)
      self = .still(min(1, max(0, passed)))
    }
  }
}

/// Direction does not identify a language: Persian, Urdu and Arabic use their own catalog copy.
nonisolated enum IOSAccessoryCopy {
  /// The inline host extracts one text value rather than laying out sibling views.
  /// Keep the image and advancing timer inside that same value.
  @MainActor
  static func inlineText(display: SalahDisplay, pause: Date? = nil, bundle: Bundle = .main)
    -> Text
  {
    guard let focus = display.focus else { return Text(verbatim: display.labels.nextUnknown) }
    let glyph = Image(
      PrayerGlyph(kind: focus.event.kind, observance: focus.event.observance).assetName,
      bundle: AppResources.bundle
    ).symbolRenderingMode(.hierarchical)
    let clock = clockText(display: display, focus: focus, pause: pause, bundle: bundle)
    return Text("\(glyph) \(display.name(of: focus.event)) \(clock)")
  }

  /// A single run keeps the words and digits on the same baseline and scaling factor. The
  /// countdown's catalog entry places the time, so each language keeps its own order: "in 2:16",
  /// "بعد ٢:١٦", "2:16 sonra". A live timer can't be formatted into a string, so it goes between
  /// the entry's two sides.
  @MainActor
  static func clockText(
    display: SalahDisplay, focus: SalahDisplay.Focus, pause: Date? = nil, bundle: Bundle = .main
  ) -> Text {
    let duration = signedTimer(display: display, focus: focus, pause: pause)
    if focus.isCountUp { return duration }
    let sides = countdownSides(locale: display.locale, bundle: bundle)
    // A right-to-left isolate keeps "بعد" before the digits on a left-to-right device.
    let rtl = display.locale.language.characterDirection == .rightToLeft
    let (open, close) = rtl ? ("\u{2067}", "\u{2069}") : ("", "")
    return Text(
      "\(Text(verbatim: open + sides.before))\(duration)\(Text(verbatim: sides.after + close))")
  }

  /// The countdown to a prayer, or the time since it began behind a "+".
  @MainActor
  static func signedTimer(
    display: SalahDisplay, focus: SalahDisplay.Focus, pause: Date? = nil
  ) -> Text {
    let duration = timer(display: display, focus: focus, pause: pause)
    // Isolated, so the sign stays before its digits in a right-to-left line.
    return focus.isCountUp ? Text("\u{2066}+\(duration)\u{2069}") : duration
  }

  /// The time to a prayer or since it began, without a sign: a ring tells the two apart by its fill.
  @MainActor
  static func timer(display: SalahDisplay, focus: SalahDisplay.Focus, pause: Date? = nil) -> Text {
    if let pause {
      return Text(
        verbatim: display.text.duration(abs(focus.event.time.timeIntervalSince(pause))))
    }
    return liveTimer(display: display, focus: focus)
  }

  /// Visible and spoken values use the same native timer, which WidgetKit advances itself.
  @MainActor
  static func liveTimer(display: SalahDisplay, focus: SalahDisplay.Focus) -> Text {
    let interval =
      focus.isCountUp
      ? focus.event.time...focus.event.time.addingTimeInterval(15 * 60)
      : display.date...max(display.date, focus.event.time)
    return Text(timerInterval: interval, countsDown: !focus.isCountUp, showsHours: true)
  }

  @MainActor
  static func accessibilityLabel(display: SalahDisplay, pause: Date? = nil) -> Text {
    guard let focus = display.focus else { return Text(verbatim: display.labels.nextUnknown) }
    let duration: Text
    if let pause {
      let seconds =
        focus.isCountUp
        ? pause.timeIntervalSince(focus.event.time) : focus.event.time.timeIntervalSince(pause)
      duration = Text(
        verbatim: PrayerDurationFormat.string(
          max(0, seconds), direction: focus.isCountUp ? .elapsed : .remaining,
          width: .spoken, locale: display.locale))
    } else {
      duration = liveTimer(display: display, focus: focus)
    }
    return Text(
      "\(display.name(of: focus.event)), \(display.timeText(of: focus.event)), \(duration)")
  }

  /// What the locale's "in %@" entry puts before and after the time: "in " and nothing in
  /// English, nothing and " sonra" in Turkish.
  static func countdownSides(locale: Locale, bundle: Bundle = .main) -> (
    before: String, after: String
  ) {
    let format = IOSL10n.text("in %@", arabic: "بعد %@", locale: locale, bundle: bundle)
    guard let time = format.range(of: "%@") else { return (format + " ", "") }
    return (String(format[..<time.lowerBound]), String(format[time.upperBound...]))
  }
}
