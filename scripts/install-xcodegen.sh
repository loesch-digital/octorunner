#!/usr/bin/env bash
# Installs the pinned XcodeGen release. Update the version and checksum together:
# https://github.com/yonaskolb/XcodeGen/releases
set -euo pipefail

VERSION=2.49.1
SHA256=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
DESTINATION="${1:?Usage: install-xcodegen.sh <new-directory>}"

DOWNLOAD=$(mktemp -d)
trap 'rm -rf "$DOWNLOAD"' EXIT
curl --fail --silent --show-error --location --retry 3 \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip" -o "$DOWNLOAD/xcodegen.zip"
echo "$SHA256  $DOWNLOAD/xcodegen.zip" | shasum -a 256 --check --quiet
unzip -q "$DOWNLOAD/xcodegen.zip" -d "$DOWNLOAD"
mv "$DOWNLOAD/xcodegen" "$DESTINATION"
