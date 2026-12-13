#!/bin/bash
set -euo pipefail

phone_app=${1:?Provide the built iPhone app path}
output=${2:?Provide an absolute output IPA path}
watch_app="$phone_app/Watch/WristQQWatch.app"
plist=/usr/libexec/PlistBuddy

test -f "$phone_app/Info.plist"
test -f "$watch_app/Info.plist"
phone_id=$("$plist" -c "Print CFBundleIdentifier" "$phone_app/Info.plist")
watch_id=$("$plist" -c "Print CFBundleIdentifier" "$watch_app/Info.plist")
companion=$("$plist" -c "Print WKCompanionAppBundleIdentifier" "$watch_app/Info.plist")
test "$phone_id" = "$companion"
[[ "$watch_id" == "$phone_id".* ]]
phone_bin=$("$plist" -c "Print CFBundleExecutable" "$phone_app/Info.plist")
watch_bin=$("$plist" -c "Print CFBundleExecutable" "$watch_app/Info.plist")
xcrun lipo -verify_arch arm64 "$phone_app/$phone_bin"
xcrun lipo -verify_arch arm64 "$watch_app/$watch_bin"
xcrun vtool -show-build "$watch_app/$watch_bin" | grep -Eq 'platform (WATCHOS|4)'

package_dir=$(mktemp -d)
trap 'rm -rf "$package_dir"' EXIT
mkdir "$package_dir/Payload"
ditto "$phone_app" "$package_dir/Payload/WristQQ.app"
(
  cd "$package_dir"
  ditto -c -k --norsrc Payload "$output"
)
unzip -tq "$output"
unzip -Z1 "$output" | awk '
  /^Payload\/WristQQ.app\/Info.plist$/ { phone = 1 }
  /^Payload\/WristQQ.app\/Watch\/WristQQWatch.app\/Info.plist$/ { watch = 1 }
  END { exit !(phone && watch) }
'
