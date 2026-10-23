#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for source in ./*.app; do
  name=$(basename "$source")
  case "$name" in
    'Bjorn Server.app') identifier=com.andisodantas.Bjorn-Server ;;
    'Bjorn Desktop.app') identifier=com.andisodantas.Bjorn-Desktop ;;
    *) echo 'Aplicativo Bjorn não reconhecido.' >&2; exit 1 ;;
  esac
  [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$source/Contents/Info.plist")" = "$identifier" ]
  codesign --verify --deep --strict "$source"
  codesign -v -R="anchor apple generic and certificate leaf[subject.OU] = \"5CPG4K9HB5\"" "$source"
  destination="/Applications/$name"
  if pgrep -f -x "$destination/Contents/MacOS/${name%.app}" >/dev/null; then
    echo "Feche ${name%.app} e execute o instalador novamente." >&2
    exit 1
  fi
  [ ! -L "$destination" ]
  if [ -e "$destination" ]; then
    [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist")" = "$identifier" ]
  fi
  staging=$(mktemp -d /Applications/.bjorn-install.XXXXXX)
  # Keep rollback bundles hidden from Spotlight and LaunchServices.
  trap 'if [ -d "$staging/previous.app" ] && [ ! -e "$destination" ]; then mv "$staging/previous.app" "$destination"; fi; rm -rf "$staging"' EXIT
  ditto "$source" "$staging/$name"
  codesign --verify --deep --strict "$staging/$name"
  "$LSREGISTER" -u "$source" || true
  if [ -e "$destination" ]; then
    "$LSREGISTER" -u "$destination" || true
    mv "$destination" "$staging/previous.app"
  fi
  mv "$staging/$name" "$destination"
  "$LSREGISTER" -f "$destination"
  rm -rf "$staging"
  trap - EXIT
  echo "Instalado: $destination. Configurações e biblioteca preservadas."
done
