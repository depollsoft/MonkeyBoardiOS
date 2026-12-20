#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat <<'EOF'
Usage: Scripts/ci.sh [options]

Modes (combine any; default with no mode flags runs --unit --ui --archive):
  --delivery               Validate fastlane Ruby files, scripts, and plists
  --unit                   Build and run KeyboardTests on an iPhone simulator
  --ui                     Build and run KeyboardUITests on an iPhone simulator
  --archive                Build and verify an unsigned Release iOS archive

Options:
  --only-testing <spec>    Pass -only-testing:<spec> to test runs (repeatable)
  --skip-testing <spec>    Pass -skip-testing:<spec> to test runs (repeatable)
  --derived-data <path>    DerivedData directory (default: temporary directory)
  --module-cache <path>    Clang module cache path (CLANG_MODULE_CACHE_PATH)
  --result-bundle <path>   Explicit .xcresult path (when running one test mode)
  --archive-path <path>    Explicit .xcarchive path (default: temp directory)
  --ci-archive             Use DEBUG_INFORMATION_FORMAT=dwarf and SWIFT_COMPILATION_MODE=singlefile
  --retry-ui <count>       Retry failing UI tests up to <count> iterations (default: 1)
  --unit-opt <level>       Override SWIFT_OPTIMIZATION_LEVEL for unit tests (e.g. -O)
  -h, --help               Show this help
EOF
}

run_delivery=0
run_unit=0
run_ui=0
run_archive=0
ci_archive="${MB_CI_FAST_ARCHIVE:-0}"
retry_ui="${MB_UI_TEST_ITERATIONS:-1}"
unit_opt="${MB_UNIT_SWIFT_OPT:-}"
derived_data=""
module_cache="${MB_MODULE_CACHE_DIR:-}"
result_bundle=""
archive_path=""
only_testing=()
skip_testing=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --delivery) run_delivery=1; shift ;;
    --unit) run_unit=1; shift ;;
    --ui) run_ui=1; shift ;;
    --archive) run_archive=1; shift ;;
    --only-testing) only_testing+=("$2"); shift 2 ;;
    --skip-testing) skip_testing+=("$2"); shift 2 ;;
    --derived-data) derived_data="$2"; shift 2 ;;
    --module-cache) module_cache="$2"; shift 2 ;;
    --result-bundle) result_bundle="$2"; shift 2 ;;
    --archive-path) archive_path="$2"; shift 2 ;;
    --ci-archive) ci_archive=1; shift ;;
    --retry-ui) retry_ui="$2"; shift 2 ;;
    --unit-opt) unit_opt="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ $run_delivery -eq 0 && $run_unit -eq 0 && $run_ui -eq 0 && $run_archive -eq 0 ]]; then
  run_unit=1
  run_ui=1
  run_archive=1
fi

if [[ -n "${DEVELOPER_DIR:-}" && ! -d "$DEVELOPER_DIR" ]]; then
  echo "::warning::Configured DEVELOPER_DIR ($DEVELOPER_DIR) does not exist; falling back to system default Xcode." >&2
  unset DEVELOPER_DIR
fi

now_sec() {
  echo "$SECONDS"
}

elapsed_sec() {
  echo "$(( $2 - $1 ))"
}

work="$(mktemp -d "${TMPDIR:-/tmp}/monkeyboard.XXXXXX")"
if [[ -z "$derived_data" ]]; then
  derived_data="$work/DerivedData"
fi
if [[ -z "$archive_path" ]]; then
  archive_path="$work/MonkeyBoard.xcarchive"
fi

common_build_flags=(
  COMPILER_INDEX_STORE_ENABLE=NO
)
if [[ -n "$module_cache" ]]; then
  mkdir -p "$module_cache"
  common_build_flags+=("CLANG_MODULE_CACHE_PATH=$module_cache")
fi

run_delivery_checks() {
  local t0 t1
  t0="$(now_sec)"
  echo "==> Validating delivery configuration"
  ruby -c fastlane/Fastfile
  ruby -c fastlane/delivery.rb
  ruby -c fastlane/release_notes.rb
  ruby Scripts/test-delivery.rb
  python3 -m unittest Scripts/test-fetch-pr-commits.py
  python3 -m unittest Scripts/test-report-xcresult.py
  plutil -lint \
    App/Info.plist \
    Extension/Info.plist \
    Keyboard/PrivacyInfo.xcprivacy \
    fastlane/CloudExport.plist \
    fastlane/CloudAdHocExport.plist
  t1="$(now_sec)"
  echo "[timing] delivery_checks=$(elapsed_sec "$t0" "$t1")s"
}

select_simulator() {
  if [[ -n "${SIMULATOR_UDID:-}" ]]; then
    echo "$SIMULATOR_UDID"
    return
  fi
  local sdk_version
  sdk_version="$(xcrun --sdk iphonesimulator --show-sdk-version 2>/dev/null || echo "")"
  xcrun simctl list devices available -j | SDK_VERSION="$sdk_version" IS_CI="${CI:-false}" python3 -c '
import json, os, re, sys

sdk_raw = os.environ.get("SDK_VERSION", "")
sdk_ver = tuple(map(int, re.findall(r"\d+", sdk_raw))) if sdk_raw else ()
is_ci = os.environ.get("IS_CI", "").lower() == "true"

choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if ".iOS-" not in runtime:
        continue
    version = tuple(map(int, re.findall(r"\d+", runtime)))
    if version < (18,):
        continue
    # Match simulator runtime <= active Xcode SDK version to prevent cross-version
    # DTServiceHubClient service-hub disconnects on hosted runners.
    sdk_compatible = (not sdk_ver) or (version <= sdk_ver)
    for device in devices:
        model = device["deviceTypeIdentifier"].split(".")[-1]
        if model.startswith("iPhone-"):
            prefer_booted = (not is_ci) and (device.get("state") == "Booted")
            choices.append((
                sdk_compatible,
                "Duo" not in model,
                version,
                prefer_booted,
                model.endswith("-Pro"),
                model,
                device["udid"],
                device.get("name", model),
                ".".join(map(str, version)),
            ))

if not choices:
    sys.exit("No compatible iPhone simulator found")
best = max(choices)
print(f"{best[6]}|{best[7]}|iOS {best[8]}")
'
}

boot_pid=""
boot_status_file="$work/sim_boot.status"

start_simulator_boot() {
  local udid="$1"
  python3 - "$udid" "$boot_status_file" <<'PY' &
import subprocess, sys, time

udid, out_path = sys.argv[1], sys.argv[2]
t0 = time.monotonic()

def run(cmd, timeout=120):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=False)

for attempt in (1, 2):
    run(["xcrun", "simctl", "boot", udid], timeout=60)
    try:
        res = run(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=120)
        if res.returncode == 0:
            elapsed = time.monotonic() - t0
            with open(out_path, "w", encoding="utf-8") as f:
                f.write(f"ok {elapsed:.1f} attempt={attempt}\n")
            sys.exit(0)
    except subprocess.TimeoutExpired:
        pass
    if attempt == 1:
        run(["xcrun", "simctl", "shutdown", udid], timeout=30)
        time.sleep(2)

elapsed = time.monotonic() - t0
with open(out_path, "w", encoding="utf-8") as f:
    f.write(f"failed {elapsed:.1f}\n")
sys.exit(1)
PY
  boot_pid=$!
}

wait_simulator_boot() {
  if [[ -z "$boot_pid" ]]; then
    return
  fi
  local t0 t1
  t0="$(now_sec)"
  if ! wait "$boot_pid"; then
    echo "::warning::Simulator pre-boot failed ($(cat "$boot_status_file" 2>/dev/null || true)); letting xcodebuild recover."
  fi
  boot_pid=""
  t1="$(now_sec)"
  local info
  info="$(cat "$boot_status_file" 2>/dev/null || echo "unknown")"
  echo "[timing] sim_boot_wait=$(elapsed_sec "$t0" "$t1")s (bg_boot: $info)"
}

cleanup() {
  if [[ -n "$boot_pid" ]]; then
    kill "$boot_pid" 2>/dev/null || true
    wait "$boot_pid" 2>/dev/null || true
  fi
}
trap cleanup EXIT

run_test_suite() {
  local kind="$1"
  local scheme="$2"
  local label="$3"
  local udid="$4"
  local xcresult="$5"
  shift 5
  local extra_build_flags=("$@")

  local t_build0 t_build1 t_test0 t_test1 status=0
  local filter_args=()
  for spec in "${only_testing[@]+"${only_testing[@]}"}"; do
    filter_args+=("-only-testing:$spec")
  done
  for spec in "${skip_testing[@]+"${skip_testing[@]}"}"; do
    filter_args+=("-skip-testing:$spec")
  done

  local retry_args=()
  if [[ "$kind" == "ui" && "$retry_ui" -gt 1 ]]; then
    retry_args=(-retry-tests-on-failure -test-iterations "$retry_ui")
  fi

  echo "==> Building $label (scheme $scheme)"
  t_build0="$(now_sec)"
  xcodebuild \
    -project MonkeyBoard.xcodeproj \
    -scheme "$scheme" \
    -derivedDataPath "$derived_data" \
    -destination "platform=iOS Simulator,id=$udid" \
    -enableCodeCoverage NO \
    "${common_build_flags[@]}" \
    "${extra_build_flags[@]+"${extra_build_flags[@]}"}" \
    -quiet \
    build-for-testing
  t_build1="$(now_sec)"
  echo "[timing] ${kind}_build=$(elapsed_sec "$t_build0" "$t_build1")s"

  wait_simulator_boot

  rm -rf "$xcresult"
  echo "==> Running $label on $udid"
  t_test0="$(now_sec)"
  xcodebuild \
    -project MonkeyBoard.xcodeproj \
    -scheme "$scheme" \
    -derivedDataPath "$derived_data" \
    -destination "platform=iOS Simulator,id=$udid" \
    -parallel-testing-enabled NO \
    -enableCodeCoverage NO \
    -resultBundlePath "$xcresult" \
    -collect-test-diagnostics never \
    "${retry_args[@]+"${retry_args[@]}"}" \
    "${filter_args[@]+"${filter_args[@]}"}" \
    test-without-building || status=$?
  t_test1="$(now_sec)"
  echo "[timing] ${kind}_test=$(elapsed_sec "$t_test0" "$t_test1")s"

  python3 Scripts/report-xcresult.py "$xcresult" "$label" || true
  if [[ $status -ne 0 ]]; then
    echo "Result bundle preserved at $xcresult" >&2
    return "$status"
  fi
}

run_archive_check() {
  local t0 t1 t2
  local extra_flags=()
  if [[ "$ci_archive" == "1" ]]; then
    # CI verifies the unsigned bundle and discards the archive, so compile files
    # in parallel (singlefile) and skip dsymutil. Deploy workflows keep wholemodule + dSYM.
    extra_flags+=(DEBUG_INFORMATION_FORMAT=dwarf SWIFT_COMPILATION_MODE=singlefile)
  fi
  rm -rf "$archive_path"
  echo "==> Building unsigned Release iOS archive"
  t0="$(now_sec)"
  xcodebuild \
    -project MonkeyBoard.xcodeproj \
    -scheme MonkeyBoard \
    -derivedDataPath "$derived_data" \
    -destination 'generic/platform=iOS' \
    -configuration Release \
    -archivePath "$archive_path" \
    CODE_SIGNING_ALLOWED=NO \
    "${common_build_flags[@]}" \
    "${extra_flags[@]+"${extra_flags[@]}"}" \
    -quiet \
    archive
  t1="$(now_sec)"
  echo "[timing] archive_build=$(elapsed_sec "$t0" "$t1")s"

  python3 Scripts/verify-archive.py "$archive_path"
  t2="$(now_sec)"
  echo "[timing] archive_verify=$(elapsed_sec "$t1" "$t2")s"
}

overall_t0="$(now_sec)"

if [[ $run_delivery -eq 1 ]]; then
  run_delivery_checks
fi

if [[ $run_unit -eq 1 || $run_ui -eq 1 || $run_archive -eq 1 ]]; then
  xcodebuild -version
fi

if [[ $run_unit -eq 1 || $run_ui -eq 1 ]]; then
  sim_t0="$(now_sec)"
  sim_info="$(select_simulator)"
  simulator="${sim_info%%|*}"
  sim_t1="$(now_sec)"
  echo "Selected simulator: $sim_info"
  echo "[timing] sim_select=$(elapsed_sec "$sim_t0" "$sim_t1")s"
  start_simulator_boot "$simulator"
fi

if [[ $run_unit -eq 1 ]]; then
  unit_xcresult="${result_bundle:-$work/UnitTests.xcresult}"
  unit_flags=()
  if [[ -n "$unit_opt" ]]; then
    unit_flags+=("SWIFT_OPTIMIZATION_LEVEL=$unit_opt")
  fi
  run_test_suite "unit" "KeyboardTests" "Unit Tests" "$simulator" "$unit_xcresult" "${unit_flags[@]+"${unit_flags[@]}"}"
fi

if [[ $run_ui -eq 1 ]]; then
  if [[ -n "$result_bundle" && $run_unit -eq 0 ]]; then
    ui_xcresult="$result_bundle"
  else
    ui_xcresult="$work/UITests.xcresult"
  fi
  run_test_suite "ui" "KeyboardUITests" "UI Tests" "$simulator" "$ui_xcresult"
fi

if [[ $run_archive -eq 1 ]]; then
  run_archive_check
fi

overall_t1="$(now_sec)"
echo "[timing] total=$(elapsed_sec "$overall_t0" "$overall_t1")s"
