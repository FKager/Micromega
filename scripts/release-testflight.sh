#!/bin/zsh
# Builds a Release archive, signs it for the App Store, uploads it to
# App Store Connect and waits until TestFlight has processed it. The
# "Internal" group has access to all builds, so testers get it automatically.
#
# Usage:  scripts/release-testflight.sh 1.0.0 ["German What-to-Test notes"]
#
# Needs (all on this Mac, nothing secret in the repo):
#   - asc configured with the App Store Connect API key (~/.asc/config.json)
#   - the API key .p8 in ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8
#   - the Apple Distribution identity as .p12 + .p12.password in $SIGNING_DIR
#     (default: the folder the HOTO Waage setup created; the certificate is
#     team-wide, so all apps of the team can use it)
#   - the App Store profile "MicroController AppStore" (downloaded if missing)
set -euo pipefail
cd "${0:A:h}/.."

VERSION=${1:?usage: $0 <version like 1.0.0> ["notes"]}
NOTES=${2:-}
[[ $VERSION =~ '^[0-9]+(\.[0-9]+){0,2}$' ]] || { print -u2 "Version '$VERSION' is not like 1.2.3"; exit 1; }

APP_ID=6844551897
BUNDLE_ID=it.a11y.MicroController
TEAM_ID=5Q57Y9YT8J
PROFILE_NAME="MicroController AppStore"
SIGNING_DIR=${SIGNING_DIR:-"$HOME/Library/Application Support/HotoWaage-signing"}
KEY_ID=${ASC_KEY_ID:-HAHVVGS3NX}
ISSUER_ID=${ASC_ISSUER_ID:-f7dc096f-b352-41be-b24d-35ffa14dfec5}

log() { print -- "▸ $*" >&2; }
fail() { print -u2 -- "✗ $*"; exit 1; }

[[ -z $(git status --porcelain) ]] || fail "Working tree not clean: commit first, so the build matches a commit."
[[ -f "$HOME/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8" ]] || fail "API key AuthKey_$KEY_ID.p8 missing"
P12=$(print -l "$SIGNING_DIR"/distribution-*.p12(N) | head -1)
[[ -n $P12 && -f "$P12.password" ]] || fail "No distribution-*.p12 (+ .password) in $SIGNING_DIR"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/micromega-release.XXXXXX")
KEYCHAIN="$WORK/signing.keychain-db"
KEYCHAIN_PW=$(uuidgen)
ORIGINAL_KEYCHAINS=("${(@f)$(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')}")
cleanup() {
  security list-keychains -d user -s "${ORIGINAL_KEYCHAINS[@]}" 2>/dev/null || true
  security delete-keychain "$KEYCHAIN" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

# Build number: one above the highest uploaded so far.
# A fresh upload can take a long time to show up in App Store Connect, so the
# build numbers recorded in the release tags ("… (build N)") count as well.
LAST_ASC=$(asc builds list --app "$APP_ID" --paginate --fields version --output json \
  | python3 -c 'import json,sys; v=[int(b["attributes"]["version"]) for b in json.load(sys.stdin).get("data",[]) if b["attributes"].get("version","").isdigit()]; print(max(v) if v else 0)')
LAST_TAG=$(git tag -l 'v*' --format='%(contents)' | grep -oE '\(build [0-9]+\)' | grep -oE '[0-9]+' | sort -n | tail -1)
BUILD=$(( (LAST_ASC > ${LAST_TAG:-0} ? LAST_ASC : ${LAST_TAG:-0}) + 1 ))
if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
  fail "Version $VERSION was released already (tag v$VERSION); use a higher version."
fi
log "Micromega Control $VERSION ($BUILD), commit $(git rev-parse --short HEAD)"

# Temporary keychain with the distribution identity, searched before login.
security create-keychain -p "$KEYCHAIN_PW" "$KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PW" "$KEYCHAIN"
security import "$P12" -P "$(<"$P12.password")" -A -t cert -f pkcs12 -k "$KEYCHAIN" >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -k "$KEYCHAIN_PW" "$KEYCHAIN" >/dev/null
security list-keychains -d user -s "$KEYCHAIN" "${ORIGINAL_KEYCHAINS[@]}"
DIST_SHA1=$(security find-identity -v -p codesigning "$KEYCHAIN" | awk '/"(Apple|iPhone) Distribution:/ {print $2; exit}')
[[ -n $DIST_SHA1 ]] || fail "No distribution identity in $P12"

# App Store profile: use the installed one, else download it.
PROFILES="$HOME/Library/MobileDevice/Provisioning Profiles"
PROFILE_UUID=""
for f in "$PROFILES"/*.mobileprovision(N); do
  security cms -D -i "$f" > "$WORK/p.plist" 2>/dev/null || continue
  [[ $(/usr/libexec/PlistBuddy -c "Print :Name" "$WORK/p.plist" 2>/dev/null) == "$PROFILE_NAME" ]] || continue
  exp=$(/usr/libexec/PlistBuddy -c "Print :ExpirationDate" "$WORK/p.plist")
  [[ $(date -j -f "%a %b %d %T %Z %Y" "$exp" +%s 2>/dev/null || echo 0) -gt $(date +%s) ]] || continue
  PROFILE_UUID=$(/usr/libexec/PlistBuddy -c "Print :UUID" "$WORK/p.plist"); break
done
if [[ -z $PROFILE_UUID ]]; then
  log "Downloading profile \"$PROFILE_NAME\""
  asc profiles list --profile-type IOS_APP_STORE --output json > "$WORK/profiles.json"
  PROFILE_UUID=$(python3 - "$WORK/profiles.json" "$PROFILE_NAME" "$PROFILES" <<'PY'
import json, sys, base64, os
data, name, folder = json.load(open(sys.argv[1]))["data"], sys.argv[2], sys.argv[3]
for p in data:
    a = p["attributes"]
    if a["name"] == name and a["profileState"] == "ACTIVE":
        os.makedirs(folder, exist_ok=True)
        open(os.path.join(folder, a["uuid"] + ".mobileprovision"), "wb").write(base64.b64decode(a["profileContent"]))
        print(a["uuid"]); break
PY
)
  [[ -n $PROFILE_UUID ]] || fail "Profile \"$PROFILE_NAME\" not found or not active (recreate with asc profiles create)"
fi
log "Profile $PROFILE_UUID, identity $DIST_SHA1"

log "Generating project and archiving (Release)…"
xcodegen generate --quiet
xcodebuild archive \
  -project MicromegaControl.xcodeproj -scheme MicromegaControl -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$WORK/MicromegaControl.xcarchive" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
  DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$DIST_SHA1" PROVISIONING_PROFILE_SPECIFIER="$PROFILE_UUID" \
  OTHER_CODE_SIGN_FLAGS="--keychain $KEYCHAIN" \
  -quiet > "$WORK/archive.log" 2>&1 || { tail -40 "$WORK/archive.log" >&2; fail "Archive failed"; }

cat > "$WORK/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>$DIST_SHA1</string>
  <key>provisioningProfiles</key>
  <dict><key>$BUNDLE_ID</key><string>$PROFILE_UUID</string></dict>
  <key>destination</key><string>export</string>
  <key>uploadSymbols</key><true/>
</dict>
</plist>
EOF
log "Exporting IPA…"
xcodebuild -exportArchive -archivePath "$WORK/MicromegaControl.xcarchive" \
  -exportOptionsPlist "$WORK/ExportOptions.plist" -exportPath "$WORK/export" \
  > "$WORK/export.log" 2>&1 || { tail -40 "$WORK/export.log" >&2; fail "Export failed"; }
IPA=$(print -l "$WORK"/export/*.ipa(N) | head -1)
[[ -n $IPA ]] || fail "No .ipa exported"

# Keep the dSYMs for crash symbolication.
mkdir -p build/dSYMs
ditto "$WORK/MicromegaControl.xcarchive/dSYMs" "build/dSYMs/$VERSION-$BUILD"

log "Uploading to App Store Connect…"
xcrun altool --upload-app -f "$IPA" -t ios --apiKey "$KEY_ID" --apiIssuer "$ISSUER_ID" \
  > "$WORK/upload.log" 2>&1 || { tail -30 "$WORK/upload.log" >&2; fail "Upload failed"; }

if ! git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
  git tag -a "v$VERSION" -m "${NOTES:-v$VERSION} (build $BUILD)"
  log "Tagged v$VERSION"
fi
git push -q origin "v$VERSION" && log "Pushed tag v$VERSION" \
  || log "Tag v$VERSION not pushed; push later with: git push origin v$VERSION"

log "Waiting for TestFlight processing (usually 5–30 minutes)…"
asc builds wait --app "$APP_ID" --build-number "$BUILD" --platform IOS \
  --timeout 60m --poll-interval 30s --fail-on-invalid --output table >&2 \
  || fail "Build $BUILD not processed yet; check later with: asc builds list --app $APP_ID"

if [[ -n $NOTES ]]; then
  asc builds test-notes create --app "$APP_ID" --build-number "$BUILD" --platform IOS \
    --version "$VERSION" --locale de-DE --whats-new "$NOTES" --output table >/dev/null \
    && log "What-to-Test notes set" || log "Notes not set (already there?)"
fi
log "Done: Micromega Control $VERSION ($BUILD) is in TestFlight for the Internal group."
