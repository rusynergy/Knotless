#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

build="$PWD/.build"
version=v26.12.22
geo_archive="$build/xray-$version-geodata.zip"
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
download "https://github.com/XTLS/Xray-core/releases/download/$version/Xray-android-arm64-v8a.zip" "$geo_archive" \
  ba5dd0993cb79f43f061cdc786d1b01bd7476782696d787b4e43388daf129373

# The upstream Apple binary still embeds the November core. Build the C bridge
# from pinned commits and verify the actual linked module before packaging.
bridge_sha=5a0f7d8d1c28b34afb5727b04b26a10f6dbac7e3
core_sha=cb0b20ee851d7fd68a903756b0c6ae3cd6486349
work="$(mktemp -d "$build/xray.XXXXXX")"
trap 'rm -rf "$work"' EXIT
checkout() {
  local repo="$1" sha="$2" dest="$3"
  git init -q "$dest"
  git -C "$dest" fetch --quiet --depth=1 "https://github.com/XTLS/$repo.git" "$sha"
  git -C "$dest" checkout -q --detach FETCH_HEAD
  [[ "$(git -C "$dest" rev-parse HEAD)" == "$sha" ]]
}
checkout libXray "$bridge_sha" "$work/bridge"
checkout Xray-core "$core_sha" "$work/core"
(
  cd "$work/bridge"
  export GOWORK=off
  go mod edit -replace=github.com/xtls/xray-core=../core
  # Xray 26.12.22 embeds conf.Address by value. The pinned bridge helper
  # always returns an allocated address, so unwrap it at the six call sites.
  sed -i '' 's/settings.Address = parseAddress(/settings.Address = *parseAddress(/g' share/parse_share.go
  sed -i '' -e 's/Address: parseAddress(/Address: *parseAddress(/g' \
    -e 's/settings.Address == nil/settings.Address.Address == nil/g' share/hysteria2.go
  [[ "$(grep -c -F 'settings.Address = *parseAddress(' share/parse_share.go)" -eq 5 ]]
  grep -q -F 'Address: *parseAddress(' share/hysteria2.go
  grep -q -F 'settings.Address.Address == nil' share/hysteria2.go
  cat > "$work/check.go" <<'GO'
package main
import (
  "fmt"
  "github.com/xtls/xray-core/common/version"
)
func main() { fmt.Println(version.String()) }
GO
  actual="$(go run -mod=mod "$work/check.go")"
  echo "Xray-core $actual ($core_sha)"
  [[ "v$actual" == "$version" ]]
  mkdir -p "$work/include"
  cp build/template/module.modulemap "$work/include/"
  libs=()
  for sdk in iphoneos iphonesimulator; do
    mkdir -p "$work/$sdk"
    target=arm64-apple-ios16.0
    if [[ "$sdk" == iphonesimulator ]]; then target="$target-simulator"; fi
    flags="-isysroot $(xcrun --sdk "$sdk" --show-sdk-path) -target $target"
    GOOS=ios GOARCH=arm64 CGO_ENABLED=1 CC="$(xcrun --sdk "$sdk" -f clang)" \
      CXX="$(xcrun --sdk "$sdk" -f clang++)" CGO_CFLAGS="$flags" CGO_CXXFLAGS="$flags" CGO_LDFLAGS="$flags" \
      go build -mod=mod -tags=ios -trimpath -buildvcs=false -ldflags="-s -w -buildid=" \
        -buildmode=c-archive -o "$work/$sdk/libXray.a" ./cgo_bridge
    libs+=(-library "$work/$sdk/libXray.a" -headers "$work/include")
  done
  cp "$work/iphoneos/libXray.h" "$work/include/"
  xcodebuild -create-xcframework "${libs[@]}" -output "$work/LibXray.xcframework"
  if [[ -d "$build/LibXray.xcframework" ]]; then mv "$build/LibXray.xcframework" "$work/old.xcframework"; fi
  mv "$work/LibXray.xcframework" "$build/"
)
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
