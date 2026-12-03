#!/usr/bin/env bash
# Everything CI runs, in the same order, so a push does not discover the
# failure. `scripts/build-app.sh` also generates the icon and signs the bundle.
set -euo pipefail
cd "$(dirname "$0")/.."

SWIFT_BIN="/usr/bin/swift"
if [ ! -x "$SWIFT_BIN" ]; then
    SWIFT_BIN="$(xcrun -f swift 2>/dev/null || command -v swift)"
fi

echo "== swift build"
"$SWIFT_BIN" build

echo "== self tests"
PEG_SELFTEST=1 "$("$SWIFT_BIN" build --show-bin-path)/Peg"

echo "== app bundle"
bash scripts/build-app.sh
