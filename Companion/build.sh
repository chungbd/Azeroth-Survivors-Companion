#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bundle="$PWD/Azeroth Companion.app"
if [[ "${1:-}" == "--preview" ]]; then bundle="$PWD/.build/Preview.app"; fi
keychain="$HOME/Library/Keychains/login.keychain-db"
signer=$(/usr/bin/security find-identity -p codesigning "$keychain" |
    awk '/"Azeroth Companion Local Signing"/ { print $2 }' | sort -u)
if [[ ! "$signer" =~ ^[0-9A-F]{40}$ ]]; then
    printf '%s\n' 'Expected one Azeroth Companion Local Signing identity in the login keychain. The installed app was kept.' >&2
    exit 1
fi
app_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' Info.plist)
requirement="identifier \"$app_id\" and certificate leaf = H\"$signer\""

mkdir -p .build
stage=$(mktemp -d .build/app.XXXXXX)
trap 'rm -rf -- "$stage"' EXIT
staged_bundle="$stage/Azeroth Companion.app"
mkdir -p "$staged_bundle/Contents/MacOS"
swiftc -O -whole-module-optimization -swift-version 5 -enable-bare-slash-regex \
    -target arm64-apple-macosx14.0 -module-cache-path .build/module-cache \
    -o .build/AzerothCompanion Sources/AzerothCompanion/*.swift
cp .build/AzerothCompanion "$staged_bundle/Contents/MacOS/AzerothCompanion"
cp Info.plist "$staged_bundle/Contents/Info.plist"
/usr/bin/codesign --force --sign "$signer" --keychain "$keychain" --timestamp=none \
    --requirements "=designated => $requirement" "$staged_bundle"
/usr/bin/codesign --verify --strict --test-requirement "=$requirement" "$staged_bundle"
/usr/bin/ditto "$staged_bundle" "$bundle"
printf '%s\n' "$bundle"
