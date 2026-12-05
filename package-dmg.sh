#!/bin/bash
set -euo pipefail

if [[ $# != 2 ]]; then
  printf '%s\n' 'Usage: bash package-dmg.sh APPLICATION.app OUTPUT.dmg (requires Python with dmgbuild)' >&2
  exit 64
fi

project="$(cd -- "$(dirname -- "$0")" && pwd)"
app="$1"
output="$2"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
if [[ -e "$output" ]]; then
  printf 'Output already exists: %s\n' "$output" >&2
  exit 73
fi

/usr/bin/codesign --verify "$app"
python3 -m dmgbuild -s "$project/Resources/DMGSettings.py" -D "app=$app" \
  -D "background=$project/Resources/InstallBackground.png" "墨枝 $version" "$output"
/usr/bin/hdiutil verify "$output"
