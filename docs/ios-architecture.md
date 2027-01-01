# iOS architecture

The iPhone and iPad app and its system surfaces use SalahKit's released public APIs.
Prayer calculation and schedule semantics stay in the packages; iOS owns preferences,
navigation, native services, presentation and persistence. The macOS app keeps its own
composition and feature implementation.

## Responsibilities

| Layer | Responsibility |
|---|---|
| [`SalahIOS/App`](../SalahIOS/App) | Constructs the store and platform services, connects their callbacks, handles scene activation and time changes, and owns tab navigation and background refresh. |
| [`IOSAppStore`](../SalahIOS/Domain/IOSAppStore.swift) | Owns observable application state, onboarding, selected date, settings navigation, preference edits, derived prayer schedules, Qibla geometry and deep-link routing. It depends on the preferences repository contract. |
| [`IOSPreferences`](../SalahIOSShared/IOSPreferences.swift) | Defines app-owned choices, defaults, validation bounds and the derived `SalahSettings` mirror. It has no view or system-permission dependency. |
| [`SalahIOS/Data`](../SalahIOS/Data) | Adapts storage, Core Location, MapKit, UserNotifications, audio and ActivityKit to the app. Permissions and device capability stay here. |
| [`SalahIOS/DesignSystem`](../SalahIOS/DesignSystem) | Provides semantic color, typography, sky, prayer-row, hero, card and recovery components. Feature views supply state and actions. |
| [`SalahIOS/Features`](../SalahIOS/Features) | Presents Today, Times, Qibla, setup and settings. Features read the store and request actions from the services supplied by the app's composition root. |
| [`SalahIOSShared`](../SalahIOSShared) | Contains preferences, transactional shared storage, localization, alert installation, intent and Live Activity contracts used by both iOS processes. |
| [`SalahIOSWidgets`](../SalahIOSWidgets) | Builds Home Screen and Lock Screen timelines, Live Activity and Dynamic Island presentations, and Control Center controls. It derives times from mirrored settings rather than requiring a running app, and renews the alerts. |

Portable models in [`Shared`](../Shared) provide the prayer source, display state,
settings mirror, timeline and palette. The iOS targets select these files explicitly;
macOS-only widget faces and app lifecycle code are not part of the iOS app.

## Preferences and prayer state

[`IOSPreferencesRepository`](../SalahIOS/Data/IOSPreferencesRepository.swift) is the
store's persistence boundary. Production storage is a versioned JSON file in the App
Group, owned by
[`IOSSharedPreferencesStore`](../SalahIOSShared/IOSSharedPreferencesStore.swift).
A file lock covers read, modification and write across processes; atomic replacement
protects readers. A newer schema is rejected rather than overwritten. The app merges
the fields the person edited into a fresh snapshot, preserving unrelated changes from
a Control Center intent. Failed saves keep active edits visible and surface an error.

A new installation has no location. Until a location fix or city is selected, the app
has no schedule mirror and widgets show setup. A complete location includes coordinates
and a time zone; prayer dates and displayed times use that zone. Choosing a city stops
automatic location following. City searches cancel previous requests and reject stale
responses before publishing results.

The preferences produce `CalculationSettings`, then a `SalahSettings` mirror and its
schedule. `SalahDisplay` supplies next-prayer, just-started, missing-time and tomorrow
semantics to the app and widgets. Sunrise is an optional event with an alert, rather
than a prayer that starts an approach or count-up period. Calculation stays offline.
Apple services resolve current location and city searches; Salah has no account,
analytics or sync service between devices.

## Notifications and audio

[`IOSAlertInstaller`](../SalahIOSShared/IOSAlertInstaller.swift) uses SalahAlerts to
install the alerts. iOS holds 64 requests for an app; other notifications keep their
places, two or three go to the notices below, and alerts fill the rest. A week of the
alerts at the prayer times themselves comes first, and then the nearest others. Up to
eight alerts a day, no enabled alert is left out while a later one is installed, so all of
them last equally long: twelve days with prayer times alone. With more, the reminders end
sooner: after about two and a half days with one before and one after every prayer.
Settings shows both dates then. Sunrise is no prayer, so its own alert counts with the
reminders. Requests use the app's namespace and stable prayer identities.
Replanning replaces owned requests without withdrawing unrelated notifications; request
read-back reports installation, rather than claiming delivery or audible playback.
[`IOSNotificationService`](../SalahIOS/Data/Notifications/IOSNotificationService.swift)
owns permission, presentation and responses in the app.

At-time, before and after slots have independent enablement, offsets and sound choices.
Jumu'ah inherits Dhuhr unless its Friday override is enabled. Mute silences sounds while
retaining alerts. Launch, activation, location, preference and time-zone changes replan
the schedule.

Nobody has to open Salah for the next alerts. iOS runs Salah in several ways, and each
one renews them:

- iOS runs the widget extension for a widget's next timeline and also, without any Salah
  widget, after an update of the app.
  [`IOSAlertRenewal`](../SalahIOSShared/IOSAlertRenewal.swift) renews the alerts once one
  has arrived, which leaves its place free, when the person has begun or ended a journey,
  and when the alerts are for other settings than the saved ones: the extension finishes at
  its next start what the app couldn't. iOS suspends an extension as soon as it has
  delivered its timeline, so the renewal asks for the time to finish.
- Clearing one alert starts the app in the background, even after it was swiped away in
  the app switcher. iOS doesn't report Clear All. Every installation registers the
  notification category that asks for this, so it works after an update nobody has opened.
- [`IOSBackgroundWork`](../SalahIOS/App/IOSBackgroundWork.swift) asks iOS for a refresh
  and a processing task. iOS determines whether and when they run.
- A daily automation in Shortcuts can run
  [`IOSRenewAlertsIntent`](../SalahIOS/App/IOSRenewAlertsIntent.swift), which needs neither a
  widget nor Background App Refresh.
- Any other background start, such as a control or the watch's request.

One case needs the person: Salah follows their location, and the device now keeps another
time than the saved place. Only opening Salah finds where they are, so nothing else prolongs
the alerts of the place they left. Changed settings still reach the ones iOS holds. The first
renewal that finds the other time tells them whose alerts they still get (`IOSTripNotice`),
at night without a sound. It's said once in each time zone of a journey. Near a border, a
phone can take its time from the other side's network several times a day, so a new journey
begins only after a week at home. While Salah is open, it looks for the new place itself, so
nothing tells them then, nor when Salah starts and doesn't know yet whether it's for the
screen. If it found no place, they hear it a day later. A journey to a place with the same
time goes unnoticed; every alert names the place it's for.

[`IOSLastCall`](../SalahIOSShared/IOSAlertInstaller.swift) is the last resort:
notifications that ask the person to renew the alerts. One comes at least three hours before
the first alert that isn't installed, the other a day after the last one, for somebody who
missed it. Where the reminders end a day or more before the prayer times' own alerts, one
more comes before those end. All keep between nine in the morning and nine in the evening on
the clock the device keeps when they're set. Their button renews the alerts in the
background, also from a paired watch, so not even then does anybody have to open Salah.
After a journey it can't help, and they ask for Salah to be opened instead. Each renewal
moves them, so at the saved place they arrive only when nothing renewed the alerts in all
that time. They're put right before the first alert of an installation changes, so alerts
don't end without a word when iOS or the person ends Salah halfway. iOS can also suspend an
installation for days. Once an alert is due that its plan leaves out, it leaves the notices
as they are, because those from before are still true, and starts over with the alerts from
then on.

SalahKit's [RFC 0003](https://github.com/salah-kit/SalahKit/blob/main/docs/rfcs/0003-alerts.md)
(§4.5) lets one process write a namespace, because two could install different plans.
Here the plan follows from the saved settings, the sounds the app has prepared and the
time alone, so both processes install the same one. The app publishes the names of its
sounds for the extension, which can't look into the app's folder. The extension looks at the
saved settings before every change it makes, and changes nothing once they're no longer the
ones it started with: the app installs the new ones itself. It removes only what was there
when it began or what it added, because an open Salah can be adding other alerts. The notice
after the last alert waits longest, so each installation leaves a record with it
(`IOSAlertRecord`): the settings its alerts belong to, how many there were, when the first
notice comes, and what the person has heard on a journey. From that, the extension can tell
whether there's anything to do.

At-time content requests Time Sensitive presentation. The app target's entitlement is
generated from [`project.yml`](../project.yml); the widget target does not request it.

[`IOSAudioFiles`](../SalahIOS/Data/Audio/IOSAudioFiles.swift) copies imported recordings
into managed local storage and prepares a PCM CAF notification excerpt of at most
twenty-nine seconds. It also prepares excerpts from the bundled regular and Fajr adhan
recordings. These two recordings are licensed under CC BY 4.0; [NOTICE](../NOTICE)
records their sources and terms. The same notice is copied into the app for offline
Audio credits. The other built-in choices are the system sound, a synthesized soft tone
and no sound.
Original recordings can be at most thirty minutes long. Import rejects longer files
before copying, and playback checks the same limit again for previously stored files.
Accepted recordings play intact. The optional spoken du'a has a two-minute deadline,
and the shared playback contract covers the full session for at most thirty-two
minutes, preserving external Stop throughout that window.
The system holds up whoever asks it for the du'a's voice until it has found one, which has
taken minutes on a simulator. So
[`SpeechVoice`](../SalahIOS/Data/Audio/SpeechVoice.swift), which all four apps use, asks on a
thread of its own while the recording plays. When the recording ends first, the playback
stays silent until the voice is found, for ten seconds at most, and then ends without the
du'a. iOS may suspend an app that plays nothing in the background, so the iPhone app asks
for background time during that silence. Nothing but `SpeechVoice` may ask the system for a
voice; [a script](../scripts/test_speech_voice_lookup.py) checks that in CI.
Until the voice is found, nobody knows whether the du'a follows. So a screen announces it only
when the playback's `hasQueuedDua` says so, never because the du'a is on in Settings.
[`IOSAudioService`](../SalahIOS/Data/Audio/IOSAudioService.swift) starts full playback
only from an explicit action, manages audio interruptions and remote Stop, and may
speak the optional du'a after a built-in or imported adhan. Previews stop in the background;
explicit full playback uses the audio background mode. A scheduled notification never
starts full playback.

## Widgets, controls and Live Activities

The app publishes the settings mirror and bounded playback state into the App Group.
The widget extension computes its own schedule and timeline. Setup, missing times and
expired timelines have explicit recovery presentations; an expired entry does not keep
counting toward an old prayer. Widget links route into the appropriate app destination.

Every size is one widget kind, so iOS reloads all the placed ones together. It draws each entry
of each size several times, for light and dark, tinted and dimmed, before it shows the first,
and it records an extension that keeps a processor busy for too long. So an entry has to earn
its place. Countdowns, rings and bars are timers that the system runs without one. What's left
is planned by [`SalahWidgetTimeline.Cadence`](../Shared/SalahWidgetTimeline.swift), one for each
kind of face:

- **The detailed part** has an entry wherever the face changes, until the second event from now
  has begun and settled into the next countdown. The iPad's extra-large face draws the sun at one
  moment, so it also gets an entry at least every half hour by day, and its detailed part ends
  earlier when only the tail's entries are left.
- **The tail** has one entry for each event after that, and for each new day where the face lists
  one. It keeps the prayer, its time, the countdown and the list right when iOS reloads late, as it
  can at night. It leaves out the approach, the count-up and the sun's steps.

The extension asks for the next timeline where the tail begins: three or four times a day, and about
five times for the extra-large face. From there the tail lasts at least nine hours. When that's at
five in the afternoon or later, it lasts until nine in the morning, because iOS can be hours late
and then reload nothing all night. Where it would be shorter, as after a setting changed on a summer
afternoon, the detailed part ends after the first event instead of the second, or with the count-up
that was running. In the far north, where several events can follow each other within a few hours, a
tail can still be shorter.

Where the schedule stops knowing the next event, as in a London June without an adjustment for high
latitudes, the detailed part ends too. Until it knows one again, a face has nothing to show that
changes, so those hours take no entries but one at midnight, and no reload.

[`WidgetReloadCostTests`](../SalahIOSTests/WidgetReloadCostTests.swift) multiplies the entries by
how often iOS 27 drew them, and fails when a reload outgrows its budget. It also plans days through
a year in Cairo, London and Jakarta, with reloads on time and with none from nine in the evening to
nine in the morning, and fails when a face is wrong, has run out or reloads too often. Extra reloads
at any hour and right after a prayer began are followed by such a night too, in places where the sun
sets late, and with every reload four hours late.

In the iPhone simulator, on a Mac's slow cores, one reload of all six iPhone sizes takes 7 seconds of
processor time when the Home Screen is tinted and the phone was just locked, and 10 with Salah in
another language than the device. In 1.0.0 an ordinary reload took 30 seconds, 17 of them within 20,
and iOS's reports name 16 within 20 as the limit.

The worst case found is a restart. iOS then reloads every size twice in a row, the second time with
the Lock Screen's sizes in two looks. Fast cores do that in 8 seconds, but slow ones would need
about 20. So [`IOSWidgetPace`](../SalahIOSWidgets/IOSWidgetPace.swift) lets a size wait until the
last 20 seconds have room for one more like the dearest of the last minute. A reload asks for one
size after the other, and iOS shows it once all of them are drawn. So no size waits earlier than it
has to: an ordinary reload never waits, and after a restart the waits fall into the second reload,
which brings the same faces again. One exception is left. With Salah in another language than the
device, a tinted Home Screen, all six sizes and cores as slow as an iPhone 13's efficiency cores, a
changed setting can show up to 9 seconds later.
[`WidgetPaceTests`](../SalahIOSTests/WidgetPaceTests.swift) run such reloads in every order of the
sizes, on fast cores and on ones half as fast as an iPhone 13's slow ones. They fail when iOS would
record one, or when one takes longer than it did in 1.0.0.

Salah's language can differ from the device's. Its words, times and dates are written out before
they reach a face. [`WidgetLanguage`](../SalahIOSWidgets/WidgetLanguage.swift) sets the direction,
and the locale for what's left: the running countdown and VoiceOver. It keeps the device's locale
wherever that writes a countdown the same way. With any other one, SwiftUI reads names of its own,
such as a text color's for VoiceOver, from disk again for every text, which was nearly half of a
reload's cost. Where the two languages differ, `writtenOut()` still keeps the device's locale for
text that's drawn but never read, because its element has a label. The system fills a running bar in
the device's direction, so a face mirrors it where Salah reads the other way.
[`WidgetLanguageTests`](../SalahIOSTests/WidgetLanguageTests.swift) draw each face in each language
on devices set to others.

[`IOSWidgetPublisher`](../SalahIOS/Data/Widgets/IOSWidgetPublisher.swift) asks for a reload only
when something a face shows has changed, or when a size has run out of entries. No face shows an
alert. A place counts by its name, its time zone and the times of today and the next two days, so a
move that changes none of them reloads nothing. A size that has run out can only ask the person to
open Salah. So the app looks for one when it's opened, and only then: iOS can turn down a reload
that the app asks for in the background, and the size would go on asking. Coming back from
Notification Center, Control Center or a system alert counts as an opening as well, because the
widgets can have been in sight. Each size notes when its last two timelines end, because a reload
that iOS stops leaves the one before on the screen. For the same reason the next opening asks once
more. Changes within a second go out together, and the app keeps itself running until they have.
While Salah is open it covers the widgets, so it publishes at most every 20 seconds, and at once
when it leaves the foreground. Only the Home Screen's faces show a playing recording and its Stop;
the Lock Screen's keep the schedule.

[`IOSActivityCoordinator`](../SalahIOS/Data/Activities/IOSActivityCoordinator.swift)
starts relevant prayer Live Activities while the app is foregrounded. Activity content
contains its own validity deadline. iOS suspends the app in the background, so past that
deadline the activity shows what stays true without an update: the place, the prayer and
its time, with a count-up from that time that the system keeps running when the prayer
has begun. The app ends a passed prayer's activity when it next runs, in the foreground
or on a background refresh that can read the preferences. A dismissed prayer is not
immediately recreated. Playing state requires an
actual user-started playback session. Compact presentations show status; Stop is an
interactive action in the presentations that support it.

Control Center mute changes use the canonical preferences transaction and refresh the
notification plan in the app process. Stop clears shared playback and signals the
running audio owner. The shared contracts define these actions; the extension does not
construct the app's views or own its audio player.

## iPhone Duo

iPhone Duo has two displays. Closed, its outer display has a vertical bar along one long
edge. The system moves the tab bar, Back and icon toolbar items, such as Times' calendar,
into it. Beside the bar, Salah's screens use the system's container margins rather than
the design system's 16 points.

Open, the inner display has a fold.
[`IOSDisplayGeometryReader`](../SalahIOS/DesignSystem/IOSDisplayGeometry.swift) reads the
hinge's division region, including it while it's inactive, so a flat and a folded device
report the same 40-point region. [`IOSFoldLayout`](../SalahIOS/DesignSystem/IOSFoldLayout.swift)
divides a screen into the pages on either side of it. On its side:

- Today shows the next prayer on one page and the day's prayers on the other.
- Times shows the date on one page and the day or week choice on the other. The week
  table's columns leave the fold between Dhuhr and Asr. At accessibility text sizes Times
  keeps to the first page, and without a location its recovery does.
- Qibla shows the dial beside its facts.
- Settings shows the list beside the selected pane.

In right-to-left languages the first page is the one beside the bar. Upright, Today and
Qibla put their pages above and below the fold, and while a prayer sound plays Today's
lower page starts with Stop; Times and Settings scroll through the fold as on a taller
display. Folding or unfolding moves nothing. The system's split containers meet the fold only while
it's folded, so these screens lay out around the region themselves. Live Activities read
`isDynamicIslandLimitedInWidth` and draw one 28-point view in the vertical Dynamic Island,
leaving the trailing view empty.

## Presentation and verification boundaries

Semantic assets in [`SalahIOS/Assets.xcassets`](../SalahIOS/Assets.xcassets) and
[`IOSTheme`](../SalahIOS/DesignSystem/IOSTheme.swift) keep light, dark, contrast and prayer
phase styling out of feature logic. Native navigation and controls provide the platform
behavior. Localized app and extension copy comes from the iOS String Catalogs and
[`IOSL10n`](../SalahIOSShared/IOSLocalization.swift); selected-language locale and layout
direction are applied at the view root.

[`SalahIOSTests`](../SalahIOSTests) exercises logic and adapter contracts in a non-hosted
simulator bundle. [`SalahIOSUITests`](../SalahIOSUITests) drives the constructed app,
including persistence across relaunch, phone and tablet navigation, iPhone Duo's displays,
Arabic layout and real permission alerts. Each permission case requires a fresh app installation.
[CONTRIBUTING.md](../CONTRIBUTING.md#ios-and-ipados) defines the build and journey commands.
These source boundaries describe what the tests target; a passing run does not establish
physical compass accuracy, eventual background scheduling or App Store availability.
The [iOS validation notes](ios-validation.md) describe the reproducible checks,
remaining contributor reviews and system limitations.
