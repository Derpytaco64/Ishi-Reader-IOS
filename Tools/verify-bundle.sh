#!/usr/bin/env bash
# Packaging invariants, checked against a real built .app. Usage: Tools/verify-bundle.sh <path.app>
#
# These are properties of the built bundle rather than app logic, so no unit test can reach them --
# and the failure they guard is silent: a malformed asset catalog does not fail the build. actool
# emits no icon, no warning, and the app ships blank. That shipped once already.
#
# One script called from both workflows rather than a copy in each: `check` and `release` build the
# same bundle in different configurations, and an invariant that only one of them enforces is an
# invariant that stops being true in the artifact people actually install.
set -euo pipefail

APP="${1:?usage: verify-bundle.sh <path to .app>}"
PLIST="$APP/Info.plist"

test -d "$APP"   || { echo "::error::No .app at $APP"; exit 1; }
test -f "$PLIST" || { echo "::error::No Info.plist at $PLIST"; exit 1; }

# The evidence that actool really produced an icon. Note what is NOT the test here:
# CFBundleIconName is set by this project's own Info.plist (see project.yml), because this
# toolchain does not inject it into an explicit plist -- so the key is present whether or not the
# catalog compiled to anything, and asserting it alone proves nothing. The emplaced PNGs and the
# catalog's size are the real signal, and they appear in Debug and Release alike.
ICONS=$(find "$APP" -maxdepth 1 -name 'AppIcon*.png' | wc -l | tr -d ' ')
if [ "$ICONS" -eq 0 ]; then
  echo '::error::No AppIcon*.png in the bundle -- actool produced no app icon. The 1024 entry in AppIcon.appiconset/Contents.json needs "size": "1024x1024".'
  exit 1
fi

# A catalog carrying the 1024x1024 icon is ~1.1MB; without it, ~18KB. The threshold only has to
# tell those two apart.
SIZE=$(stat -f%z "$APP/Assets.car")
if [ "$SIZE" -lt 200000 ]; then
  echo "::error::Assets.car is only ${SIZE} bytes -- too small to hold the app icon"
  exit 1
fi

# Still asserted, one rung down: iOS loads the icon out of Assets.car by this name, and losing the
# key from project.yml would be invisible until an install showed a blank home-screen tile.
plutil -extract CFBundleIconName raw "$PLIST" >/dev/null 2>&1 \
  || { echo "::error::CFBundleIconName missing -- iOS looks the icon up in Assets.car by that name"; exit 1; }
echo "app icon present (${ICONS} AppIcon png, ${SIZE} byte Assets.car)"

# xml1 rather than raw: raw is unpredictable for nested keys and arrays.
plutil -extract NSAppTransportSecurity.NSAllowsArbitraryLoads xml1 -o - "$PLIST" | grep -q '<true/>' \
  || { echo "::error::ATS arbitrary loads not set -- the app cannot reach plain-HTTP LAN servers"; exit 1; }
plutil -extract UIBackgroundModes xml1 -o - "$PLIST" | grep -q '<string>audio</string>' \
  || { echo "::error::Background audio missing -- audiobook playback would stop on lock"; exit 1; }
echo "ATS and background audio declared"
