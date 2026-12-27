#!/usr/bin/env bash
# Release archives are created only after Apple's acceptance and Gatekeeper validation.
set -euo pipefail

APP_PATH="${1:?Usage: sign-and-notarize.sh <app-path> <output.zip>}"
ZIP_PATH="${2:?Usage: sign-and-notarize.sh <app-path> <output.zip>}"

for name in MATCH_GIT_URL MATCH_PASSWORD MATCH_GIT_TOKEN APP_STORE_CONNECT_API_KEY_CONTENT APP_STORE_CONNECT_API_KEY_ID APP_STORE_CONNECT_API_KEY_ISSUER_ID; do
  if [[ -z "${!name:-}" ]]; then
    echo "Missing required release secret: ${name}" >&2
    exit 1
  fi
done
MATCH_GIT_BASIC_AUTHORIZATION=$(printf 'x-access-token:%s' "$MATCH_GIT_TOKEN" | base64 | tr -d '\n')
export MATCH_GIT_BASIC_AUTHORIZATION
if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
  printf '::add-mask::%s\n' "$MATCH_GIT_BASIC_AUTHORIZATION"
fi
unset MATCH_GIT_TOKEN
[[ -d "$APP_PATH" ]] || { echo "App not found: $APP_PATH" >&2; exit 1; }
# Prevent a stale archive from being mistaken for a successfully notarized release.
rm -f "$ZIP_PATH"
HELPER_PATH="$APP_PATH/Contents/MacOS/OctoRunnerBackgroundMonitor"
[[ -f "$HELPER_PATH" && -x "$HELPER_PATH" ]] || { echo "Background helper missing or not executable: $HELPER_PATH" >&2; exit 1; }
umask 077
SIGNING_DIR=$(mktemp -d)
KEYCHAIN_PATH="$SIGNING_DIR/release.keychain-db"
KEYCHAIN_PASSWORD=$(openssl rand -hex 32)
ORIGINAL_KEYCHAINS=()
while IFS= read -r keychain; do
  keychain="${keychain#"${keychain%%[![:space:]]*}"}"
  keychain="${keychain//\"/}"
  [[ -n "$keychain" ]] && ORIGINAL_KEYCHAINS+=("$keychain")
done < <(security list-keychains -d user)
cleanup() {
  # Restore the user's keychain search list before removing the temporary keychain.
  security list-keychains -d user -s ${ORIGINAL_KEYCHAINS[@]+"${ORIGINAL_KEYCHAINS[@]}"} >/dev/null 2>&1 || true
  security delete-keychain "$KEYCHAIN_PATH" >/dev/null 2>&1 || true
  rm -rf "$SIGNING_DIR"
}
trap cleanup EXIT

printf '%s' "$APP_STORE_CONNECT_API_KEY_CONTENT" > "$SIGNING_DIR/AuthKey.p8"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
security set-keychain-settings -lut 21600 "$KEYCHAIN_PATH"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
# Match imports the existing certificate/private key and configures signing access.
CI=true MATCH_KEYCHAIN_NAME="$KEYCHAIN_PATH" MATCH_KEYCHAIN_PASSWORD="$KEYCHAIN_PASSWORD" \
  bundle exec fastlane mac sync_certificates
# codesign resolves the certificate chain through the keychain search list.
security list-keychains -d user -s "$KEYCHAIN_PATH" ${ORIGINAL_KEYCHAINS[@]+"${ORIGINAL_KEYCHAINS[@]}"}
IDENTITY=$(security find-identity -v -p codesigning "$KEYCHAIN_PATH" \
  | sed -nE '/"Developer ID Application:/s/.*\) ([A-Fa-f0-9]{40}) .*/\1/p' | head -1)
[[ -n "$IDENTITY" ]] || { echo "No valid Developer ID Application identity in certificate." >&2; exit 1; }
echo "Signing with the Developer ID identity from the temporary keychain."

codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN_PATH" \
  --options runtime --timestamp "$HELPER_PATH"
codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN_PATH" \
  --options runtime --timestamp --entitlements App/OctoRunner.entitlements "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$SIGNING_DIR/submission.zip"
NOTARY_KEY=(--key "$SIGNING_DIR/AuthKey.p8" --key-id "$APP_STORE_CONNECT_API_KEY_ID" --issuer "$APP_STORE_CONNECT_API_KEY_ISSUER_ID")
NOTARY_EXIT=0
xcrun notarytool submit "$SIGNING_DIR/submission.zip" "${NOTARY_KEY[@]}" \
  --wait --timeout 30m --output-format json > "$SIGNING_DIR/notarization.json" || NOTARY_EXIT=$?
NOTARY_RESULT=$(python3 - "$SIGNING_DIR/notarization.json" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as result:
        response = json.load(result)
except ValueError:
    response = {}
print(response.get("id", ""), response.get("status", ""), sep="|")
PY
)
if [[ "$NOTARY_EXIT" != 0 || "${NOTARY_RESULT#*|}" != Accepted ]]; then
  echo "Apple notarization failed (notarytool exit code $NOTARY_EXIT):" >&2
  cat "$SIGNING_DIR/notarization.json" >&2
  if [[ -n "${NOTARY_RESULT%%|*}" ]]; then
    xcrun notarytool log "${NOTARY_RESULT%%|*}" "${NOTARY_KEY[@]}" >&2 || true
  fi
  exit 1
fi
echo "Apple notarization accepted."
xcrun stapler staple "$APP_PATH"
xcrun stapler validate "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
spctl --assess --type execute --verbose=2 "$APP_PATH"
mkdir -p "$(dirname "$ZIP_PATH")"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"
