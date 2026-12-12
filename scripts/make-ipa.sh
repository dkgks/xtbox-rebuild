#!/usr/bin/env bash
# 在 macOS/Xcode 本地编译打包；本脚本不执行云端回归。
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
if [[ $# -gt 1 ]]; then
  printf 'Usage: %s [output-batch-directory]\n' "$0" >&2; exit 2
fi
if [[ $# -eq 1 ]]; then
  output_dir="$1"
elif [[ -d "$project_dir/../../02-交付/XiaoteBox-delivery" ]]; then
  output_dir="$project_dir/../../02-交付/XiaoteBox-delivery/local-$(date -u +%Y%m%dT%H%M%SZ)"
else
  printf 'Usage: %s output-batch-directory\n' "$0" >&2; exit 2
fi
mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
plist="$project_dir/XiaoteBox/Resources/Info.plist"
short=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
name="XiaoteBox-${short}-unsigned.ipa"
if [[ -e "$output_dir/$name" ]]; then
  printf 'IPA already exists: %s\n' "$output_dir/$name" >&2; exit 2
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/xiaote-box-ipa.XXXXXX")"
staging=''
trap 'rm -rf "$work"; if [[ -n "$staging" ]]; then rm -rf "$staging"; fi' EXIT
staging="$(mktemp -d "$output_dir/.ipa-stage.XXXXXX")"

xcodebuild -project "$project_dir/XiaoteBox.xcodeproj" -scheme XiaoteBox \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$work/build" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" CODE_SIGN_ENTITLEMENTS="" DEVELOPMENT_TEAM=""

mkdir "$work/Payload"
cp -R "$work/build/Build/Products/Release-iphoneos/XiaoteBox.app" "$work/Payload/"
(cd "$work" && zip -qr "$staging/$name" Payload)
ln "$staging/$name" "$output_dir/$name"
printf 'OK  %s\n' "$output_dir/$name"
