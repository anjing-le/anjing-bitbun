#!/usr/bin/env bash

set -euo pipefail

version="${1:-0.0.2}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z]+)*$ ]]; then
  echo "Invalid version: $version" >&2
  exit 1
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
output_dir="$repo_root/build/releases/v$version"
derived_data="$output_dir/DerivedData"
stage_dir="$output_dir/dmg-root"
asset_name="BitBun-$version-macos-universal-unsigned.dmg"
dmg_path="$output_dir/$asset_name"
app_path="$derived_data/Build/Products/Release/BitBun.app"

case "$output_dir" in
  "$repo_root"/build/releases/v*) ;;
  *) echo "Refusing unsafe output path: $output_dir" >&2; exit 1 ;;
esac

rm -rf -- "$output_dir"
mkdir -p "$stage_dir"

xcodebuild clean build \
  -project "$repo_root/BitBun.xcodeproj" \
  -scheme BitBun \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$derived_data" \
  ARCHS='arm64 x86_64' \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO

actual_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_path/Contents/Info.plist")"
if [[ "$actual_version" != "$version" ]]; then
  echo "Version mismatch: expected $version, built $actual_version" >&2
  exit 1
fi

architectures="$(lipo -archs "$app_path/Contents/MacOS/BitBun")"
if [[ "$architectures" != *arm64* || "$architectures" != *x86_64* ]]; then
  echo "Universal build required; found: $architectures" >&2
  exit 1
fi

codesign --force --deep --sign - --options runtime --timestamp=none \
  --entitlements "$repo_root/Sources/BitBun/Resources/BitBun.entitlements" \
  "$app_path"
codesign --verify --deep --strict --verbose=2 "$app_path"

ditto "$app_path" "$stage_dir/BitBun.app"
ln -s /Applications "$stage_dir/Applications"

hdiutil create \
  -volname "BitBun $version" \
  -srcfolder "$stage_dir" \
  -fs HFS+ \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov "$dmg_path"

hdiutil verify "$dmg_path"
(
  cd "$output_dir"
  shasum -a 256 "$asset_name" > "$asset_name.sha256"
)

echo "Built: $dmg_path"
echo "SHA-256: $dmg_path.sha256"
echo "Architectures: $architectures"
echo "Signing: ad hoc (not Apple notarized)"
