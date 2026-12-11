#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

: "${APPLE_TEAM_ID:?}" "${KNOTLESS_BUNDLE_ID:?}" "${APPLE_CERTIFICATE_BASE64:?}"
: "${APPLE_CERTIFICATE_PASSWORD:?}" "${APPLE_APP_PROFILE_BASE64:?}" "${APPLE_TUNNEL_PROFILE_BASE64:?}"
: "${GITHUB_RUN_NUMBER:?}" "${GITHUB_RUN_ATTEMPT:?}"
export IOS_DISTRIBUTION="${IOS_DISTRIBUTION:-testflight}"
case "$IOS_DISTRIBUTION" in
  testflight) : "${ASC_KEY_BASE64:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" ;;
  ad-hoc) : "${KNOTLESS_AD_HOC_KEY:?}" ;;
  *) printf 'Unknown iOS distribution method\n' >&2; exit 1 ;;
esac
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
ad_hoc = os.environ["IOS_DISTRIBUTION"] == "ad-hoc"
profiles = {}
prefixes = set()
devices = []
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
    registered = profile.get("ProvisionedDevices", [])
    if bool(registered) != ad_hoc or profile.get("ProvisionsAllDevices") or entitlements.get("get-task-allow"):
        raise SystemExit(f"The {filename} profile has the wrong distribution method.")
    devices.append(set(registered))
    profiles[identifier] = profile["UUID"]
if len(prefixes) != 1:
    raise SystemExit("Both signing profiles must have the same App ID prefix for Keychain Sharing.")
if devices[0] != devices[1]:
    raise SystemExit("Both signing profiles must include the same devices.")
(work / "keychain-group").write_text(prefixes.pop() + "." + bundle + ".shared")
options = {
    "destination": "export" if ad_hoc else "upload",
    "method": "release-testing" if ad_hoc else "app-store-connect",
    "teamID": team, "signingStyle": "manual", "signingCertificate": "Apple Distribution",
    "provisioningProfiles": profiles, "manageAppVersionAndBuildNumber": False
}
if not ad_hoc:
    options["testFlightInternalTestingOnly"] = os.environ.get("IOS_TESTFLIGHT_INTERNAL_ONLY", "true") == "true"
with (work / "ExportOptions.plist").open("wb") as file:
    plistlib.dump(options, file)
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
export_args=(-exportArchive -archivePath "$work/Knotless.xcarchive" \
  -exportOptionsPlist "$work/ExportOptions.plist" -exportPath "$work/export")
if [[ "$IOS_DISTRIBUTION" == testflight ]]; then
  decode "$ASC_KEY_BASE64" "$work/AuthKey.p8"
  xcodebuild "${export_args[@]}" -allowProvisioningUpdates -authenticationKeyPath "$work/AuthKey.p8" \
    -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
else
  xcodebuild "${export_args[@]}"
  node --input-type=module - "$work/export/Knotless.ipa" ".build/Knotless-Ad-Hoc.ipa.enc" <<'JS'
import { createCipheriv, randomBytes } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';

const key = Buffer.from(process.env.KNOTLESS_AD_HOC_KEY, 'base64');
const nonce = randomBytes(12);
const cipher = createCipheriv('aes-256-gcm', key, nonce);
const [input, output] = process.argv.slice(2);
const ciphertext = Buffer.concat([cipher.update(readFileSync(input)), cipher.final()]);
// The public repository receives only the nonce, authentication tag and ciphertext.
writeFileSync(output, Buffer.concat([nonce, cipher.getAuthTag(), ciphertext]));
JS
fi
