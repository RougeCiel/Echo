#!/bin/zsh
# Offline unit tests of MonochromeKit (macOS), on recorded fixtures.
# Usage: tools/run-tests.sh
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null || { echo "brew install xcodegen"; exit 1; }
xcodegen generate --quiet
xcodebuild test -project Monochrome.xcodeproj -scheme MonochromeMac \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO -quiet
