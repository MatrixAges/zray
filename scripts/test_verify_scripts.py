#!/usr/bin/env python3
"""Unit tests for scripts/smoke_stage1.py and scripts/verify_tier1.py."""

from __future__ import annotations

import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import smoke_stage1  # noqa: E402
import verify_tier1  # noqa: E402


class SmokeStage1Tests(unittest.TestCase):
    def test_find_latest_main_manifest_depth_one_only(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cache_o = Path(tmp) / "o"
            old_dir = cache_o / "aaa" / "manifests"
            new_dir = cache_o / "bbb" / "manifests"
            raw_dir = cache_o / "raw"
            nested_dir = cache_o / "ccc" / "nested" / "manifests"
            old_dir.mkdir(parents=True)
            new_dir.mkdir(parents=True)
            raw_dir.mkdir(parents=True)
            nested_dir.mkdir(parents=True)

            old_manifest = old_dir / "main.pkg.yaml"
            new_manifest = new_dir / "main.pkg.yaml"
            raw_manifest = raw_dir / "main.pkg.yaml"
            nested_manifest = nested_dir / "main.pkg.yaml"
            old_manifest.write_text("{}", encoding="utf-8")
            new_manifest.write_text("{}", encoding="utf-8")
            raw_manifest.write_text("{}", encoding="utf-8")
            nested_manifest.write_text("{}", encoding="utf-8")

            os.utime(old_manifest, (1000, 1000))
            os.utime(new_manifest, (2000, 2000))
            os.utime(raw_manifest, (3000, 3000))
            os.utime(nested_manifest, (4000, 4000))

            found = smoke_stage1.find_latest_main_manifest(cache_o)
            self.assertEqual(found, new_manifest)

            json_manifest = old_dir / "main.json"
            json_manifest.write_text("{}", encoding="utf-8")
            os.utime(json_manifest, (5000, 5000))

            self.assertEqual(smoke_stage1.find_latest_main_manifest(cache_o), new_manifest)

            os.utime(old_manifest, (2000, 2000))
            with redirect_stderr(io.StringIO()) as warning:
                self.assertEqual(smoke_stage1.find_latest_main_manifest(cache_o), new_manifest)
            self.assertIn("--manifest", warning.getvalue())

    def test_rss_units(self):
        with patch.object(sys, "platform", "darwin"):
            self.assertEqual(smoke_stage1._parse_time_l_rss_mb("2097152 maximum resident set size"), 2)
        with patch.object(sys, "platform", "linux"):
            self.assertEqual(smoke_stage1._parse_time_l_rss_mb("2048 maximum resident set size"), 2)
            self.assertEqual(smoke_stage1._parse_time_l_rss_mb("Maximum resident set size (kbytes): 2048"), 2)
            self.assertIsNone(smoke_stage1._parse_time_l_rss_mb("no metrics"))

    def test_ceiling_status(self):
        defaults = smoke_stage1.parse_args([])
        self.assertEqual((defaults.max_rss_mb, defaults.max_wall_s), (0.0, 12.0))
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "probe"
            binary.write_text("#!/bin/sh\nexit 0\n")
            binary.chmod(0o755)
            manifest = Path(tmp) / "main.pkg.yaml"
            manifest.write_text("{}")
            args = ["--bin", str(binary), "--manifest", str(manifest), "--skip-ast-check", "--skip-rss-curve"]
            allow = "--allow-perf-regression"
            for flags, status, expected in (
                ([], "PASS", 0),
                ([allow], "PASS", 0),
                (["--max-wall-s", "0.000001"], "FAIL", 1),
                ([allow, "--max-wall-s", "0.000001"], "WARN", 0),
                ([allow, "--max-bin-mb", "0.000001"], "WARN", 0),
                ([allow, "--max-rss-mb", "0.000001"], "WARN", 0),
            ):
                with self.subTest(flags=flags), redirect_stdout(io.StringIO()) as out, redirect_stderr(io.StringIO()):
                    self.assertEqual(smoke_stage1.main(args + flags), expected)
                    markers = [line for line in out.getvalue().splitlines() if line.startswith("STAGE1_SMOKE=")]
                    self.assertEqual(markers, ["STAGE1_SMOKE=" + status])

    def test_rss_curve_trend_detection(self):
        with tempfile.TemporaryDirectory() as tmp:
            waves = Path(tmp) / "waves"
            waves.mkdir()
            for wid, rss_text in (
                (501, "max_rss=330MB"),
                (502, "max_rss=334 / 336MB"),
                (503, "max_rss=342MB"),
                (504, "max_rss=350MB"),
            ):
                (waves / f"wave-{wid}.md").write_text(f"- 指标：{rss_text}\n", encoding="utf-8")

            history = smoke_stage1.load_rss_history(waves)
            self.assertEqual(history, [(501, 330.0), (502, 335.0), (503, 342.0), (504, 350.0)])

            summary_ok, breach_ok = smoke_stage1.evaluate_rss_curve(332.0, history)
            self.assertIsNotNone(summary_ok)
            self.assertIsNone(breach_ok)

            _, breach_climb = smoke_stage1.evaluate_rss_curve(358.0, history)
            self.assertIsNotNone(breach_climb)
            self.assertIn("rss_curve_monotonic_climb", breach_climb)

            _, breach_spike = smoke_stage1.evaluate_rss_curve(395.0, history[:2])
            self.assertIsNotNone(breach_spike)
            self.assertIn("rss_curve_spike", breach_spike)

    def test_check_generated_validates_signatures_and_ast(self) -> None:
        env = os.environ.copy()
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp) / "out"
            out_dir.mkdir()
            (out_dir / "root.zig").write_text("pub const ok: u64 = 1;\n", encoding="utf-8")
            (out_dir / "types.zig").write_text("pub const T = u64;\n", encoding="utf-8")
            part = out_dir / "part_0"
            part.mkdir()
            functions = (out_dir / "functions.zig", part / "functions.zig")
            for path in functions:
                path.write_text("const zx_fns = @This();\n", encoding="utf-8")

            sig = out_dir / "signatures.zig"
            sig.write_text('const zx_abi = @import("zxc_abi");\npub const S = zx_abi.T;\n', encoding="utf-8")
            with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                self.assertTrue(smoke_stage1.check_generated(out_dir, env))

            sig.write_text("pub const S = zx_abi.T;\n", encoding="utf-8")
            with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()) as err:
                self.assertFalse(smoke_stage1.check_generated(out_dir, env))
            self.assertIn('@import("zxc_abi")', err.getvalue())

            sig.write_text('const zx_abi = @import("zxc_abi");\npub const S = zx_abi.T;\n', encoding="utf-8")
            for path in (out_dir / "root.zig", *functions):
                with self.subTest(path=path):
                    source = path.read_bytes()
                    path.write_text("pub const broken = ;\n", encoding="utf-8")
                    with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                        self.assertFalse(smoke_stage1.check_generated(out_dir, env))
                    path.write_bytes(source)

    def test_missing_binary_or_manifest_exits_two(self) -> None:
        res_bin = subprocess.run(
            [
                sys.executable,
                str(ROOT / "scripts" / "smoke_stage1.py"),
                "--bin",
                "/nonexistent/zxc-bootstrap",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=15,
            check=False,
        )
        self.assertEqual(res_bin.returncode, 2)
        self.assertIn("stage1 binary not found", res_bin.stderr)

        with tempfile.TemporaryDirectory() as tmp:
            fake_bin = Path(tmp) / "zxc-bootstrap"
            fake_bin.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            res_manifest = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "smoke_stage1.py"),
                    "--bin",
                    str(fake_bin),
                    "--manifest",
                    "/nonexistent/main.pkg.yaml",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=15,
                check=False,
            )
            self.assertEqual(res_manifest.returncode, 2)
            self.assertIn("manifest not found", res_manifest.stderr)


class VerifyTier1Tests(unittest.TestCase):
    def test_resolve_stage0_prefers_first_existing_cleanup_keep_and_honors_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            keep_dir = root / ".zig-cache"
            keep_dir.mkdir(parents=True)
            second = root / ".zig-cache" / "s2" / "zxc-bootstrap"
            override = root / "custom-stage0"
            second.parent.mkdir(parents=True)
            second.write_text("bin", encoding="utf-8")
            override.write_text("bin", encoding="utf-8")

            (keep_dir / ".cleanup-keep").write_text(
                "# comment\n.zig-cache/missing/zxc-bootstrap\n.zig-cache/s2/zxc-bootstrap\n",
                encoding="utf-8",
            )

            self.assertEqual(verify_tier1.resolve_stage0(root), second.resolve())
            self.assertEqual(verify_tier1.resolve_stage0(root, str(override)), override.resolve())

    def test_dry_run_splits_batches_and_avoids_osafe_compiler_segv(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_stage0 = Path(tmp) / "zxc-bootstrap"
            fake_stage0.write_text("bin", encoding="utf-8")
            res = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "verify_tier1.py"),
                    "--stage0",
                    str(fake_stage0),
                    "--dry-run",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=15,
                check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            out = res.stdout
            self.assertIn("TIER1_VERIFY=DRY_RUN", out)
            self.assertIn("[packages/test Batch A]", out)
            self.assertIn("[packages/test Batch B]", out)
            self.assertIn("[stage1 30s smoke]", out)
            self.assertIn("[CLI store_paths_test]", out)
            self.assertIn("[CLI watch_test]", out)
            self.assertIn("[CLI ReleaseSafe zxc check (std:* >16 roots)]", out)
            self.assertIn("[cli build (ReleaseSafe)]", out)

            self.assertIn("[cli test]", out)
            self.assertNotIn(" ZXC=", out)
            for line in out.splitlines():
                if "[CLI watch_test]" in line:
                    self.assertIn("timeout=300s", line)
                if "test-expression-bindings" in line:
                    self.assertIn("-Doptimize=ReleaseSmall", line)
                    self.assertNotIn("ReleaseSafe", line)
                if "cli build (ReleaseSafe)" in line or "[cli test]" in line:
                    self.assertIn("-Doptimize=ReleaseSafe", line)

    def test_resolve_zig_archive_checksum_and_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            releases_file = root / "packages" / "cli" / "build" / "toolchain" / "releases.json"
            releases_file.parent.mkdir(parents=True)
            payload = b"dummy-zig-archive"
            digest = hashlib.sha256(payload).hexdigest()
            archive_url = "https://example.invalid/zig-test-0.17.1.tar.xz"
            releases_file.write_text(
                json.dumps(
                    {
                        "version": "0.17.1",
                        "releases": [
                            {
                                "host": verify_tier1.host_release_key(),
                                "archive": archive_url,
                                "archive_sha256": digest,
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )

            cached = root / ".zig-cache" / "verification-tmp" / "zig-test-0.17.1.tar.xz"
            cached.parent.mkdir(parents=True)
            cached.write_bytes(b"corrupt")
            self.assertIsNone(verify_tier1.resolve_zig_archive(root, download=False))

            cached.write_bytes(payload)
            self.assertEqual(verify_tier1.resolve_zig_archive(root, download=False), cached.resolve())

            override = root / "custom.tar.xz"
            override.write_bytes(b"override")
            self.assertEqual(
                verify_tier1.resolve_zig_archive(root, str(override), download=False),
                override.resolve(),
            )

            with self.assertRaises(FileNotFoundError):
                verify_tier1.resolve_zig_archive(root, "missing.tar.xz", download=False)

    def test_zxc_forwarding_to_packages_test_steps(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stage0 = root / "zxc-bootstrap"
            expected_default_zxc = str(root / "packages" / "cli" / "zig-out" / "bin" / "zxc")

            steps_default = verify_tier1.build_steps(root, stage0)
            test_steps_default = [s for s in steps_default if s.cwd == root / "packages" / "test"]
            self.assertEqual(len(test_steps_default), 7)
            for step in test_steps_default:
                self.assertIn(f"-Dzxc={expected_default_zxc}", step.cmd)

            explicit_zxc = root / "prebuilt" / "zxc"
            steps_explicit = verify_tier1.build_steps(
                root, stage0, zxc="prebuilt/zxc", skip_core=True
            )
            test_steps_explicit = [s for s in steps_explicit if s.cwd == root / "packages" / "test"]
            self.assertEqual(len(test_steps_explicit), 7)
            for step in test_steps_explicit:
                self.assertIn(f"-Dzxc={explicit_zxc.resolve()}", step.cmd)

            steps_skip_core = verify_tier1.build_steps(root, stage0, skip_core=True)
            test_steps_skip_core = [s for s in steps_skip_core if s.cwd == root / "packages" / "test"]
            self.assertEqual(len(test_steps_skip_core), 7)
            for step in test_steps_skip_core:
                self.assertFalse(any(arg.startswith("-Dzxc=") for arg in step.cmd))

            fake_stage0 = root / "stage0"
            fake_stage0.write_text("bin", encoding="utf-8")
            res = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "verify_tier1.py"),
                    "--stage0",
                    str(fake_stage0),
                    "--zxc",
                    str(explicit_zxc),
                    "--skip-core",
                    "--skip-cli",
                    "--dry-run",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=15,
                check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn(f"-Dzxc={explicit_zxc.resolve()}", res.stdout)


if __name__ == "__main__":
    unittest.main()
