#!/usr/bin/env bash
# Dual-simulator parallel XCUITest runner for OpenHOYI iOS / iPadOS.
#
# Highlights:
# - Reuses a single shared DerivedData path (`build/DerivedDataShared`) across runs.
# - Auto-discovers available iPad Pro 11" and iPhone 18 Pro Max (or latest iPhone Pro Max)
#   simulator UDIDs, overridable via OPENHOYI_IPAD_UDID / OPENHOYI_IPHONE_UDID (or IPAD_UDID / IPHONE_UDID).
# - Runs 1x `xcodebuild build-for-testing` followed by 2x parallel `xcodebuild test-without-building`
#   with independent `-resultBundlePath` and log files, reporting per-device timings and PASS/FAIL.
# - Supports `--only <TestName>` for fast single-test iteration, `--full` (default),
#   and `--prune-legacy-derived-data` to safely remove old `build/DerivedData*` directories
#   while strictly preserving `build/DerivedDataShared` and all `build/*.ipa` artifacts.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SCHEME="${OPENHOYI_UITEST_SCHEME:-OpenHOYI-Mock}"
PROJECT_PATH="${OPENHOYI_XCODEPROJ:-${REPO_ROOT}/OpenHOYI.xcodeproj}"
DERIVED_DATA_PATH="${OPENHOYI_DERIVED_DATA:-${REPO_ROOT}/build/DerivedDataShared}"
TEST_TARGET="${OPENHOYI_UITEST_TARGET:-HoyiAppUITests}"
TEST_CLASS="${OPENHOYI_UITEST_CLASS:-HoyiAppSimulatorSmokeTests}"
RESULTS_DIR="${OPENHOYI_UITEST_RESULTS_DIR:-${REPO_ROOT}/build/dual-sim-results}"
CODE_SIGNING_ALLOWED="${OPENHOYI_CODE_SIGNING_ALLOWED:-NO}"
IPAD_UDID="${OPENHOYI_IPAD_UDID:-${IPAD_UDID:-}}"
IPHONE_UDID="${OPENHOYI_IPHONE_UDID:-${IPHONE_UDID:-}}"

MODE="full"
EXPLICIT_RUN_REQUESTED=0
PRUNE_LEGACY=0
SKIP_BUILD=0
DRY_RUN=0
ONLY_TESTS=()

usage() {
    cat <<'EOF'
Usage: scripts/run_dual_sim_uitests.sh [options]

Options:
  --full                        Run full XCUITest suite on iPad + iPhone in parallel (default).
  --only <TestName>             Run only matching test (repeatable). Accepts:
                                  - testMethodName (expanded to HoyiAppUITests/HoyiAppSimulatorSmokeTests/<name>)
                                  - TestClass/testMethodName
                                  - Target/TestClass/testMethodName
  --prune-legacy-derived-data   Safely delete old build/DerivedData* directories while strictly
                                preserving build/DerivedDataShared and all build/*.ipa files.
                                When passed alone without --full/--only, exits after pruning.
  --skip-build                  Skip `build-for-testing` and reuse existing build/DerivedDataShared.
  --dry-run                     Print resolved simulators, prune targets, and xcodebuild commands only.
  -h, --help                    Show this help message.

Environment overrides:
  OPENHOYI_IPAD_UDID / IPAD_UDID       Override iPad Pro 11" simulator UDID
  OPENHOYI_IPHONE_UDID / IPHONE_UDID   Override iPhone Pro Max simulator UDID
  OPENHOYI_DERIVED_DATA                Override shared DerivedData path (default: build/DerivedDataShared)
  OPENHOYI_UITEST_SCHEME               Override Xcode scheme (default: OpenHOYI-Mock)
  OPENHOYI_UITEST_RESULTS_DIR          Override logs/xcresult directory (default: build/dual-sim-results)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --full)
            MODE="full"
            EXPLICIT_RUN_REQUESTED=1
            shift
            ;;
        --only)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "ERROR: --only requires a test identifier." >&2
                exit 2
            fi
            MODE="only"
            EXPLICIT_RUN_REQUESTED=1
            ONLY_TESTS+=("$2")
            shift 2
            ;;
        --prune-legacy-derived-data)
            PRUNE_LEGACY=1
            shift
            ;;
        --skip-build)
            SKIP_BUILD=1
            EXPLICIT_RUN_REQUESTED=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

normalize_only_testing() {
    local spec="$1"
    # Count slashes safely in bash 3.2
    local stripped="${spec//[^\/]/}"
    local slashes="${#stripped}"
    if [[ "${slashes}" -ge 2 ]]; then
        printf '%s' "${spec}"
    elif [[ "${slashes}" -eq 1 ]]; then
        printf '%s/%s' "${TEST_TARGET}" "${spec}"
    else
        printf '%s/%s/%s' "${TEST_TARGET}" "${TEST_CLASS}" "${spec}"
    fi
}

prune_legacy_derived_data() {
    local build_dir="${REPO_ROOT}/build"
    echo "[prune] Inspecting ${build_dir} for legacy DerivedData* directories..."
    if [[ ! -d "${build_dir}" ]]; then
        echo "[prune] No build/ directory present; nothing to prune."
        return 0
    fi

    local protected_shared="${build_dir}/DerivedDataShared"
    local protected_shared_real=""
    local configured_dd_real=""
    if [[ -d "${protected_shared}" ]]; then
        protected_shared_real="$(cd "${protected_shared}" && pwd -P)"
    fi
    if [[ -d "${DERIVED_DATA_PATH}" ]]; then
        configured_dd_real="$(cd "${DERIVED_DATA_PATH}" && pwd -P)"
    fi

    local removed_count=0
    local entry=""
    local base=""
    local entry_real=""
    local size_label=""

    while IFS= read -r entry; do
        [[ -n "${entry}" ]] || continue
        base="$(basename "${entry}")"

        # Hard safety guards: NEVER remove DerivedDataShared, configured shared DerivedData, or any *.ipa.
        if [[ "${base}" == "DerivedDataShared" || "${base}" == *.ipa ]]; then
            continue
        fi
        if [[ ! -d "${entry}" || -L "${entry}" ]]; then
            continue
        fi
        entry_real="$(cd "${entry}" && pwd -P)"
        if [[ -n "${protected_shared_real}" && "${entry_real}" == "${protected_shared_real}" ]]; then
            continue
        fi
        if [[ -n "${configured_dd_real}" && "${entry_real}" == "${configured_dd_real}" ]]; then
            continue
        fi

        size_label="$(du -sh "${entry}" 2>/dev/null | awk '{print $1}' || echo "?")"
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            echo "[prune][dry-run] Would remove legacy directory: ${entry} (${size_label})"
        else
            echo "[prune] Removing legacy directory: ${entry} (${size_label})"
            rm -rf -- "${entry}"
        fi
        removed_count=$((removed_count + 1))
    done < <(find "${build_dir}" -maxdepth 1 -mindepth 1 -type d -name 'DerivedData*' | sort)

    local ipa_count=0
    while IFS= read -r ipa_path; do
        [[ -n "${ipa_path}" ]] || continue
        ipa_count=$((ipa_count + 1))
    done < <(find "${build_dir}" -maxdepth 1 -mindepth 1 -type f -name '*.ipa' | sort)

    echo "[prune] Summary: removed=${removed_count}, preserved_shared=$( [[ -d "${protected_shared}" ]] && echo "yes" || echo "not-created-yet" ), preserved_ipas=${ipa_count}"
}

discover_simulators() {
    python3 - "${IPAD_UDID}" "${IPHONE_UDID}" <<'PY'
import json
import re
import subprocess
import sys

override_ipad = sys.argv[1].strip()
override_iphone = sys.argv[2].strip()

raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"], text=True)
data = json.loads(raw)

devices = []
for runtime_id, items in data.get("devices", {}).items():
    if "iOS" not in runtime_id:
        continue
    m = re.search(r"iOS-(\d+)-(\d+)(?:-(\d+))?", runtime_id)
    rt_ver = tuple(int(x) for x in m.groups() if x is not None) if m else (0, 0)
    for item in items:
        if not item.get("isAvailable", False):
            continue
        devices.append({
            "udid": item["udid"],
            "name": item["name"],
            "state": item.get("state", "Shutdown"),
            "runtime": rt_ver,
        })

by_udid = {d["udid"]: d for d in devices}

def rank_ipad(d):
    name = d["name"]
    booted = 1 if d["state"] == "Booted" else 0
    if "iPad Pro 11-inch" in name or "iPad Pro (11-inch)" in name:
        tier = 5
    elif "iPad Pro" in name and "11" in name:
        tier = 4
    elif "iPad Pro" in name:
        tier = 3
    elif "iPad Air 11" in name:
        tier = 2
    elif "iPad" in name:
        tier = 1
    else:
        tier = 0
    m_chip = re.search(r"\(M(\d+)\)", name)
    chip_gen = int(m_chip.group(1)) if m_chip else 0
    return (tier, d["runtime"], chip_gen, booted, name)

def rank_iphone(d):
    name = d["name"]
    booted = 1 if d["state"] == "Booted" else 0
    m_promax = re.search(r"iPhone\s+(\d+)\s+Pro\s+Max\b", name)
    if name == "iPhone 18 Pro Max":
        tier = 5
        model_gen = 18
    elif m_promax:
        tier = 4
        model_gen = int(m_promax.group(1))
    elif "iPhone" in name and "Pro Max" in name:
        tier = 3
        model_gen = 0
    elif "iPhone" in name and "Pro" in name:
        tier = 2
        model_gen = 0
    elif "iPhone" in name:
        tier = 1
        model_gen = 0
    else:
        tier = 0
        model_gen = 0
    return (tier, model_gen, d["runtime"], booted, name)

if override_ipad:
    ipad = by_udid.get(override_ipad, {"udid": override_ipad, "name": f"Custom iPad ({override_ipad})"})
else:
    ipad_candidates = [d for d in devices if "iPad" in d["name"]]
    if not ipad_candidates:
        sys.stderr.write("ERROR: No available iPad simulator found via xcrun simctl.\n")
        sys.exit(1)
    ipad = max(ipad_candidates, key=rank_ipad)

if override_iphone:
    iphone = by_udid.get(override_iphone, {"udid": override_iphone, "name": f"Custom iPhone ({override_iphone})"})
else:
    iphone_candidates = [d for d in devices if "iPhone" in d["name"]]
    if not iphone_candidates:
        sys.stderr.write("ERROR: No available iPhone simulator found via xcrun simctl.\n")
        sys.exit(1)
    iphone = max(iphone_candidates, key=rank_iphone)

print(f"{ipad['udid']}\t{ipad['name']}")
print(f"{iphone['udid']}\t{iphone['name']}")
PY
}

if [[ "${PRUNE_LEGACY}" -eq 1 ]]; then
    prune_legacy_derived_data
    if [[ "${EXPLICIT_RUN_REQUESTED}" -eq 0 ]]; then
        echo "[prune] Prune-only run complete (pass --full or --only <TestName> alongside --prune-legacy-derived-data to run tests too)."
        exit 0
    fi
fi

# Resolve simulators
SIM_INFO="$(discover_simulators)"
IPAD_LINE="$(printf '%s\n' "${SIM_INFO}" | sed -n '1p')"
IPHONE_LINE="$(printf '%s\n' "${SIM_INFO}" | sed -n '2p')"
IPAD_UDID="$(printf '%s' "${IPAD_LINE}" | cut -f1)"
IPAD_NAME="$(printf '%s' "${IPAD_LINE}" | cut -f2)"
IPHONE_UDID="$(printf '%s' "${IPHONE_LINE}" | cut -f1)"
IPHONE_NAME="$(printf '%s' "${IPHONE_LINE}" | cut -f2)"

if [[ -z "${IPAD_UDID}" || -z "${IPHONE_UDID}" ]]; then
    echo "ERROR: Failed to resolve both iPad and iPhone simulator UDIDs." >&2
    exit 1
fi

# Build `-only-testing:` args if requested
ONLY_ARGS=()
if [[ "${MODE}" == "only" ]]; then
    for raw_spec in "${ONLY_TESTS[@]}"; do
        ONLY_ARGS+=("-only-testing:$(normalize_only_testing "${raw_spec}")")
    done
fi

RUN_ID="$(date +%Y%m%d-%H%M%S)"
BUILD_LOG="${RESULTS_DIR}/${RUN_ID}-build.log"
IPAD_LOG="${RESULTS_DIR}/${RUN_ID}-ipad.log"
IPHONE_LOG="${RESULTS_DIR}/${RUN_ID}-iphone.log"
IPAD_RESULT="${RESULTS_DIR}/${RUN_ID}-ipad.xcresult"
IPHONE_RESULT="${RESULTS_DIR}/${RUN_ID}-iphone.xcresult"

echo "=== OpenHOYI Dual-Simulator Parallel XCUITest ==="
echo "  Mode:          ${MODE}$( [[ "${MODE}" == "only" ]] && printf ' (%s)' "${ONLY_TESTS[*]}" || true )"
echo "  Scheme:        ${SCHEME}"
echo "  DerivedData:   ${DERIVED_DATA_PATH}"
echo "  iPad Target:   ${IPAD_NAME} [${IPAD_UDID}]"
echo "  iPhone Target: ${IPHONE_NAME} [${IPHONE_UDID}]"
echo "  Results Dir:   ${RESULTS_DIR}"

if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run] Would run:"
    if [[ "${SKIP_BUILD}" -eq 0 ]]; then
        echo "  xcodebuild build-for-testing -project \"${PROJECT_PATH}\" -scheme \"${SCHEME}\" -derivedDataPath \"${DERIVED_DATA_PATH}\" -destination \"platform=iOS Simulator,id=${IPAD_UDID}\" CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}"
    else
        echo "  (skip build-for-testing)"
    fi
    echo "  (parallel) xcodebuild test-without-building -project \"${PROJECT_PATH}\" -scheme \"${SCHEME}\" -derivedDataPath \"${DERIVED_DATA_PATH}\" -destination \"platform=iOS Simulator,id=${IPAD_UDID}\" -parallel-testing-enabled NO -resultBundlePath \"${IPAD_RESULT}\" CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED} ${ONLY_ARGS[*]:-}"
    echo "  (parallel) xcodebuild test-without-building -project \"${PROJECT_PATH}\" -scheme \"${SCHEME}\" -derivedDataPath \"${DERIVED_DATA_PATH}\" -destination \"platform=iOS Simulator,id=${IPHONE_UDID}\" -parallel-testing-enabled NO -resultBundlePath \"${IPHONE_RESULT}\" CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED} ${ONLY_ARGS[*]:-}"
    exit 0
fi

# Ensure Xcode project exists (OpenHOYI.xcodeproj is gitignored and generated from project.yml).
if [[ ! -d "${PROJECT_PATH}" ]]; then
    if [[ -f "${REPO_ROOT}/project.yml" ]] && command -v xcodegen >/dev/null 2>&1; then
        echo "[setup] ${PROJECT_PATH} missing; running xcodegen generate..."
        (cd "${REPO_ROOT}" && xcodegen generate)
    else
        echo "ERROR: Xcode project not found at ${PROJECT_PATH} and xcodegen unavailable." >&2
        exit 1
    fi
fi

mkdir -p "${DERIVED_DATA_PATH}" "${RESULTS_DIR}"
rm -rf "${IPAD_RESULT}" "${IPHONE_RESULT}"

TOTAL_START="$(date +%s)"
BUILD_ELAPSED=0

if [[ "${SKIP_BUILD}" -eq 0 ]]; then
    echo "[build] Starting single shared build-for-testing -> ${BUILD_LOG}"
    BUILD_START="$(date +%s)"
    if ! xcodebuild build-for-testing \
        -project "${PROJECT_PATH}" \
        -scheme "${SCHEME}" \
        -derivedDataPath "${DERIVED_DATA_PATH}" \
        -destination "platform=iOS Simulator,id=${IPAD_UDID}" \
        "CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}" \
        >"${BUILD_LOG}" 2>&1; then
        BUILD_END="$(date +%s)"
        BUILD_ELAPSED=$((BUILD_END - BUILD_START))
        echo "[build] FAIL (${BUILD_ELAPSED}s). Tail of ${BUILD_LOG}:" >&2
        tail -n 40 "${BUILD_LOG}" >&2 || true
        exit 1
    fi
    BUILD_END="$(date +%s)"
    BUILD_ELAPSED=$((BUILD_END - BUILD_START))
    echo "[build] PASS (${BUILD_ELAPSED}s)"
else
    echo "[build] Skipped (--skip-build); reusing ${DERIVED_DATA_PATH}"
fi

# Pre-boot both simulators (ignore if already booted) so parallel test launches don't contend on cold boot.
xcrun simctl boot "${IPAD_UDID}" >/dev/null 2>&1 || true
xcrun simctl boot "${IPHONE_UDID}" >/dev/null 2>&1 || true

STATUS_DIR="$(mktemp -d)"
IPAD_PID=""
IPHONE_PID=""

cleanup() {
    if [[ -n "${IPAD_PID}" ]]; then
        kill "${IPAD_PID}" >/dev/null 2>&1 || true
    fi
    if [[ -n "${IPHONE_PID}" ]]; then
        kill "${IPHONE_PID}" >/dev/null 2>&1 || true
    fi
    rm -rf "${STATUS_DIR}"
}
trap cleanup EXIT INT TERM

run_sim_test() {
    local label="$1"
    local name="$2"
    local udid="$3"
    local result_bundle="$4"
    local log_file="$5"
    local status_file="$6"

    local start_ts end_ts elapsed rc
    start_ts="$(date +%s)"
    echo "[${label}] Started test-without-building on ${name} [${udid}] -> ${log_file}"

    rc=0
    if [[ "${#ONLY_ARGS[@]}" -gt 0 ]]; then
        xcodebuild test-without-building \
            -project "${PROJECT_PATH}" \
            -scheme "${SCHEME}" \
            -derivedDataPath "${DERIVED_DATA_PATH}" \
            -destination "platform=iOS Simulator,id=${udid}" \
            -parallel-testing-enabled NO \
            -resultBundlePath "${result_bundle}" \
            "CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}" \
            "${ONLY_ARGS[@]}" \
            >"${log_file}" 2>&1 || rc=$?
    else
        xcodebuild test-without-building \
            -project "${PROJECT_PATH}" \
            -scheme "${SCHEME}" \
            -derivedDataPath "${DERIVED_DATA_PATH}" \
            -destination "platform=iOS Simulator,id=${udid}" \
            -parallel-testing-enabled NO \
            -resultBundlePath "${result_bundle}" \
            "CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}" \
            >"${log_file}" 2>&1 || rc=$?
    fi

    end_ts="$(date +%s)"
    elapsed=$((end_ts - start_ts))
    printf '%s\t%s\n' "${rc}" "${elapsed}" >"${status_file}"
    if [[ "${rc}" -eq 0 ]]; then
        echo "[${label}] PASS (${elapsed}s) | xcresult: ${result_bundle}"
    else
        echo "[${label}] FAIL (exit=${rc}, ${elapsed}s) | log: ${log_file}" >&2
    fi
}

run_sim_test "iPad" "${IPAD_NAME}" "${IPAD_UDID}" "${IPAD_RESULT}" "${IPAD_LOG}" "${STATUS_DIR}/ipad.status" &
IPAD_PID=$!

run_sim_test "iPhone" "${IPHONE_NAME}" "${IPHONE_UDID}" "${IPHONE_RESULT}" "${IPHONE_LOG}" "${STATUS_DIR}/iphone.status" &
IPHONE_PID=$!

wait "${IPAD_PID}" || true
IPAD_PID=""
wait "${IPHONE_PID}" || true
IPHONE_PID=""

IPAD_RC="$(cut -f1 "${STATUS_DIR}/ipad.status" 2>/dev/null || echo 1)"
IPAD_ELAPSED="$(cut -f2 "${STATUS_DIR}/ipad.status" 2>/dev/null || echo 0)"
IPHONE_RC="$(cut -f1 "${STATUS_DIR}/iphone.status" 2>/dev/null || echo 1)"
IPHONE_ELAPSED="$(cut -f2 "${STATUS_DIR}/iphone.status" 2>/dev/null || echo 0)"

TOTAL_END="$(date +%s)"
TOTAL_ELAPSED=$((TOTAL_END - TOTAL_START))

IPAD_VERDICT="PASS"
[[ "${IPAD_RC}" -ne 0 ]] && IPAD_VERDICT="FAIL(rc=${IPAD_RC})"
IPHONE_VERDICT="PASS"
[[ "${IPHONE_RC}" -ne 0 ]] && IPHONE_VERDICT="FAIL(rc=${IPHONE_RC})"

echo ""
echo "=== Dual-Simulator XCUITest Summary ==="
printf "  %-10s %-14s %6ss  %s\n" "Build" "$( [[ "${SKIP_BUILD}" -eq 1 ]] && echo "SKIPPED" || echo "PASS" )" "${BUILD_ELAPSED}" "${BUILD_LOG}"
printf "  %-10s %-14s %6ss  %s\n" "iPad" "${IPAD_VERDICT}" "${IPAD_ELAPSED}" "${IPAD_RESULT}"
printf "  %-10s %-14s %6ss  %s\n" "iPhone" "${IPHONE_VERDICT}" "${IPHONE_ELAPSED}" "${IPHONE_RESULT}"
printf "  %-10s %-14s %6ss\n" "Total" "$( [[ "${IPAD_RC}" -eq 0 && "${IPHONE_RC}" -eq 0 ]] && echo "PASS" || echo "FAIL" )" "${TOTAL_ELAPSED}"

if [[ "${IPAD_RC}" -ne 0 ]]; then
    echo "--- Tail of iPad failure log (${IPAD_LOG}) ---" >&2
    tail -n 30 "${IPAD_LOG}" >&2 || true
fi
if [[ "${IPHONE_RC}" -ne 0 ]]; then
    echo "--- Tail of iPhone failure log (${IPHONE_LOG}) ---" >&2
    tail -n 30 "${IPHONE_LOG}" >&2 || true
fi

if [[ "${IPAD_RC}" -ne 0 || "${IPHONE_RC}" -ne 0 ]]; then
    exit 1
fi
exit 0
