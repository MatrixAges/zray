#!/usr/bin/env python3
"""Unit tests for scripts/run_bounded.py."""

from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "run_bounded.py"


class RunBoundedTests(unittest.TestCase):
    def _run(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=15,
            check=False,
        )

    def test_normal_command_and_non_resident_env(self) -> None:
        res = self._run(
            "--timeout",
            "10",
            "--",
            sys.executable,
            "-c",
            "import os; print(os.environ.get('ZXC_RESIDENT_GENERATOR'))",
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stdout.strip(), "0")

    def test_rejects_lldb_direct_and_via_shell(self) -> None:
        direct = self._run("--timeout", "5", "--", "lldb", "--batch", "/bin/true")
        self.assertEqual(direct.returncode, 2)
        self.assertIn("BLOCKED", direct.stderr)

        via_shell = self._run("--timeout", "5", "--", "bash", "-c", "lldb --batch /bin/true")
        self.assertEqual(via_shell.returncode, 2)
        self.assertIn("BLOCKED", via_shell.stderr)

    def test_rejects_sample_direct_and_via_shell(self) -> None:
        direct = self._run("--timeout", "5", "--", "sample", "1234", "5")
        self.assertEqual(direct.returncode, 2)
        self.assertIn("BLOCKED", direct.stderr)

        via_shell = self._run("--timeout", "5", "--", "sh", "-c", "sample 1234 5")
        self.assertEqual(via_shell.returncode, 2)
        self.assertIn("BLOCKED", via_shell.stderr)

    def test_rejects_unpruned_find_in_zig_cache_o(self) -> None:
        res = self._run("--timeout", "5", "--", "find", "packages/test/.zig-cache/o", "-name", "*.zig")
        self.assertEqual(res.returncode, 2)
        self.assertIn("BLOCKED", res.stderr)

    def test_rejects_zig_cache_args_listen_dash(self) -> None:
        res = self._run("--timeout", "5", "--", ".zig-cache/args/abc", "--listen=-")
        self.assertEqual(res.returncode, 2)
        self.assertIn("BLOCKED", res.stderr)

    def test_timeout_kills_process_group_and_returns_124(self) -> None:
        res = self._run(
            "--timeout",
            "1",
            "--",
            sys.executable,
            "-c",
            "import time; time.sleep(30)",
        )
        self.assertEqual(res.returncode, 124)
        self.assertIn("TIMEOUT", res.stderr)

    def test_rejects_git_worktree_add_direct_and_via_shell(self) -> None:
        direct = self._run("--timeout", "5", "--", "git", "worktree", "add", "/tmp/bad-wt")
        self.assertEqual(direct.returncode, 2)
        self.assertIn("BLOCKED", direct.stderr)

        with_opt = self._run("--timeout", "5", "--", "git", "-C", ".", "worktree", "add", "/tmp/bad-wt")
        self.assertEqual(with_opt.returncode, 2)
        self.assertIn("BLOCKED", with_opt.stderr)

        via_shell = self._run("--timeout", "5", "--", "sh", "-c", "git -C . worktree add /tmp/bad-wt")
        self.assertEqual(via_shell.returncode, 2)
        self.assertIn("BLOCKED", via_shell.stderr)

    def test_build_lock_serializes_and_nested_reentry_avoids_deadlock(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            lock_file = str(Path(td) / "build.lock")
            log_file = Path(td) / "events.log"
            worker_code = (
                "import sys, time\n"
                "p, tag = sys.argv[1], sys.argv[2]\n"
                "with open(p, 'a', encoding='utf-8') as f: f.write(f'START {tag}\\n')\n"
                "time.sleep(0.35)\n"
                "with open(p, 'a', encoding='utf-8') as f: f.write(f'END {tag}\\n')\n"
            )
            p1 = subprocess.Popen(
                [
                    sys.executable,
                    str(SCRIPT),
                    "--timeout",
                    "10",
                    "--force-lock",
                    "--lock-file",
                    lock_file,
                    "--",
                    sys.executable,
                    "-c",
                    worker_code,
                    str(log_file),
                    "1",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            p2 = subprocess.Popen(
                [
                    sys.executable,
                    str(SCRIPT),
                    "--timeout",
                    "10",
                    "--force-lock",
                    "--lock-file",
                    lock_file,
                    "--",
                    sys.executable,
                    "-c",
                    worker_code,
                    str(log_file),
                    "2",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            out1, err1 = p1.communicate(timeout=15)
            out2, err2 = p2.communicate(timeout=15)
            self.assertEqual(p1.returncode, 0, err1 or out1)
            self.assertEqual(p2.returncode, 0, err2 or out2)
            lines = log_file.read_text(encoding="utf-8").splitlines()
            self.assertIn(
                lines,
                (
                    ["START 1", "END 1", "START 2", "END 2"],
                    ["START 2", "END 2", "START 1", "END 1"],
                ),
            )

            nested = self._run(
                "--timeout",
                "10",
                "--force-lock",
                "--lock-file",
                lock_file,
                "--",
                sys.executable,
                str(SCRIPT),
                "--timeout",
                "5",
                "--force-lock",
                "--lock-file",
                lock_file,
                "--",
                sys.executable,
                "-c",
                "print('NESTED_OK')",
            )
            self.assertEqual(nested.returncode, 0, nested.stderr)
            self.assertEqual(nested.stdout.strip(), "NESTED_OK")

    def test_oom_guard_kills_process_group_exceeding_max_rss(self) -> None:
        alloc_code = (
            "import time\n"
            "buf = bytearray(64 * 1024 * 1024)\n"
            "for i in range(0, len(buf), 4096):\n"
            "    buf[i] = 1\n"
            "time.sleep(5)\n"
        )
        res = self._run(
            "--timeout",
            "10",
            "--max-rss-mb",
            "20",
            "--",
            sys.executable,
            "-c",
            alloc_code,
        )
        self.assertEqual(res.returncode, 137, res.stderr)
        self.assertIn("OOM_GUARD", res.stderr)


if __name__ == "__main__":
    unittest.main()
