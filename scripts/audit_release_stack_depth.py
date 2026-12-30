#!/usr/bin/env python3
"""Release arm64 SwiftUI stack-depth (all-symbol type complexity) audit.

Uses `nm -U` + `swift demangle -compact` to audit defined Swift symbols in the
compiled Release binary against OpenHOYI's 1 MB real-device main-thread stack gate:
  - DEMANGLE_BAILOUTS == 0
  - MAX_DEMANGLED < 12000 (configurable via --threshold)

Usage:
  python3 scripts/audit_release_stack_depth.py [path/to/OpenHOYI]
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
SWIFT_MANGLED_PREFIXES = ("_$s", "$s", "_$S", "$S", "__T")
APP_TYPE_HINT_RE = re.compile(r"\bOpenHOYI\.[A-Za-z0-9_]+")


def resolve_binary_path(explicit: Path | None, repo_root: Path = REPO_ROOT) -> Path:
    if explicit is not None:
        candidate = explicit
        if candidate.is_dir() and candidate.suffix == ".app":
            candidate = candidate / candidate.stem
        if not candidate.is_file():
            raise FileNotFoundError(f"Release binary not found: {candidate}")
        return candidate

    preferred = repo_root / "build/DerivedDataShared/Build/Products/Release-iphoneos/OpenHOYI.app/OpenHOYI"
    if preferred.is_file():
        return preferred

    shared_root = repo_root / "build/DerivedDataShared"
    if shared_root.is_dir():
        matches = sorted(
            shared_root.glob("**/Release-iphoneos/OpenHOYI.app/OpenHOYI"),
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )
        for m in matches:
            if m.is_file():
                return m

    build_root = repo_root / "build"
    if build_root.is_dir():
        fallback_matches = sorted(
            build_root.glob("DerivedData*/Build/Products/Release-iphoneos/OpenHOYI.app/OpenHOYI"),
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )
        for m in fallback_matches:
            if m.is_file():
                return m

    raise FileNotFoundError(
        "Could not locate Release binary automatically. Checked:\n"
        "  - build/DerivedDataShared/Build/Products/Release-iphoneos/OpenHOYI.app/OpenHOYI\n"
        "  - build/DerivedData*/Build/Products/Release-iphoneos/OpenHOYI.app/OpenHOYI\n"
        "Pass an explicit binary path or build Release-iphoneos first."
    )


def detect_archs(binary: Path) -> str:
    lipo = shutil.which("lipo")
    if not lipo:
        return "unknown"
    proc = subprocess.run([lipo, "-archs", str(binary)], capture_output=True, text=True)
    if proc.returncode == 0 and proc.stdout.strip():
        return proc.stdout.strip()
    return "unknown"


def extract_app_hints(demangled: str, limit: int = 5) -> list[str]:
    seen: set[str] = set()
    hints: list[str] = []
    for match in APP_TYPE_HINT_RE.findall(demangled):
        if match not in seen:
            seen.add(match)
            hints.append(match)
            if len(hints) >= limit:
                break
    return hints


def audit_binary(
    binary: Path,
    *,
    threshold: int = 12000,
    top_n: int = 5,
) -> dict[str, object]:
    t0 = time.perf_counter()
    nm_proc = subprocess.run(
        ["nm", "-U", str(binary)],
        capture_output=True,
        text=True,
    )
    if nm_proc.returncode != 0:
        raise RuntimeError(f"`nm -U` failed (exit={nm_proc.returncode}): {nm_proc.stderr.strip()}")

    swift_symbols: list[str] = []
    for line in nm_proc.stdout.splitlines():
        parts = line.split()
        if not parts:
            continue
        sym = parts[-1]
        if sym.startswith(SWIFT_MANGLED_PREFIXES):
            swift_symbols.append(sym)

    if not swift_symbols:
        raise RuntimeError(f"No defined Swift symbols found in {binary} (wrong file or fully stripped?).")

    demangle_cmd = ["swift", "demangle", "-compact"] if shutil.which("swift") else ["xcrun", "swift", "demangle", "-compact"]
    dem_proc = subprocess.run(
        demangle_cmd,
        input="\n".join(swift_symbols) + "\n",
        capture_output=True,
        text=True,
    )
    if dem_proc.returncode != 0:
        raise RuntimeError(f"`{' '.join(demangle_cmd)}` failed (exit={dem_proc.returncode}): {dem_proc.stderr.strip()}")

    demangled_lines = dem_proc.stdout.splitlines()
    if len(demangled_lines) != len(swift_symbols):
        raise RuntimeError(
            f"Demangle line count mismatch: input={len(swift_symbols)}, output={len(demangled_lines)}"
        )

    bailout_samples: list[dict[str, object]] = []
    bailout_count = 0
    over_12k_count = 0
    over_threshold_count = 0
    ranked: list[tuple[int, str, str]] = []

    for orig, dem in zip(swift_symbols, demangled_lines):
        if dem == orig or dem.startswith(SWIFT_MANGLED_PREFIXES):
            bailout_count += 1
            if len(bailout_samples) < top_n:
                bailout_samples.append({"length": len(orig), "mangled": orig})
        length = len(dem)
        if length >= 12000:
            over_12k_count += 1
        if length >= threshold:
            over_threshold_count += 1
        ranked.append((length, dem, orig))

    ranked.sort(key=lambda item: item[0], reverse=True)
    max_demangled = ranked[0][0] if ranked else 0

    top_symbols = [
        {
            "rank": idx,
            "length": length,
            "hints": extract_app_hints(dem),
            "demangled": dem,
            "mangled_prefix": orig[:96],
        }
        for idx, (length, dem, orig) in enumerate(ranked[: max(0, top_n)], 1)
    ]

    elapsed = time.perf_counter() - t0
    passed = bailout_count == 0 and max_demangled < threshold

    return {
        "binary": str(binary),
        "archs": detect_archs(binary),
        "symbols": len(swift_symbols),
        "DEMANGLE_BAILOUTS": bailout_count,
        "MAX_DEMANGLED": max_demangled,
        "OVER_12K": over_12k_count,
        "OVER_THRESHOLD": over_threshold_count,
        "threshold": threshold,
        "passed": passed,
        "elapsed_seconds": round(elapsed, 3),
        "top_symbols": top_symbols,
        "bailout_samples": bailout_samples,
    }


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Audit Release arm64 binary SwiftUI symbol depth (`nm -U` + `swift demangle -compact`)."
    )
    parser.add_argument(
        "binary",
        nargs="?",
        type=Path,
        default=None,
        help="Path to Release binary (or OpenHOYI.app). Auto-discovers build/DerivedDataShared/... when omitted.",
    )
    parser.add_argument(
        "--threshold",
        type=int,
        default=12000,
        help="Strict upper bound for MAX_DEMANGLED (fails when MAX_DEMANGLED >= threshold; default: 12000).",
    )
    parser.add_argument(
        "--top",
        type=int,
        default=5,
        help="Number of longest demangled symbols to print (default: 5).",
    )
    parser.add_argument(
        "--max-preview",
        type=int,
        default=220,
        help="Preview length for each printed symbol (default: 220).",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="Emit machine-readable JSON summary.",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        binary = resolve_binary_path(args.binary)
        report = audit_binary(binary, threshold=args.threshold, top_n=args.top)
    except (FileNotFoundError, RuntimeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
        return 0 if report["passed"] else 1

    extra_over = (
        f"  OVER_THRESHOLD={report['OVER_THRESHOLD']}"
        if report["threshold"] != 12000
        else ""
    )
    print(f"Release Stack-Depth Audit: {report['binary']} (archs: {report['archs']}, {report['elapsed_seconds']:.2f}s)")
    print(
        f"  symbols={report['symbols']}  "
        f"DEMANGLE_BAILOUTS={report['DEMANGLE_BAILOUTS']}  "
        f"MAX_DEMANGLED={report['MAX_DEMANGLED']}  "
        f"OVER_12K={report['OVER_12K']}{extra_over}  "
        f"(gate: DEMANGLE_BAILOUTS == 0 && MAX_DEMANGLED < {report['threshold']})"
    )

    top_symbols = report["top_symbols"]
    if isinstance(top_symbols, list) and top_symbols:
        print(f"  Top-{len(top_symbols)} longest demangled Swift symbols:")
        for item in top_symbols:
            preview = str(item["demangled"])
            if len(preview) > args.max_preview:
                preview = preview[: args.max_preview] + "..."
            hints = item.get("hints") or []
            hint_str = f" hints=[{', '.join(hints)}]" if hints else ""
            print(f"    #{item['rank']} len={item['length']}{hint_str}")
            print(f"       {preview}")

    bailouts = report["bailout_samples"]
    if isinstance(bailouts, list) and bailouts:
        print("  Demangle bailout samples:", file=sys.stderr)
        for sample in bailouts:
            mangled = str(sample["mangled"])
            snippet = mangled[:180] + ("..." if len(mangled) > 180 else "")
            print(f"    - len={sample['length']}: {snippet}", file=sys.stderr)

    if report["passed"]:
        print("RELEASE_STACK_DEPTH_AUDIT_OK")
        return 0

    print(
        f"RELEASE_STACK_DEPTH_AUDIT_FAILED: DEMANGLE_BAILOUTS={report['DEMANGLE_BAILOUTS']}, "
        f"MAX_DEMANGLED={report['MAX_DEMANGLED']} (limit < {report['threshold']})",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
