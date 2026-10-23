#!/bin/bash
set -euo pipefail

# Publish changed sources; otherwise refresh daily. launchd serializes executions.
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE="$PROJECT_ROOT/dist/mobile-renewal"
APP="$PROJECT_ROOT/dist/derived-data-iphone-install/Build/Products/Debug-iphoneos/Bjorn Mobile.app"
DEVICE=00008120-000425AE2212601E
mkdir -p "$STATE"
now=$(date +%s)
last=0
if [ -f "$STATE/last-install" ]; then read -r last < "$STATE/last-install"; fi
source_hash=$(find -s "$PROJECT_ROOT/ios/Bjorn Client/Bjorn Client" \
  "$PROJECT_ROOT/ios/Bjorn Share" \
  "$PROJECT_ROOT/ios/refresh-mobile.sh" \
  "$PROJECT_ROOT/ios/Bjorn Client/Bjorn Client.xcodeproj/project.pbxproj" \
  "$PROJECT_ROOT/ios/Bjorn Client/Bjorn Client.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" \
  -type f ! -name '.DS_Store' -print0 | xargs -0 shasum -a 256 | shasum -a 256 | awk '{print $1}')
commit=$(git -C "$PROJECT_ROOT" rev-parse --short HEAD)
version=$(cat "$PROJECT_ROOT/distribution/version.txt")
build=$(git -C "$PROJECT_ROOT" rev-list --count HEAD)
source_hash="$source_hash:$commit"
published_hash=""
if [ -f "$STATE/last-source" ]; then read -r published_hash < "$STATE/last-source"; fi
if [ "$source_hash" = "$published_hash" ] && (( now - last < 86400 )) && [ "${1:-}" != "--force" ]; then exit 0; fi
exec >> "$STATE/refresh.log" 2>&1
echo "$(date -u): checking paired iPhone"
xcrun devicectl --timeout 30 device info details --device "$DEVICE" > "$STATE/device.log"
xcodebuild -project "$PROJECT_ROOT/ios/Bjorn Client/Bjorn Client.xcodeproj" \
  -scheme 'Bjorn Mobile' -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath "$PROJECT_ROOT/dist/derived-data-iphone-install" \
  BJORN_COMMIT="$commit" MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" -allowProvisioningUpdates build > "$STATE/build.log" 2>&1

# Xcode may reuse valid profiles instead of resetting their seven-day lifetime.
for bundle in "$APP" "$APP/PlugIns/Bjorn Share.appex"; do
  expiry=$(security cms -D -i "$bundle/embedded.mobileprovision" | plutil -extract ExpirationDate raw -)
  expires=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$expiry" +%s)
  echo "Profile: $bundle; expires $expiry"
  if (( expires - now < 86400 )); then
    echo 'ERROR: Xcode did not provide a profile with at least one day remaining.'
    exit 1
  fi
done
xcrun devicectl --timeout 90 device install app --device "$DEVICE" "$APP" > "$STATE/install.log" 2>&1
date +%s > "$STATE/last-install"
printf '%s\n' "$source_hash" > "$STATE/last-source"
echo "$(date -u): installed in place; app data preserved"
