#!/bin/bash
# Prayer alerts renew without anyone opening Salah (CONTRIBUTING.md, iOS and iPadOS), checked
# with the app as it ships on a new iPhone simulator:
#
#   1. notifications are turned on in Salah, Salah is opened again, which installs the alerts,
#      and is swiped away in the app switcher
#   2. other settings are saved, as when Salah ends before it has installed them, and an update
#      is installed. iOS starts the widget extension for that although no Salah widget is
#      placed, and the extension has to install the alerts. Salah itself must not run
#   3. one of the extension's alerts arrives and is cleared, and iOS has to start Salah in the
#      background, which has to install the next alerts
#
# What each process installed is read from the system log, where the count is what iOS confirmed.
#
# Usage: scripts/alert-renewal-journey.sh [derived data path]
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/identity.sh
derived_path="${1:-.derived/alert-renewal}"
results="$derived_path/Results/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$results"

selection="$(xcrun simctl list --json runtimes devicetypes \
  | python3 scripts/select-ios-simulator.py iPhone)"
IFS=$'\t' read -r runtime device_type <<< "$selection"
simulator_id="$(xcrun simctl create "Salah alert renewal journey $$" "$device_type" "$runtime")"
cleanup() {
  xcrun simctl shutdown "$simulator_id" >/dev/null 2>&1 || true
  xcrun simctl delete "$simulator_id"
}
trap cleanup EXIT
xcrun simctl boot "$simulator_id"
xcrun simctl bootstatus "$simulator_id" -b

xcodebuild build-for-testing -jobs 4 -project Salah.xcodeproj -scheme SalahIOSUITests \
  -destination "platform=iOS Simulator,id=$simulator_id" -derivedDataPath "$derived_path" \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM= "${identity[@]}"
app="$derived_path/Build/Products/Debug-iphonesimulator/SalahIOS.app"
xcrun simctl install "$simulator_id" "$app"

# Saves settings where Salah keeps them: reminders before and after every prayer, at a place
# where Dhuhr begins in the given number of minutes.
save_settings() {
  local container
  container="$(xcrun simctl get_app_container "$simulator_id" "$bundle_identifier" "$app_group")"
  python3 - "$container/Library/Application Support/Salah" "$@" <<'PY'
import datetime, json, math, os, sys

folder, minutes, muted = sys.argv[1], float(sys.argv[2]), sys.argv[3] == "muted"
noon = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(minutes=minutes)
turn = 2 * math.pi * (noon.timetuple().tm_yday - 81) / 364
equation = 9.87 * math.sin(2 * turn) - 7.53 * math.cos(turn) - 1.5 * math.sin(turn)
longitude = (720 - equation - noon.hour * 60 - noon.minute - noon.second / 60) / 4
longitude = (longitude + 180) % 360 - 180
offset = round(longitude / 15)
place = {
    "latitude": 21.4225, "longitude": longitude, "name": "Journey",
    "timeZone": "Etc/GMT%+d" % -offset if offset else "Etc/GMT"}
alerts = {
    "atTime": True, "beforeEnabled": True, "beforeMinutes": 30, "afterEnabled": True,
    "afterMinutes": 5, "sound": {"system": {}}, "beforeSound": {"system": {}},
    "afterSound": {"system": {}}}
prayers = ["fajr", "dhuhr", "asr", "maghrib", "isha"]
settings = {
    "location": place, "language": "english", "onboardingCompleted": True, "muteSounds": muted,
    "notifications": {prayer: alerts for prayer in prayers}}
os.makedirs(folder, exist_ok=True)
path = os.path.join(folder, "preferences-v1.json")
with open(path + ".new", "w") as file:
    json.dump({"schemaVersion": 1, "preferences": settings}, file)
os.replace(path + ".new", path)
PY
}

run_step() {
  # TEST_RUNNER_ passes the variable to the test runner without the prefix.
  TEST_RUNNER_SALAH_IOS_ALERT_RENEWAL=1 xcodebuild test-without-building \
    -project Salah.xcodeproj -scheme SalahIOSUITests \
    -destination "platform=iOS Simulator,id=$simulator_id" \
    -only-testing:"SalahIOSUITests/IOSAlertRenewalJourneys/$1" \
    -parallel-testing-enabled NO -collect-test-diagnostics never \
    -derivedDataPath "$derived_path" -resultBundlePath "$results/$1.xcresult" \
    CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM= "${identity[@]}"
}

# What a process has written about the alerts since a moment.
alert_log() {
  xcrun simctl spawn "$simulator_id" log show --style compact --start "$2" \
    --predicate "subsystem == \"$1\" && category == \"alerts\"" 2>/dev/null || true
}

# Waits until a process has installed all the alerts iOS has room for. Three of its 64 places go
# to the notices that come when nothing renews them.
require_installation() {
  for _ in $(seq 1 90); do
    if alert_log "$1" "$2" | tee "$results/$3.log" | grep -q "Installed 61 alerts"; then
      grep "Installed 61 alerts" "$results/$3.log"
      return
    fi
    sleep 2
  done
  echo "$3: $1 installed no alerts." >&2
  exit 1
}

save_settings 120 audible
run_step testTurningNotificationsOn
# Once notifications are first allowed, the iOS 27.0 simulator can turn every alert away until
# it restarts (SalahKit, Alerts within the notification limit).
xcrun simctl shutdown "$simulator_id"
xcrun simctl boot "$simulator_id"
xcrun simctl bootstatus "$simulator_id" -b
run_step testOpeningSalahAndSwipingItAway

# The reminder thirty minutes before Dhuhr arrives six to nine minutes from here, which leaves
# time for the update on a slow Mac.
save_settings 37 muted
started="$(date '+%Y-%m-%d %H:%M:%S')"
# iOS takes a build with another date for an update.
update="$results/Update/SalahIOS.app"
mkdir -p "$results/Update"
cp -R "$app" "$update"
touch "$update" "$update/PlugIns/SalahIOSWidgets.appex"{,/Info.plist}
xcrun simctl install "$simulator_id" "$update"
require_installation "$bundle_identifier.Widgets" "$started" update
if alert_log "$bundle_identifier" "$started" | grep -q "Installed"; then
  echo "update: Salah itself ran." >&2
  exit 1
fi
rm -rf "$results/Update"

started="$(date '+%Y-%m-%d %H:%M:%S')"
run_step testClearingAnAlertStartsSalah
require_installation "$bundle_identifier" "$started" cleared
echo "Alerts were renewed after an update and after a cleared alert, without opening Salah."
