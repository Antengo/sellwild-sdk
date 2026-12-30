#!/usr/bin/env bash
# Starts a built iOS sample app in its own simulator and waits until its feed
# says it loaded. The simulator is made for this run and removed after it.
# Usage: release/check/run-sample.sh <SellwildSample.app> <dir for the screenshot and log>
set -euo pipefail
app="$1"
out="$2"
bundle=com.sellwild.sample
runtime="$(xcrun simctl list runtimes -j | node -p "
  JSON.parse(require('fs').readFileSync(0)).runtimes.filter((r) => r.platform === 'iOS' && r.isAvailable).pop().identifier")"
type="$(xcrun simctl list runtimes -j | node -p "
  JSON.parse(require('fs').readFileSync(0)).runtimes.find((r) => r.identifier === '$runtime')
    .supportedDeviceTypes.filter((d) => /^iPhone \d+$/.test(d.name)).pop().identifier")"
sim="$(xcrun simctl create sellwild-release-check "$type" "$runtime")"
trap 'xcrun simctl shutdown "$sim" 2>/dev/null; xcrun simctl delete "$sim"' EXIT
xcrun simctl bootstatus "$sim" -b > /dev/null
xcrun simctl install "$sim" "$app"
xcrun simctl launch --console-pty "$sim" "$bundle" > "$out/app.log" 2>&1 &
# The SDK's debug log says how many listings the feed drew.
for _ in $(seq 60); do
  if grep -qE 'feed rows=[0-9]+ listings=[1-9]' "$out/app.log"; then
    sleep 5
    # Not grep -q: it stops reading early, and pipefail then fails the check.
    xcrun simctl spawn "$sim" launchctl list | grep "$bundle" > /dev/null || { echo "check: the app quit after it loaded" >&2; exit 1; }
    xcrun simctl io "$sim" screenshot "$out/sample.png" > /dev/null 2>&1
    grep -oE 'feed rows=[0-9]+ listings=[0-9]+' "$out/app.log" | tail -1 | sed 's/^/sample app: /'
    exit 0
  fi
  sleep 1
done
echo "check: the sample app loaded no listings in 60 s; its log:" >&2
tail -30 "$out/app.log" >&2
exit 1
