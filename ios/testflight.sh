#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

: "${APPLE_TEAM_ID:?}" "${KNOTLESS_BUNDLE_ID:?}" "${APPLE_CERTIFICATE_BASE64:?}"
: "${APPLE_CERTIFICATE_PASSWORD:?}" "${APPLE_APP_PROFILE_BASE64:?}" "${APPLE_TUNNEL_PROFILE_BASE64:?}"
: "${ASC_KEY_BASE64:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}"
: "${GITHUB_RUN_NUMBER:?}" "${GITHUB_RUN_ATTEMPT:?}"
umask 077
work="$(mktemp -d)"
keychain="$work/signing.keychain-db"
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
app_installed=
tunnel_installed=
cleanup() {
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  for file in "$app_installed" "$tunnel_installed"; do
    if [[ -n "$file" ]]; then rm -f -- "$file"; fi
  done
  /usr/bin/find "$work" -depth -delete
}
trap cleanup EXIT

decode() { printf '%s' "$1" | base64 -D > "$2"; }
decode "$APPLE_CERTIFICATE_BASE64" "$work/distribution.p12"
decode "$APPLE_APP_PROFILE_BASE64" "$work/app.mobileprovision"
decode "$APPLE_TUNNEL_PROFILE_BASE64" "$work/tunnel.mobileprovision"
security cms -D -i "$work/app.mobileprovision" -o "$work/app.plist"
security cms -D -i "$work/tunnel.mobileprovision" -o "$work/tunnel.plist"

python3 - "$work" <<'PY'
import os
import plistlib
import sys
from pathlib import Path

work = Path(sys.argv[1])
team = os.environ["APPLE_TEAM_ID"]
bundle = os.environ["KNOTLESS_BUNDLE_ID"]
profiles = {}
prefixes = set()
for filename, identifier in (("app", bundle), ("tunnel", bundle + ".tunnel")):
    with (work / f"{filename}.plist").open("rb") as file:
        profile = plistlib.load(file)
    prefixes.add(profile["ApplicationIdentifierPrefix"][0])
    expected_id = profile["ApplicationIdentifierPrefix"][0] + "." + identifier
    entitlements = profile["Entitlements"]
    if team not in profile["TeamIdentifier"] or entitlements["application-identifier"] != expected_id:
        raise SystemExit(f"The {filename} signing profile belongs to a different team or bundle.")
    if "packet-tunnel-provider" not in entitlements.get("com.apple.developer.networking.networkextension", []):
        raise SystemExit(f"Enable the Network Extensions capability for the {filename} app ID.")
    if "ProvisionedDevices" in profile or profile.get("ProvisionsAllDevices"):
        raise SystemExit(f"The {filename} profile must be an App Store distribution profile.")
    profiles[identifier] = profile["UUID"]
if len(prefixes) != 1:
    raise SystemExit("Both signing profiles must have the same App ID prefix for Keychain Sharing.")
(work / "keychain-group").write_text(prefixes.pop() + "." + bundle + ".shared")
with (work / "ExportOptions.plist").open("wb") as file:
    plistlib.dump({
        "destination": "upload", "method": "app-store-connect", "teamID": team,
        "signingStyle": "manual", "signingCertificate": "Apple Distribution",
        "provisioningProfiles": profiles, "testFlightInternalTestingOnly": True,
        "manageAppVersionAndBuildNumber": False
    }, file)
PY

read_plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$work/$1.plist"; }
mkdir -p "$profiles"
app_installed="$profiles/$(read_plist app UUID).mobileprovision"
tunnel_installed="$profiles/$(read_plist tunnel UUID).mobileprovision"
cp "$work/app.mobileprovision" "$app_installed"
cp "$work/tunnel.mobileprovision" "$tunnel_installed"
keychain_password="$(openssl rand -hex 32)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security list-keychains -d user -s "$keychain"
security import "$work/distribution.p12" -k "$keychain" -P "$APPLE_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null

xcodebuild -project Knotless.xcodeproj -scheme Knotless -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$work/Knotless.xcarchive" \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" \
  KNOTLESS_BUNDLE_ID="$KNOTLESS_BUNDLE_ID" KNOTLESS_KEYCHAIN_GROUP="$(cat "$work/keychain-group")" \
  KNOTLESS_APP_PROFILE="$(read_plist app Name)" KNOTLESS_TUNNEL_PROFILE="$(read_plist tunnel Name)" \
  CURRENT_PROJECT_VERSION="$GITHUB_RUN_NUMBER.$GITHUB_RUN_ATTEMPT" archive
decode "$ASC_KEY_BASE64" "$work/AuthKey.p8"
xcodebuild -exportArchive -archivePath "$work/Knotless.xcarchive" \
  -exportOptionsPlist "$work/ExportOptions.plist" -exportPath "$work/export" \
  -allowProvisioningUpdates -authenticationKeyPath "$work/AuthKey.p8" \
  -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
