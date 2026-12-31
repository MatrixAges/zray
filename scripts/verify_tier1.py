#!/usr/bin/env python3
"""Run split Tier 1 verification batches with bounded timeouts and macOS Zig 0.17.1 guardrails."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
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


def resolve_stage0(root: Path, override: str = "", *, dry_run: bool = False) -> Path:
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

    if dry_run:
        print("[verify_tier1] No pinned binary, showing --stage0 placeholder only", file=sys.stderr)
        return root / "<stage0>"

    raise FileNotFoundError(
        f"Could not resolve stage0 binary from {keep_file}; pass --stage0 <path>."
    )


def rel_stage0(stage0: Path, cwd: Path) -> str:
    return os.path.relpath(stage0, cwd)


def host_release_key() -> str:
    machine = platform.machine().lower()
    arch = "aarch64" if machine in ("arm64", "aarch64") else "x86_64" if machine in ("x86_64", "amd64") else machine
    if sys.platform == "darwin":
        os_name = "macos"
    elif sys.platform.startswith("linux"):
        os_name = "linux"
    elif sys.platform in ("win32", "cygwin"):
        os_name = "windows"
    else:
        os_name = sys.platform
    return f"{arch}-{os_name}"


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest().lower()


def resolve_zig_archive(
    root: Path,
    override: str | None = None,
    *,
    download: bool = False,
) -> Path | None:
    """Resolve official Zig archive from override or .zig-cache/verification-tmp cache."""
    if override:
        candidate = Path(override)
        if not candidate.is_absolute():
            candidate = root / candidate
        candidate = candidate.resolve()
        if not candidate.is_file():
            raise FileNotFoundError(f"Explicit --zig-archive file not found: {candidate}")
        return candidate

    releases_path = root / "packages" / "cli" / "build" / "toolchain" / "releases.json"
    if not releases_path.is_file():
        return None

    data = json.loads(releases_path.read_text(encoding="utf-8"))
    host_key = host_release_key()
    release = next((item for item in data.get("releases", []) if item.get("host") == host_key), None)
    if release is None:
        return None

    url = release["archive"]
    expected_sha256 = release["archive_sha256"].lower()
    cache_dir = root / ".zig-cache" / "verification-tmp"
    cached = (cache_dir / Path(url).name).resolve()

    if cached.is_file() and _sha256_file(cached) == expected_sha256:
        return cached

    if not download:
        return None

    cache_dir.mkdir(parents=True, exist_ok=True)
    tmp_path: Path | None = None
    try:
        sys.stderr.write(f"[verify_tier1] caching official Zig archive {url} -> {cached}\n")
        sys.stderr.flush()
        with tempfile.NamedTemporaryFile(dir=cache_dir, prefix=".zig-dl-", delete=False) as tmp_file:
            tmp_path = Path(tmp_file.name)
            try:
                digest = hashlib.sha256()
                with urllib.request.urlopen(url, timeout=300) as resp:
                    while True:
                        chunk = resp.read(1024 * 1024)
                        if not chunk:
                            break
                        digest.update(chunk)
                        tmp_file.write(chunk)
                actual_sha256 = digest.hexdigest().lower()
            except Exception:
                curl_bin = shutil.which("curl")
                if not curl_bin:
                    raise
                tmp_file.close()
                subprocess.run(
                    [curl_bin, "-fsSL", "--max-time", "300", "-o", str(tmp_path), url],
                    check=True,
                )
                actual_sha256 = _sha256_file(tmp_path)
        if actual_sha256 != expected_sha256:
            raise ValueError(f"SHA-256 mismatch: expected {expected_sha256}, got {actual_sha256}")
        tmp_path.replace(cached)
        tmp_path = None
        return cached
    except Exception as exc:  # noqa: BLE001
        sys.stderr.write(f"[verify_tier1] WARNING: failed to cache Zig archive ({exc}); falling back to build default\n")
        return None
    finally:
        if tmp_path is not None and tmp_path.exists():
            tmp_path.unlink(missing_ok=True)


def build_steps(
    root: Path,
    stage0: Path,
    *,
    partitions: int = 4,
    zig_archive: Path | None = None,
    zxc: Path | str = "",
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
    archive_flags = [f"-Dzig-archive={zig_archive}"] if zig_archive is not None else []
    compiler_test_opt = "ReleaseSafe" if safe_compiler_test else "ReleaseSmall"

    steps: list[Step] = []

    if not skip_core:
        c_s0 = rel_stage0(stage0, compiler_dir)
        p_s0 = rel_stage0(stage0, pkgs_dir)
        cli_flags = [
            "-Doptimize=ReleaseSafe",
            part_flag,
            f"-Dstage0={rel_stage0(stage0, cli_dir)}",
            *archive_flags,
        ]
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
                    name="cli build (ReleaseSafe)",
                    cwd=cli_dir,
                    timeout=240,
                    cmd=["zig", "build", *cli_flags],
                ),
                Step(
                    name="cli test",
                    cwd=cli_dir,
                    timeout=180,
                    cmd=["zig", "build", "test", *cli_flags],
                ),
            ]
        )

    if not skip_tests:
        t_s0 = rel_stage0(stage0, test_dir)
        if zxc:
            zxc_candidate = Path(zxc)
            if not zxc_candidate.is_absolute():
                zxc_candidate = root / zxc_candidate
            test_zxc = str(zxc_candidate.resolve())
        elif not skip_core:
            test_zxc = str(cli_dir / "zig-out" / "bin" / "zxc")
        else:
            test_zxc = ""
        zxc_flags = [f"-Dzxc={test_zxc}"] if test_zxc else []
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
                        *archive_flags,
                        *zxc_flags,
                    ],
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
                        *archive_flags,
                        *zxc_flags,
                    ],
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
                        *archive_flags,
                        *zxc_flags,
                    ],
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
                        *archive_flags,
                        *zxc_flags,
                    ],
                ),
                Step(
                    name="packages/test State (ReleaseSmall)",
                    cwd=test_dir,
                    timeout=240,
                    cmd=[
                        "zig",
                        "build",
                        "test-state",
                        "-Doptimize=ReleaseSmall",
                        part_flag,
                        f"-Dstage0={t_s0}",
                        *archive_flags,
                        *zxc_flags,
                    ],
                ),
                Step(
                    name="packages/test Batch C",
                    cwd=test_dir,
                    timeout=240,
                    cmd=[
                        "zig",
                        "build",
                        "test-cz1",
                        "test-bt16",
                        "test-map-set",
                        "-Doptimize=ReleaseSmall",
                        part_flag,
                        f"-Dstage0={t_s0}",
                        *archive_flags,
                        *zxc_flags,
                    ],
                ),
                Step(
                    name="packages/test Batch D",
                    cwd=test_dir,
                    timeout=240,
                    cmd=[
                        "zig",
                        "build",
                        "test-integer-widening",
                        "test-literals-patterns",
                        "-Doptimize=ReleaseSmall",
                        part_flag,
                        f"-Dstage0={t_s0}",
                        *archive_flags,
                        *zxc_flags,
                    ],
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
                    timeout=300,
                    cmd=[
                        "node",
                        "packages/test/tests/rx/cli/watch_test.ts",
                        "./packages/cli/zig-out/bin/zxc",
                    ],
                ),
                Step(
                    name="CLI ReleaseSafe zxc check (std:* >16 roots)",
                    cwd=root,
                    timeout=60,
                    cmd=[
                        "./packages/cli/zig-out/bin/zxc",
                        "check",
                        "packages/test/tests/standard/json/app_e2e/main.rx",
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
        "--zig-archive",
        default="",
        help="Path to official Zig archive for the zxc host (default: cached under .zig-cache/verification-tmp).",
    )
    parser.add_argument(
        "--zxc",
        default="",
        help="Path to prebuilt zxc executable to forward via -Dzxc= to packages/test steps.",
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
        stage0 = resolve_stage0(ROOT, args.stage0, dry_run=args.dry_run)
        zig_archive = resolve_zig_archive(ROOT, args.zig_archive or None, download=not args.dry_run)
    except FileNotFoundError as exc:
        sys.stderr.write(f"[verify_tier1] ERROR: {exc}\n")
        return 2

    steps = build_steps(
        ROOT,
        stage0,
        partitions=args.partitions,
        zig_archive=zig_archive,
        zxc=args.zxc,
        safe_compiler_test=args.safe_compiler_test,
        skip_core=args.skip_core,
        skip_tests=args.skip_tests,
        skip_cli=args.skip_cli,
    )

    run_bounded = str(ROOT / "scripts" / "run_bounded.py")

    print(f"[verify_tier1] stage0={stage0} zig_archive={zig_archive or '(default)'}")
    if args.dry_run:
        for idx, step in enumerate(steps, start=1):
            rendered = " ".join(shlex.quote(p) for p in step.cmd)
            print(
                f"  {idx:2d}. [{step.name}] cwd={step.cwd.relative_to(ROOT) if step.cwd != ROOT else '.'} "
                f"timeout={step.timeout}s :: {rendered}"
            )
        print("TIER1_VERIFY=DRY_RUN")
        return 0

    total_start = time.monotonic()
    for idx, step in enumerate(steps, start=1):
        print(f"\n=== [{idx}/{len(steps)}] {step.name} (timeout={step.timeout}s) ===", flush=True)
        env = os.environ.copy()
        env["ZXC_RESIDENT_GENERATOR"] = "0"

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
