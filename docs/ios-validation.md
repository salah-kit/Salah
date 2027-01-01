# iOS verification and remaining validation

The iPhone and iPad app is available as Unreleased source. There is no iOS App Store
listing or signed iOS download yet. Simulator builds need no paid developer membership;
[CONTRIBUTING](../CONTRIBUTING.md#ios-and-ipados) explains how to build and run them.

## Reproducible checks

[`scripts/verify-ios.sh`](../scripts/verify-ios.sh) builds the app and extension, runs
logic and adapter tests, and drives the installed app through XCUITest. The iPhone, iPad
and iPhone Duo CI jobs upload their result bundles. The script keeps each simulator run
separate and uses fresh app installations for permission cases.

- Logic and adapter tests cover calculation and presentation state, preference
  transactions, notification plans, audio bounds, localized text and shared widget and
  activity contracts.
- App journeys cover setup, location and calculation choices, day and week navigation,
  Qibla recovery, independent alert settings, explicit playback and Stop, and preference
  persistence across relaunch. iPad journeys exercise the settings list and detail.
- iPhone Duo journeys check, in English and Arabic, that the outer display's side bar
  holds the tabs, Back and Times' calendar beside the content. The tent and the open
  display's poses need Device Hub, so their journeys run locally
  ([CONTRIBUTING](../CONTRIBUTING.md#ios-and-ipados)). On its side, flat or folded, each
  screen's pages meet at the fold without text or controls in it, in English and Arabic.
  At accessibility text sizes each screen leaves the fold empty too, and Times keeps to
  the first page. Without a location, Today's and Times' recovery keeps to the first page
  and Qibla's to the second, beside its dial. Upright, Today's and Qibla's pages stack at
  the fold, Stop starts Today's lower page, and their recovery stays clear of the fold. Unit
  tests cover the page and week-column arithmetic.
  A rendered test keeps the vertical Dynamic Island's drawn views inside its 28-point circle
  and its trailing view empty; the live progress ring is drawn by the system, in the host.
- Permission journeys use the actual system prompts, including Allow, Don't Allow and
  returning after notification access changes in Settings. Production storage journeys
  use the actual App Group rather than an isolated preferences fixture.
- The alert renewal journey
  ([`scripts/alert-renewal-journey.sh`](../scripts/alert-renewal-journey.sh)) swipes Salah
  away and checks in the system log that the alerts are installed again without opening it:
  by the widget extension after an update, with no widget placed, and by Salah after one of
  the extension's alerts is cleared. Unit tests cover a widget's timeline and the notices'
  button, end an installation at every point and renew the alerts for two months. Run by
  hand in the Shortcuts app on an iOS 27.2 simulator, Salah's action installed the alerts
  again without bringing Salah to the screen; only an iPhone can show that a daily
  automation runs it by itself, because the simulator keeps one but never starts it.

A rendered widget test covers the view it draws. Actual placement and interaction in
Home Screen, Lock Screen, Control Center and Live Activity hosts are separate checks;
source inspection or a preview does not establish that a system host ran an action.
Keep the build's commit and OS version with any reported native-host evidence.

## Pending

- [Physical iPhone/iPad and elapsed-time validation (#65)](https://github.com/salah-kit/Salah/issues/65):
  compass accuracy, audible delivery while locked, physical audio routes and
  interruptions, real system presentation and OS-granted refresh across days.
  [StandBy measurements (#28)](https://github.com/salah-kit/Salah/issues/28) remain in
  the existing design-size issue.
- [Physical iPhone Duo validation (#67)](https://github.com/salah-kit/Salah/issues/67):
  the layouts in the hand in each pose, opening and closing on each screen, the vertical
  Dynamic Island and the compass while open, folded or in the tent.
- [VoiceOver review (#17)](https://github.com/salah-kit/Salah/issues/17): spoken
  wording, navigation order and actions across the app and system surfaces. Automated
  label and structure assertions do not complete this listening review.
- Native-speaker review of draft iOS app, permission and system-surface text. Entries
  remain `needs_review` until reviewed; compiling and rendering them does not approve
  their wording.

| Language | Review issue |
|---|---|
| Arabic | [#18](https://github.com/salah-kit/Salah/issues/18) |
| French | [#19](https://github.com/salah-kit/Salah/issues/19) |
| Urdu | [#20](https://github.com/salah-kit/Salah/issues/20) |
| Indonesian | [#21](https://github.com/salah-kit/Salah/issues/21) |
| Turkish | [#22](https://github.com/salah-kit/Salah/issues/22) |
| Persian | [#23](https://github.com/salah-kit/Salah/issues/23) |
| Bengali | [#24](https://github.com/salah-kit/Salah/issues/24) |
| Malay | [#25](https://github.com/salah-kit/Salah/issues/25) |

## Known limitations

- Scheduled notifications use short sound excerpts. Full adhan playback starts only
  from an explicit action; it is not launched by a scheduled notification. iOS and the
  person's notification, Focus, Silent Mode and Time Sensitive settings determine
  presentation and audibility.
- iOS holds 64 pending notifications for an app. How many days they cover depends on the
  enabled alerts: twelve with prayer times alone, and with reminders before and after every
  prayer seven for the prayer times and about two and a half for the reminders. Opening the
  app, a widget's next timeline, an update of the app, clearing an alert, an automation in
  Shortcuts and background work renew them. iOS decides when widgets and background work run,
  and reports one cleared alert but not Clear All, so there is no promise of indefinite
  delivery without opening the app. When nothing has renewed the alerts and they are about to
  end, a notification offers to renew them, and another one follows a day after the last
  alert.
- With the current location on, Salah finds a new place only while it's open. After a
  journey to a place with another local time, nothing else prolongs the old place's alerts,
  and a notification says so. Salah can't tell such a journey from a time zone that was set
  by hand. Where the local time is the same, the alerts go on, and each names the place it's
  for.
- A device without heading hardware shows the calculated Qibla bearing rather than a
  working compass. Simulator bearing checks do not establish physical sensor accuracy.
- Live Activities, Dynamic Island, Control Center and widget presentation follow the
  device's capabilities and system rules. App and widget settings are shared locally;
  there is no settings sync between iPhone, iPad and Mac.

