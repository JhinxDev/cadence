#!/usr/bin/env bash
set -euo pipefail

# Which iPhone to test: the large one (with the core tests and the icon check), the small one,
# or both when nothing is given.
phone="${2:-both}"
if [[ $# -lt 1 || $# -gt 2 || ! "$phone" =~ ^(large|small|both)$ || "$(uname -s)" != "Darwin" ]]; then
  echo "Usage on macOS: bash scripts/qualify-ios.sh NEW_EVIDENCE_DIRECTORY [large|small]" >&2
  exit 2
fi

mkdir -p "$1"
evidence="$(cd -- "$1" && pwd -P)"
cd -- "$(dirname "$0")/.."
root="$PWD"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/cadence-ios.XXXXXXXX")"
device=""
small=""

cleanup() {
  local status=$?
  local each
  for each in $device $small; do
    xcrun simctl shutdown "$each" >/dev/null 2>&1 || true
    xcrun simctl delete "$each" >/dev/null 2>&1 || true
  done
  rm -rf -- "$scratch" || true
  exit "$status"
}
trap cleanup EXIT

{
  git rev-parse HEAD || true
  xcodebuild -version
  swift --version
  xcodegen --version
} > "$evidence/toolchain.txt"

# Verify iOS + CarPlay opaque RGB icons before building
if [[ "$phone" != small ]]; then
  python3 "$root/scripts/verify_app_icons.py" "$root/ios/Cadence/Resources/Assets.xcassets/AppIcon.appiconset" \
    2>&1 | tee "$evidence/appicon-check.log"
fi

# Generate Cadence.xcodeproj cleanly from ios/project.yml
(cd "$root/ios" && xcodegen generate)

# Newest iOS runtime, its newest "Pro Max" iPhone, and its small iPhone when it has one
xcrun simctl list runtimes -j > "$scratch/runtimes.json"
template="$(python3 - "$scratch/runtimes.json" <<'PY'
import json
import re
import sys

rows = [
    row for row in json.load(open(sys.argv[1]))["runtimes"]
    if row.get("isAvailable") and ".iOS-" in row["identifier"]
]
if not rows:
    sys.exit("No available iPhone Simulator runtime found.")
runtime = max(rows, key=lambda row: tuple(map(int, row["version"].split("."))))
phones = [d for d in runtime.get("supportedDeviceTypes", []) if d["name"].startswith("iPhone")]
if not phones:
    sys.exit("The newest runtime has no iPhone.")

def rank(device):
    match = re.fullmatch(r"iPhone (\d+) Pro Max", device["name"])
    return (int(match.group(1)) if match else 0, device["identifier"])

small = next((d["identifier"] for d in phones if d["name"].startswith("iPhone SE")), "")
print(max(phones, key=rank)["identifier"], runtime["identifier"], small, sep="\t")
PY
)"
IFS=$'\t' read -r device_type runtime small_type <<< "$template"
printf 'Device type: %s\nRuntime: %s\nSmall device type: %s\n' "$device_type" "$runtime" "$small_type" \
  > "$evidence/simulator.txt"

if [[ "$phone" != small ]]; then
  device="$(xcrun simctl create "Cadence Qualification" "$device_type" "$runtime")"
fi
if [[ "$phone" != large && -n "$small_type" ]]; then
  small="$(xcrun simctl create "Cadence Small" "$small_type" "$runtime")"
fi
if [[ -z "$device$small" ]]; then
  echo "The newest iOS runtime has no small iPhone." >&2
  exit 1
fi

xcodebuild_args=(
  -project "$root/ios/Cadence.xcodeproj"
  -scheme Cadence
  -configuration Debug
  -derivedDataPath "$scratch/derived"
  CODE_SIGNING_ALLOWED=NO
)

# Build the app and its UI tests first, so that compile errors show within minutes
xcodebuild build-for-testing "${xcodebuild_args[@]}" -destination "platform=iOS Simulator,id=${device:-$small}" \
  2>&1 | tee "$evidence/ios-build.log"

if [[ "$phone" != small ]]; then
  true
fi

# Boots a simulator with the clock, signal and battery that store pictures show
boot() {
  xcrun simctl bootstatus "$1" -b >> "$evidence/boot.log" 2>&1
  xcrun simctl status_bar "$1" override --time 9:41 --dataNetwork wifi --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
}

# Watches the app and the machine from outside while the test runs
mkdir -p "$evidence/samples"
(
  while true; do
    now="$(date +%s)"
    pid="$(pgrep -x Cadence | head -1 || true)"
    if [[ -n "$pid" ]]; then
      sample "$pid" 1 20 -mayDie -file "$evidence/samples/$now.txt" >/dev/null 2>&1 || true
    fi
    { echo "== $now"; top -l 1 -n 7 -o cpu -stats pid,command,cpu,mem,state | sed -n '3,20p'; sysctl vm.swapusage; } \
      >> "$evidence/machine.log" 2>/dev/null || true
    sleep 2
  done
) &
watcher=$!

# A failed test must not stop the second phone or the export of the evidence
failed=0

if [[ -n "$device" ]]; then
  mkdir -p "$evidence/screenshots"
  boot "$device"
  export TEST_RUNNER_CADENCE_SCREENSHOT_DIR="$evidence/screenshots"
  xcodebuild test-without-building "${xcodebuild_args[@]}" \
    -destination "platform=iOS Simulator,id=$device" -only-testing:CadenceUITests/CadenceUITests/testProbeFreeze \
    -resultBundlePath "$evidence/CadenceUI.xcresult" \
    -parallel-testing-enabled NO \
    2>&1 | tee "$evidence/ios-tests.log" || failed=1

  xcrun xcresulttool get test-results summary --path "$evidence/CadenceUI.xcresult" \
    > "$evidence/test-summary.json" || true

  # Export PNG attachments from xcresult as guaranteed fallback
  xcrun xcresulttool export attachments \
    --path "$evidence/CadenceUI.xcresult" \
    --output-path "$evidence/screenshots-xcresult" || true
fi

# The crowded screens once more on a small phone without a home indicator
if [[ -n "$small" ]]; then
  mkdir -p "$evidence/screenshots-small"
  boot "$small"
  export TEST_RUNNER_CADENCE_SCREENSHOT_DIR="$evidence/screenshots-small"
  only=()
  for name in ProbeFreeze; do
    only+=("-only-testing:CadenceUITests/CadenceUITests/test$name")
  done
  xcodebuild test-without-building "${xcodebuild_args[@]}" \
    -destination "platform=iOS Simulator,id=$small" "${only[@]}" \
    -resultBundlePath "$evidence/CadenceSmall.xcresult" \
    -parallel-testing-enabled NO \
    2>&1 | tee "$evidence/ios-small-tests.log" || failed=1
fi

kill "$watcher" 2>/dev/null || true
exit "$failed"
