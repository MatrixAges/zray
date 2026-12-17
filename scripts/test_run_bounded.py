#!/usr/bin/env python3
"""Unit tests for scripts/run_bounded.py."""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "scripts"
SCRIPT = SCRIPTS / "run_bounded.py"
sys.path.insert(0, str(SCRIPTS))

import run_bounded  # noqa: E402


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

    def test_defaults_and_env_overrides(self) -> None:
        with patch.dict(os.environ, {}, clear=True):
            args = run_bounded.parse_args(["--", "echo", "ok"])
            self.assertEqual(args.max_rss_mb, 8192.0)
            self.assertEqual(args.max_swap_growth_mb, 2048.0)
            self.assertFalse(args.allow_no_llvm_host)

        with patch.dict(
            os.environ,
            {"ZXC_MAX_RSS_MB": "6144", "ZXC_MAX_SWAP_GROWTH_MB": "1024"},
            clear=True,
        ):
            args = run_bounded.parse_args(["--", "echo", "ok"])
            self.assertEqual(args.max_rss_mb, 6144.0)
            self.assertEqual(args.max_swap_growth_mb, 1024.0)

    def test_parse_darwin_swap_used_mb(self) -> None:
        self.assertAlmostEqual(
            run_bounded._parse_darwin_swap_used_mb(
                "total = 1024.00M  used = 287.44M  free = 736.56M  (encrypted)"
            )
            or -1.0,
            287.44,
        )
        self.assertAlmostEqual(
            run_bounded._parse_darwin_swap_used_mb("total = 4096.00M  used = 2.50G  free = 1.50G") or -1.0,
            2560.0,
        )
        self.assertAlmostEqual(
            run_bounded._parse_darwin_swap_used_mb("total = 1024.00M  used = 512.00K  free = 1023.50M") or -1.0,
            0.5,
        )
        self.assertIsNone(run_bounded._parse_darwin_swap_used_mb("invalid"))

    def test_evaluate_memory_guard_rss_and_swap_surge(self) -> None:
        rss_reason = run_bounded._evaluate_memory_guard(
            pgid=123,
            rss_mb=9000.0,
            max_rss_mb=8192.0,
            baseline_swap_mb=200.0,
            current_swap_mb=300.0,
            max_swap_growth_mb=2048.0,
        )
        self.assertIsNotNone(rss_reason)
        self.assertIn("exceeded max RSS", rss_reason or "")

        swap_reason = run_bounded._evaluate_memory_guard(
            pgid=123,
            rss_mb=512.0,
            max_rss_mb=8192.0,
            baseline_swap_mb=200.0,
            current_swap_mb=2500.0,
            max_swap_growth_mb=2048.0,
        )
        self.assertIsNotNone(swap_reason)
        self.assertIn("system swap grew by", swap_reason or "")

        unrelated_swap = run_bounded._evaluate_memory_guard(
            pgid=123,
            rss_mb=12.0,
            max_rss_mb=8192.0,
            baseline_swap_mb=200.0,
            current_swap_mb=5000.0,
            max_swap_growth_mb=2048.0,
        )
        self.assertIsNone(unrelated_swap)

        rss_disabled_swap_active = run_bounded._evaluate_memory_guard(
            pgid=123,
            rss_mb=512.0,
            max_rss_mb=0.0,
            baseline_swap_mb=100.0,
            current_swap_mb=2400.0,
            max_swap_growth_mb=2048.0,
        )
        self.assertIsNotNone(rss_disabled_swap_active)

    def test_darwin_arm64_blocks_host_no_llvm_test_and_unbounded_exe(self) -> None:
        with patch.object(run_bounded.platform, "system", return_value="Darwin"), patch.object(
            run_bounded.platform, "machine", return_value="arm64"
        ):
            self.assertIsNotNone(
                run_bounded.validate_command(["zig", "test", "main.zig", "-fno-llvm"])
            )
            self.assertIsNotNone(
                run_bounded.validate_command(
                    ["zsh", "-c", "export ZXC_RESIDENT_GENERATOR=0 && /opt/homebrew/bin/zig test main.zig -fno-llvm"]
                )
            )
            self.assertIsNotNone(
                run_bounded.validate_command(
                    ["zig", "build-exe", "main.zig", "-fno-llvm"],
                    max_rss_mb=8192.0,
                    timeout=300.0,
                )
            )
            self.assertIsNone(
                run_bounded.validate_command(
                    ["zig", "build-exe", "main.zig", "-fno-llvm"],
                    max_rss_mb=2048.0,
                    timeout=15.0,
                )
            )
            self.assertIsNone(
                run_bounded.validate_command(["zig", "build-obj", "main.zig", "-fno-llvm"])
            )
            self.assertIsNone(
                run_bounded.validate_command(
                    ["zig", "test", "main.zig", "-fno-llvm", "-target", "x86_64-linux"]
                )
            )
            self.assertIsNone(
                run_bounded.validate_command(
                    ["zig", "test", "main.zig", "-fno-llvm"],
                    allow_no_llvm_host=True,
                )
            )

        res = self._run("--timeout", "5", "--", "zig", "test", "main.zig", "-fno-llvm")
        if run_bounded._is_darwin_arm64():
            self.assertEqual(res.returncode, 2)
            self.assertIn("BLOCKED", res.stderr)


if __name__ == "__main__":
    unittest.main()
