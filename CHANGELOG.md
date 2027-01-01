# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- A **Renew prayer alerts** action in Shortcuts on iPhone and iPad. In a daily automation it
  keeps the alerts coming without opening Salah and without a widget.
- The Mac's first launch goes on to set Salah up, as on the iPhone: choose **Adhan**,
  **Notification** or **Silent** at prayer time, see the reminders before and after a
  prayer, pick the calculation method, and finish on the next prayer. **Back** returns to a
  page with its choice kept. The pages after the notifications show only on a Mac that's
  new to Salah
  ([#98](https://github.com/salah-kit/Salah/issues/98)).

### Changed

- On Apple Watch, the corner complication shows the countdown and then the prayer's name along the
  edge, without the curved bar.

### Fixed

- In Persian and Urdu, sentences in the Mac's welcome that begin with Salah's name start at
  the right. The name stood at their other end.
- Prayer alerts on iPhone and iPad keep coming without opening Salah: a Salah widget, an
  update of Salah, clearing an alert or background work schedules the next days. When none
  of them could, a notification before the alerts end offers **Renew Alerts**, which needs
  no opening either, and another one follows a day after the last alert.
- After you travel to a place with another local time, a notification on iPhone and iPad
  says that your alerts are still for the place you left. Open Salah to update your
  location: until then, those alerts aren't extended. This is for the current location; a
  city you chose stays as it is.
- Reminders before and after a prayer no longer all end two days after Salah was last opened
  on iPhone and iPad. With up to eight alerts a day, they last as long as the prayer's own
  alert, at least a week. With more, a week of prayer-time alerts comes first, and Settings
  shows how long each of them lasts.
- Today's countdown on iPhone and iPad runs as soon as Salah opens, also while the alerts
  are being scheduled.
- A background refresh on iPhone and iPad ends only once the alerts are scheduled.
- Salah's widgets on iPhone, iPad and Apple Watch need far less processor time. iOS had recorded
  the iPhone's for working too long, and a watch on a slow processor could stop its complications
  before they were done. The rings and bars fill by themselves, and a setting that no widget
  shows, such as an alert, doesn't redraw them.
- Widgets and complications keep naming the right prayer when the system refreshes them hours late,
  as it can at night, instead of asking for an update in the morning. When one does ask for it,
  opening Salah updates it.
- On Mac, VoiceOver says amounts and durations in words ([#17](https://github.com/salah-kit/Salah/issues/17)).
  The steppers in Adjustments and Notifications say "minus 5 minutes" instead of a bare
  number, the dropdown and Today spell out how long each prayer is away and how early its
  reminder comes, and the menu bar preview says what the menu bar item says.
- On Mac, VoiceOver says the widgets' countdown in hours and minutes as it runs, without a bare
  "+" after a prayer begins. On macOS 14 it says the seconds too.
- On Mac, VoiceOver reads Today and the medium widget in the order they're seen: the next
  prayer, then the day's prayers, and in Today the note with its button last.
- On Mac, the prayer picker in Notifications has its name for VoiceOver again, which it lost
  when it moved into the section's header. It also says which prayers have their alert off,
  and in Arabic VoiceOver goes through it from Fajr to Jumu'ah.
- On iPhone, iPad and Apple TV, VoiceOver says the minus of an earlier prayer time or Hijri
  date. In most languages "−5 minutes" sounded like "5 minutes".
- On Apple TV, closing the location question with the TV button no longer leaves setup
  looking for a city.
- On iPhone and iPad, **Start** closes setup itself. Before the App Store release, setup's last page
  sometimes stayed open until Salah was started again (#89).
- On iPhone and iPad, location permission warnings clear when access is restored in Settings,
  and setup can retry an unanswered notification request, as on Mac since 1.0.0.
- Ask macOS only for what it keeps of a scheduled alert. With Time Sensitive on, Salah asked
  for relevance scores, which macOS gives back as 0, so it confirmed none of its alerts and
  added all of them again at every refresh
  ([#43](https://github.com/salah-kit/Salah/issues/43)). If macOS changes anything else in an
  alert, Salah's log names it.
- Show the banner for an alert that macOS delivers as the Mac wakes, as Salah starts or as the
  clock changes. Salah posted the alert as well while macOS was still delivering it, and macOS
  then showed neither. Salah now leaves it to macOS, and posts it only if macOS hasn't delivered
  it after 30 seconds.
- With the du'a on, Salah keeps working while the system looks for its voice. Until the voice
  was found, the app stood still and Stop did nothing: on Apple TV and Apple Watch as the
  adhan began, on iPhone, iPad and Mac as it ended. Salah now looks for the voice while the
  adhan plays. If it isn't found within ten seconds of the adhan's end, there's no du'a
  ([#101](https://github.com/salah-kit/Salah/issues/101)).
- On iPhone, iPad, Mac and Apple TV, Salah says that the du'a follows only once its voice is
  found. It said so on a device without an Arabic voice too: on iPhone, iPad and Mac for as long
  as the adhan played, on Apple TV until the search for a voice had ended. The Mac also said so
  during a soft tone ([#109](https://github.com/salah-kit/Salah/issues/109)).
- On Apple TV and Apple Watch, Stop no longer waits while the system ends the audio session.

### Pending

- Physical iPhone/iPad sensor, audio-route, locked-delivery and elapsed-time checks
  ([#65](https://github.com/salah-kit/Salah/issues/65)); StandBy sizing remains in
  [#28](https://github.com/salah-kit/Salah/issues/28).
- iOS VoiceOver listening and action review
  ([#17](https://github.com/salah-kit/Salah/issues/17)), and native-speaker review of
  draft iOS translations ([Arabic #18](https://github.com/salah-kit/Salah/issues/18),
  [French #19](https://github.com/salah-kit/Salah/issues/19),
  [Urdu #20](https://github.com/salah-kit/Salah/issues/20),
  [Indonesian #21](https://github.com/salah-kit/Salah/issues/21),
  [Turkish #22](https://github.com/salah-kit/Salah/issues/22),
  [Persian #23](https://github.com/salah-kit/Salah/issues/23),
  [Bengali #24](https://github.com/salah-kit/Salah/issues/24) and
  [Malay #25](https://github.com/salah-kit/Salah/issues/25)).
- iPhone Duo checks on a real device: each pose in the hand, opening and closing on each
  screen, the vertical Dynamic Island and the compass, and the pose journeys a person runs on
  the simulator ([#67](https://github.com/salah-kit/Salah/issues/67)).
- Apple TV checks on a real device: sound through a television, the Siri Remote, the room
  display and the screen saver, and the Top Shelf over time
  ([#69](https://github.com/salah-kit/Salah/issues/69)); VoiceOver on Apple TV
  ([#17](https://github.com/salah-kit/Salah/issues/17)); and native-speaker
  review of the draft tvOS translations, in the language issues above.
- [Remaining work](docs/remaining-work.md) lists every pending check and open bug, by
  platform.

## [1.0.0] - 2026-12-03

Salah's first version in the App Store: for iPhone, iPad and Apple Watch on 3 December 2026
(build 5), and for Mac later that month (build 9). The source releases before it were
published as 1.0.0, 1.1.0, 1.1.1 and 1.1.2. They're now 0.1.0, 0.2.0, 0.2.1 and 0.2.2, on
the same commits.

### Added

- Open the privacy policy during location setup on iPhone and iPad. Read the policy
  and audio licenses on Apple Watch, including before the iPhone sends its settings.
- Alternate built-in adhan recording (`Adhan 2 · Ahmed Khalaf`, CC BY 4.0) alongside the
  regular and Fajr adhan recordings across macOS, iOS, iPadOS, watchOS and tvOS.
- Time Sensitive notification entitlement on macOS (`com.apple.developer.usernotifications.time-sensitive`),
  so that the alert at a prayer's time can break through a Focus when macOS allows it.
- Distinct unreadable-settings recovery banner on iOS and iPadOS with **Try again** and
  **Start over** actions instead of a save-error banner (#72).
- Per-app iOS, iPadOS, watchOS and tvOS Settings language support when Salah's language is
  set to System, mirrored into widgets, controls and Top Shelf (#73).
- An iPhone and iPad app for iOS and iPadOS 26 or later: Today, day and
  week prayer times, Qibla, setup and settings; automatic or manual location;
  fourteen calculation methods and custom angles; per-prayer reminders and a Friday
  override; English and Arabic, light and dark appearance; Home Screen and Lock Screen
  widgets, Live Activities, Dynamic Island and Control Center controls. iOS includes
  licensed regular and Fajr adhan recordings, system sounds, a synthesized tone and
  imported audio, with short notification excerpts, explicit in-app full playback and
  an optional spoken du'a.
- iPhone Duo support. On the outer display, content stays clear of the side bar that holds
  the tabs, Back and Times' calendar. Open on its side, Today, Times, Qibla and Settings each
  show two pages that meet at the fold and don't move when it folds; the week's times split
  between Dhuhr and Asr. Upright, Today and Qibla show their pages above and below the fold,
  and a playing sound's Stop starts the lower page. Live Activities fit the vertical Dynamic
  Island's 28-point circle.
- On first launch on Mac, choose a city by default. Selecting **Current location** and
  clicking **Continue** opens the macOS location prompt directly. Pick **Not Now** to
  skip notification setup.
- Salah's window: Today, an overview with the next prayer, the day's timeline and its
  prayers, and the six settings panes in a sidebar. Open Salah in the dropdown, ⌘, (at
  General), Finder, Spotlight, the Dock icon and a widget's tap open it, or bring it
  forward; it opens on Today the first time, then on the last pane.
- While the window is open, Salah has a Dock icon, a place in ⌘-Tab and its own menus,
  hidden and minimized included. A login launch stays in the menu bar.
- An extra-large desktop widget: the next prayer and its countdown, the day's sun arc,
  and the day's six times.
- A soft tone, a generated sound, for alerts and reminders. No du’a follows it.
- A website at <https://salah-kit.github.io/Salah/>, with a support page and the privacy
  policy.
- An Apple TV app for tvOS 26 or later, available as source: Today, with the next prayer
  beside the day's prayers; a week of times; and Settings, all made for the Siri Remote. A
  room display keeps the day's times on screen and the screen saver off. The adhan plays
  at each prayer while Salah is open, and Stop, Play/Pause or Back ends it. The Top Shelf
  shows the next prayer, today's prayers and the room display. It's built on the iPhone
  app's settings, calculation and city search, and bundles the same CC BY 4.0 recordings;
  each device keeps its own settings. It isn't in the App Store.
- An Apple Watch app for watchOS 26 or later, the iPhone app's companion.
  Three pages the Digital Crown moves through: the next prayer with its countdown
  and the rest of its day; today's prayers; and the Qibla, with the watch's compass. The
  iPhone app sends its preferences to the watch, which keeps its own copy and calculates its
  own times, so it works while the iPhone app is closed or the iPhone is away; until then it
  says to set Salah up on the iPhone. The iPhone's alerts reach the watch as notifications,
  and while Salah is open on the watch the adhan plays at each prayer whose alert is on,
  with Stop. Complications in the circular, rectangular, inline and corner families, and
  the Smart Stack, count down to the next prayer. English and Arabic right to left, with
  the other seven languages drafted. It comes with the iPhone app.

### Changed

- Replaced macOS's seven unconfirmed audio files with the three CC BY 4.0 recordings by
  Ahmed Khalaf and spoken Arabic du'a synthesis across all platforms, migrating saved
  legacy built-in sound selections automatically and crediting audio licenses in macOS's
  About panel.
- Added the macOS export-compliance declaration (`ITSAppUsesNonExemptEncryption = false`)
  and macOS coverage in [docs/privacy.md](docs/privacy.md).
- Replaced device-specific "iPhone" copy in universal iOS/iPadOS Settings screens with
  device-neutral wording.
- Prevented Urdu Nastaliq descenders and oversized Accessibility fonts from clipping inside
  the 20 pt macOS menu-bar approaching capsule (#90).
- Kept iPad onboarding's calculation method button clear of the bottom bar and avoided
  deactivating an inactive iOS audio session (#88, #89).
- The macOS, iOS/iPadOS and tvOS apps share `com.omarkhaled.salah` for one App Store
  record. Watch and extension IDs use that prefix. These are new app identities: source
  installs using the previous IDs keep their old containers and start with fresh settings
  under the new IDs; add the new widgets again. Choose permanent IDs before the first
  TestFlight or App Store build upload.
- Signing Salah with your own team takes two more lines in `Config/Local.xcconfig`:
  `APP_BUNDLE_IDENTIFIER` and `APP_GROUP_IDENTIFIER`, a bundle identifier and an App Group
  of your own. Apple registers each identifier to one team, so only the team that holds
  Salah's own could sign a build before. Every target's bundle identifier follows the
  first, and each app and its extensions read the second. Simulator builds need neither.
- The App Group each app shares with its own extensions is
  `group.com.omarkhaled.salah` on every platform: the widgets on Mac, iPhone
  and iPad, the Top Shelf on Apple TV and the complications on Apple Watch. The Mac,
  Apple TV and Apple Watch apps write what their extensions read there. Preferences from
  the previous App Group are not migrated automatically on any platform.
- The app icon is the design system's: a gold arch and crescent on a burgundy sky, on
  every platform, with dark, tinted and clear versions where the system has them.
- Closing the window, ⌘Q included, keeps Salah running in the menu bar, and the first
  time a note says so. Quit Salah, the power button in the dropdown and the button on
  Today, turns Salah off: it removes the alerts Salah scheduled, so nothing alerts until
  Salah opens again, and quits. Logout, restart and shutdown quit and keep the alerts.
- The dropdown's footer is Silent, Open Salah and Quit Salah. The window replaces the
  Settings window, so Help and About are in its menus.
- New look for the widgets, the dropdown, Today and the status item. The next prayer sits
  on a sky that follows the prayer period you're in: dawn from Fajr, day from sunrise,
  afternoon from Asr, dusk from Maghrib and night from Isha. Widgets count down live to
  the second, the large one shows the progress to the next prayer, and after Isha they
  show tomorrow's times. The status item shows the next prayer's symbol, and a gold
  capsule in the last 15 minutes.
- Settings → Appearance is now Light, Dark or System, for the window, the dropdown and the
  widgets, with a switch to keep the sky neutral instead of following the time of day,
  and a preview of the medium widget. It replaces the widget themes, sizes and colors; a
  custom theme set to always light or always dark carries over.
- Settings → Notifications follows the new look: Sound (mute, the du’a, volume), a prayer
  picker across the pane whose segments show a muted bell when every alert of that prayer
  is off, then At prayer time, Before and After, each with its sound, and System
  notification settings last. Jumu’ah is the picker’s last segment, with a switch for
  different alerts on Friday; with it off, Fridays use Dhuhr’s alerts. Reminder offsets
  read "10 min" beside their stepper. Every prayer's alert reads "Play the adhan", and
  System notification settings opens with a bordered Open… button.
- Settings → General, Location, Calculation, Adjustments and Appearance follow the new
  look too, with the design's spacing and regular-size controls, and gold only on
  switches, the slider and the selected segment; the sidebar's selection is neutral.
  - General: Language is a pop-up ("System (English)") with no search field, and Name and
    Time sit with the menu bar's switches.
  - Location: "Use current location" says it updates when you travel, and the region,
    coordinates and time zone use the language's commas, digits and names.
  - Calculation: "Suggest from location" names its suggestion ("Umm al-Qura for Saudi
    Arabia"), and "Choose automatically" its high-latitude rule. Their pop-ups stay
    enabled, and choosing by hand turns the switch off.
  - Adjustments: the Hijri date offset and each prayer's minutes have steppers, and the
    Ramadan switch says what it does.
- Salah's default place, Makkah, is named in the app's language everywhere, "مكة المكرمة"
  in Arabic, until a location or a chosen city replaces it.
- Salah's Arabic reads as Arabic rather than as translated English, on every platform:
  prayer times are "مواقيت الصلاة", a prayer's time "enters" ("ذكّرني قبل دخول الوقت"), the
  app is named «صلاة» in its own sentences, and switches read "تشغيل" and "إيقاف".
- Document the release process in CONTRIBUTING, and point contributors to the checks that
  need a real Mac or a native speaker, which are open `help wanted` issues.

### Fixed

- The Mac window title follows the selected language immediately. Settings switches with
  descriptions are centered beside both lines of text.
- On Mac, switching between English and Arabic keeps the sidebar and settings controls in place when resizing the window.
- Improve small-text contrast in Mac settings and Today, and keep prayer text and alert
  buttons legible when a schedule row is hovered or pressed.
- VoiceOver reads the dates and location in the menu-bar schedule, names both custom prayer-angle fields,
  and follows language changes in the notification prayer picker. The named Clear search
  button stays available during a city lookup.
- On Mac, finishing the notification step in the welcome window opens Salah without crashing.
- Open Salah at login can now register a fresh Mac installation and reflects changes made
  in Login Items when you return to Salah.
- Mac location lookups now keep the most recent choice when a city lookup or GPS fix arrives late.
- On Mac and Apple TV, location permission warnings clear when access is restored in
  Settings. On Mac, setup can retry an unanswered notification request.
- On Apple TV, choosing a city during setup cancels a pending GPS lookup so it cannot replace the manual choice.
- Starting Salah after setup opens Today on compact iPhones, including after declining
  permissions or returning from Settings to enable notifications. Opening or closing iPhone Duo
  during setup keeps the current step and alert choice. Setup also picks up a permission granted while
  switching displays.
- On Mac, keep the selected city's name when an earlier translation finishes after a
  change of location or language. Allow macOS to ask permission to pause Music for a
  prayer alert.
- Show the Gregorian date in the Gregorian calendar where the region counts in the Islamic
  calendar, such as Saudi Arabia; the date line showed the Hijri date a second time.
- In Ramadan, Qatar's Isha stays 90 minutes after Maghrib, as Qatar's timetables have it.
  The delayed Isha, and its switch, now apply to Umm al-Qura only; before, it moved Qatar's
  Isha to 120 minutes too.
- Appearance set back to System follows macOS again after Light or Dark, in the window,
  the dropdown and the note, which now follows the setting too.
- In Arabic, Urdu and Persian, Salah's window lays out right to left with its panes at full
  width; before, each pane was squeezed by the sidebar's width on both sides.
- Nothing in Salah's window takes the keyboard focus as it opens, so no control shows a
  focus ring.
- The note that Salah keeps running hangs centered under the menu bar item, on a solid
  card.
- Refresh the widget promptly after stopping audio, including when small, medium and
  large widgets are installed together ([#52](https://github.com/salah-kit/Salah/issues/52)).
  Recheck playback after planning a refresh, archive the static Stop face only once, and
  return to the schedule at its exact playback expiry.
- Draw the Appearance widget preview at the desktop size measured on macOS 27.0.1
  ([#28](https://github.com/salah-kit/Salah/issues/28)).
- Keep menu-bar prayer names, times and countdowns readable, including passed prayers and
  Increase Contrast.
- Expose the menu-bar countdown and count-up as read-only accessible text while retaining
  the full duration in the selected language.
- Preserve a scheduled prayer notification while macOS is delivering it, including a
  refresh after the app reports the alert, so it is neither withdrawn nor replaced.
  Queued fallback notifications use the updated language and sound settings.
- Open Settings when a sandboxed app follows a `salah://settings` link.
- Show the banner for an alert the Mac slept through even when Salah's alert timer reports
  it before macOS reports the wake. The adhan played, but the banner was skipped and its
  request removed.
- Fix French, Arabic, Urdu and Bengali wording:
  - French notifications read "C'est l'heure de Asr"; they now say "C'est l'heure : Asr".
  - The Friday section in Settings spelled the prayer "Jumu'ah" in French, unlike its name
    "Joumouah" everywhere else.
  - Arabic reminders wrote "١٠ دقيقة", which doesn't agree with 3 to 10. They now write
    minutes as "١٠ د", as the dropdown does, and the Settings steppers take each number's
    plural: "١٠ دقائق", "٣٠ دقيقة".
  - The Ramadan Isha detail writes its 120 minutes in the language's digits, as the rest of
    the app does.
- Name the time zone's pop-up in Settings → Location for VoiceOver, which read only the zone.
- Name the menu-bar dropdown for VoiceOver in the selected app language
  ([#14](https://github.com/salah-kit/Salah/issues/14)).
- Draw the version line under the Settings sidebar and the menu bar preview's caption in the
  secondary label colour; they had too little contrast.
- Group the Appearance preview's rows for VoiceOver, in a group named "Preview".
- Give the widget's text enough contrast in the widget and the Appearance preview
  ([#35](https://github.com/salah-kit/Salah/issues/35)): text draws in the design system's
  text colors, held to 4.5:1 on every time of day's sky, and passed prayers to 3:1.
- Keep the next prayer prominent in accented and vibrant widgets by using the system's
  text hierarchy and making its name the accent element
  ([#38](https://github.com/salah-kit/Salah/issues/38)).
- Read the count-up after a prayer in each language's word order. On the small widget's
  line, Turkish read "Öğle önce" ("Öğle ago") and Persian put "از" after the name. For
  VoiceOver in the dropdown, English, Indonesian and Malay said "since 5 minutes", Turkish
  "önce", and Persian, Urdu and Bengali put their word on the wrong side of the time.
- A Mac build's widget extension is granted the App Group by its own provisioning profile.
  Xcode could sign it with a team's wildcard profile, which grants no group, and macOS keeps
  a process signed that way out of the group's container, where the widget reads what Salah
  mirrors.

## [0.2.2] - 2026-10-14

### Fixed

- Keep small widget/menu headings and the silent-mode label legible with separate
  text ink while preserving the selected theme's decorative accents.

## [0.2.1] - 2026-10-14

### Fixed

- Keep the widget's Stop action available while a known prayer's audio plays during a
  schedule gap, including polar days with missing later prayer times.
- Give the notification volume slider a localized accessibility name.

## [0.2.0] - 2026-10-14

### Changed

- Use SalahKit 0.4.0 for missing-kind rows, sunrise-aware focus and just-started count-up,
  midnight widget entries and the handled-alert record after a clock reversal. The app no
  longer carries those workarounds; method detection, reminder wording, widget labels and
  the live last-minute timer keep their existing behavior.
- Rows and focus cards use SalahUI's localized short time text. In 24-hour locales this
  includes the locale's leading zero. App-owned notification and compact status text use
  the same Foundation short-time style.

### Fixed

- The Settings sidebar reads the app version from bundle metadata, so it stays aligned
  with the About panel after an update.
- A clock rollback into the engine's early-report window no longer requests an already
  handled alert again, including on later ordinary refreshes. The package retains the
  exclusion; ordinary wake and activation replans keep new early requests pending.

## [0.1.0] - 2026-10-14

Salah's first release, as source. Salah grew out of a 2026 rebuild of Batoul Apps' Guidance
for Mac ([batoulapps/GuidanceMac#8](https://github.com/batoulapps/GuidanceMac/pull/8)), and the
Changed and Removed sections compare it with that rebuild.

### Added

- Salah, a macOS menu-bar app for the five daily prayers:
  - a menu-bar status item with a countdown or the next prayer's time, which turns red
    in the last 15 minutes and green for a 15-minute count-up after the adhan;
  - a dropdown with the day's schedule, the Hijri date, per-prayer alert toggles, silent
    mode and a stop control;
  - small, medium and large desktop and Notification Center widgets, with a stop button;
  - per-prayer alerts with before and after reminders, a Jumu'ah override, built-in or
    custom adhan sounds, volume, a du'a after the adhan and catch-up after sleep;
  - eleven calculation methods plus custom angles, madhab, high-latitude rules,
    per-prayer adjustments, a Hijri offset and a delayed Isha in Ramadan;
  - automatic or manual location, with a manual time zone;
  - five widget themes and a custom theme with contrast guardrails;
  - nine languages (English, Arabic, French, Urdu, Indonesian, Turkish, Persian, Bengali
    and Malay), with right-to-left layouts and local digits.
- Characterization tests and 450 visual baselines of the widget faces and the menu-bar
  dropdown, in English, Arabic and French, light and dark.
- UI tests that drive the real app: its status item, menu-bar dropdown, Settings link
  and About panel, and an alert turned on and off in Settings, which the running app
  replans.
- Real-app tests (`SalahRoundTripTests`, with `SalahStopHarness` standing in for the
  widget extension): the widget's stop round trip, the stop signal alone, an alert
  missed while the app was frozen as during sleep, a reminder missed past its grace,
  and a changed alert setting at the next launch.

### Changed

- Built on [SalahKit](https://github.com/salah-kit/SalahKit) 0.2.0 and
  [SalahTimes](https://github.com/salah-kit/SalahTimes) 0.1.0, through their public API
  only:
  - Prayer times come from SalahCalculation. At Salah's default settings they're the
    same to the minute; with the Muslim World League, Egyptian, Karachi and North
    America methods Dhuhr is a minute earlier (adhan-swift added a minute it doesn't
    document); from about 55° of latitude Asr can differ by a few minutes, and the days
    adhan-swift couldn't calculate near the poles are now partial days that name what's
    missing. SalahKit's `docs/calculation-parity.md` explains every difference.
  - The widget builds its own timelines in the extension, from settings the app mirrors
    into the App Group, so it stays right when Salah isn't running and crosses midnight;
    a timeline that runs out before WidgetKit asks for another shows "Open Salah to
    update" instead of an old countdown, and opening Salah, or waking the Mac, asks for
    a new one. The Stop control shows only while a sound can still be playing.
  - The state comes from SalahCore: before Fajr the small widget shows the time since
    the previous night's Isha, and where the next prayer's time can't be calculated the
    menu bar shows "–" and the widget and dropdown say so, without a countdown. A prayer
    the calculation can't give today keeps its row, with a dash; while today's times
    aren't available at all, the dropdown shows the last known day, marked as such.
  - Alerts are planned by SalahAlerts: requests keep one identifier per prayer and alert,
    so a changed time replaces its request; the next two days' alerts and reminders come
    first, then prayer-time alerts up to two weeks ahead; and every alert, reminders the
    system plan leaves out included, still plays while Salah runs, caught up after sleep.
    A clock set back past an alert doesn't deliver it again.
  - Rows and the focus are SalahUI's `PrayerTimesList` and `NextPrayerView` in Salah's
    own styles; the custom theme's guardrails are SalahUI's `ContrastCheck`.
  - Countdowns use SalahCore's durations: the same in English, Arabic and French;
    Turkish, Indonesian, Malay, Bengali and Urdu now use their languages' standard short
    units.
- The setup face of a widget placed before Salah first runs follows the device's
  language.
- VoiceOver reads the dropdown's countdown in words.
- Custom twilight angles stay within 1 to 30 degrees and per-prayer adjustments within a
  day either way, the range the calculation accepts.
- Rebranded from Guidance: bundle identifiers `io.github.salah-kit.Salah` and
  `io.github.salah-kit.Salah.Widgets`, App Group `group.io.github.salah-kit.Salah`,
  the `salah://` deep link, Salah's notification identifiers, logging subsystem and
  preference keys, and a new app icon drawn from code.
- The Xcode project is generated by XcodeGen from `project.yml`. Signing comes from a
  gitignored `Config/Local.xcconfig`.

### Removed

- adhan-swift, the widget snapshot (`SalahWidgetSnapshot.v1`) and its store, and the
  app's own alert scheduler, state logic, duration formatter and theme contrast math,
  which SalahKit replaces.
- Guidance compatibility: the migration of Guidance's `kBA*` preferences and v2
  settings, the older stored sound and bookmark formats, and the widget snapshot
  Guidance wrote. Salah starts from its own defaults.

[Unreleased]: https://github.com/salah-kit/Salah/compare/1.0.0...HEAD
[1.0.0]: https://github.com/salah-kit/Salah/compare/0.2.2...1.0.0
[0.2.2]: https://github.com/salah-kit/Salah/compare/0.2.1...0.2.2
[0.2.1]: https://github.com/salah-kit/Salah/compare/0.2.0...0.2.1
[0.2.0]: https://github.com/salah-kit/Salah/compare/0.1.0...0.2.0
[0.1.0]: https://github.com/salah-kit/Salah/releases/tag/0.1.0
