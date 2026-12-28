#!/bin/zsh
# Automated test suite for YTD (Swift core + DaVinciPlugin JS). Runs in a few seconds with CLT + Node.
# shared/cases.json is run by both apps; ./sync.mjs also runs the Windows app's tests and compares the two.
set -euo pipefail
cd "$(dirname "$0")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "→ Compiling & running Swift unit tests"
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
    Sources/YTD/Tools.swift \
    Sources/YTD/Errors.swift \
    Sources/YTD/Cookies.swift \
    Sources/YTD/Advanced.swift \
    Sources/YTD/Models.swift \
    Sources/YTD/Report.swift \
    Tests/shared_cases.swift \
    Tests/swift_tests.swift \
    -o "$TMP/ytd-tests"
"$TMP/ytd-tests"

echo "→ Checking DaVinciPlugin JS syntax & running unit tests"
for f in DaVinciPlugin/*.js; do
    node --check "$f"
done
node --test Tests/davinci.test.mjs

echo "✓ All automated tests passed"
