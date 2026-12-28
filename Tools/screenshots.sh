#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/Screenshots"
derived="$PWD/build/Simulator"
mkdir -p "$out"
device="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
phones = [d for runtime,devs in sorted(devices.items(), reverse=True)
          if ".iOS-26-" in runtime for d in devs if d["name"].startswith("iPhone")]
if not phones: sys.exit("No iOS 26 iPhone simulator installed")
phone = next((p for p in phones if p["name"] in ("iPhone 17 Pro", "iPhone 16 Pro")), phones[0])
print(phone["name"], file=sys.stderr)
print(phone["udid"])
')"
xcrun simctl bootstatus "$device" -b > "$PWD/build/boot.log" &
boot=$!
xcodebuild -project LunaStore.xcodeproj -scheme LunaStore -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" \
  ARCHS=arm64 EXCLUDED_ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- build
wait "$boot"
app="$derived/Build/Products/Debug-iphonesimulator/LunaStore.app"
bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
xcrun simctl install "$device" "$app"
data="$(xcrun simctl get_app_container "$device" "$bundle" data)"
capture() {
  local name="$1" tab="$2" mode="$3" onboarded="YES"
  if [[ "$tab" == "welcome" ]]; then onboarded="NO"; fi
  xcrun simctl ui "$device" appearance "$mode"
  SIMCTL_CHILD_LUNA_TAB="$tab" xcrun simctl launch --terminate-running-process "$device" "$bundle" \
    -AppleLanguages '(fr)' -AppleLocale fr_FR -onboarded "$onboarded"
  if [[ "$tab" =~ ^[0-9]$ ]]; then
    local marker="$data/tmp/tab-$tab.ready"
    for i in {1..60}; do
      if [[ -f "$marker" ]]; then break; fi
      sleep 1
    done
    if [[ ! -f "$marker" ]]; then
      xcrun simctl io "$device" screenshot "$out/error.png"
      xcrun simctl spawn "$device" log show --last 1m --predicate 'process == "LunaStore"' | tail -100
      exit 1
    fi
    echo "$name · catalog size and sync timestamps: $(cat "$marker")"
  fi
  if [[ "$tab" =~ ^[0-9]$ ]]; then sleep 5; else sleep 12; fi
  xcrun simctl io "$device" screenshot "$out/$name.png"
}
capture 01-bienvenue welcome light
capture 02-accueil 0 light
capture 03-sources 2 light
python3 - "$data/tmp" <<'PY'
import pathlib, sys, time
folder = pathlib.Path(sys.argv[1])
def summary(index):
    return list(map(int, (folder / f"tab-{index}.ready").read_text().split()))
first, second = summary(0), summary(2)
if first != second or len(second) != 3 or second[0] < 2:
    sys.exit("The two source records did not survive relaunch")
if not all(-60 <= time.time() - stamp < 900 for stamp in second[1:]):
    sys.exit("Unexpected catalog sync timestamp after relaunch")
print("Verified persisted source dates after relaunch")
PY
capture 04-mes-apps 1 light
capture 05-reglages settings light
capture 15-apps 4 light
capture 16-recherche 5 light
capture 06-configuration setup light
capture 07-fiche detail light
capture 08-ajouter-source add light
capture 09-aide help light
capture 10-avance advanced light
capture 11-historique history light
capture 14-apps-et-certificats phone light
capture 12-accueil-sombre 0 dark
capture 13-mes-apps-sombre 1 dark
