#!/usr/bin/env python3
"""Run split Tier 1 verification batches with bounded timeouts and macOS Zig 0.17.1 guardrails."""

from __future__ import annotations

import argparse
import os
import shlex
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CLEANUP_KEEP = ROOT / ".zig-cache" / ".cleanup-keep"


@dataclass(frozen=True)
class Step:
    name: str
    cwd: Path
    timeout: int
    cmd: list[str]
    pass_zxc_env: bool = False


def resolve_stage0(root: Path, override: str = "") -> Path:
    """Resolve stage0 zxc-bootstrap binary from explicit override or .zig-cache/.cleanup-keep."""
    if override:
        candidate = Path(override)
        if not candidate.is_absolute():
            candidate = root / candidate
        candidate = candidate.resolve()
        if not candidate.is_file():
            raise FileNotFoundError(f"Explicit --stage0 binary not found: {candidate}")
        return candidate

    keep_file = root / ".zig-cache" / ".cleanup-keep"
    if keep_file.is_file():
        for raw_line in keep_file.read_text(encoding="utf-8").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "wave146" in line:
                continue
            candidate = (root / line).resolve()
            if candidate.is_file():
                return candidate

    raise FileNotFoundError(
        f"Could not resolve stage0 binary from {keep_file}; pass --stage0 <path>."
    )


def rel_stage0(stage0: Path, cwd: Path) -> str:
    return os.path.relpath(stage0, cwd)


def build_steps(
    root: Path,
    stage0: Path,
    *,
    partitions: int = 4,
    safe_compiler_test: bool = False,
    skip_core: bool = False,
    skip_tests: bool = False,
    skip_cli: bool = False,
) -> list[Step]:
    compiler_dir = root / "packages" / "compiler"
    pkgs_dir = root / "packages" / "pkgs"
    cli_dir = root / "packages" / "cli"
    test_dir = root / "packages" / "test"
    part_flag = f"-Dgenerated-partitions={partitions}"
    compiler_test_opt = "ReleaseSafe" if safe_compiler_test else "ReleaseSmall"

    steps: list[Step] = []

    if not skip_core:
        c_s0 = rel_stage0(stage0, compiler_dir)
        p_s0 = rel_stage0(stage0, pkgs_dir)
        cli_s0 = rel_stage0(stage0, cli_dir)
        steps.extend(
            [
                Step(
                    name="compiler bootstrap-stage",
                    cwd=compiler_dir,
                    timeout=240,
                    cmd=[
                        "zig",
                        "build",
                        "bootstrap-stage",
                        "-Doptimize=ReleaseSmall",
                        part_flag,
                        f"-Dstage0={c_s0}",
                    ],
                ),
                Step(
                    name="stage1 30s smoke",
                    cwd=root,
                    timeout=45,
                    cmd=[sys.executable, str(root / "scripts" / "smoke_stage1.py"), "--timeout", "30"],
                ),
                Step(
                    name=f"compiler test ({compiler_test_opt})",
                    cwd=compiler_dir,
                    timeout=240,
                    cmd=[
                        "zig",
                        "build",
                        "test",
                        f"-Doptimize={compiler_test_opt}",
                        part_flag,
                        f"-Dstage0={c_s0}",
                    ],
                ),
                Step(
                    name="pkgs build",
                    cwd=pkgs_dir,
                    timeout=180,
                    cmd=["zig", "build", "-Doptimize=ReleaseSmall", part_flag, f"-Dstage0={p_s0}"],
                ),
                Step(
                    name="cli build",
                    cwd=cli_dir,
                    timeout=240,
                    cmd=["zig", "build", "-Doptimize=ReleaseSmall", part_flag, f"-Dstage0={cli_s0}"],
                ),
                Step(
                    name="cli test",
                    cwd=cli_dir,
                    timeout=180,
                    cmd=["zig", "build", "test", "-Doptimize=ReleaseSmall", part_flag, f"-Dstage0={cli_s0}"],
                ),
            ]
        )

    if not skip_tests:
        t_s0 = rel_stage0(stage0, test_dir)
        steps.extend(
            [
                Step(
                    name="test-arena (ReleaseSafe)",
                    cwd=test_dir,
                    timeout=120,
                    cmd=[
                        "zig",
                        "build",
                        "test-arena",
                        "-Doptimize=ReleaseSafe",
                        part_flag,
                        f"-Dstage0={t_s0}",
                    ],
                    pass_zxc_env=True,
                ),
                Step(
                    name="test-verification (ReleaseSmall)",
                    cwd=test_dir,
                    timeout=180,
                    cmd=[
                        "zig",
                        "build",
                        "test-verification",
                        "-Doptimize=ReleaseSmall",
                        part_flag,
                        f"-Dstage0={t_s0}",
                    ],
                    pass_zxc_env=True,
                ),
                Step(
                    name="packages/test Batch A",
                    cwd=test_dir,
                    timeout=240,
                    cmd=[
                        "zig",
                        "build",
                        "test-expression-bindings",
                        "test-tagged-union",
                        "test-cache-codec",
                        "test-semantic-cache",
                        "test-persistent-cache",
                        "test-rx-runtime",
                        "test-rx-task-output",
                        "test-library-link",
                        "-Doptimize=ReleaseSmall",
                        part_flag,
                        f"-Dstage0={t_s0}",
                    ],
                    pass_zxc_env=True,
                ),
                Step(
                    name="packages/test Batch B",
                    cwd=test_dir,
                    timeout=300,
                    cmd=[
                        "zig",
                        "build",
                        "test-reduce-floating",
                        "test-filter-traces",
                        "test-map-traces",
                        "-Doptimize=ReleaseSmall",
                        part_flag,
                        f"-Dstage0={t_s0}",
                    ],
                    pass_zxc_env=True,
                ),
            ]
        )

    if not skip_cli:
        steps.extend(
            [
                Step(
                    name="CLI store_paths_test",
                    cwd=root,
                    timeout=120,
                    cmd=[
                        "node",
                        "packages/test/tests/rx/cli/store_paths_test.ts",
                        "./packages/cli/zig-out/bin/zxc",
                    ],
                ),
                Step(
                    name="CLI watch_test",
                    cwd=root,
                    timeout=120,
                    cmd=[
                        "node",
                        "packages/test/tests/rx/cli/watch_test.ts",
                        "./packages/cli/zig-out/bin/zxc",
                    ],
                ),
            ]
        )

    return steps


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run split Tier 1 verification steps via scripts/run_bounded.py."
    )
    parser.add_argument(
        "--stage0",
        default="",
        help="Path to stage0 zxc-bootstrap binary (default: first existing entry in .zig-cache/.cleanup-keep).",
    )
    parser.add_argument(
        "--partitions",
        type=int,
        default=4,
        help="Value for -Dgenerated-partitions across all Zig build/test steps (default: 4).",
    )
    parser.add_argument(
        "--safe-compiler-test",
        action="store_true",
        help="Run compiler unit tests with -Doptimize=ReleaseSafe instead of ReleaseSmall.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print planned steps and exit 0 without running commands.",
    )
    parser.add_argument(
        "--skip-core",
        action="store_true",
        help="Skip compiler, smoke_stage1, pkgs, and cli build/test steps.",
    )
    parser.add_argument(
        "--skip-tests",
        action="store_true",
        help="Skip packages/test Zig test batches.",
    )
    parser.add_argument(
        "--skip-cli",
        action="store_true",
        help="Skip Node CLI integration tests.",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    try:
        stage0 = resolve_stage0(ROOT, args.stage0)
    except FileNotFoundError as exc:
        sys.stderr.write(f"[verify_tier1] ERROR: {exc}\n")
        return 2

    steps = build_steps(
        ROOT,
        stage0,
        partitions=args.partitions,
        safe_compiler_test=args.safe_compiler_test,
        skip_core=args.skip_core,
        skip_tests=args.skip_tests,
        skip_cli=args.skip_cli,
    )

    zxc_bin = str((ROOT / "packages" / "cli" / "zig-out" / "bin" / "zxc").resolve())
    run_bounded = str(ROOT / "scripts" / "run_bounded.py")

    print(f"[verify_tier1] stage0={stage0}")
    if args.dry_run:
        for idx, step in enumerate(steps, start=1):
            rendered = " ".join(shlex.quote(p) for p in step.cmd)
            env_note = f" ZXC={shlex.quote(zxc_bin)}" if step.pass_zxc_env else ""
            print(
                f"  {idx:2d}. [{step.name}] cwd={step.cwd.relative_to(ROOT) if step.cwd != ROOT else '.'} "
                f"timeout={step.timeout}s{env_note} :: {rendered}"
            )
        print("TIER1_VERIFY=DRY_RUN")
        return 0

    total_start = time.monotonic()
    for idx, step in enumerate(steps, start=1):
        print(f"\n=== [{idx}/{len(steps)}] {step.name} (timeout={step.timeout}s) ===", flush=True)
        env = os.environ.copy()
        env["ZXC_RESIDENT_GENERATOR"] = "0"
        if step.pass_zxc_env:
            env["ZXC"] = zxc_bin

        wrapped = [
            sys.executable,
            run_bounded,
            "--timeout",
            str(step.timeout),
            "--cwd",
            str(step.cwd),
            "--",
            *step.cmd,
        ]
        step_start = time.monotonic()
        res = subprocess.run(wrapped, cwd=str(ROOT), env=env, check=False)
        elapsed = time.monotonic() - step_start
        if res.returncode != 0:
            sys.stderr.write(
                f"[verify_tier1] FAILED at [{idx}/{len(steps)}] {step.name} "
                f"(exit={res.returncode}, elapsed={elapsed:.1f}s)\n"
            )
            return res.returncode
        print(f"--- [{idx}/{len(steps)}] {step.name} PASS ({elapsed:.1f}s) ---", flush=True)

    total_elapsed = time.monotonic() - total_start
    print(f"\n[verify_tier1] total_elapsed={total_elapsed:.1f}s")
    print("TIER1_VERIFY=PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
