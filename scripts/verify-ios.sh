#!/bin/bash
# The same unsigned build and simulator journeys run locally and on hosted CI.
#
# Without an argument this runs everything for a family. For the iPhone that ran into the
# 90-minute limit of a CI job, so CI gives it two jobs: "core" runs the family's core journeys,
# and "rest" runs all that "core" doesn't.
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/identity.sh
family="${SALAH_IOS_SIMULATOR_FAMILY:-iPhone}"
part="${1:-all}"
case "$part" in
  all | core | rest) ;;
  *)
    echo "usage: SALAH_IOS_SIMULATOR_FAMILY=iPhone|iPad|Duo verify-ios.sh [core | rest]" >&2
    exit 64
    ;;
esac
derived_path="${SALAH_IOS_DERIVED_DATA:-.derived/ios-$family}"
run_stamp="$(date +%Y%m%d-%H%M%S)-$$"
results="$derived_path/Results/$run_stamp"
mkdir -p "$results"

# Ad-hoc simulator signing never needs an Apple Developer membership. A generic device
# build additionally catches SDK and extension integration that is device-specific.
if [[ "$family" == iPhone && "$part" != core ]]; then
  xcodebuild build -jobs 4 -project Salah.xcodeproj -scheme SalahIOS -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$derived_path" \
    CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= "${identity[@]}"
  test -d "$derived_path/Build/Products/Release-iphoneos/SalahIOS.app/PlugIns/SalahIOSWidgets.appex"
  test -f "$derived_path/Build/Products/Release-iphoneos/SalahIOS.app/NOTICE"
  # The watch app ships inside the iPhone app.
  test -d "$derived_path/Build/Products/Release-iphoneos/SalahIOS.app/Watch/SalahWatch.app"
  # Every bundle carries Salah's identifier and names the App Group its code reads.
  release="$derived_path/Build/Products/Release-iphoneos/SalahIOS.app"
  python3 scripts/check-identity.py "$app_group" \
    "$release=$bundle_identifier" \
    "$release/PlugIns/SalahIOSWidgets.appex=$bundle_identifier.Widgets" \
    "$release/Watch/SalahWatch.app=$bundle_identifier.watchkitapp" \
    "$release/Watch/SalahWatch.app/PlugIns/SalahWatchWidgets.appex=$bundle_identifier.watchkitapp.Widgets"
  app_info="$derived_path/Build/Products/Release-iphoneos/SalahIOS.app/Info.plist"
  icon_name="$(plutil -extract CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName raw \
    -o - "$app_info" 2>/dev/null || plutil -extract CFBundleIconName raw -o - "$app_info")"
  test "$icon_name" = Salah
fi

selection="$(xcrun simctl list --json runtimes devicetypes \
  | python3 scripts/select-ios-simulator.py "$family")"
IFS=$'\t' read -r runtime device_type <<< "$selection"
simulator_id="$(xcrun simctl create "Salah iOS validation $family $$" "$device_type" "$runtime")"
cleanup() {
  xcrun simctl shutdown "$simulator_id" >/dev/null 2>&1 || true
  xcrun simctl delete "$simulator_id"
}
trap cleanup EXIT
xcrun simctl boot "$simulator_id"
xcrun simctl bootstatus "$simulator_id" -b
# "set" would hand this position over once. When another process in the simulator holds the
# location provider by then, setup's request gets nothing and fails (#89). "start" repeats it
# every second instead, moving a centimetre at a time.
xcrun simctl location "$simulator_id" start --speed=0.01 --interval=1 \
  21.4225,39.8262 21.4235,39.8262

# iPhone Duo starts closed, on its outer display, where its journeys run.
case "$family" in
  iPad) core_class=IOSIPadJourneys ;;
  Duo) core_class=IOSDuoJourneys ;;
  *) core_class=IOSCoreJourneys ;;
esac

if [[ "$part" != core ]]; then
  xcodebuild test -jobs 4 -project Salah.xcodeproj -scheme SalahIOS \
    -destination "platform=iOS Simulator,id=$simulator_id" \
    -parallel-testing-enabled NO -derivedDataPath "$derived_path" \
    -resultBundlePath "$results/Unit.xcresult" \
    CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM= "${identity[@]}"
fi

# One build serves all the journeys below.
xcodebuild build-for-testing -jobs 4 -project Salah.xcodeproj -scheme SalahIOSUITests \
  -destination "platform=iOS Simulator,id=$simulator_id" -derivedDataPath "$derived_path" \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM= "${identity[@]}"

# Xcode embeds these simulated entitlements in the simulator executables; their ad-hoc
# code signatures can legitimately have an empty entitlement dictionary. The app and its
# widget extension share the App Group, and name it in the key their code reads.
intermediates="$derived_path/Build/Intermediates.noindex/Salah.build/Debug-iphonesimulator"
cp "$intermediates/SalahIOS.build/SalahIOS.app-Simulated.xcent" "$results/AppEntitlements.plist"
cp "$intermediates/SalahIOSWidgets.build/SalahIOSWidgets.appex-Simulated.xcent" \
  "$results/WidgetsEntitlements.plist"
python3 - "$results/AppEntitlements.plist" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as source:
    entitlements = plistlib.load(source)
if entitlements.get("com.apple.developer.usernotifications.time-sensitive") is not True:
    sys.exit("The built app is missing its Time Sensitive notification entitlement.")
PY
simulator_app="$derived_path/Build/Products/Debug-iphonesimulator/SalahIOS.app"
python3 scripts/check-identity.py "$app_group" \
  "$results/AppEntitlements.plist" "$results/WidgetsEntitlements.plist" \
  "$simulator_app=$bundle_identifier" \
  "$simulator_app/PlugIns/SalahIOSWidgets.appex=$bundle_identifier.Widgets"

# The Settings fallback must search for the installed app, not a retired platform suffix.
ui_test_info="$derived_path/Build/Products/Debug-iphonesimulator/SalahIOSUITests-Runner.app/PlugIns/SalahIOSUITests.xctest/Info.plist"
test "$(plutil -extract AppBundleIdentifier raw -o - "$ui_test_info")" = "$bundle_identifier"

journeys() { # <class or class/test> <name of its result bundle>
  xcodebuild test-without-building -project Salah.xcodeproj -scheme SalahIOSUITests \
    -destination "platform=iOS Simulator,id=$simulator_id" -only-testing:"SalahIOSUITests/$1" \
    -parallel-testing-enabled NO -derivedDataPath "$derived_path" \
    -resultBundlePath "$results/$2.xcresult" "${identity[@]}"
}

if [[ "$part" != rest ]]; then
  journeys "$core_class" Journeys
fi
if [[ "$part" == core ]]; then
  exit 0
fi

# Notification authorization belongs to the installed app, not its preferences.
# Each permission journey must see a genuinely fresh system alert. Reinstall only
# this task's app between cases; never reset permissions on another simulator.
for permission_test in \
  testNotificationDeniedKeepsManualCityAndCompletesSetup \
  testLocationAndNotificationsAllowCompleteSetup \
  testSettingsPermissionGrantSchedulesSavedAlertsImmediately \
  testSilentSetupGoesBackAndAsksWhenAnAlertIsTurnedOn \
  testDeniedNotificationsRecoverFromSystemSettings; do
  xcrun simctl uninstall "$simulator_id" "$bundle_identifier"
  journeys "IOSPermissionJourneys/$permission_test" "$permission_test"
done

# Exercise production composition with its real App Group and no Debug fixture
# or test-preferences overrides, after a fresh install of this task's app.
xcrun simctl uninstall "$simulator_id" "$bundle_identifier"
journeys IOSProductionJourneys Production
