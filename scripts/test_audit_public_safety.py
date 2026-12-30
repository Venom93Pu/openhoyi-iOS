import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import audit_public_safety as audit  # noqa: E402


# Synthetic violation strings assembled dynamically so this test file itself
# never contains raw leak literals when scanned by `audit_public_safety.py`.
SYNTH_ABS_PATH = "/" + "Users" + "/demo_tester/workspace/secret.txt"
SYNTH_CORP_EMAIL = "dev" + "@" + "example" + "-inc." + "com"
SYNTH_CORP_HOST = "api." + "corp." + "example.net"
SYNTH_SIGNING_TEAM = "DEVELOPMENT" + "_TEAM = " + "AB12CD34EF"
SYNTH_PRIVATE_KEY = "-----BEGIN " + "RSA " + "PRIVATE " + "KEY-----"
SYNTH_LIVE_TOKEN = "ghp_" + "A1B2C3D4E5F6G7H8I9J0K1L2"
SYNTH_FORBIDDEN_REMOTE = "https://github.com/" + "boolean93" + "/" + "openhoyi.git"
CLEAN_EMAIL = "TestUser@users.noreply.github.com"


def _git(repo: Path, *args: str, env_override: dict[str, str] | None = None) -> str:
    env = os.environ.copy()
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_CONFIG_GLOBAL"] = os.devnull
    if env_override:
        env.update(env_override)
    return subprocess.check_output(
        ["git", "-C", str(repo), *args],
        text=True,
        stderr=subprocess.DEVNULL,
        env=env,
    )


def _init_repo_with_origin(
    tmp: Path,
    *,
    initial_commits: int = 1,
    files_per_commit: int = 1,
) -> tuple[Path, Path]:
    bare = tmp / "origin.git"
    bare.mkdir(parents=True, exist_ok=True)
    _git(bare, "init", "--bare", "-b", "main")

    repo = tmp / "work"
    repo.mkdir(parents=True, exist_ok=True)
    _git(repo, "init", "-b", "main")
    _git(repo, "config", "--local", "user.name", "TestUser")
    _git(repo, "config", "--local", "user.email", CLEAN_EMAIL)
    _git(repo, "config", "--local", "commit.gpgsign", "false")
    _git(repo, "remote", "add", "origin", str(bare))

    (repo / ".gitignore").write_text("Config/LocalSigning.xcconfig\nbuild/\n", encoding="utf-8")
    for idx in range(initial_commits):
        for fidx in range(files_per_commit):
            p = repo / f"history/c{idx:03d}_f{fidx:03d}.txt"
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(f"clean historical content #{idx}-{fidx}\n" * 5, encoding="utf-8")
        _git(repo, "add", ".")
        _git(repo, "commit", "-m", f"chore: clean history commit {idx}")

    _git(repo, "push", "-u", "origin", "main")
    return repo, bare


class AuditPublicSafetyTests(unittest.TestCase):
    def test_clean_repo_passes_full_and_fast_cli(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo, _ = _init_repo_with_origin(Path(tmp), initial_commits=3)

            # Add one clean commit ahead of origin/main
            (repo / "feature.swift").write_text("let value = 42\n", encoding="utf-8")
            _git(repo, "add", "feature.swift")
            _git(repo, "commit", "-m", "feat: add clean feature")

            full_proc = subprocess.run(
                [sys.executable, str(SCRIPTS_DIR / "audit_public_safety.py"), "--repo-root", str(repo)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(full_proc.returncode, 0, full_proc.stderr)
            self.assertIn("PUBLIC_SAFETY_AUDIT_OK", full_proc.stdout)

            fast_proc = subprocess.run(
                [sys.executable, str(SCRIPTS_DIR / "audit_public_safety.py"), "--fast", "--repo-root", str(repo)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(fast_proc.returncode, 0, fast_proc.stderr)
            self.assertIn("PUBLIC_SAFETY_AUDIT_FAST_OK", fast_proc.stdout)
            self.assertIn("origin/main..HEAD (1 commits", fast_proc.stdout)

    def test_both_modes_catch_remote_and_local_git_config_violations(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo, _ = _init_repo_with_origin(Path(tmp))
            _git(repo, "remote", "add", "upstream", SYNTH_FORBIDDEN_REMOTE)
            _git(repo, "config", "--local", "user.email", SYNTH_CORP_EMAIL)

            for fast in (False, True):
                failures, _ = audit.run_audit(repo_root=repo, fast=fast, extra_patterns=[])
                joined = "\n".join(failures)
                self.assertIn("[remote]", joined, f"fast={fast}")
                self.assertIn("[git-config]", joined, f"fast={fast}")

    def test_both_modes_catch_all_tracked_content_patterns_and_local_signing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo, _ = _init_repo_with_origin(Path(tmp))
            payload = "\n".join(
                [
                    f"path = {SYNTH_ABS_PATH}",
                    f"email = {SYNTH_CORP_EMAIL}",
                    f"host = {SYNTH_CORP_HOST}",
                    SYNTH_SIGNING_TEAM,
                    SYNTH_PRIVATE_KEY,
                    f"token = {SYNTH_LIVE_TOKEN}",
                ]
            )
            (repo / "leak.txt").write_text(payload + "\n", encoding="utf-8")
            (repo / "Config").mkdir(exist_ok=True)
            (repo / "Config/LocalSigning.xcconfig").write_text("PRODUCT_BUNDLE_IDENTIFIER = demo\n", encoding="utf-8")
            _git(repo, "add", "leak.txt")
            _git(repo, "add", "-f", "Config/LocalSigning.xcconfig")

            for fast in (False, True):
                failures, _ = audit.run_audit(repo_root=repo, fast=fast, extra_patterns=[])
                joined = "\n".join(failures)
                for tag in (
                    "[tree:local_abs_path]",
                    "[tree:corp_domain_or_email]",
                    "[tree:apple_signing_team]",
                    "[tree:private_key]",
                    "[tree:live_secret_token]",
                    "[tracked-secret]",
                ):
                    self.assertIn(tag, joined, f"missing {tag} in fast={fast}")

    def test_fast_mode_catches_untracked_non_ignored_and_skips_ignored_local_signing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo, _ = _init_repo_with_origin(Path(tmp))

            # Ignored local signing file must NOT trigger a false positive when untracked.
            (repo / "Config").mkdir(exist_ok=True)
            (repo / "Config/LocalSigning.xcconfig").write_text(SYNTH_SIGNING_TEAM + "\n", encoding="utf-8")

            clean_failures, _ = audit.run_audit(repo_root=repo, fast=True, extra_patterns=[])
            self.assertEqual(clean_failures, [])

            # Untracked non-ignored source file MUST be caught by --fast.
            (repo / "new_untracked.swift").write_text(f"let p = \"{SYNTH_ABS_PATH}\"\n", encoding="utf-8")
            failures, stats = audit.run_audit(repo_root=repo, fast=True, extra_patterns=[])
            self.assertEqual(stats["untracked_files"], 1)
            self.assertTrue(
                any("[untracked:local_abs_path]" in item and "new_untracked.swift" in item for item in failures),
                f"Expected untracked finding, got: {failures}",
            )

    def test_both_modes_catch_deleted_secret_in_ahead_commit_and_bad_commit_metadata(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo, _ = _init_repo_with_origin(Path(tmp))

            # Commit 1 ahead of origin/main introduces a secret AND a bad author email/subject.
            (repo / "temp_secret.txt").write_text(f"secret = {SYNTH_LIVE_TOKEN}\n", encoding="utf-8")
            _git(repo, "add", "temp_secret.txt")
            _git(
                repo,
                "commit",
                "-m",
                f"fix: accidentally logged {SYNTH_ABS_PATH}",
                env_override={
                    "GIT_AUTHOR_EMAIL": SYNTH_CORP_EMAIL,
                    "GIT_COMMITTER_EMAIL": CLEAN_EMAIL,
                },
            )

            # Commit 2 removes the secret from the working tree.
            (repo / "temp_secret.txt").unlink()
            _git(repo, "rm", "temp_secret.txt")
            _git(repo, "commit", "-m", "chore: remove temporary file")

            for fast in (False, True):
                failures, _ = audit.run_audit(repo_root=repo, fast=fast, extra_patterns=[])
                joined = "\n".join(failures)
                self.assertIn("[commit-meta]", joined, f"fast={fast}")
                self.assertIn("[commit-msg:local_abs_path]", joined, f"fast={fast}")
                self.assertIn(":live_secret_token]", joined, f"fast={fast}")
                self.assertIn("temp_secret.txt", joined, f"fast={fast}")

    def test_full_mode_catches_pre_origin_history_while_fast_mode_scopes_to_origin_main_range(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo, _ = _init_repo_with_origin(Path(tmp), initial_commits=2)

            # Inject a historical leak BEFORE origin/main, then clean it and push to origin/main.
            (repo / "old_leak.txt").write_text(SYNTH_PRIVATE_KEY + "\n", encoding="utf-8")
            _git(repo, "add", "old_leak.txt")
            _git(repo, "commit", "-m", "chore: old historical leak")
            _git(repo, "rm", "old_leak.txt")
            _git(repo, "commit", "-m", "chore: clean old leak")
            _git(repo, "push", "origin", "main")

            # Add one clean commit ahead of origin/main.
            (repo / "new_clean.txt").write_text("clean\n", encoding="utf-8")
            _git(repo, "add", "new_clean.txt")
            _git(repo, "commit", "-m", "feat: clean change ahead of origin/main")

            full_failures, _ = audit.run_audit(repo_root=repo, fast=False, extra_patterns=[])
            self.assertTrue(
                any(":private_key]" in item and "old_leak.txt" in item for item in full_failures),
                f"Full mode must catch pre-origin historical blob, got: {full_failures}",
            )

            fast_failures, fast_stats = audit.run_audit(repo_root=repo, fast=True, extra_patterns=[])
            self.assertEqual(fast_failures, [])
            self.assertEqual(fast_stats["commits_scanned"], 1)

    def test_extra_patterns_file_applies_in_both_modes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            repo, _ = _init_repo_with_origin(tmp_path)
            patterns_file = tmp_path / "extra_patterns.txt"
            patterns_file.write_text("# comment\n^FORBIDDEN_CUSTOM_TOKEN_[0-9]+$\n", encoding="utf-8")

            (repo / "custom.txt").write_text("line1\nFORBIDDEN_CUSTOM_TOKEN_99\nline3\n", encoding="utf-8")
            _git(repo, "add", "custom.txt")
            _git(repo, "commit", "-m", "chore: add custom line")

            env = os.environ.copy()
            env["OPENHOYI_EXTRA_AUDIT_PATTERNS_FILE"] = str(patterns_file)
            for extra_args in ([], ["--fast"]):
                proc = subprocess.run(
                    [sys.executable, str(SCRIPTS_DIR / "audit_public_safety.py"), *extra_args, "--repo-root", str(repo)],
                    capture_output=True,
                    text=True,
                    env=env,
                )
                self.assertEqual(proc.returncode, 1)
                self.assertIn("extra_pattern_2", proc.stderr)

    def test_fast_mode_is_significantly_faster_than_full_mode(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo, _ = _init_repo_with_origin(Path(tmp), initial_commits=10, files_per_commit=8)

            # One clean commit ahead of origin/main
            (repo / "ahead.txt").write_text("fast incremental check\n", encoding="utf-8")
            _git(repo, "add", "ahead.txt")
            _git(repo, "commit", "-m", "feat: single ahead commit")

            t0 = time.perf_counter()
            full_failures, full_stats = audit.run_audit(repo_root=repo, fast=False, extra_patterns=[])
            full_elapsed = time.perf_counter() - t0

            t1 = time.perf_counter()
            fast_failures, fast_stats = audit.run_audit(repo_root=repo, fast=True, extra_patterns=[])
            fast_elapsed = time.perf_counter() - t1

            self.assertEqual(full_failures, [])
            self.assertEqual(fast_failures, [])
            self.assertGreaterEqual(int(full_stats["blobs_scanned"]), 60)
            self.assertEqual(int(fast_stats["commits_scanned"]), 1)
            self.assertLessEqual(int(fast_stats["blobs_scanned"]), 2)
            self.assertLess(
                fast_elapsed,
                full_elapsed * 0.5,
                f"Expected --fast ({fast_elapsed:.3f}s) to be at least 2x faster than full ({full_elapsed:.3f}s)",
            )


if __name__ == "__main__":
    unittest.main()
