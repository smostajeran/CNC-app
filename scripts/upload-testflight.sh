#!/usr/bin/env bash
# Verify signing or upload PenliftMobile from a macOS CI runner with Xcode 26.3.
set +x
set -euo pipefail
umask 077

# Keep annotations on the original stdout when validation writes into temporary files.
exec 3>&1
report() {
  local level=$1
  local message=$2
  if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    message=${message//%/%25}
    message=${message//$'\r'/%0D}
    message=${message//$'\n'/%0A}
    printf '::%s::%s\n' "$level" "$message" >&3
  elif [[ "$level" == error ]]; then
    printf 'Error: %s\n' "$message" >&2
  else
    printf '%s\n' "$message"
  fi
}

fail() {
  report error "$1"
  exit 1
}

verify_only=false
if (( $# != 0 )); then
  [[ "$#" == 1 && "$1" == --verify-only ]] || fail "Usage: upload-testflight.sh [--verify-only]"
  verify_only=true
fi

[[ "$(uname -s)" == Darwin ]] || fail "TestFlight signing requires macOS."
missing_variables=''
for variable in IOS_DISTRIBUTION_CERTIFICATE_BASE64 IOS_DISTRIBUTION_CERTIFICATE_PASSWORD \
  IOS_PROVISIONING_PROFILE_BASE64 APP_STORE_CONNECT_KEY_ID APP_STORE_CONNECT_ISSUER_ID \
  APP_STORE_CONNECT_PRIVATE_KEY PENLIFT_TESTFLIGHT_BUILD_NUMBER; do
  if [[ -z "${!variable:-}" ]]; then
    missing_variables="${missing_variables}${missing_variables:+, }$variable"
  fi
done
[[ -z "$missing_variables" ]] || fail "Missing required variables: $missing_variables."

command -v xcodegen >/dev/null || fail "Install XcodeGen before signing."
command -v python3 >/dev/null || fail "Python 3 is required."
xcode_version=$(xcodebuild -version 2>/dev/null) || fail "Xcode is unavailable."
[[ "$xcode_version" =~ ^Xcode[[:space:]]26\.3(\.[0-9]+)?([[:space:]]|$) ]] \
  || fail "Select Xcode 26.3 before signing."

build_number=$PENLIFT_TESTFLIGHT_BUILD_NUMBER
[[ "$build_number" =~ ^[1-9][0-9]*$ ]] || fail "The TestFlight build number must be a positive integer."
bundle_id=ae.one52.penlift
scheme=PenliftMobile
repo_root=$(cd "$(dirname "$0")/.." && pwd)
revision=$(git -C "$repo_root" rev-parse HEAD 2>/dev/null) || fail "Could not identify the Penlift source revision."
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/penlift-testflight.XXXXXXXX" 2>/dev/null) \
  || fail "Could not create a private directory for TestFlight signing."
keychain_path="$work/signing.keychain-db"
profiles_created=("")
keychain_created=false
search_list_changed=false
previous_keychains=("")
previous_keychain_count=0
success_message=''

cleanup() {
  local status=$?
  local failed=false
  trap - EXIT
  set +e
  local created_profile
  for created_profile in "${profiles_created[@]}"; do
    if [[ -n "$created_profile" ]]; then
      rm -f "$created_profile" || failed=true
    fi
  done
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
    report error "Could not fully clean up the temporary signing environment."
    (( status != 0 )) || status=1
  elif (( status == 0 )) && [[ -n "$success_message" ]]; then
    report notice "$success_message"
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Pass through only the deliberate, value-free errors defined in the Python validators.
validate_python() {
  local fallback=$1
  shift
  local diagnostics="$work/python-validation.log"
  local message=''
  if python3 "$@" 2> "$diagnostics"; then
    return 0
  fi
  IFS= read -r message < "$diagnostics" || true
  if [[ "$message" == 'Error: '* ]]; then
    fail "${message#Error: }"
  fi
  fail "$fallback"
}

# Keep secret values out of command output and off child process command lines where possible.
validate_python "Could not prepare the TestFlight signing inputs." - "$work" <<'PY'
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
validate_python "Could not inspect the Apple provisioning profile." - "$work/profile.plist" "$bundle_id" \
  > "$work/profile-settings" <<'PY'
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
profile_name = profile.get('Name')
if not isinstance(profile_name, str) or not profile_name.strip() or '\n' in profile_name or '\r' in profile_name:
    sys.exit('Error: The provisioning profile has no valid name.')
print(teams[0])
print(profile_id)
print(profile_name)
PY
{
  read -r team_id
  read -r profile_id
  IFS= read -r profile_name
} < "$work/profile-settings"

keychain_password=$(openssl rand -hex 32 2>/dev/null) || fail "Could not generate a temporary keychain password."
security list-keychains -d user > "$work/keychain-search-list" 2>/dev/null \
  || fail "Could not read the current signing keychain list."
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
rm -f "$work/distribution.p12" || fail "Could not remove the temporary certificate file."
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain_path" \
  >/dev/null 2>&1 || fail "Could not grant Xcode access to the temporary signing identity."
unset keychain_password
search_list_changed=true
security list-keychains -d user -s "$keychain_path" >/dev/null 2>&1 \
  || fail "Could not select the temporary signing keychain."

security find-identity -v -p codesigning "$keychain_path" > "$work/identities" 2>/dev/null \
  || fail "Could not inspect the imported signing identity."
certificate_hash=$(validate_python "Could not compare the signing identity with the profile." \
  - "$work/profile.plist" "$work/identities" <<'PY'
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

for profile_dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" \
  "$HOME/Library/MobileDevice/Provisioning Profiles"; do
  mkdir -p "$profile_dir" 2>/dev/null || fail "Could not open Xcode's provisioning profile directory."
  profile_path="$profile_dir/$profile_id.mobileprovision"
  if [[ -e "$profile_path" || -L "$profile_path" ]]; then
    cmp -s "$work/app.mobileprovision" "$profile_path" \
      || fail "A different provisioning profile already exists at the supplied UUID."
  else
    profiles_created+=("$profile_path")
    cp "$work/app.mobileprovision" "$profile_path" 2>/dev/null \
      || fail "Could not install the supplied provisioning profile for Xcode."
  fi
done

# Generate from the immutable commit in scratch space. Only the mobile Release target
# receives manual signing settings, leaving the Swift package and macOS target alone.
source_dir="$work/source"
mkdir "$source_dir" || fail "Could not create a directory for the archived source."
git -C "$repo_root" archive "$revision" 2>/dev/null | tar -xf - -C "$source_dir" 2>/dev/null \
  || fail "Could not prepare the exact release source revision for Xcode."
validate_python "Could not create the Xcode signing configuration." - "$source_dir" "$scheme" \
  "$team_id" "$profile_name" "$build_number" "$bundle_id" "$certificate_hash" "$work" <<'PY'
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
validate_python "Could not inspect the effective PenliftMobile Release build settings." \
  - "$work/build-settings.json" "$work/expected-build-settings.json" "$scheme" <<'PY'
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

if $verify_only; then
  success_message="TestFlight preflight verified signing assets, effective Release settings, and internal-only export support for Penlift build $build_number."
  exit 0
fi

report_xcode_errors() {
  local diagnostics
  diagnostics=$(python3 - "$1" "$source_dir" "$work" "$team_id" "$profile_id" "$profile_name" "$certificate_hash" <<'PY'
import os
from pathlib import Path
import re
import sys

log, source, work, team, profile, profile_name, identity = sys.argv[1:]
replacements = [
    (source + '/', ''), (work, '<temporary build directory>'), (str(Path.home()), '<home>'),
    (team, '<team ID>'), (profile, '<profile ID>'), (profile_name, '<profile name>'), (identity, '<certificate hash>'),
    (os.environ.get('APP_STORE_CONNECT_KEY_ID', ''), '<API key ID>'),
    (os.environ.get('APP_STORE_CONNECT_ISSUER_ID', ''), '<API issuer ID>'),
]
seen = set()
for line in Path(log).read_text(errors='replace').splitlines():
    if not re.search(r'\b(?:fatal )?error:|errSecInternalComponent|unable to build chain to self-signed root', line, re.I):
        continue
    for old, new in replacements:
        if old:
            line = re.sub(re.escape(old), lambda _: new, line, flags=re.I)
    line = re.sub(r'''(["“])Apple Distribution:[^"”]*["”]''', r'\1Apple Distribution:<redacted>"', line)
    line = re.sub(r'https?://\S+', '<URL>', line)
    line = re.sub(r'[^\x20-\x7e]+', ' ', line).strip()[:480]
    if line and line not in seen:
        print(line)
        seen.add(line)
        if len(seen) >= 8:
            break
PY
  ) || return 0
  while IFS= read -r line; do
    [[ -z "$line" ]] || report error "$line"
  done <<< "$diagnostics"
}

printf 'Archiving Penlift commit %s, build %s.\n' "$revision" "$build_number"
archive="$work/Penlift.xcarchive"
xcode_auth=(-authenticationKeyPath "$work/app-store-connect.p8"
  -authenticationKeyID "$APP_STORE_CONNECT_KEY_ID" -authenticationKeyIssuerID "$APP_STORE_CONNECT_ISSUER_ID")
if ! xcodebuild "${project_options[@]}" -archivePath "$archive" -allowProvisioningUpdates \
  "${xcode_auth[@]}" archive > "$work/archive.log" 2>&1; then
  report_xcode_errors "$work/archive.log"
  fail "The signed PenliftMobile Release archive failed."
fi
app="$archive/Products/Applications/Penlift.app"
codesign --verify --deep --strict "$app" > "$work/codesign.log" 2>&1 \
  || fail "The archived Penlift app did not pass code signature verification."
codesign -d --verbose=4 "$app" > "$work/signature" 2>&1 \
  || fail "Could not inspect the archived Penlift app signature."
grep -qxF "TeamIdentifier=$team_id" "$work/signature" \
  || fail "The archived Penlift app was signed for a different Apple team."
cmp -s "$work/app.mobileprovision" "$app/embedded.mobileprovision" \
  || fail "The archive did not embed the supplied App Store provisioning profile."
validate_python "Could not inspect the signed Penlift app's bundle metadata." \
  - "$app/Info.plist" "$bundle_id" "$build_number" <<'PY'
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
  "${xcode_auth[@]}" > "$work/upload.log" 2>&1; then
  # Report Apple diagnostic identifiers without printing the private upload log.
  apple_errors=$(grep -Eo 'ITMS-[0-9]+' "$work/upload.log" | sort -u | paste -s -d ',' - || true)
  if [[ -n "$apple_errors" ]]; then
    report error "Apple upload diagnostics: $apple_errors."
  fi
  report_xcode_errors "$work/upload.log"
  fail "The internal-only TestFlight upload failed. Verify App Store Connect access, the app record and the build number."
fi
grep -qF '** EXPORT SUCCEEDED **' "$work/upload.log" \
  || fail "Xcode did not confirm the TestFlight upload. Check App Store Connect before retrying this build number."
success_message="Xcode accepted Penlift build $build_number for internal TestFlight upload. App Store Connect processing is pending."
