#!/bin/bash
set -euo pipefail

project="$(cd -- "$(dirname -- "$0")" && pwd)"
app="${1:-"$project/build/墨枝.app"}"
arch="${MOZHI_ARCH:-arm64}"
stage="$(mktemp -d "$project/.signing.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
cp "$project/Resources/Info.plist" "$stage/Contents/Info.plist"

swift_flags=(-swift-version 5 -O -whole-module-optimization -target "$arch-apple-macos13.0")
sources=("$project"/Sources/*.swift)
if [[ "${MOZHI_VERIFY:-0}" == 1 ]]; then
  swift_flags+=(-D MOZHI_VERIFY)
  sources+=("$project"/Tests/EditorVerification.swift)
  /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.qingmo.mozhi.verify' "$stage/Contents/Info.plist"
fi

xcrun swiftc "${swift_flags[@]}" "${sources[@]}" -o "$stage/Contents/MacOS/Mozhi"
if [[ -f "$project/Resources/Mozhi.icns" ]]; then
  cp "$project/Resources/Mozhi.icns" "$stage/Contents/Resources/Mozhi.icns"
fi
/usr/bin/xattr -cr "$stage"
/usr/bin/codesign --force --sign - --timestamp=none "$stage"
/usr/bin/ditto --norsrc --noextattr "$stage" "$app"
