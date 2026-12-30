#!/usr/bin/env python3
"""Pre-push safety & privacy audit for OpenHOYI iOS / iPadOS.

Checks:
1. Git remotes: never push to upstream `boolean93/openhoyi`.
2. Repo-local git identity & commit history: disallow corporate/internal emails
   (e.g. `*-inc.com`, `corp.*`) and require clean personal/GitHub-noreply metadata.
3. Working tree + git blobs: reject hardcoded local user paths, private keys,
   API/auth tokens, and committed Apple `DEVELOPMENT_TEAM` values.
4. Optional user-supplied local blocklist file via `OPENHOYI_EXTRA_AUDIT_PATTERNS_FILE`
   (one regex per line, kept strictly outside this git repository).

Modes:
- Default (no flags): full history audit across ALL commits and ALL blobs.
  Mandatory before every `git push`.
- `--fast`: incremental audit across remotes, repo-local git config, tracked and
  untracked working tree files, and `origin/main..HEAD` commits/blobs (< 2s).
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]

# Generic leak patterns (zero employer/proprietary names embedded in repo).
CONTENT_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("local_abs_path", re.compile(r"(/Users/[A-Za-z0-9._-]+|/home/[A-Za-z0-9._-]+|C:\\\\Users\\\\[A-Za-z0-9._-]+|/\." + r"gemini/|antigravity/brain)")),
    ("corp_domain_or_email", re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]*-inc\.com\b|\b[a-z0-9.-]+\.(corp\.|internal\.)", re.I)),
    ("apple_signing_team", re.compile(r"DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}\b")),
    ("private_key", re.compile(r"-----BEGIN (RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----")),
    ("live_secret_token", re.compile(r"\b(ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16})\b")),
]

# Necessary-substring pre-filters to avoid regex backtracking on large non-matching files
# while preserving 100% identical match semantics.
CONTENT_PREFILTERS: dict[str, re.Pattern[str]] = {
    "corp_domain_or_email": re.compile(r"-inc\.com|\.corp\.|\.internal\.", re.I),
    "live_secret_token": re.compile(r"ghp_|github_pat_|AKIA"),
}

# Known synthetic test fixture files for redaction/sanitizer tests.
ALLOWED_SYNTHETIC_SECRET_FILES = {
    "Tests/HoyiDiagnosticsTests/DiagnosticsTests.swift",
}
SELF_AUDIT_SCRIPT = "scripts/audit_public_safety.py"

ALLOWED_EMAIL_PATTERN = re.compile(
    r"^([0-9]+\+)?[A-Za-z0-9-]+@users\.noreply\.github\.com$"
)


def git(*args: str, repo_root: Path = REPO_ROOT) -> str:
    return subprocess.check_output(["git", "-C", str(repo_root), *args], text=True)


def git_ref_exists(ref: str, repo_root: Path = REPO_ROOT) -> bool:
    proc = subprocess.run(
        ["git", "-C", str(repo_root), "rev-parse", "--verify", "--quiet", ref],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return proc.returncode == 0


def resolve_fast_range(repo_root: Path = REPO_ROOT, base_ref: str | None = None) -> tuple[str | None, str]:
    """Resolve the incremental git revision range for `--fast` mode."""
    has_head = git_ref_exists("HEAD", repo_root=repo_root)
    if base_ref is not None:
        if not git_ref_exists(base_ref, repo_root=repo_root):
            raise ValueError(f"Base ref not found: {base_ref}")
        if not has_head:
            return None, f"{base_ref}..HEAD (unborn HEAD)"
        return f"{base_ref}..HEAD", f"{base_ref}..HEAD"

    for candidate in ("origin/main", "@{upstream}", "origin/master"):
        if git_ref_exists(candidate, repo_root=repo_root):
            if not has_head:
                return None, f"{candidate}..HEAD (unborn HEAD)"
            return f"{candidate}..HEAD", f"{candidate}..HEAD"

    if has_head:
        return "HEAD", "HEAD (fallback: no origin/main)"
    return None, "unborn HEAD"


def load_extra_patterns() -> list[tuple[str, re.Pattern[str]]]:
    extra_path = os.environ.get("OPENHOYI_EXTRA_AUDIT_PATTERNS_FILE")
    if not extra_path:
        return []
    p = Path(extra_path).expanduser()
    if not p.is_file():
        print(f"ERROR: OPENHOYI_EXTRA_AUDIT_PATTERNS_FILE not found: {p}", file=sys.stderr)
        sys.exit(2)
    extra: list[tuple[str, re.Pattern[str]]] = []
    for idx, raw in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        extra.append((f"extra_pattern_{idx}", re.compile(line, re.I | re.M)))
    return extra


def check_remotes(failures: list[str], repo_root: Path = REPO_ROOT) -> None:
    remotes = git("remote", "-v", repo_root=repo_root).strip().splitlines()
    for line in remotes:
        if "boolean93/openhoyi" in line.lower():
            failures.append(f"[remote] Forbidden upstream remote configured: {line}")


def check_git_identity_and_history(
    failures: list[str],
    extra_patterns: list[tuple[str, re.Pattern[str]]],
    *,
    fast: bool = False,
    commit_range: str | None = None,
    repo_root: Path = REPO_ROOT,
) -> int:
    # Check repo-local config (must be set locally so global corporate gitconfig is never inherited).
    try:
        local_email = git("config", "--local", "--get", "user.email", repo_root=repo_root).strip()
    except subprocess.CalledProcessError:
        local_email = ""
    if not local_email:
        failures.append("[git-config] Missing repo-local user.email (`git config --local user.email ...`).")
    elif not ALLOWED_EMAIL_PATTERN.match(local_email):
        if "-inc." in local_email.lower() or ".corp" in local_email.lower():
            failures.append(f"[git-config] Corporate repo-local user.email disallowed: {local_email}")

    if fast:
        if not commit_range:
            log_lines: list[str] = []
        else:
            log_lines = git(
                "log",
                commit_range,
                "--format=%H\t%an\t%ae\t%cn\t%ce\t%s",
                repo_root=repo_root,
            ).splitlines()
    else:
        log_lines = git(
            "log",
            "--all",
            "--format=%H\t%an\t%ae\t%cn\t%ce\t%s",
            repo_root=repo_root,
        ).splitlines()

    for line in log_lines:
        sha, an, ae, cn, ce, subject = (line.split("\t") + [""] * 6)[:6]
        for role, name, email in (("author", an, ae), ("committer", cn, ce)):
            if not ALLOWED_EMAIL_PATTERN.match(email):
                failures.append(f"[commit-meta] {sha[:8]} {role} non-noreply email: {name} <{email}>")
            for label, pat in extra_patterns:
                if pat.search(name) or pat.search(email):
                    failures.append(f"[commit-meta:{label}] {sha[:8]} {role}: {name} <{email}>")
        for label, pat in CONTENT_PATTERNS + extra_patterns:
            if pat.search(subject):
                failures.append(f"[commit-msg:{label}] {sha[:8]}: {subject}")
    return len(log_lines)


def scan_text(
    source_desc: str,
    rel_path: str,
    text: str,
    patterns: list[tuple[str, re.Pattern[str]]],
    failures: list[str],
) -> None:
    active_patterns: list[tuple[str, re.Pattern[str]]] = []
    for label, pat in patterns:
        if label == "live_secret_token" and rel_path in ALLOWED_SYNTHETIC_SECRET_FILES:
            continue
        if rel_path == SELF_AUDIT_SCRIPT and label in {"local_abs_path", "corp_domain_or_email", "private_key"}:
            continue
        prefilter = CONTENT_PREFILTERS.get(label)
        if prefilter is not None and not prefilter.search(text):
            continue
        if pat.search(text):
            active_patterns.append((label, pat))
    if not active_patterns:
        return

    for lineno, line in enumerate(text.splitlines(), 1):
        for label, pat in active_patterns:
            m = pat.search(line)
            if m:
                failures.append(f"[{source_desc}:{label}] {rel_path}:{lineno} -> {m.group(0)!r}")


def read_blobs_batch(
    repo_root: Path,
    oids_with_paths: list[tuple[str, str]],
) -> list[tuple[str, str, bytes]]:
    """Read unique blob objects in a single `git cat-file --batch` invocation."""
    unique: list[tuple[str, str]] = []
    seen: set[str] = set()
    for oid, rel in oids_with_paths:
        if oid in seen:
            continue
        seen.add(oid)
        unique.append((oid, rel))

    if not unique:
        return []

    payload = ("\n".join(oid for oid, _ in unique) + "\n").encode("ascii")
    proc = subprocess.run(
        ["git", "-C", str(repo_root), "cat-file", "--batch"],
        input=payload,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=True,
    )
    buf = proc.stdout
    pos = 0
    results: list[tuple[str, str, bytes]] = []
    for _, rel in unique:
        nl = buf.index(b"\n", pos)
        header = buf[pos:nl].decode("ascii")
        pos = nl + 1
        parts = header.split(" ")
        if len(parts) == 2 and parts[1] == "missing":
            continue
        oid, obj_type, size_str = parts[0], parts[1], parts[2]
        size = int(size_str)
        content = buf[pos : pos + size]
        pos += size + 1  # trailing newline emitted by `git cat-file --batch`
        if obj_type == "blob":
            results.append((oid, rel, content))
    return results


def _scan_working_tree_file(
    source_desc: str,
    rel: str,
    patterns: list[tuple[str, re.Pattern[str]]],
    failures: list[str],
    repo_root: Path,
) -> None:
    p = repo_root / rel
    if not p.is_file():
        return
    raw = p.read_bytes()
    if b"\x00" in raw[:4096]:
        return
    scan_text(source_desc, rel, raw.decode("utf-8", errors="ignore"), patterns, failures)


def check_working_tree_and_blobs(
    failures: list[str],
    extra_patterns: list[tuple[str, re.Pattern[str]]],
    *,
    fast: bool = False,
    commit_range: str | None = None,
    repo_root: Path = REPO_ROOT,
) -> dict[str, int]:
    patterns = CONTENT_PATTERNS + extra_patterns

    # Check tracked files in working tree
    tracked = git("ls-files", repo_root=repo_root).splitlines()
    for rel in tracked:
        if rel == "Config/LocalSigning.xcconfig":
            failures.append("[tracked-secret] Config/LocalSigning.xcconfig must never be tracked!")
            continue
        _scan_working_tree_file("tree", rel, patterns, failures, repo_root)

    untracked_count = 0
    blobs_scanned = 0

    if fast:
        # Also scan untracked non-ignored files in working tree so new files are checked before `git add`.
        untracked = git("ls-files", "--others", "--exclude-standard", repo_root=repo_root).splitlines()
        untracked_count = len(untracked)
        for rel in untracked:
            _scan_working_tree_file("untracked", rel, patterns, failures, repo_root)

        if commit_range:
            rev_objs = git("rev-list", "--objects", commit_range, repo_root=repo_root).splitlines()
            oids_with_paths: list[tuple[str, str]] = []
            for line in rev_objs:
                parts = line.split(" ", 1)
                oid = parts[0]
                rel = parts[1] if len(parts) > 1 else "<unknown>"
                oids_with_paths.append((oid, rel))

            for oid, rel, raw in read_blobs_batch(repo_root, oids_with_paths):
                blobs_scanned += 1
                if b"\x00" in raw[:4096]:
                    continue
                scan_text(f"blob:{oid[:8]}", rel, raw.decode("utf-8", errors="ignore"), patterns, failures)
    else:
        # Default full mode: preserve exact full-history audit across ALL git history blobs.
        rev_objs = git("rev-list", "--all", "--objects", repo_root=repo_root).splitlines()
        seen_blobs: set[str] = set()
        for line in rev_objs:
            parts = line.split(" ", 1)
            oid = parts[0]
            rel = parts[1] if len(parts) > 1 else "<unknown>"
            if oid in seen_blobs:
                continue
            obj_type = git("cat-file", "-t", oid, repo_root=repo_root).strip()
            if obj_type != "blob":
                continue
            seen_blobs.add(oid)
            blobs_scanned += 1
            raw = subprocess.check_output(["git", "-C", str(repo_root), "cat-file", "-p", oid])
            if b"\x00" in raw[:4096]:
                continue
            scan_text(f"blob:{oid[:8]}", rel, raw.decode("utf-8", errors="ignore"), patterns, failures)

    return {
        "tracked_files": len(tracked),
        "untracked_files": untracked_count,
        "blobs_scanned": blobs_scanned,
    }


def run_audit(
    *,
    repo_root: Path = REPO_ROOT,
    fast: bool = False,
    base_ref: str | None = None,
    extra_patterns: list[tuple[str, re.Pattern[str]]] | None = None,
) -> tuple[list[str], dict[str, object]]:
    resolved_extra = load_extra_patterns() if extra_patterns is None else extra_patterns
    failures: list[str] = []
    commit_range: str | None = None
    range_label = "--all"
    if fast:
        commit_range, range_label = resolve_fast_range(repo_root=repo_root, base_ref=base_ref)

    check_remotes(failures, repo_root=repo_root)
    commits_scanned = check_git_identity_and_history(
        failures,
        resolved_extra,
        fast=fast,
        commit_range=commit_range,
        repo_root=repo_root,
    )
    tree_stats = check_working_tree_and_blobs(
        failures,
        resolved_extra,
        fast=fast,
        commit_range=commit_range,
        repo_root=repo_root,
    )
    stats: dict[str, object] = {
        "fast": fast,
        "range": range_label,
        "commits_scanned": commits_scanned,
        **tree_stats,
    }
    return failures, stats


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Safety & privacy audit for OpenHOYI iOS / iPadOS (default: full history; --fast: incremental)."
    )
    parser.add_argument(
        "--fast",
        action="store_true",
        help="Scan remotes, git config, tracked+untracked working tree, and origin/main..HEAD commits/blobs (<2s).",
    )
    parser.add_argument(
        "--base",
        default=None,
        help="Base git ref for --fast mode (defaults to origin/main with automatic fallback).",
    )
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=REPO_ROOT,
        help="Override target git repository root (defaults to this repository).",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.base and not args.fast:
        print("ERROR: --base can only be used with --fast.", file=sys.stderr)
        return 2

    try:
        failures, stats = run_audit(
            repo_root=args.repo_root.resolve(),
            fast=args.fast,
            base_ref=args.base,
        )
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    if failures:
        mode_tag = "FAST AUDIT" if args.fast else "AUDIT"
        print(f"{mode_tag} FAILED ({len(failures)} findings):", file=sys.stderr)
        for item in failures[:80]:
            print(f"  - {item}", file=sys.stderr)
        if len(failures) > 80:
            print(f"  ... and {len(failures) - 80} more", file=sys.stderr)
        return 1

    if args.fast:
        print(
            "PUBLIC_SAFETY_AUDIT_FAST_OK: 0 findings across remotes, git config, "
            f"working tree ({stats['tracked_files']} tracked + {stats['untracked_files']} untracked), "
            f"and {stats['range']} ({stats['commits_scanned']} commits, {stats['blobs_scanned']} blobs)."
        )
    else:
        print(
            "PUBLIC_SAFETY_AUDIT_OK: 0 findings across remotes, git config, "
            "commit history, and tracked/historical blobs."
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
