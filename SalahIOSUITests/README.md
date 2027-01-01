# iOS app journeys

These XCUITests drive the installed app. Their Debug launch options isolate durable
preferences without replacing city search, calculation, permission requests or navigation.
Every launch uses its own suite; a relaunch retains that suite so a reconstruction has to
read the saved changes. Screenshots are kept as result-bundle attachments.

- `IOSCoreJourneys` covers city search, saved calculation and independent notification
  preferences, global mute, day/week navigation, missing-location recovery, the minus of an
  earlier prayer and date in words for VoiceOver, Arabic RTL, dark appearance, accessibility
  text sizes, and explicit prayer playback/stop.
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
  iOS notification authorization. The allow journey brings its own simulated location: XCTest
  clears one that was set before, for example with `simctl location`, whenever a test run ends.
  Neither journey grants consent through a fixture.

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

## What a red journey means

It should mean that the app is broken, not that the machine is slow. Without CPU to spare, XCTest
can wait nearly two minutes to hear that the app is up, most of a minute for a picture of it and
three minutes for an answer about what it shows. It gives up after 60, 30 and three times 30
seconds. `IOSJourneyLimits` raises the first two to five minutes and the last to three times two. An
app that doesn't launch or never answers still fails.

Settings drops a touch while a page is still sliding in, and XCTest can call it idle by then. So
where a tap in Settings or on a system alert has no effect within ten seconds, the permission
journeys repeat it, twice at most. In Salah they never do: a tap without effect there is a failure.

Without a network, or when Apple's search is down, the journeys that look for a city fail too. A
single search sometimes fails as well. When the page says that it could not search cities, the
journey presses **Try again**, once per search, and the log says so. When setup or the search finds
no city, the failure quotes what the page says. When setup stays after **Start**, the log also says
what the app opens when it's started again: Today if setup had been saved.
