#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

build="$PWD/.build"
version=v26.11.9
archive="$build/libxray-apple-cgo.zip"
geo_archive="$build/xray-android-arm64-v8a.zip"
mkdir -p "$build/Geo" "$build/Assets.xcassets/AppIcon.appiconset"
download() {
  local url="$1" file="$2" sha="$3"
  if [[ ! -f "$file" ]]; then
    curl --fail --location --silent --show-error --retry 3 "$url" --output "$file.part"
    printf '%s  %s\n' "$sha" "$file.part" | shasum -a 256 -c -
    mv "$file.part" "$file"
  else
    printf '%s  %s\n' "$sha" "$file" | shasum -a 256 -c -
  fi
}
download "https://github.com/XTLS/libXray/releases/download/$version/libxray-apple-cgo.zip" "$archive" \
  7c58346709f1856782a48d8f9926fb815c8ad1bbaf9e5d9dec4ee0cd1f41ed6f
download "https://github.com/XTLS/Xray-core/releases/download/$version/Xray-android-arm64-v8a.zip" "$geo_archive" \
  edcefc25b9b3195b11e18624c8269a969d6aabc39c6298a9a5ab29de15d46f3b

if [[ ! -d "$build/LibXray.xcframework" ]]; then
  unzip -oq "$archive" -d "$build/upstream"
  framework="$(find "$build/upstream" -type d -name LibXray.xcframework -print -quit)"
  [[ -n "$framework" ]]
  ditto "$framework" "$build/LibXray.xcframework"
fi
unzip -ojq "$geo_archive" geoip.dat geosite.dat -d "$build/Geo"
node prepare.mjs
xcrun swift render-icon.swift ../src-tauri/icons/icon.png "$build/Assets.xcassets/AppIcon.appiconset/Icon.png"
cat > "$build/Assets.xcassets/Contents.json" <<'JSON'
{"info":{"author":"xcode","version":1}}
JSON
cat > "$build/Assets.xcassets/AppIcon.appiconset/Contents.json" <<'JSON'
{"images":[{"filename":"Icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}
JSON
xcodegen generate --spec project.yml
