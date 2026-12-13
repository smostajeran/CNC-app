#!/usr/bin/env bash
# Archive and upload PenliftMobile from a macOS CI runner with Xcode 26.3.
set +x
set -euo pipefail
umask 077

fail() {
  printf 'Error: %s\n' "$1" >&2
  exit 1
}

[[ "$(uname -s)" == Darwin ]] || fail "TestFlight upload requires macOS."
command -v xcodegen >/dev/null || fail "Install XcodeGen before uploading."
command -v python3 >/dev/null || fail "Python 3 is required."
xcode_version=$(xcodebuild -version) || fail "Xcode is unavailable."
[[ "$xcode_version" =~ ^Xcode[[:space:]]26\.3(\.[0-9]+)?([[:space:]]|$) ]] \
  || fail "Select Xcode 26.3 before uploading."

for variable in IOS_DISTRIBUTION_CERTIFICATE_BASE64 IOS_DISTRIBUTION_CERTIFICATE_PASSWORD \
  IOS_PROVISIONING_PROFILE_BASE64 APP_STORE_CONNECT_KEY_ID APP_STORE_CONNECT_ISSUER_ID \
  APP_STORE_CONNECT_PRIVATE_KEY PENLIFT_TESTFLIGHT_BUILD_NUMBER; do
  [[ -n "${!variable:-}" ]] || fail "$variable is required."
done

build_number=$PENLIFT_TESTFLIGHT_BUILD_NUMBER
[[ "$build_number" =~ ^[1-9][0-9]*$ ]] || fail "The TestFlight build number must be a positive integer."
bundle_id=ae.one52.penlift
scheme=PenliftMobile
repo_root=$(cd "$(dirname "$0")/.." && pwd)
revision=$(git -C "$repo_root" rev-parse HEAD)
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/penlift-testflight.XXXXXXXX")
keychain_path="$work/signing.keychain-db"
profile_created=''
keychain_created=false
search_list_changed=false
previous_keychains=("")
previous_keychain_count=0

cleanup() {
  local status=$?
  local failed=false
  trap - EXIT
  set +e
  if [[ -n "$profile_created" ]]; then
    rm -f "$profile_created" || failed=true
  fi
  if $search_list_changed; then
    if (( previous_keychain_count > 0 )); then
      security list-keychains -d user -s "${previous_keychains[@]}" >/dev/null 2>&1 || failed=true
    else
      security list-keychains -d user -s >/dev/null 2>&1 || failed=true
    fi
  fi
  if $keychain_created; then
    security delete-keychain "$keychain_path" >/dev/null 2>&1 || failed=true
  fi
  rm -rf "$work" || failed=true
  if $failed; then
    printf 'Error: Could not fully clean up the temporary signing environment.\n' >&2
    (( status != 0 )) || status=1
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Keep secret values out of command output and off child process command lines where possible.
python3 - "$work" <<'PY'
import base64
import binascii
import os
from pathlib import Path
import re
import sys
import uuid

work = Path(sys.argv[1])
for variable, filename in (
    ('IOS_DISTRIBUTION_CERTIFICATE_BASE64', 'distribution.p12'),
    ('IOS_PROVISIONING_PROFILE_BASE64', 'app.mobileprovision'),
):
    try:
        data = base64.b64decode(''.join(os.environ[variable].split()), validate=True)
    except (ValueError, binascii.Error):
        sys.exit(f'Error: {variable} is not valid Base64.')
    if not data:
        sys.exit(f'Error: {variable} decoded to an empty file.')
    (work / filename).write_bytes(data)

if not re.fullmatch(r'[A-Z0-9]{10}', os.environ['APP_STORE_CONNECT_KEY_ID']):
    sys.exit('Error: APP_STORE_CONNECT_KEY_ID must be the 10-character Apple key ID.')
try:
    uuid.UUID(os.environ['APP_STORE_CONNECT_ISSUER_ID'])
except ValueError:
    sys.exit('Error: APP_STORE_CONNECT_ISSUER_ID must be the team API key issuer UUID.')
key = os.environ['APP_STORE_CONNECT_PRIVATE_KEY'].strip()
if not key.startswith('-----BEGIN PRIVATE KEY-----\n') or not key.endswith('-----END PRIVATE KEY-----'):
    sys.exit('Error: APP_STORE_CONNECT_PRIVATE_KEY must contain the multiline .p8 PEM.')
(work / 'app-store-connect.p8').write_text(key + '\n', encoding='ascii')
PY
certificate_password=$IOS_DISTRIBUTION_CERTIFICATE_PASSWORD
unset IOS_DISTRIBUTION_CERTIFICATE_BASE64 IOS_DISTRIBUTION_CERTIFICATE_PASSWORD
unset IOS_PROVISIONING_PROFILE_BASE64 APP_STORE_CONNECT_PRIVATE_KEY
openssl pkey -in "$work/app-store-connect.p8" -noout >/dev/null 2>&1 \
  || fail "The App Store Connect .p8 key could not be read."

security cms -D -i "$work/app.mobileprovision" -o "$work/profile.plist" >/dev/null 2>&1 \
  || fail "The Apple provisioning profile could not be decoded."
python3 - "$work/profile.plist" "$bundle_id" > "$work/profile-settings" <<'PY'
import datetime
import plistlib
import re
import sys
import uuid

with open(sys.argv[1], 'rb') as source:
    profile = plistlib.load(source)
bundle = sys.argv[2]
teams = profile.get('TeamIdentifier', [])
entitlements = profile.get('Entitlements', {})
prefixes = profile.get('ApplicationIdentifierPrefix', [])
if len(teams) != 1 or not re.fullmatch(r'[A-Z0-9]{10}', teams[0]):
    sys.exit('Error: The provisioning profile has no unique Apple team ID.')
if entitlements.get('com.apple.developer.team-identifier') != teams[0]:
    sys.exit('Error: The provisioning profile team entitlement does not match its Apple team.')
if entitlements.get('application-identifier') not in [f'{prefix}.{bundle}' for prefix in prefixes]:
    sys.exit('Error: The provisioning profile does not match the explicit Penlift bundle ID.')
if ('iOS' not in profile.get('Platform', []) or 'ProvisionedDevices' in profile
        or profile.get('ProvisionsAllDevices') or entitlements.get('get-task-allow') is not False
        or entitlements.get('beta-reports-active') is not True):
    sys.exit('Error: An iOS App Store distribution provisioning profile is required.')
expires = profile.get('ExpirationDate')
if not isinstance(expires, datetime.datetime) or expires.replace(tzinfo=datetime.timezone.utc) <= datetime.datetime.now(datetime.timezone.utc):
    sys.exit('Error: The provisioning profile is expired or has no expiry date.')
try:
    profile_id = str(uuid.UUID(profile.get('UUID', ''))).upper()
except ValueError:
    sys.exit('Error: The provisioning profile has no valid UUID.')
print(teams[0])
print(profile_id)
PY
{
  read -r team_id
  read -r profile_id
} < "$work/profile-settings"

keychain_password=$(openssl rand -hex 32)
security list-keychains -d user > "$work/keychain-search-list"
while IFS= read -r entry; do
  [[ "$entry" == *'"'*'"'* ]] || continue
  entry=${entry#*\"}
  previous_keychains[$previous_keychain_count]=${entry%\"*}
  previous_keychain_count=$((previous_keychain_count + 1))
done < "$work/keychain-search-list"
security create-keychain -p "$keychain_password" "$keychain_path" >/dev/null 2>&1 \
  || fail "Could not create the temporary signing keychain."
keychain_created=true
security set-keychain-settings -lut 21600 "$keychain_path" >/dev/null 2>&1 \
  || fail "Could not configure the temporary signing keychain."
security unlock-keychain -p "$keychain_password" "$keychain_path" >/dev/null 2>&1 \
  || fail "Could not unlock the temporary signing keychain."
security import "$work/distribution.p12" -k "$keychain_path" -P "$certificate_password" \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null 2>&1 \
  || fail "Could not import the Apple Distribution certificate and private key. Check the .p12 and its password."
unset certificate_password
rm -f "$work/distribution.p12"
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain_path" \
  >/dev/null 2>&1 || fail "Could not grant Xcode access to the temporary signing identity."
unset keychain_password
search_list_changed=true
security list-keychains -d user -s "$keychain_path" >/dev/null 2>&1 \
  || fail "Could not select the temporary signing keychain."

security find-identity -v -p codesigning "$keychain_path" > "$work/identities" 2>/dev/null \
  || fail "Could not inspect the imported signing identity."
certificate_hash=$(python3 - "$work/profile.plist" "$work/identities" <<'PY'
import hashlib
from pathlib import Path
import plistlib
import re
import sys

with open(sys.argv[1], 'rb') as source:
    certs = plistlib.load(source).get('DeveloperCertificates', [])
allowed = {hashlib.sha1(cert).hexdigest().upper() for cert in certs}
identities = Path(sys.argv[2]).read_text()
matches = re.findall(r'\b([0-9A-F]{40})\s+"Apple Distribution:', identities)
matching = [identity for identity in matches if identity in allowed]
if len(matching) != 1:
    sys.exit('Error: The .p12 must contain one valid Apple Distribution identity in the provisioning profile.')
print(matching[0])
PY
)

profile_dir="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profile_dir"
profile_path="$profile_dir/$profile_id.mobileprovision"
if [[ -e "$profile_path" || -L "$profile_path" ]]; then
  cmp -s "$work/app.mobileprovision" "$profile_path" \
    || fail "A different provisioning profile already exists at the supplied UUID."
else
  profile_created=$profile_path
  cp "$work/app.mobileprovision" "$profile_path"
fi

# Generate from the immutable commit in scratch space. Only the mobile Release target
# receives manual signing settings, leaving the Swift package and macOS target alone.
source_dir="$work/source"
mkdir "$source_dir"
git -C "$repo_root" archive "$revision" | tar -xf - -C "$source_dir"
python3 - "$source_dir" "$scheme" "$team_id" "$profile_id" "$build_number" "$bundle_id" "$certificate_hash" "$work" <<'PY'
import json
from pathlib import Path
import plistlib
import sys

source, scheme, team, profile, build, bundle, identity, work = sys.argv[1:]
settings = {
    'CODE_SIGN_STYLE': 'Manual',
    'CODE_SIGN_IDENTITY': 'Apple Distribution',
    'CODE_SIGNING_ALLOWED': 'YES',
    'CODE_SIGNING_REQUIRED': 'YES',
    'DEVELOPMENT_TEAM': team,
    'CURRENT_PROJECT_VERSION': build,
    'PROVISIONING_PROFILE_SPECIFIER': profile,
}
overlay = {
    'include': ['project.yml'],
    'targets': {scheme: {'settings': {'configs': {'Release': settings}}}},
}
(Path(source) / 'testflight.yml').write_text(json.dumps(overlay))
settings['PRODUCT_BUNDLE_IDENTIFIER'] = bundle
(Path(work) / 'expected-build-settings.json').write_text(json.dumps(settings))
export = {
    'method': 'app-store-connect',
    'destination': 'upload',
    'signingStyle': 'manual',
    'signingCertificate': identity,
    'teamID': team,
    'provisioningProfiles': {bundle: profile},
    'manageAppVersionAndBuildNumber': False,
    'testFlightInternalTestingOnly': True,
}
with (Path(work) / 'export-options.plist').open('wb') as output:
    plistlib.dump(export, output)
PY
xcodegen generate --spec "$source_dir/testflight.yml" --project "$source_dir" > "$work/xcodegen.log" 2>&1 \
  || fail "XcodeGen could not generate the Penlift TestFlight project."

project_options=(-project "$source_dir/Penlift.xcodeproj" -scheme "$scheme" -configuration Release
  -destination 'generic/platform=iOS' -derivedDataPath "$work/DerivedData")
xcodebuild "${project_options[@]}" -showBuildSettings -json > "$work/build-settings.json" 2> "$work/build-settings.log" \
  || fail "Xcode could not resolve the PenliftMobile Release build settings."
python3 - "$work/build-settings.json" "$work/expected-build-settings.json" "$scheme" <<'PY'
import json
from pathlib import Path
import sys

builds = json.loads(Path(sys.argv[1]).read_text())
expected = json.loads(Path(sys.argv[2]).read_text())
target = next((build for build in builds if build.get('target') == sys.argv[3]), None)
if target is None:
    sys.exit('Error: Xcode did not resolve the PenliftMobile target.')
actual = target['buildSettings']
missing = [key for key, value in expected.items() if actual.get(key) != value]
if missing:
    sys.exit('Error: Unexpected PenliftMobile Release settings: ' + ', '.join(missing))
PY

xcodebuild -help > "$work/xcodebuild-help" 2>&1 \
  || fail "Could not check the installed Xcode's export options."
grep -qF testFlightInternalTestingOnly "$work/xcodebuild-help" \
  || fail "The installed Xcode does not support internal-only TestFlight uploads."

printf 'Archiving Penlift commit %s, build %s.\n' "$revision" "$build_number"
archive="$work/Penlift.xcarchive"
xcodebuild "${project_options[@]}" -archivePath "$archive" archive > "$work/archive.log" 2>&1 \
  || fail "The signed PenliftMobile Release archive failed. Check Xcode CI validation and the supplied signing assets."
app="$archive/Products/Applications/Penlift.app"
codesign --verify --deep --strict "$app" > "$work/codesign.log" 2>&1 \
  || fail "The archived Penlift app did not pass code signature verification."
codesign -d --verbose=4 "$app" > "$work/signature" 2>&1 \
  || fail "Could not inspect the archived Penlift app signature."
grep -qxF "TeamIdentifier=$team_id" "$work/signature" \
  || fail "The archived Penlift app was signed for a different Apple team."
cmp -s "$work/app.mobileprovision" "$app/embedded.mobileprovision" \
  || fail "The archive did not embed the supplied App Store provisioning profile."
python3 - "$app/Info.plist" "$bundle_id" "$build_number" <<'PY'
import plistlib
import sys

with open(sys.argv[1], 'rb') as source:
    info = plistlib.load(source)
if info.get('CFBundleIdentifier') != sys.argv[2]:
    sys.exit('Error: The archive has the wrong bundle identifier.')
if info.get('CFBundleVersion') != sys.argv[3]:
    sys.exit('Error: The archive has the wrong build number.')
PY
plutil -lint "$app/PrivacyInfo.xcprivacy" >/dev/null 2>&1 \
  || fail "The archived app does not contain a valid privacy manifest."

if ! xcodebuild -exportArchive -archivePath "$archive" -exportPath "$work/export" \
  -exportOptionsPlist "$work/export-options.plist" -allowProvisioningUpdates \
  -authenticationKeyPath "$work/app-store-connect.p8" \
  -authenticationKeyID "$APP_STORE_CONNECT_KEY_ID" \
  -authenticationKeyIssuerID "$APP_STORE_CONNECT_ISSUER_ID" > "$work/upload.log" 2>&1; then
  # Report Apple diagnostic identifiers without printing the private upload log.
  grep -Eo 'ITMS-[0-9]+' "$work/upload.log" | sort -u >&2 || true
  fail "The internal-only TestFlight upload failed. Verify App Store Connect access, the app record and the build number."
fi
grep -qF '** EXPORT SUCCEEDED **' "$work/upload.log" \
  || fail "Xcode did not confirm the TestFlight upload. Check App Store Connect before retrying this build number."
printf 'Xcode accepted Penlift build %s for internal TestFlight upload. App Store Connect processing is pending.\n' "$build_number"
