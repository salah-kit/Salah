import Foundation
import OSLog
import SalahCore
import SalahUI
import SalahWidgets
import SwiftUI
import WidgetKit

extension SalahWidgetEntry: TimelineEntry {
  /// The Smart Stack raises the complication from 15 minutes before a prayer until 15 minutes
  /// after it begins. The tail of a timeline shows neither, so its entries don't raise it.
  var relevance: TimelineEntryRelevance? {
    guard case .schedule(let display) = content, let state = display.prayerState else {
      return nil
    }
    let near = state.isApproaching || display.focus?.isCountUp == true
    return TimelineEntryRelevance(score: near ? 100 : 1)
  }
}

/// The complications calculate their own schedule from the settings the watch app mirrors
/// into its App Group, so they keep counting down while the watch app and the iPhone are away.
struct WatchComplicationProvider: TimelineProvider {
  var settings = SharedValue<SalahSettings>.settings
  /// Where each size notes when its entries end.
  var runOut = SalahWidgetRunOut()

  func placeholder(in context: Context) -> SalahWidgetEntry { Self.sampleEntry(at: .now) }

  func getSnapshot(
    in context: Context, completion: @escaping @Sendable (SalahWidgetEntry) -> Void
  ) {
    let now = Date()
    guard let settings = settings.load() else {
      completion(
        context.isPreview ? Self.sampleEntry(at: now) : .init(date: now, content: .setupNeeded))
      return
    }
    completion(
      .init(
        date: now,
        content: .schedule(
          SalahDisplay(date: now, settings: settings, schedule: settings.schedule))))
  }

  /// What a size plans: an entry only where its face changes, and for the rectangle also where
  /// the Smart Stack raises it.
  static func timeline(
    for family: WidgetFamily, settings: SalahSettings?, now: Date
  ) -> SalahWidgetTimeline {
    SalahWidgetTimeline.make(
      settings: settings, playback: nil, now: now,
      cadence: family == .accessoryRectangular ? .smartStack : .accessory)
  }

  func getTimeline(
    in context: Context, completion: @escaping @Sendable (Timeline<SalahWidgetEntry>) -> Void
  ) {
    completion(timeline(for: context.family))
  }

  func timeline(for family: WidgetFamily) -> Timeline<SalahWidgetEntry> {
    let timeline = Self.timeline(for: family, settings: settings.load(), now: Date())
    runOut.record(timeline, for: family.description)
    Self.log.notice(
      "Timeline in \(family.description, privacy: .public): \(timeline.entries.count, privacy: .public) entries, first \(Self.state(of: timeline.entries.first), privacy: .public)"
    )
    let policy: TimelineReloadPolicy
    switch timeline.reload {
    case .never: policy = .never
    case .after(let date): policy = .after(date)
    }
    return Timeline(entries: timeline.entries, policy: policy)
  }

  /// When WidgetKit asked for a timeline and what it got, without the place: diagnostics, and
  /// the evidence the Smart Stack journey reads.
  static let log = Logger(
    subsystem: "com.omarkhaled.salah.watchkitapp.Widgets", category: "Timeline")

  static func state(of entry: SalahWidgetEntry?) -> String {
    switch entry?.content {
    case .setupNeeded?: "setup"
    case .expired?: "expired"
    case .schedule?: "schedule"
    case nil: "none"
    }
  }

  /// The gallery alone may show example data: Makkah, in the watch's language. A placed
  /// complication never invents a place.
  static func sampleEntry(at date: Date) -> SalahWidgetEntry {
    let settings = SalahSettings.sample
    return .init(
      date: date,
      content: .schedule(SalahDisplay(date: date, settings: settings, schedule: settings.schedule)))
  }
}

struct WatchPrayerComplication: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WatchComplicationKind.prayer, provider: WatchComplicationProvider()) {
      entry in
      WatchComplicationView(entry: entry)
    }
    .configurationDisplayName("Next prayer")
    .description("The next prayer and its countdown.")
    .supportedFamilies([
      .accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner,
    ])
  }
}

/// One complication in its family: the next prayer's glyph, name, time and live countdown, or
/// why there's none. On a tinted watch face the ring, the countdown and the progress take the
/// face's accent.
struct WatchComplicationView: View {
  let entry: SalahWidgetEntry
  @Environment(\.widgetFamily) private var family
  @Environment(\.locale) private var locale

  private var settings: SalahSettings? {
    switch entry.content {
    case .setupNeeded: nil
    case .expired(let settings): settings
    case .schedule(let display): display.settings
    }
  }

  var body: some View {
    content
      .modifier(WidgetLanguage(chosen: settings?.locale))
      .widgetURL(URL(string: "salah://now"))
      .containerBackground(for: .widget) {}
  }

  @ViewBuilder
  private var content: some View {
    switch entry.content {
    case .setupNeeded:
      message(
        WatchComplicationCopy.setUp(locale: settings?.locale ?? locale), systemImage: "iphone")
    case .expired(let settings):
      message(WatchComplicationCopy.refresh(locale: settings.locale), systemImage: "moon.stars")
    case .schedule(let display):
      if let focus = display.focus {
        WatchAccessoryFace(display: display, focus: focus, family: family)
      } else {
        message(display.labels.nextUnknown, systemImage: "moon.stars")
      }
    }
  }

  @ViewBuilder
  private func message(_ text: String, systemImage: String) -> some View {
    switch family {
    case .accessoryInline:
      Label(text, systemImage: systemImage)
    case .accessoryCircular:
      ZStack {
        AccessoryWidgetBackground()
        Image(systemName: systemImage).font(.title3)
      }
      .accessibilityLabel(Text(verbatim: text))
    case .accessoryCorner:
      Image(systemName: systemImage)
        .font(.title3)
        .widgetLabel { Text(verbatim: text) }
        .accessibilityLabel(Text(verbatim: text))
    default:
      HStack(spacing: 6) {
        Image(systemName: systemImage).accessibilityHidden(true)
        Text(verbatim: text)
          .font(.headline)
          .lineLimit(3)
          .minimumScaleFactor(0.8)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// The complications' own wording: what to do when they can't count down.
nonisolated enum WatchComplicationCopy {
  static func setUp(locale: Locale) -> String {
    WatchCopy(locale: locale)("Set up Salah on your iPhone", "أكمل إعداد تطبيق صلاة على iPhone")
  }

  static func refresh(locale: Locale) -> String {
    WatchCopy(locale: locale)("Open Salah to refresh the times", "افتح تطبيق صلاة لتحديث المواقيت")
  }

  /// The corner's line along the watch's edge: the countdown, or the time since the prayer began,
  /// and the prayer's name. The edge cuts a line that's too long at its end, such as the French
  /// "Lever du soleil", so the time comes first. There's no room for a gauge beside them: one that
  /// fills by itself would show only one of the two.
  @MainActor
  static func corner(
    display: SalahDisplay, focus: SalahDisplay.Focus, pause: Date? = nil
  ) -> Text {
    let clock = IOSAccessoryCopy.signedTimer(display: display, focus: focus, pause: pause)
      .monospacedDigit()
    return Text("\(clock)\(Text(verbatim: " " + display.name(of: focus.event)))")
  }
}

/// The focus in each accessory family, as the iPhone's Lock Screen draws it, and the watch's
/// corner.
struct WatchAccessoryFace: View {
  let display: SalahDisplay
  let focus: SalahDisplay.Focus
  let family: WidgetFamily
  @Environment(\.layoutDirection) private var direction
  /// The watch's own direction, which the system's running bar follows.
  @Environment(\.hostLayoutDirection) private var hostDirection
  @Environment(\.salahTimerPause) private var pause
  @Environment(\.widgetRenderingMode) private var renderingMode
  @Environment(\.colorSchemeContrast) private var contrast

  private var progress: IOSAccessoryProgress { IOSAccessoryProgress(of: display, pause: pause) }
  private var name: String { display.name(of: focus.event) }
  /// Gold in full color; the face's own accent when the face is tinted.
  private var accent: Color {
    renderingMode == .fullColor ? WatchTheme(contrast: contrast).accentText : .primary
  }

  var body: some View {
    switch family {
    case .accessoryInline:
      // One text with its live timer, as the Lock Screen draws it: a live timer stretches to
      // whatever it's offered, so no shorter alternative would ever be chosen.
      IOSAccessoryCopy.inlineText(display: display, pause: pause, bundle: AppResources.bundle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    case .accessoryCircular:
      ring
        .tint(accent)
        .widgetAccentable()
        .accessibilityLabel(accessibilityLabel)
    case .accessoryCorner:
      glyph
        .font(.title3)
        .widgetAccentable()
        .widgetLabel {
          WatchComplicationCopy.corner(display: display, focus: focus, pause: pause)
        }
        .accessibilityLabel(accessibilityLabel)
    default:
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 5) {
          glyph.font(.headline).accessibilityHidden(true)
          Text(verbatim: name).font(.headline)
          Spacer(minLength: 2)
          Text(verbatim: display.timeText(of: focus.event))
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .writtenOut()
        IOSAccessoryCopy.clockText(
          display: display, focus: focus, pause: pause, bundle: AppResources.bundle
        )
        .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
        .foregroundStyle(accent)
        .widgetAccentable()
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        bar
          .tint(accent)
          .widgetAccentable()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(accessibilityLabel)
    }
  }

  @ViewBuilder
  private var ring: some View {
    let reading = VStack(spacing: 1) {
      glyph.font(.caption)
      timer.font(.caption2.weight(.semibold))
    }
    switch progress {
    case .running(let span):
      ProgressView(timerInterval: span, countsDown: false) {
        glyph
      } currentValueLabel: {
        reading
      }
      .progressViewStyle(.circular)
    case .still(let share):
      Gauge(value: share) {
        glyph
      } currentValueLabel: {
        reading
      }
      .gaugeStyle(.accessoryCircularCapacity)
    }
  }

  @ViewBuilder
  private var bar: some View {
    switch progress {
    case .running(let span):
      ProgressView(timerInterval: span, countsDown: false) {
        EmptyView()
      } currentValueLabel: {
        EmptyView()
      }
      .progressViewStyle(.linear)
      .scaleEffect(x: direction == hostDirection ? 1 : -1, y: 1)
    case .still(let share):
      ProgressView(value: share)
    }
  }

  /// Custom prayer symbols never mirror.
  private var glyph: some View {
    Image(focus.event.glyphName, bundle: AppResources.bundle)
      .symbolRenderingMode(.hierarchical)
      .environment(\.layoutDirection, .leftToRight)
  }

  /// WidgetKit advances the timer itself, without asking for another entry.
  private var timer: some View {
    IOSAccessoryCopy.timer(display: display, focus: focus, pause: pause)
      .monospacedDigit()
      .lineLimit(1)
      .minimumScaleFactor(0.6)
  }

  private var accessibilityLabel: Text {
    IOSAccessoryCopy.accessibilityLabel(display: display, pause: pause)
  }
}
