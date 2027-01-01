# Remaining work

What Salah still needs, app by app. CI builds every app, runs the unit tests and drives the
simulator journeys on every change, so nearly everything left needs what CI can't give: real
hardware, days of elapsed time, or a person, such as a VoiceOver user or a native speaker.
Each check and bug links to the issue with its steps and what to record. The open bugs and
follow-ups in each section are code work, and the release tasks are the owner's.

## A plan

Each row needs one kind of equipment, so one sitting can cover it. Most Mac checks take 20 to
30 minutes; [#16] needs a night, and [#65] a few days of ordinary use.

| With | Checks |
|---|---|
| A Mac | [#14] first, then [#11], [#12], [#15], [#16], [#28], [#38], [#43], [#46], [#54], [#64] |
| A Mac that runs macOS 14, 15 or 26, or a MacBook with a notch | [#86] |
| An iPhone and an iPad | [#65], and StandBy in [#28] |
| An iPhone Duo | [#67], with its simulator checks |
| An Apple TV with a television | [#69] |
| An Apple Watch and its iPhone | [#77], and [#27], which a simulator can do too |
| A VoiceOver user | [#17], in each app |
| Native speakers | [#18] to [#25] |

## Mac

### Checks on a real Mac

- [#11]: after the Mac sleeps through a prayer, the adhan plays once on waking within five
  minutes of the prayer, with one banner, and a reminder more than two minutes late is skipped.
- [#12]: setting the clock back doesn't deliver an alert a second time.
- [#15]: the widget on a new user account, before Salah first runs.
- [#16]: the widget moves to the next day overnight while Salah is quit. The first night
  turned over at midnight but showed placeholders in the morning, and a later run stopped
  before midnight, so it needs a full night.
- [#38]: the accented and vibrant rendering fix is on `main`, and the clear and tinted styles
  have been seen on a real desktop. What's left is the widget in vibrant rendering itself, and
  its states beyond the idle one.
- [#43]: with Time Sensitive on, and again after switching it off in System Settings, Salah's
  log counts every scheduled alert as confirmed, and the next refresh adds none of them again.
  The fix is on `main` with regression tests. Only an app with the Time Sensitive entitlement
  can show it.
- [#46]: a refresh just after a prayer's time leaves the alert that macOS is delivering alone.
  The fix is on `main` with regression tests, and a real notification center has to confirm it.
- [#54]: the large desktop widget redraws after Salah quits while the adhan plays.
- [#64]: notification banners show the place under the title, stack by day, keep the title
  with previews hidden, and open Today when clicked.
- [#86]: the menu bar's gold capsule inside the highlight of an open item, on macOS 14, 15 and
  26 and on a notched display. It's measured on macOS 27, on a display without a notch.
- [#14]: run the dropdown's accessibility audit again on a Mac with room for Salah's item.
  Its first run failed on contrast; the contrast fixes for [#40] have landed since, and this
  run decides whether [#40] needs more.

### Open bugs

- [#17]: VoiceOver gets the widgets' running countdown with its seconds ("2:16:00") and stops
  at the "+" of a count-up by itself, and it goes through the medium widget line by line,
  across both columns.
- [#107]: in the dropdown, Today and the menu bar item, VoiceOver says some durations as they
  are by themselves, without the ending they take in a sentence. In Arabic that's two hours or
  two minutes after "in", "before" and "since" ("بعد ساعتان و١٦ دقيقة", "قبل ساعة ودقيقتان",
  "منذ دقيقتان"), and in Urdu one hour with "in" ("گھنٹہ میں"). The words come from SalahKit,
  which can't yet be told where in a sentence they stand ([SalahKit#73]).
- [#28]: the extra-large desktop widget measured 704 × 344 pt, but its faces still draw at
  715 × 342; moving them needs new visual baselines. The banner's Before and After variants
  still need measuring on a Mac.
- [#82]: Xcode signs the UI tests' runner with a team's wildcard provisioning profile, which
  grants no App Group, so the two alert tests would have nothing to read on such a team.

### After 1.0

- [#98]: the Mac welcome asks only for the location and notifications. Add the iPhone's
  choice of what happens at prayer time, its Reminders, Calculation and Ready steps, and
  Back, in the release after 1.0.

### Before a release

The owner's tasks: complete App Store Connect privacy answers, publish Mac App Store build,
and sign and notarize a Developer ID download. Bundled recordings on all platforms now use
the CC BY 4.0 recordings by Ahmed Khalaf ([NOTICE](../NOTICE)).

## iPhone and iPad

### Checks on a device

- [#65], over a few days:
  - Qibla against a known bearing, and on iOS 26 with the device lying flat;
  - setup and the current location with Precise Location off;
  - notifications while locked, with Mute on and off;
  - full adhan playback and the du'a after it, also with the iPhone locked, Stop, a route
    change and an interruption;
  - alerts renewed across days without opening Salah: by an update from the App Store, by a
    widget, by clearing one alert on the iPhone or a paired watch, and by background work,
    with the widget's alerts still Time Sensitive and playing the chosen sounds;
  - Renew Alerts in the notification before the alerts end, on a locked iPhone, after Salah
    was swiped away, and on a paired watch;
  - Salah's action in a daily automation in Shortcuts, while the iPhone is locked and Salah
    was swiped away;
  - widgets, Live Activities and the Dynamic Island at a real prayer boundary.
- [#28]: StandBy's real widget size.
- [#93]: the widget gallery and a newly placed widget, a language change reaching the widgets,
  the Live Activity's bar direction and its return after a swipe, Stop on the first tap, and
  the bar above the tab bar on iOS 26.0. Also, over two days with Lock Screen widgets placed:
  - the ring and the bar fill by themselves, and the widgets are right first thing in the
    morning;
  - on an iPhone with an Always-On display (14 Pro or later), they're as full on the dimmed Lock
    Screen as on the lit one;
  - with Salah in Arabic on an iPhone in English, and the other way round, they fill in the
    direction Salah reads;
  - iOS records no excessive processor use. Its reports are in Settings › Privacy & Security ›
    Analytics & Improvements › Analytics Data, with names that begin with
    `SalahIOSWidgets.cpu_resource`.

### Open bugs

- [#17]: VoiceOver gets the running countdown of the widgets and the Live Activities with its
  seconds ("2:16:00"), not as hours and minutes in words. So do the watch's complications.

### Not built

- A notification when a person whose location Salah follows travels to a place with the same
  local time. iOS can watch the area around the saved place for it
  (`UNLocationNotificationTrigger`), with the permission Salah already asks for. First check
  on an iPhone whether the status bar then shows the location arrow all the time.

### Before a release

The app's App Store Connect record exists. Before distribution, complete App Privacy
answers from [privacy.md](privacy.md), screenshots, distribution builds, and TestFlight.
Widget and watch extensions ship inside the app build and use their own signing
identifiers; they need no separate store records.

## iPhone Duo

- [#67], in the hand: the outer display, the open display on its side and upright, opening
  and closing on each screen, the vertical Dynamic Island with its live progress ring, and
  Qibla in each pose.
- [#67]'s simulator checks, which need a person because XCTest can't choose a pose: the
  pose journeys in Device Hub, a pose change while a screen shows, upright in Arabic and at
  accessibility sizes, and Split View on the inner display.

### Not built

Ideas from the design that the app leaves out, each a feature change: two Salah windows side
by side, the bell sheet for a prayer's alerts, a sky that follows the hinge, and Qibla on the
table.

## Apple TV

- [#69], with a television and a Siri Remote:
  - the adhan through the television, and each way to stop it;
  - leaving Salah during the adhan;
  - the screen saver and sleep, and an hour of the room display;
  - the Top Shelf in light and dark appearance, and after a prayer begins while Salah is
    closed;
  - the clickpad and the touch surface, with Larger Text and Bold Text;
  - the settings after a restart.
- The Apple TV section of [#17]: VoiceOver through setup, Today, the room display, the adhan,
  Week and Settings, in English and Arabic.
- [#74]: a journey for Back on the location alert, and a unit test for the Top Shelf's
  reload at a phase change.

### Before a release

The Apple TV app shares `com.omarkhaled.salah` with the Mac and iPhone/iPad apps so it
can join their App Store record. Apple TV distribution and physical-device checks remain
pending; the initial store release targets iOS and macOS.

## Apple Watch

- [#77], with an Apple Watch and its iPhone:
  - the preferences reaching a newly installed watch app, a change on the iPhone following,
    and the watch keeping its times with the iPhone away;
  - the iPhone's notifications on the watch, and while Salah is open on it;
  - the compass, its location request, and the tap on the wrist when facing the Qibla;
  - the adhan through the watch's speaker and through headphones, with the wrist down;
  - the complications on real faces in each family, full color and tinted, and the Smart
    Stack around a prayer. Their rings and bars fill by themselves, also with the wrist down,
    the corner shows the countdown, also beside a long prayer name, where the watch may leave out
    the seconds, and the times are right in the morning.
- [#27]: the icon in the App Switcher, which needs a person to double-press the Digital
  Crown.
- The Apple Watch section of [#17]: VoiceOver through the pages, the Qibla dial and Stop.

### Before a release

The owner's task: the watch app ships inside the iPhone app, so it's on the iPhone app's App
Store record, and distribution signing covers its bundle identifiers,
`com.omarkhaled.salah.watchkitapp` and its complications'.

## Every app

- [#17]: a VoiceOver user listening through each app.
- Native speakers reviewing the drafted text. String Catalog entries stay `needs_review`
  until then: Arabic [#18], French [#19], Urdu [#20], Indonesian [#21], Turkish [#22],
  Persian [#23], Bengali [#24] and Malay [#25].

[#11]: https://github.com/salah-kit/Salah/issues/11
[#12]: https://github.com/salah-kit/Salah/issues/12
[#14]: https://github.com/salah-kit/Salah/issues/14
[#15]: https://github.com/salah-kit/Salah/issues/15
[#16]: https://github.com/salah-kit/Salah/issues/16
[#17]: https://github.com/salah-kit/Salah/issues/17
[#18]: https://github.com/salah-kit/Salah/issues/18
[#19]: https://github.com/salah-kit/Salah/issues/19
[#20]: https://github.com/salah-kit/Salah/issues/20
[#21]: https://github.com/salah-kit/Salah/issues/21
[#22]: https://github.com/salah-kit/Salah/issues/22
[#23]: https://github.com/salah-kit/Salah/issues/23
[#24]: https://github.com/salah-kit/Salah/issues/24
[#25]: https://github.com/salah-kit/Salah/issues/25
[#27]: https://github.com/salah-kit/Salah/issues/27
[#28]: https://github.com/salah-kit/Salah/issues/28
[#38]: https://github.com/salah-kit/Salah/issues/38
[#40]: https://github.com/salah-kit/Salah/issues/40
[#43]: https://github.com/salah-kit/Salah/issues/43
[#46]: https://github.com/salah-kit/Salah/issues/46
[#54]: https://github.com/salah-kit/Salah/issues/54
[#64]: https://github.com/salah-kit/Salah/issues/64
[#65]: https://github.com/salah-kit/Salah/issues/65
[#67]: https://github.com/salah-kit/Salah/issues/67
[#69]: https://github.com/salah-kit/Salah/issues/69
[#74]: https://github.com/salah-kit/Salah/issues/74
[#77]: https://github.com/salah-kit/Salah/issues/77
[#82]: https://github.com/salah-kit/Salah/issues/82
[#86]: https://github.com/salah-kit/Salah/issues/86
[#93]: https://github.com/salah-kit/Salah/issues/93
[#98]: https://github.com/salah-kit/Salah/issues/98
[#107]: https://github.com/salah-kit/Salah/issues/107
[SalahKit#73]: https://github.com/salah-kit/SalahKit/issues/73
