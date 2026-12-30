#!/usr/bin/env bash
# Dual-simulator multi-clone parallel XCUITest runner for OpenHOYI iOS / iPadOS.
#
# Highlights:
# - Reuses a single shared DerivedData path (`build/DerivedDataShared`) across runs and strictly
#   preserves `Build/Products/Release-iphoneos` and `build/*.ipa`.
# - Auto-discovers available iPad Pro 11" and iPhone 18 Pro Max (or latest iPhone Pro Max)
#   simulator UDIDs, overridable via OPENHOYI_IPAD_UDID / OPENHOYI_IPHONE_UDID (or IPAD_UDID / IPHONE_UDID).
# - Runs 1x `xcodebuild build-for-testing` followed by parallel `-xctestrun` execution (zero SwiftPM
#   re-resolution or DerivedData lock contention!) across iPad + iPhone worker simulators.
# - Default `--clone-mode persistent` reuses persistent pre-warmed worker simulators (`OpenHOYI Shard k - ...`)
#   with LPT (Longest-Processing-Time) bin-packing across the 9 XCUITest classes, avoiding Xcode's
#   multi-minute cold clone create/boot/destroy tax on every run.
# - Also supports `--clone-mode xcode` (native `xcodebuild -parallel-testing-enabled YES`),
#   `--workers <N>`, `--serial`, `--suite <ClassName>`, `--only <TestName>`, `--skip-build`,
#   `--cleanup-shards`, `--prune-legacy-derived-data`, and `--dry-run`.
# - Automatically parses all iPad/iPhone worker logs to print a unified per-class timing table
#   and build / parallel-test / total wall-clock breakdown.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SCHEME="${OPENHOYI_UITEST_SCHEME:-OpenHOYI-Mock}"
PROJECT_PATH="${OPENHOYI_XCODEPROJ:-${REPO_ROOT}/OpenHOYI.xcodeproj}"
DERIVED_DATA_PATH="${OPENHOYI_DERIVED_DATA:-${REPO_ROOT}/build/DerivedDataShared}"
TEST_TARGET="${OPENHOYI_UITEST_TARGET:-HoyiAppUITests}"
RESULTS_DIR="${OPENHOYI_UITEST_RESULTS_DIR:-${REPO_ROOT}/build/dual-sim-results}"
CODE_SIGNING_ALLOWED="${OPENHOYI_CODE_SIGNING_ALLOWED:-NO}"
IPAD_UDID="${OPENHOYI_IPAD_UDID:-${IPAD_UDID:-}}"
IPHONE_UDID="${OPENHOYI_IPHONE_UDID:-${IPHONE_UDID:-}}"
DEFAULT_WORKERS="${OPENHOYI_UITEST_WORKERS:-2}"
CLONE_MODE="${OPENHOYI_UITEST_CLONE_MODE:-persistent}"

MODE="full"
EXPLICIT_RUN_REQUESTED=0
PRUNE_LEGACY=0
CLEANUP_SHARDS=0
SKIP_BUILD=0
DRY_RUN=0
SERIAL=0
WORKERS="${DEFAULT_WORKERS}"
ONLY_SPECS=()

usage() {
    cat <<'EOF'
Usage: scripts/run_dual_sim_uitests.sh [options]

Options:
  --full                        Run all 9 XCUITest classes on iPad + iPhone in parallel (default).
  --workers <N>                 Per-device parallel worker count (default: 2, or OPENHOYI_UITEST_WORKERS).
                                Total active simulators across iPad + iPhone = 2 * N (1 or --serial disables sharding).
  --serial                      Disable multi-worker sharding (1 simulator per device, `-parallel-testing-enabled NO`).
  --clone-mode <persistent|xcode>
                                Parallel clone strategy (default: persistent, or OPENHOYI_UITEST_CLONE_MODE):
                                  - persistent: LPT-balanced shards on persistent pre-warmed `OpenHOYI Shard k`
                                    simulators using `-xctestrun` (zero Xcode cold-clone boot/destroy tax).
                                  - xcode: native `xcodebuild -parallel-testing-enabled YES -parallel-testing-worker-count N`.
  --suite <ClassName>           Run a specific XCUITestCase class (repeatable), e.g. `--suite M5cDeviceHubLanUITests`.
                                Single-suite runs target the already-booted base iPad + iPhone directly.
  --only <TestName>             Run only matching test or class (repeatable). Accepts:
                                  - ClassName (e.g. M5cDeviceHubLanUITests -> HoyiAppUITests/M5cDeviceHubLanUITests)
                                  - testMethodName (auto-resolved to owning class in UITests/HoyiAppUITests/)
                                  - TestClass/testMethodName
                                  - Target/TestClass/testMethodName
  --cleanup-shards              Shut down and delete all persistent `OpenHOYI Shard *` worker simulators.
                                When passed alone without --full/--suite/--only, exits after cleanup.
  --prune-legacy-derived-data   Safely delete old build/DerivedData* directories while strictly
                                preserving build/DerivedDataShared, Release-iphoneos, and all build/*.ipa files.
                                When passed alone without --full/--suite/--only, exits after pruning.
  --skip-build                  Skip `build-for-testing` and reuse existing build/DerivedDataShared.
  --dry-run                     Print resolved simulators, shard plan, and xcodebuild commands only.
  -h, --help                    Show this help message.

Environment overrides:
  OPENHOYI_UITEST_WORKERS              Default per-device workers (default: 2)
  OPENHOYI_UITEST_CLONE_MODE           Default clone strategy: persistent | xcode (default: persistent)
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
        --workers)
            if [[ $# -lt 2 || -z "$2" ]] || ! [[ "$2" =~ ^[1-9][0-9]*$ ]]; then
                echo "ERROR: --workers requires a positive integer >= 1." >&2
                exit 2
            fi
            WORKERS="$2"
            if [[ "${WORKERS}" -le 1 ]]; then
                SERIAL=1
            else
                SERIAL=0
            fi
            shift 2
            ;;
        --serial)
            SERIAL=1
            WORKERS=1
            shift
            ;;
        --clone-mode)
            if [[ $# -lt 2 || ( "$2" != "persistent" && "$2" != "xcode" ) ]]; then
                echo "ERROR: --clone-mode must be 'persistent' or 'xcode'." >&2
                exit 2
            fi
            CLONE_MODE="$2"
            shift 2
            ;;
        --suite)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "ERROR: --suite requires a test class name." >&2
                exit 2
            fi
            MODE="suite"
            EXPLICIT_RUN_REQUESTED=1
            IFS=',' read -r -a _suite_items <<< "$2"
            for _item in "${_suite_items[@]}"; do
                [[ -n "${_item}" ]] && ONLY_SPECS+=("${_item}")
            done
            shift 2
            ;;
        --only)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "ERROR: --only requires a test identifier." >&2
                exit 2
            fi
            MODE="only"
            EXPLICIT_RUN_REQUESTED=1
            ONLY_SPECS+=("$2")
            shift 2
            ;;
        --cleanup-shards)
            CLEANUP_SHARDS=1
            shift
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
    local stripped="${spec//[^\/]/}"
    local slashes="${#stripped}"
    if [[ "${slashes}" -ge 2 ]]; then
        printf '%s' "${spec}"
        return
    elif [[ "${slashes}" -eq 1 ]]; then
        printf '%s/%s' "${TEST_TARGET}" "${spec}"
        return
    fi

    local tests_dir="${REPO_ROOT}/UITests/${TEST_TARGET}"
    if [[ -f "${tests_dir}/${spec}.swift" ]] || [[ "${spec}" == *UITests ]]; then
        printf '%s/%s' "${TEST_TARGET}" "${spec}"
        return
    fi

    if [[ -d "${tests_dir}" ]]; then
        local owner_file=""
        owner_file="$(grep -l -E "func[[:space:]]+${spec}[[:space:]]*\(" "${tests_dir}"/*.swift 2>/dev/null | head -n 1 || true)"
        if [[ -n "${owner_file}" ]]; then
            local owner_class=""
            owner_class="$(basename "${owner_file}" .swift)"
            printf '%s/%s/%s' "${TEST_TARGET}" "${owner_class}" "${spec}"
            return
        fi
    fi

    printf '%s/%s' "${TEST_TARGET}" "${spec}"
}

cleanup_persistent_shards() {
    echo "[shards] Scanning for persistent 'OpenHOYI Shard *' simulators..."
    python3 - "${DRY_RUN}" <<'PY'
import json
import subprocess
import sys

dry_run = sys.argv[1] == "1"
raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "-j"], text=True)
data = json.loads(raw)

targets = []
for _rt, items in data.get("devices", {}).items():
    for item in items:
        name = item.get("name", "")
        if name.startswith("OpenHOYI Shard "):
            targets.append((item["udid"], name, item.get("state", "Shutdown")))

if not targets:
    print("[shards] No persistent OpenHOYI Shard simulators found.")
    sys.exit(0)

for udid, name, state in targets:
    if dry_run:
        print(f"[shards][dry-run] Would delete {name} [{udid}] (state={state})")
    else:
        print(f"[shards] Deleting {name} [{udid}] (state={state})...")
        subprocess.run(["xcrun", "simctl", "shutdown", udid], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["xcrun", "simctl", "delete", udid], check=False)

print(f"[shards] Cleanup complete: count={len(targets)}")
PY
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

        # Hard safety guards: NEVER remove DerivedDataShared, configured shared DerivedData, Release-iphoneos, or any *.ipa.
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
            "runtime_id": runtime_id,
            "device_type_id": item.get("deviceTypeIdentifier", ""),
        })

by_udid = {d["udid"]: d for d in devices}
# Exclude persistent shard simulators when picking primary base iPad / iPhone.
base_devices = [d for d in devices if not d["name"].startswith("OpenHOYI Shard ")]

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
    ipad = by_udid.get(override_ipad, {
        "udid": override_ipad,
        "name": f"Custom iPad ({override_ipad})",
        "device_type_id": "",
        "runtime_id": "",
    })
else:
    ipad_candidates = [d for d in base_devices if "iPad" in d["name"]]
    if not ipad_candidates:
        sys.stderr.write("ERROR: No available iPad simulator found via xcrun simctl.\n")
        sys.exit(1)
    ipad = max(ipad_candidates, key=rank_ipad)

if override_iphone:
    iphone = by_udid.get(override_iphone, {
        "udid": override_iphone,
        "name": f"Custom iPhone ({override_iphone})",
        "device_type_id": "",
        "runtime_id": "",
    })
else:
    iphone_candidates = [d for d in base_devices if "iPhone" in d["name"]]
    if not iphone_candidates:
        sys.stderr.write("ERROR: No available iPhone simulator found via xcrun simctl.\n")
        sys.exit(1)
    iphone = max(iphone_candidates, key=rank_iphone)

print(f"{ipad['udid']}\t{ipad['name']}\t{ipad['device_type_id']}\t{ipad['runtime_id']}")
print(f"{iphone['udid']}\t{iphone['name']}\t{iphone['device_type_id']}\t{iphone['runtime_id']}")
PY
}

# Provision Worker 1..N UDIDs for a device family (Worker 1 = base simulator, Worker 2..N = persistent shards).
ensure_worker_udids() {
    local base_udid="$1"
    local base_name="$2"
    local dev_type="$3"
    local runtime_id="$4"
    local count="$5"
    local dry="$6"
    python3 - "${base_udid}" "${base_name}" "${dev_type}" "${runtime_id}" "${count}" "${dry}" <<'PY'
import json
import subprocess
import sys

base_udid, base_name, dev_type, runtime_id, count_s, dry_s = sys.argv[1:7]
count = int(count_s)
dry_run = dry_s == "1"

raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"], text=True)
data = json.loads(raw)
existing = {}
for rt, items in data.get("devices", {}).items():
    if runtime_id and rt != runtime_id:
        continue
    for item in items:
        if not item.get("isAvailable", False):
            continue
        if dev_type and item.get("deviceTypeIdentifier") != dev_type:
            continue
        existing[item["name"]] = item["udid"]

udids = [base_udid]
for k in range(2, count + 1):
    shard_name = f"OpenHOYI Shard {k} - {base_name}"
    if shard_name in existing:
        udids.append(existing[shard_name])
    elif dry_run:
        udids.append(f"<create:{shard_name}>")
    else:
        if not dev_type or not runtime_id:
            sys.stderr.write(f"ERROR: Missing deviceType/runtime to create persistent shard '{shard_name}'.\n")
            sys.exit(1)
        new_udid = subprocess.check_output(
            ["xcrun", "simctl", "create", shard_name, dev_type, runtime_id],
            text=True,
        ).strip()
        udids.append(new_udid)

for u in udids:
    print(u)
PY
}

# LPT bin-packing of test specs across N workers (outputs 1 line per worker: space-separated `-only-testing:` targets).
compute_lpt_shards() {
    local worker_count="$1"
    shift
    python3 - "${REPO_ROOT}" "${TEST_TARGET}" "${worker_count}" "$@" <<'PY'
import re
import sys
from pathlib import Path

repo_root = Path(sys.argv[1])
test_target = sys.argv[2]
worker_count = int(sys.argv[3])
explicit_specs = sys.argv[4:]

# Empirical runtime weights (seconds) for balanced bin-packing across workers.
WEIGHTS = {
    "M5bAiWorkbenchUITests": 185,
    "M5aUpstreamSyncUITests": 128,
    "M5cDeviceHubLanUITests": 105,
    "M2BeansAndHistoryUITests": 102,
    "M2SettingsAndBackupUITests": 95,
    "M2CurvesAndSequencesUITests": 80,
    "CoreBrewFlowUITests": 75,
    "M6bExperienceUITests": 60,
    "VisualResilienceUITests": 52,
}

if explicit_specs:
    items = explicit_specs
else:
    tests_dir = repo_root / "UITests" / test_target
    discovered = []
    for p in sorted(tests_dir.glob("*.swift")):
        text = p.read_text(encoding="utf-8", errors="replace")
        # Only include concrete test classes that contain at least one `func test...()` method.
        if not re.search(r"\bfunc\s+test[A-Za-z0-9_]*\s*\(", text):
            continue
        m = re.search(r"\bclass\s+([A-Za-z0-9_]+)\s*:", text)
        cls_name = m.group(1) if m else p.stem
        discovered.append(f"{test_target}/{cls_name}")
    items = discovered

def weight_of(spec: str) -> int:
    parts = spec.split("/")
    cls = parts[1] if len(parts) >= 2 else parts[0]
    return WEIGHTS.get(cls, 50)

sorted_items = sorted(items, key=lambda s: (-weight_of(s), s))
k = max(1, min(worker_count, len(sorted_items)))

# Exact min-makespan partition when item count is small (<= 12); greedy LPT otherwise.
def partition_items(sorted_list, num_bins):
    if len(sorted_list) <= 12 and num_bins > 1:
        best_max = 10**9
        best_bins = None
        cur_bins = [[] for _ in range(num_bins)]
        cur_loads = [0] * num_bins

        def dfs(idx, cur_max):
            nonlocal best_max, best_bins
            if cur_max >= best_max:
                return
            if idx == len(sorted_list):
                best_max = cur_max
                best_bins = [list(b) for b in cur_bins]
                return
            item = sorted_list[idx]
            w = weight_of(item)
            seen_loads = set()
            for b in range(num_bins):
                if cur_loads[b] in seen_loads:
                    continue
                seen_loads.add(cur_loads[b])
                cur_bins[b].append(item)
                cur_loads[b] += w
                dfs(idx + 1, max(cur_max, cur_loads[b]))
                cur_loads[b] -= w
                cur_bins[b].pop()

        dfs(0, 0)
        return best_bins
    bins = [[] for _ in range(num_bins)]
    loads = [0] * num_bins
    for item in sorted_list:
        idx = min(range(num_bins), key=lambda i: (loads[i], len(bins[i]), i))
        bins[idx].append(item)
        loads[idx] += weight_of(item)
    return bins

bins = partition_items(sorted_items, k)
for b in bins:
    print(" ".join(b))
PY
}

find_latest_xctestrun() {
    local products_dir="${DERIVED_DATA_PATH}/Build/Products"
    if [[ ! -d "${products_dir}" ]]; then
        return 1
    fi
    local found=""
    found="$(find "${products_dir}" -maxdepth 1 -type f -name "${SCHEME}_*iphonesimulator*.xctestrun" -print0 2>/dev/null | xargs -0 ls -t 2>/dev/null | head -n 1 || true)"
    if [[ -z "${found}" ]]; then
        found="$(find "${products_dir}" -maxdepth 1 -type f -name '*.xctestrun' -print0 2>/dev/null | xargs -0 ls -t 2>/dev/null | head -n 1 || true)"
    fi
    [[ -n "${found}" ]] || return 1
    printf '%s' "${found}"
}

print_per_class_timings() {
    local results_dir="$1"
    local run_id="$2"
    python3 - "${results_dir}" "${run_id}" <<'PY'
import re
import sys
from pathlib import Path

results_dir = Path(sys.argv[1])
run_id = sys.argv[2]

PREFERRED_ORDER = [
    "CoreBrewFlowUITests",
    "VisualResilienceUITests",
    "M2CurvesAndSequencesUITests",
    "M2BeansAndHistoryUITests",
    "M2SettingsAndBackupUITests",
    "M5aUpstreamSyncUITests",
    "M5bAiWorkbenchUITests",
    "M5cDeviceHubLanUITests",
    "M6bExperienceUITests",
]

RE_PARALLEL = re.compile(
    r"Test case '([A-Za-z0-9_]+)\.([A-Za-z0-9_]+)\(\)'\s+(passed|failed)\s+on\s+'[^']+'\s+\(([0-9.]+)\s+seconds\)"
)
RE_SERIAL = re.compile(
    r"Test Case '-\[(?:[A-Za-z0-9_]+\.)?([A-Za-z0-9_]+)\s+([A-Za-z0-9_]+)\]'\s+(passed|failed)\s+\(([0-9.]+)\s+seconds\)"
)

def parse_logs(paths):
    classes = {}
    for path in sorted(paths):
        if not path.exists():
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        for line in text.splitlines():
            m = RE_PARALLEL.search(line) or RE_SERIAL.search(line)
            if not m:
                continue
            cls_name, _method, status, secs = m.group(1), m.group(2), m.group(3).upper(), float(m.group(4))
            entry = classes.setdefault(cls_name, {"seconds": 0.0, "passed": 0, "failed": 0})
            entry["seconds"] += secs
            if status == "PASSED":
                entry["passed"] += 1
            else:
                entry["failed"] += 1
    return classes

ipad = parse_logs(results_dir.glob(f"{run_id}-ipad*.log"))
iphone = parse_logs(results_dir.glob(f"{run_id}-iphone*.log"))

seen = set(ipad.keys()) | set(iphone.keys())
if not seen:
    print("  (No per-class test case timing lines found in logs)")
    sys.exit(0)

ordered = [c for c in PREFERRED_ORDER if c in seen] + sorted(c for c in seen if c not in PREFERRED_ORDER)

def fmt_cell(entry):
    if entry is None:
        return ("-", "-")
    status = "PASS" if entry["failed"] == 0 and entry["passed"] > 0 else "FAIL"
    return (f"{entry['seconds']:.1f}s", status)

print("")
print("=== Per-Class XCUITest Timings ===")
print(f"  {'Test Class':<32} {'iPad':>9}  {'Status':<6}  {'iPhone':>9}  {'Status':<6}")
print("  " + "-" * 68)

ipad_sum = 0.0
iphone_sum = 0.0
ipad_pass = 0
iphone_pass = 0

for cls in ordered:
    ip = ipad.get(cls)
    ph = iphone.get(cls)
    if ip:
        ipad_sum += ip["seconds"]
        if ip["failed"] == 0 and ip["passed"] > 0:
            ipad_pass += 1
    if ph:
        iphone_sum += ph["seconds"]
        if ph["failed"] == 0 and ph["passed"] > 0:
            iphone_pass += 1
    ip_t, ip_s = fmt_cell(ip)
    ph_t, ph_s = fmt_cell(ph)
    print(f"  {cls:<32} {ip_t:>9}  {ip_s:<6}  {ph_t:>9}  {ph_s:<6}")

print("  " + "-" * 68)
print(
    f"  {'Class Sum (' + str(len(ordered)) + ' classes)':<32} "
    f"{ipad_sum:>8.1f}s  {ipad_pass}/{len(ordered):<4}  "
    f"{iphone_sum:>8.1f}s  {iphone_pass}/{len(ordered):<4}"
)
PY
}

if [[ "${CLEANUP_SHARDS}" -eq 1 ]]; then
    cleanup_persistent_shards
fi

if [[ "${PRUNE_LEGACY}" -eq 1 ]]; then
    prune_legacy_derived_data
fi

if [[ ( "${CLEANUP_SHARDS}" -eq 1 || "${PRUNE_LEGACY}" -eq 1 ) && "${EXPLICIT_RUN_REQUESTED}" -eq 0 ]]; then
    exit 0
fi

# Resolve primary iPad and iPhone simulators
SIM_INFO="$(discover_simulators)"
IPAD_LINE="$(printf '%s\n' "${SIM_INFO}" | sed -n '1p')"
IPHONE_LINE="$(printf '%s\n' "${SIM_INFO}" | sed -n '2p')"
IPAD_UDID="$(printf '%s' "${IPAD_LINE}" | cut -f1)"
IPAD_NAME="$(printf '%s' "${IPAD_LINE}" | cut -f2)"
IPAD_DEVTYPE="$(printf '%s' "${IPAD_LINE}" | cut -f3)"
IPAD_RUNTIME="$(printf '%s' "${IPAD_LINE}" | cut -f4)"
IPHONE_UDID="$(printf '%s' "${IPHONE_LINE}" | cut -f1)"
IPHONE_NAME="$(printf '%s' "${IPHONE_LINE}" | cut -f2)"
IPHONE_DEVTYPE="$(printf '%s' "${IPHONE_LINE}" | cut -f3)"
IPHONE_RUNTIME="$(printf '%s' "${IPHONE_LINE}" | cut -f4)"

if [[ -z "${IPAD_UDID}" || -z "${IPHONE_UDID}" ]]; then
    echo "ERROR: Failed to resolve both iPad and iPhone simulator UDIDs." >&2
    exit 1
fi

# Normalize explicit targets if `--suite` or `--only` was passed
NORMALIZED_SPECS=()
if [[ "${MODE}" == "suite" || "${MODE}" == "only" ]]; then
    for raw_spec in "${ONLY_SPECS[@]}"; do
        NORMALIZED_SPECS+=("$(normalize_only_testing "${raw_spec}")")
    done
fi

# Compute effective worker count per device
EFFECTIVE_WORKERS="${WORKERS}"
if [[ "${SERIAL}" -eq 1 || "${WORKERS}" -le 1 ]]; then
    EFFECTIVE_WORKERS=1
elif [[ "${#NORMALIZED_SPECS[@]}" -eq 1 ]]; then
    EFFECTIVE_WORKERS=1
elif [[ "${#NORMALIZED_SPECS[@]}" -gt 1 && "${#NORMALIZED_SPECS[@]}" -lt "${WORKERS}" ]]; then
    EFFECTIVE_WORKERS="${#NORMALIZED_SPECS[@]}"
fi

RUN_ID="$(date +%Y%m%d-%H%M%S)"
BUILD_LOG="${RESULTS_DIR}/${RUN_ID}-build.log"

SHARD_LINES=()
IPAD_WORKERS=()
IPHONE_WORKERS=()

if [[ "${CLONE_MODE}" == "persistent" && "${EFFECTIVE_WORKERS}" -gt 1 ]]; then
    if [[ "${#NORMALIZED_SPECS[@]}" -gt 0 ]]; then
        while IFS= read -r line; do
            [[ -n "${line}" ]] && SHARD_LINES+=("${line}")
        done < <(compute_lpt_shards "${EFFECTIVE_WORKERS}" "${NORMALIZED_SPECS[@]}")
    else
        while IFS= read -r line; do
            [[ -n "${line}" ]] && SHARD_LINES+=("${line}")
        done < <(compute_lpt_shards "${EFFECTIVE_WORKERS}")
    fi
    EFFECTIVE_WORKERS="${#SHARD_LINES[@]}"
    while IFS= read -r u; do
        [[ -n "${u}" ]] && IPAD_WORKERS+=("${u}")
    done < <(ensure_worker_udids "${IPAD_UDID}" "${IPAD_NAME}" "${IPAD_DEVTYPE}" "${IPAD_RUNTIME}" "${EFFECTIVE_WORKERS}" "${DRY_RUN}")
    while IFS= read -r u; do
        [[ -n "${u}" ]] && IPHONE_WORKERS+=("${u}")
    done < <(ensure_worker_udids "${IPHONE_UDID}" "${IPHONE_NAME}" "${IPHONE_DEVTYPE}" "${IPHONE_RUNTIME}" "${EFFECTIVE_WORKERS}" "${DRY_RUN}")
else
    IPAD_WORKERS=("${IPAD_UDID}")
    IPHONE_WORKERS=("${IPHONE_UDID}")
fi

echo "=== OpenHOYI Dual-Simulator Multi-Clone XCUITest ==="
echo "  Mode:          ${MODE}$( [[ "${#ONLY_SPECS[@]}" -gt 0 ]] && printf ' (%s)' "${ONLY_SPECS[*]}" || true )"
echo "  Strategy:      ${CLONE_MODE} (workers/device=${EFFECTIVE_WORKERS}, active simulators=$((EFFECTIVE_WORKERS * 2)))"
echo "  Scheme:        ${SCHEME}"
echo "  DerivedData:   ${DERIVED_DATA_PATH}"
echo "  iPad Base:     ${IPAD_NAME} [${IPAD_UDID}]"
echo "  iPhone Base:   ${IPHONE_NAME} [${IPHONE_UDID}]"
echo "  Results Dir:   ${RESULTS_DIR}"

if [[ "${CLONE_MODE}" == "persistent" && "${EFFECTIVE_WORKERS}" -gt 1 ]]; then
    echo "  LPT Shards:"
    for idx in "${!SHARD_LINES[@]}"; do
        w_num=$((idx + 1))
        echo "    Worker ${w_num}: ${SHARD_LINES[${idx}]}"
    done
fi

if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run] Would run:"
    if [[ "${SKIP_BUILD}" -eq 0 ]]; then
        echo "  xcodebuild build-for-testing -project \"${PROJECT_PATH}\" -scheme \"${SCHEME}\" -derivedDataPath \"${DERIVED_DATA_PATH}\" -destination \"platform=iOS Simulator,id=${IPAD_UDID}\" CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}"
    else
        echo "  (skip build-for-testing)"
    fi
    if [[ "${CLONE_MODE}" == "xcode" && "${EFFECTIVE_WORKERS}" -gt 1 ]]; then
        echo "  (parallel) xcodebuild test-without-building -xctestrun <latest.xctestrun> -destination \"platform=iOS Simulator,id=${IPAD_UDID}\" -parallel-testing-enabled YES -parallel-testing-worker-count ${EFFECTIVE_WORKERS} -maximum-concurrent-test-simulator-destinations ${EFFECTIVE_WORKERS} -resultBundlePath \"${RESULTS_DIR}/${RUN_ID}-ipad.xcresult\" CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}"
        echo "  (parallel) xcodebuild test-without-building -xctestrun <latest.xctestrun> -destination \"platform=iOS Simulator,id=${IPHONE_UDID}\" -parallel-testing-enabled YES -parallel-testing-worker-count ${EFFECTIVE_WORKERS} -maximum-concurrent-test-simulator-destinations ${EFFECTIVE_WORKERS} -resultBundlePath \"${RESULTS_DIR}/${RUN_ID}-iphone.xcresult\" CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}"
    elif [[ "${EFFECTIVE_WORKERS}" -gt 1 ]]; then
        for idx in "${!SHARD_LINES[@]}"; do
            w_num=$((idx + 1))
            echo "  (parallel) iPad w${w_num} [${IPAD_WORKERS[${idx}]}]: xcodebuild test-without-building -xctestrun <latest.xctestrun> -parallel-testing-enabled NO (${SHARD_LINES[${idx}]})"
            echo "  (parallel) iPhone w${w_num} [${IPHONE_WORKERS[${idx}]}]: xcodebuild test-without-building -xctestrun <latest.xctestrun> -parallel-testing-enabled NO (${SHARD_LINES[${idx}]})"
        done
    else
        echo "  (parallel) iPad [${IPAD_UDID}]: xcodebuild test-without-building -xctestrun <latest.xctestrun> -parallel-testing-enabled NO ${NORMALIZED_SPECS[*]:-}"
        echo "  (parallel) iPhone [${IPHONE_UDID}]: xcodebuild test-without-building -xctestrun <latest.xctestrun> -parallel-testing-enabled NO ${NORMALIZED_SPECS[*]:-}"
    fi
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

XCTESTRUN_PATH="$(find_latest_xctestrun || true)"
if [[ -z "${XCTESTRUN_PATH}" ]]; then
    echo "ERROR: No .xctestrun found in ${DERIVED_DATA_PATH}/Build/Products. Re-run without --skip-build." >&2
    exit 1
fi

# Pre-boot all worker simulators in parallel (in persistent or single-worker mode) so workers are warm.
if [[ "${CLONE_MODE}" == "persistent" || "${EFFECTIVE_WORKERS}" -eq 1 ]]; then
    BOOT_START="$(date +%s)"
    BOOT_PIDS=()
    for u in "${IPAD_WORKERS[@]}" "${IPHONE_WORKERS[@]}"; do
        (
            xcrun simctl boot "${u}" >/dev/null 2>&1 || true
            xcrun simctl bootstatus "${u}" -b >/dev/null 2>&1 || true
        ) &
        BOOT_PIDS+=("$!")
    done
    for pid in "${BOOT_PIDS[@]}"; do
        wait "${pid}" || true
    done
    BOOT_END="$(date +%s)"
    BOOT_ELAPSED=$((BOOT_END - BOOT_START))
    if [[ "${BOOT_ELAPSED}" -ge 2 ]]; then
        echo "[boot] All $((EFFECTIVE_WORKERS * 2)) worker simulators booted & ready (${BOOT_ELAPSED}s)"
    fi
fi

STATUS_DIR="$(mktemp -d)"
ALL_PIDS=()

cleanup() {
    for pid in "${ALL_PIDS[@]:-}"; do
        [[ -n "${pid}" ]] && kill "${pid}" >/dev/null 2>&1 || true
    done
    rm -rf "${STATUS_DIR}"
}
trap cleanup EXIT INT TERM

run_worker() {
    local label="$1"
    local udid="$2"
    local result_bundle="$3"
    local log_file="$4"
    local status_file="$5"
    local parallel_flag="$6"
    local xcode_workers="$7"
    shift 7
    local only_specs=("$@")

    rm -rf "${result_bundle}"
    local start_ts end_ts elapsed rc
    start_ts="$(date +%s)"

    local cmd=(
        xcodebuild test-without-building
        -xctestrun "${XCTESTRUN_PATH}"
        -destination "platform=iOS Simulator,id=${udid}"
        -resultBundlePath "${result_bundle}"
        "CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}"
    )

    if [[ "${parallel_flag}" == "YES" ]]; then
        cmd+=(
            -parallel-testing-enabled YES
            -parallel-testing-worker-count "${xcode_workers}"
            -maximum-concurrent-test-simulator-destinations "${xcode_workers}"
        )
    else
        cmd+=(-parallel-testing-enabled NO)
    fi

    for spec in "${only_specs[@]}"; do
        [[ -n "${spec}" ]] && cmd+=("-only-testing:${spec}")
    done

    echo "[${label}] Started on [${udid}] -> ${log_file}"
    rc=0
    "${cmd[@]}" >"${log_file}" 2>&1 || rc=$?

    end_ts="$(date +%s)"
    elapsed=$((end_ts - start_ts))
    printf '%s\t%s\t%s\n' "${rc}" "${elapsed}" "${log_file}" >"${status_file}"
    if [[ "${rc}" -eq 0 ]]; then
        echo "[${label}] PASS (${elapsed}s) | xcresult: ${result_bundle}"
    else
        echo "[${label}] FAIL (exit=${rc}, ${elapsed}s) | log: ${log_file}" >&2
    fi
}

TEST_PHASE_START="$(date +%s)"

if [[ "${CLONE_MODE}" == "xcode" && "${EFFECTIVE_WORKERS}" -gt 1 ]]; then
    run_worker "iPad" "${IPAD_UDID}" "${RESULTS_DIR}/${RUN_ID}-ipad.xcresult" "${RESULTS_DIR}/${RUN_ID}-ipad.log" "${STATUS_DIR}/ipad-w1.status" "YES" "${EFFECTIVE_WORKERS}" "${NORMALIZED_SPECS[@]:-}" &
    ALL_PIDS+=("$!")
    run_worker "iPhone" "${IPHONE_UDID}" "${RESULTS_DIR}/${RUN_ID}-iphone.xcresult" "${RESULTS_DIR}/${RUN_ID}-iphone.log" "${STATUS_DIR}/iphone-w1.status" "YES" "${EFFECTIVE_WORKERS}" "${NORMALIZED_SPECS[@]:-}" &
    ALL_PIDS+=("$!")
elif [[ "${EFFECTIVE_WORKERS}" -gt 1 ]]; then
    for idx in "${!SHARD_LINES[@]}"; do
        w_num=$((idx + 1))
        # shellcheck disable=SC2206
        shard_specs=(${SHARD_LINES[${idx}]})
        run_worker "iPad-w${w_num}" "${IPAD_WORKERS[${idx}]}" "${RESULTS_DIR}/${RUN_ID}-ipad-w${w_num}.xcresult" "${RESULTS_DIR}/${RUN_ID}-ipad-w${w_num}.log" "${STATUS_DIR}/ipad-w${w_num}.status" "NO" "1" "${shard_specs[@]}" &
        ALL_PIDS+=("$!")
        run_worker "iPhone-w${w_num}" "${IPHONE_WORKERS[${idx}]}" "${RESULTS_DIR}/${RUN_ID}-iphone-w${w_num}.xcresult" "${RESULTS_DIR}/${RUN_ID}-iphone-w${w_num}.log" "${STATUS_DIR}/iphone-w${w_num}.status" "NO" "1" "${shard_specs[@]}" &
        ALL_PIDS+=("$!")
    done
else
    run_worker "iPad" "${IPAD_UDID}" "${RESULTS_DIR}/${RUN_ID}-ipad.xcresult" "${RESULTS_DIR}/${RUN_ID}-ipad.log" "${STATUS_DIR}/ipad-w1.status" "NO" "1" "${NORMALIZED_SPECS[@]:-}" &
    ALL_PIDS+=("$!")
    run_worker "iPhone" "${IPHONE_UDID}" "${RESULTS_DIR}/${RUN_ID}-iphone.xcresult" "${RESULTS_DIR}/${RUN_ID}-iphone.log" "${STATUS_DIR}/iphone-w1.status" "NO" "1" "${NORMALIZED_SPECS[@]:-}" &
    ALL_PIDS+=("$!")
fi

for pid in "${ALL_PIDS[@]}"; do
    wait "${pid}" || true
done
ALL_PIDS=()

TEST_PHASE_END="$(date +%s)"
TEST_PHASE_ELAPSED=$((TEST_PHASE_END - TEST_PHASE_START))
TOTAL_END="$(date +%s)"
TOTAL_ELAPSED=$((TOTAL_END - TOTAL_START))

IPAD_RC=0
IPAD_MAX_ELAPSED=0
IPHONE_RC=0
IPHONE_MAX_ELAPSED=0
FAILED_LOGS=()

for sf in "${STATUS_DIR}"/ipad-*.status; do
    [[ -f "${sf}" ]] || continue
    rc="$(cut -f1 "${sf}")"
    el="$(cut -f2 "${sf}")"
    lg="$(cut -f3 "${sf}")"
    [[ "${rc}" -ne 0 ]] && { IPAD_RC="${rc}"; FAILED_LOGS+=("${lg}"); }
    [[ "${el}" -gt "${IPAD_MAX_ELAPSED}" ]] && IPAD_MAX_ELAPSED="${el}"
done

for sf in "${STATUS_DIR}"/iphone-*.status; do
    [[ -f "${sf}" ]] || continue
    rc="$(cut -f1 "${sf}")"
    el="$(cut -f2 "${sf}")"
    lg="$(cut -f3 "${sf}")"
    [[ "${rc}" -ne 0 ]] && { IPHONE_RC="${rc}"; FAILED_LOGS+=("${lg}"); }
    [[ "${el}" -gt "${IPHONE_MAX_ELAPSED}" ]] && IPHONE_MAX_ELAPSED="${el}"
done

IPAD_VERDICT="PASS"
[[ "${IPAD_RC}" -ne 0 ]] && IPAD_VERDICT="FAIL(rc=${IPAD_RC})"
IPHONE_VERDICT="PASS"
[[ "${IPHONE_RC}" -ne 0 ]] && IPHONE_VERDICT="FAIL(rc=${IPHONE_RC})"
OVERALL_VERDICT="PASS"
[[ "${IPAD_RC}" -ne 0 || "${IPHONE_RC}" -ne 0 ]] && OVERALL_VERDICT="FAIL"

print_per_class_timings "${RESULTS_DIR}" "${RUN_ID}"

echo ""
echo "=== Dual-Simulator XCUITest Summary ==="
printf "  %-16s %-14s %6ss  %s\n" "Build" "$( [[ "${SKIP_BUILD}" -eq 1 ]] && echo "SKIPPED" || echo "PASS" )" "${BUILD_ELAPSED}" "${BUILD_LOG}"
printf "  %-16s %-14s %6ss  (%s, w=%s)\n" "iPad Wall" "${IPAD_VERDICT}" "${IPAD_MAX_ELAPSED}" "${CLONE_MODE}" "${EFFECTIVE_WORKERS}"
printf "  %-16s %-14s %6ss  (%s, w=%s)\n" "iPhone Wall" "${IPHONE_VERDICT}" "${IPHONE_MAX_ELAPSED}" "${CLONE_MODE}" "${EFFECTIVE_WORKERS}"
printf "  %-16s %-14s %6ss\n" "Test Phase Wall" "${OVERALL_VERDICT}" "${TEST_PHASE_ELAPSED}"
printf "  %-16s %-14s %6ss\n" "Total Wall" "${OVERALL_VERDICT}" "${TOTAL_ELAPSED}"

for lg in "${FAILED_LOGS[@]:-}"; do
    [[ -n "${lg}" ]] || continue
    echo "--- Tail of failure log (${lg}) ---" >&2
    tail -n 35 "${lg}" >&2 || true
done

if [[ "${IPAD_RC}" -ne 0 || "${IPHONE_RC}" -ne 0 ]]; then
    exit 1
fi
exit 0
