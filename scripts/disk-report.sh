#!/usr/bin/env bash
# Read-only disk usage report for a checkout and shared Xcode storage.
set -euo pipefail

repo=$(git -C "${1:-.}" rev-parse --show-toplevel)
status=0

report() {
  for path in "$@"; do
    if [[ -d "$path" ]]; then
      du -sh "$path" || status=1
    fi
  done
}

printf 'Repository storage (%s)\n' "$repo"
report "$repo/DerivedData" "$repo/SPMCache" "$repo/.build" "$repo/Archives" \
  "$repo/build" "$repo/dist" "$repo"/Packages/*/.build

printf '\nShared host storage (all repositories)\n'
report "$HOME/Library/Developer/Xcode/DerivedData" \
  "$HOME/Library/Developer/Xcode/Archives" \
  "$HOME/Library/Developer/CoreSimulator/Devices" \
  "$HOME/Library/Developer/CoreSimulator/Profiles/Runtimes" \
  /Library/Developer/CoreSimulator/Profiles/Runtimes \
  /Library/Developer/CoreSimulator/Volumes

exit "$status"
