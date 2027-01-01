# iOS app journeys

These XCUITests drive the installed app. Their Debug launch options isolate durable
preferences without replacing city search, calculation, permission requests or navigation.
Every launch uses its own suite; a relaunch retains that suite so a reconstruction has to
read the saved changes. Screenshots are kept as result-bundle attachments.

- `IOSCoreJourneys` covers city search, saved calculation and independent notification
  preferences, global mute, day/week navigation, missing-location recovery, Arabic RTL,
  dark appearance, accessibility text sizes, and explicit prayer playback/stop.
- `IOSIPadJourneys` covers the regular-width layout in landscape and first-run form-sheet
  geometry over the app. Run it on an iPad.
- `IOSDuoJourneys` covers iPhone Duo's outer display: its side bar holds the tabs, Back and
  icon controls beside the content, in English and Arabic. Run it on iPhone Duo, closed.
- `IOSDuoPoseJourneys` covers the poses XCTest can't choose: the tent, and the open display
  on its side and upright, where screens with two pages keep the fold empty. Choose each
  pose in Device Hub first ([CONTRIBUTING](../CONTRIBUTING.md#ios-and-ipados)); each test
  skips unless the simulator is in its pose.
- `IOSProductionJourneys` completes first-run setup and verifies shared-container
  persistence without Debug launch overrides. Run it after a fresh installation.
- `IOSAlertRenewalJourneys` swipes Salah away and clears an alert in Notification Center.
  Its tests skip unless `scripts/alert-renewal-journey.sh` runs them, which prepares the
  simulator for each and checks what was installed.
- `IOSPermissionJourneys` answers the actual SpringBoard alerts and completes onboarding.
  Run each method separately after a fresh app installation, since XCTest cannot reset
  iOS notification authorization. The allow journey needs a simulated location that repeats,
  as [below](#the-simulated-location). Neither journey grants consent through a fixture.

Run the following permission methods independently, reinstalling the app between them:

```text
SalahIOSUITests/IOSPermissionJourneys/testNotificationDeniedKeepsManualCityAndCompletesSetup
SalahIOSUITests/IOSPermissionJourneys/testLocationAndNotificationsAllowCompleteSetup
SalahIOSUITests/IOSPermissionJourneys/testSettingsPermissionGrantSchedulesSavedAlertsImmediately
SalahIOSUITests/IOSPermissionJourneys/testSilentSetupGoesBackAndAsksWhenAnAlertIsTurnedOn
SalahIOSUITests/IOSPermissionJourneys/testDeniedNotificationsRecoverFromSystemSettings
```

The city journeys use Apple's live search and need a network connection. Prayer arithmetic,
notification content/planning, stale results and repository failures are tested below the UI;
these journeys observe the production construction and interaction boundaries instead.

## The simulated location

`simctl location set` hands its position over once. When another process in the simulator holds
the location provider at that moment, Salah's request gets nothing and setup says that it could
not get the location. Repeat the position instead, as `scripts/verify-ios.sh` does:

```sh
xcrun simctl location <simulator id> start --speed=0.01 --interval=1 \
  21.4225,39.8262 21.4235,39.8262
```

## What a red journey means

It should mean that the app is broken, not that the machine is slow. Without CPU to spare, XCTest
can wait nearly two minutes to hear that the app is up and most of a minute for a picture of it,
but it gives up after 60 and 30 seconds. `IOSJourneyLimits` raises both to five minutes. An app that
doesn't launch still fails.

Without a network, or when Apple's search is down, the journeys that look for a city fail too. When
setup or the search finds none, the failure quotes what the page says. When setup stays after
**Start**, the log also says what the app opens when it's started again: Today if setup had been
saved.
