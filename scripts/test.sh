#!/bin/bash
# Runs the HuddleCore tests with only the Command Line Tools installed.
set -euo pipefail
cd "$(dirname "$0")/.."
CLT=/Library/Developer/CommandLineTools
[ -d "$CLT/SDKs/MacOSX26.5.sdk" ] && export SDKROOT="$CLT/SDKs/MacOSX26.5.sdk"
swift test -Xswiftc -plugin-path -Xswiftc "$CLT/usr/lib/swift/host/plugins/testing" "$@"
