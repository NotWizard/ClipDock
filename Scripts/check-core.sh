#!/bin/bash
# Run after Scripts/build.sh. Every storage case needs a fresh process.
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/ClipDock.app/Contents/MacOS/Trove
"$app" --selftest
"$app" --check-updates
"$app" --check-capture
"$app" --check-ocr
for scenario in retention dynamic-limit pending-delete corrupt backup-recovery missing-primary \
    unreadable future-version delete-failure erase-failure trim-failure backup-failure \
    pinboard-create dedupe startup-cleanup missing-manifest recovery-cleanup \
    matching-manifests distinct-manifests payload-lifetime; do
    "$app" --check-store "$scenario"
done
