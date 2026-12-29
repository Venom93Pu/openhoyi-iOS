#!/usr/bin/env python3
"""Pre-push safety & privacy audit for OpenHOYI iOS / iPadOS.

Checks:
1. Git remotes: never push to upstream `boolean93/openhoyi`.
2. Repo-local git identity & full commit history: disallow corporate/internal emails
   (e.g. `*-inc.com`, `corp.*`) and require clean personal/GitHub-noreply metadata.
3. Tracked working tree + all git history blobs: reject hardcoded local user paths,
   private keys, API/auth tokens, and committed Apple `DEVELOPMENT_TEAM` values.
4. Optional user-supplied local blocklist file via `OPENHOYI_EXTRA_AUDIT_PATTERNS_FILE`
   (one regex per line, kept strictly outside this git repository).
"""

from __future__ import annotations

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

# Known synthetic test fixture files for redaction/sanitizer tests.
ALLOWED_SYNTHETIC_SECRET_FILES = {
    "Tests/HoyiDiagnosticsTests/DiagnosticsTests.swift",
}
SELF_AUDIT_SCRIPT = "scripts/audit_public_safety.py"

ALLOWED_EMAIL_PATTERN = re.compile(
    r"^([0-9]+\+)?[A-Za-z0-9-]+@users\.noreply\.github\.com$"
)


def git(*args: str) -> str:
    return subprocess.check_output(["git", "-C", str(REPO_ROOT), *args], text=True)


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
        extra.append((f"extra_pattern_{idx}", re.compile(line, re.I)))
    return extra


def check_remotes(failures: list[str]) -> None:
    remotes = git("remote", "-v").strip().splitlines()
    for line in remotes:
        if "boolean93/openhoyi" in line.lower():
            failures.append(f"[remote] Forbidden upstream remote configured: {line}")


def check_git_identity_and_history(failures: list[str], extra_patterns: list[tuple[str, re.Pattern[str]]]) -> None:
    # Check repo-local config (must be set locally so global corporate gitconfig is never inherited).
    try:
        local_email = git("config", "--local", "--get", "user.email").strip()
    except subprocess.CalledProcessError:
        local_email = ""
    if not local_email:
        failures.append("[git-config] Missing repo-local user.email (`git config --local user.email ...`).")
    elif not ALLOWED_EMAIL_PATTERN.match(local_email):
        if "-inc." in local_email.lower() or ".corp" in local_email.lower():
            failures.append(f"[git-config] Corporate repo-local user.email disallowed: {local_email}")

    log_lines = git("log", "--all", "--format=%H\t%an\t%ae\t%cn\t%ce\t%s").splitlines()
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


def scan_text(
    source_desc: str,
    rel_path: str,
    text: str,
    patterns: list[tuple[str, re.Pattern[str]]],
    failures: list[str],
) -> None:
    for lineno, line in enumerate(text.splitlines(), 1):
        for label, pat in patterns:
            if label == "live_secret_token" and rel_path in ALLOWED_SYNTHETIC_SECRET_FILES:
                continue
            if rel_path == SELF_AUDIT_SCRIPT and label in {"local_abs_path", "corp_domain_or_email", "private_key"}:
                continue
            m = pat.search(line)
            if m:
                failures.append(f"[{source_desc}:{label}] {rel_path}:{lineno} -> {m.group(0)!r}")


def check_working_tree_and_blobs(failures: list[str], extra_patterns: list[tuple[str, re.Pattern[str]]]) -> None:
    patterns = CONTENT_PATTERNS + extra_patterns

    # Check tracked files in working tree
    tracked = git("ls-files").splitlines()
    for rel in tracked:
        if rel == "Config/LocalSigning.xcconfig":
            failures.append("[tracked-secret] Config/LocalSigning.xcconfig must never be tracked!")
            continue
        p = REPO_ROOT / rel
        if not p.is_file():
            continue
        raw = p.read_bytes()
        if b"\x00" in raw[:4096]:
            continue
        scan_text("tree", rel, raw.decode("utf-8", errors="ignore"), patterns, failures)

    # Check ALL git history blobs
    rev_objs = git("rev-list", "--all", "--objects").splitlines()
    seen_blobs: set[str] = set()
    for line in rev_objs:
        parts = line.split(" ", 1)
        oid = parts[0]
        rel = parts[1] if len(parts) > 1 else "<unknown>"
        if oid in seen_blobs:
            continue
        obj_type = git("cat-file", "-t", oid).strip()
        if obj_type != "blob":
            continue
        seen_blobs.add(oid)
        raw = subprocess.check_output(["git", "-C", str(REPO_ROOT), "cat-file", "-p", oid])
        if b"\x00" in raw[:4096]:
            continue
        scan_text(f"blob:{oid[:8]}", rel, raw.decode("utf-8", errors="ignore"), patterns, failures)


def main() -> int:
    extra_patterns = load_extra_patterns()
    failures: list[str] = []
    check_remotes(failures)
    check_git_identity_and_history(failures, extra_patterns)
    check_working_tree_and_blobs(failures, extra_patterns)

    if failures:
        print(f"AUDIT FAILED ({len(failures)} findings):", file=sys.stderr)
        for item in failures[:80]:
            print(f"  - {item}", file=sys.stderr)
        if len(failures) > 80:
            print(f"  ... and {len(failures) - 80} more", file=sys.stderr)
        return 1

    print("PUBLIC_SAFETY_AUDIT_OK: 0 findings across remotes, git config, commit history, and tracked/historical blobs.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
