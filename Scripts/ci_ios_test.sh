#!/bin/bash
# Build the iOS app for a device, then run its unit tests in an iPhone simulator.
# Needs the XCFramework from Scripts/build_thirdparty_ios.sh. The device build is
# not signed. This script must not read Developer ID or App Store Connect secrets.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR
# shellcheck source=ci_common.sh
source "${SCRIPT_DIR}/ci_common.sh"

if [[ "$(uname -s)" != "Darwin" ]]; then
  ci_die "ci_ios_test.sh must run on macOS."
fi

REPO_ROOT=$(ci_repo_root)
cd "${REPO_ROOT}"

xcode_major=$(ci_xcode_major)
if (( xcode_major < CI_MIN_RELEASE_XCODE_MAJOR )); then
  ci_die "The iOS app icon needs Xcode ${CI_MIN_RELEASE_XCODE_MAJOR} or later. This is Xcode ${xcode_major}."
fi

# The iOS target's search paths are fixed to this location under $HOME.
xcframework="${HOME}/Library/Caches/Tristimulator/ThirdParty/xcframeworks/TristimulatorThirdParty.xcframework"
if [[ ! -d "${xcframework}" ]]; then
  ci_die "Missing ${xcframework}. Run Scripts/build_thirdparty_ios.sh first."
fi

work="${RUNNER_TEMP:-$(mktemp -d)}"
derived="${work}/DerivedData-iOS"
results="${work}/TestResults"
mkdir -p "${derived}" "${results}"

ci_log "Building for a generic iOS device."
run_xcodebuild build \
  -project Tristimulator.xcodeproj \
  -scheme TristimulatoriOS \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "${derived}" \
  CODE_SIGNING_ALLOWED=NO

# Simulator names change with each Xcode, so use the first iPhone on the newest
# installed iOS runtime instead of a fixed name.
simulators=$(xcrun simctl list devices available --json)
simulator=$(SIMULATORS="${simulators}" python3 - <<'PY'
import json, os, re
best = None
for runtime, devices in json.loads(os.environ["SIMULATORS"])["devices"].items():
    match = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = (int(match.group(1)), int(match.group(2)))
    phones = [d for d in devices if d["name"].startswith("iPhone")]
    if phones and version >= (18, 0) and (best is None or version > best[0]):
        best = (version, phones[0])
if best:
    print(best[1]["udid"])
PY
)
if [[ -z "${simulator}" ]]; then
  xcrun simctl list runtimes >&2 || true
  ci_die "No iPhone simulator with iOS 18 or later is installed."
fi

ci_log "Testing in simulator ${simulator}."
run_xcodebuild test \
  -project Tristimulator.xcodeproj \
  -scheme TristimulatoriOS \
  -destination "platform=iOS Simulator,id=${simulator}" \
  -derivedDataPath "${derived}" \
  -resultBundlePath "${results}/TristimulatoriOS.xcresult" \
  -parallel-testing-enabled NO \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY=- \
  DEVELOPMENT_TEAM=
