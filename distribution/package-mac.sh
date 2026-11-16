#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
CACHE="$ROOT/dist/distribution-cache.noindex"
OUTPUT="$ROOT/dist/installers"
COMMIT=$(git rev-parse --short HEAD)
VERSION=$(cat distribution/version.txt)
BUILD=$(git rev-list --count HEAD)
SIGNING_IDENTITY='Developer ID Application: Anderson Dantas (5CPG4K9HB5)'
if ! security find-identity -v -p codesigning | /usr/bin/grep -Fq "\"$SIGNING_IDENTITY\""; then
  echo "Certificado Developer ID do Bjorn ausente. Restaure-o no Keychain; não gere uma assinatura ad-hoc." >&2
  exit 1
fi
sign_with_timestamp() {
  local attempt
  for attempt in 1 2 3; do
    if codesign --force --timestamp --options runtime --sign "$SIGNING_IDENTITY" "$@"; then return 0; fi
    [ "$attempt" -eq 3 ] || sleep "$((attempt * 3))"
  done
  return 1
}

mkdir -p "$CACHE" "$OUTPUT"
if [ ! -x "$CACHE/python/bin/python3" ]; then
  curl -fL 'https://github.com/astral-sh/python-build-standalone/releases/download/20261021/cpython-3.11.17%2B20261021-aarch64-apple-darwin-install_only_stripped.tar.gz' -o "$CACHE/python.tar.gz"
  tar -xzf "$CACHE/python.tar.gz" -C "$CACHE"
fi
"$CACHE/python/bin/python3" -m pip install -r bjorn-server/requirements.txt -r bjorn-server/requirements-subtitles.txt > "$CACHE/pip.log" 2>&1
if [ "$#" -eq 0 ]; then set -- server client; fi
for product in "$@"; do
  case "$product" in server|client) ;; *) echo 'Use server ou client.' >&2; exit 1 ;; esac
  if [ "$product" = server ]; then
    PROJECT='bjorn-server/Bjorn Server/Bjorn Server.xcodeproj'
    NAME='Bjorn Server'
  else
    PROJECT='ios/Bjorn Desktop/Bjorn Desktop.xcodeproj'
    NAME='Bjorn Desktop'
  fi
  xcodebuild -project "$PROJECT" -scheme "$NAME" -configuration Release -destination 'platform=macOS' -derivedDataPath "$CACHE/$product-build" ARCHS=arm64 CODE_SIGNING_ALLOWED=NO BJORN_COMMIT="$COMMIT" MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" build > "$CACHE/$product-build.log" 2>&1
  BUILT="$CACHE/$product-build/Build/Products/Release/$NAME.app"
  [ "$(plutil -extract CFBundleVersion raw "$BUILT/Contents/Info.plist")" = "$BUILD" ]
  [ "$(plutil -extract CFBundleShortVersionString raw "$BUILT/Contents/Info.plist")" = "$VERSION" ]
  STAGE=$(mktemp -d "$CACHE/stage-$product.XXXXXX")
  ditto "$CACHE/$product-build/Build/Products/Release/$NAME.app" "$STAGE/$NAME.app"
  if [ "$product" = server ]; then
    RUNTIME="$STAGE/$NAME.app/Contents/Resources/runtime"
    mkdir -p "$RUNTIME"
    cp bjorn-server/{core.py,daemon.py,subtitles.py,requirements.txt,requirements-subtitles.txt,install-daemon.sh} "$RUNTIME/"
    ditto "$CACHE/python" "$RUNTIME/python"
    # Console entry points from pip embed the build machine's interpreter path.
    printf '#!/bin/sh\nexec "$(dirname "$0")/python3" -m yt_dlp "$@"\n' > "$RUNTIME/python/bin/yt-dlp"
    chmod +x "$RUNTIME/python/bin/yt-dlp"
    cp "$(command -v ffmpeg)" "$(command -v ffprobe)" "$(command -v deno)" "$RUNTIME/python/bin/"
    dylibbundler -od -b -x "$RUNTIME/python/bin/ffmpeg" -x "$RUNTIME/python/bin/ffprobe" -x "$RUNTIME/python/bin/deno" -d "$RUNTIME/python/lib/ffmpeg" -p '@executable_path/../lib/ffmpeg/' > "$CACHE/ffmpeg-bundle.log" 2>&1
    # A stable Developer ID preserves code identity when the runtime is replaced.
    find "$RUNTIME/python" -type f -print0 | while IFS= read -r -d '' file; do
      if file -b "$file" | /usr/bin/grep -q 'Mach-O'; then
        if [ "$file" = "$RUNTIME/python/bin/deno" ]; then
          sign_with_timestamp --entitlements distribution/deno.entitlements "$file"
        else
          sign_with_timestamp "$file"
        fi
      fi
    done
    mkdir -p "$STAGE/FFmpeg-licenses"
    ffmpeg -L > "$STAGE/FFmpeg-licenses/FFmpeg.txt" 2>&1
    for formula in ffmpeg $(brew deps ffmpeg); do
      prefix=$(brew --prefix "$formula")
      mkdir -p "$STAGE/FFmpeg-licenses/$formula"
      find "$prefix/" -maxdepth 2 -type f \( -iname '*license*' -o -iname '*copying*' -o -name '*.rb' \) -exec cp {} "$STAGE/FFmpeg-licenses/$formula/" \;
    done
    cp distribution/THIRD-PARTY.txt "$STAGE/THIRD-PARTY.txt"
  fi
  SPARKLE="$STAGE/$NAME.app/Contents/Frameworks/Sparkle.framework"
  if [ -d "$SPARKLE" ]; then
    for component in Versions/Current/Autoupdate Versions/Current/Updater.app Versions/Current/XPCServices/Downloader.xpc Versions/Current/XPCServices/Installer.xpc; do
      [ ! -e "$SPARKLE/$component" ] || sign_with_timestamp "$SPARKLE/$component"
    done
    sign_with_timestamp "$SPARKLE"
  fi
  sign_with_timestamp "$STAGE/$NAME.app"
  codesign --verify --deep --strict "$STAGE/$NAME.app"
  codesign -d -r- "$STAGE/$NAME.app" 2>&1 | /usr/bin/grep -Fq 'certificate leaf[subject.OU] = "5CPG4K9HB5"'
  cp distribution/LEIA-ME.txt "$STAGE/LEIA-ME.txt"
  cp distribution/install-mac.command "$STAGE/Instalar Bjorn.command"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$BUILT"
  DMG="$OUTPUT/$NAME-Apple-Silicon.dmg"
  hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" > "$CACHE/$product-dmg.log"
  hdiutil verify "$DMG"
  rm -rf "$STAGE"
done
shasum -a 256 "$OUTPUT/"*.dmg > "$OUTPUT/SHA256SUMS.txt"
