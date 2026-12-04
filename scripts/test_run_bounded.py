#!/usr/bin/env python3
"""Unit tests for scripts/run_bounded.py."""

from __future__ import annotations

import subprocess
import sys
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


if __name__ == "__main__":
    unittest.main()
