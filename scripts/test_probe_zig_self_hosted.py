#!/usr/bin/env python3
"""Mocked checks for the Zig self-hosted backend probe."""

from __future__ import annotations

import io
import json
import subprocess
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS))

import probe_zig_self_hosted as probe  # noqa: E402


class ProbeTests(unittest.TestCase):
    def setUp(self) -> None:
        runner = patch.object(probe.subprocess, "run")
        self.run_mock = runner.start()
        self.addCleanup(runner.stop)
        self.run_mock.return_value = subprocess.CompletedProcess([], 0, stderr="")

    def invoke(self, *args: str) -> tuple[int, str]:
        with redirect_stdout(io.StringIO()) as output:
            code = probe.main(list(args))
        return code, output.getvalue()

    def test_bounded_commands_and_isolated_files(self) -> None:
        sources = []

        def compile_mock(cmd, *, cwd, **kwargs):
            sources.append((cwd / cmd[cmd.index("--") + 3]).read_text(encoding="utf-8"))
            return subprocess.CompletedProcess(cmd, 0, stderr="")

        self.run_mock.side_effect = compile_mock
        target = "aarch64-linux-gnu"
        code, output = self.invoke("--zig", "./tools/zig", "--target", target, "--json")
        self.assertEqual(code, 0)

        report = json.loads(output)
        self.assertEqual(report["target"], target)
        self.assertEqual(report["UNLOCK_AARCH64_FNO_LLVM"], "yes")
        self.assertEqual([c["name"] for c in report["cases"]], ["main_exe", "vector_reduce", "std_hash"])

        expected = [
            ("build-exe", "main.zig", "main_probe", "pub fn main() void {}"),
            ("build-obj", "vector_reduce.zig", "vector_reduce.o", "@reduce(.Or, a == b)"),
            ("build-obj", "std_hash.zig", "std_hash.o", "std.hash.Wyhash.hash(0, ptr[0..len])"),
        ]
        self.assertEqual(self.run_mock.call_count, 3)
        root = self.run_mock.call_args.kwargs["cwd"]
        self.assertFalse(root.exists())

        for call, source, (action, filename, output_name, fragment) in zip(
            self.run_mock.call_args_list, sources, expected
        ):
            self.assertIn(fragment, source)
            self.assertEqual(call.kwargs["cwd"], root)
            env = call.kwargs["env"]
            self.assertEqual(env["ZXC_RESIDENT_GENERATOR"], "0")
            self.assertNotEqual(env["ZIG_GLOBAL_CACHE_DIR"], env["ZIG_LOCAL_CACHE_DIR"])
            for key in ("ZIG_GLOBAL_CACHE_DIR", "ZIG_LOCAL_CACHE_DIR"):
                self.assertEqual(Path(env[key]).parent, root)

            self.assertEqual(call.args[0], [
                sys.executable, str(SCRIPTS / "run_bounded.py"),
                "--timeout", "15", "--max-rss-mb", "2048", "--",
                str(Path.cwd() / "tools/zig"), action, filename, "-fno-llvm",
                f"-femit-bin={root / output_name}", "-target", target,
            ])

    @patch.object(probe.platform, "system", return_value="Darwin")
    @patch.object(probe.platform, "machine", return_value="arm64")
    def test_native_and_cross_target_verdicts(self, machine, system) -> None:
        code, output = self.invoke("--require-pass")
        self.assertEqual(code, 0)
        self.assertIn("target=aarch64-macos", output)
        self.assertIn("SELF_HOSTED_PROBE=PASS", output)
        self.assertIn("UNLOCK_AARCH64_FNO_LLVM=yes", output)
        for call in self.run_mock.call_args_list:
            self.assertNotIn("-target", call.args[0])
            self.assertEqual(call.args[0][call.args[0].index("--") + 1], "zig")

        code, output = self.invoke("--target", "x86_64-linux", "--require-pass")
        self.assertEqual(code, 0)
        self.assertIn("SELF_HOSTED_PROBE=PASS", output)
        self.assertIn("UNLOCK_AARCH64_FNO_LLVM=no", output)

    def test_failure_reports_and_cleanup(self) -> None:
        success = self.run_mock.return_value
        failure = subprocess.CompletedProcess([], 124, stderr="timeout\n" + "x" * 500)

        for flags, expected_code in [((), 0), (("--require-pass",), 1)]:
            with self.subTest(flags=flags):
                self.run_mock.side_effect = [success, failure, success]
                code, output = self.invoke("--target", "aarch64-macos", *flags)

                self.assertEqual(code, expected_code)
                self.assertIn("main_exe PASS", output)
                self.assertRegex(output, r"vector_reduce FAIL elapsed=\d+\.\d+s exit=124")
                self.assertIn("stderr: timeout ", output)
                self.assertNotIn("x" * 240, output)
                self.assertIn("std_hash PASS", output)
                self.assertIn("SELF_HOSTED_PROBE=FAIL", output)
                self.assertIn("UNLOCK_AARCH64_FNO_LLVM=no", output)
                self.assertFalse(self.run_mock.call_args.kwargs["cwd"].exists())

    def test_exception_cleans_up_workspace(self) -> None:
        self.run_mock.side_effect = OSError("runner unavailable")
        with self.assertRaisesRegex(OSError, "runner unavailable"):
            self.invoke()

        self.assertFalse(self.run_mock.call_args.kwargs["cwd"].exists())


if __name__ == "__main__":
    unittest.main()
