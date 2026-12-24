#!/usr/bin/env python3
"""Run a bounded single-manifest smoke test on a built stage1 zxc-bootstrap binary."""

from __future__ import annotations

import argparse
import os
import re
import resource
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BIN = ROOT / "packages" / "compiler" / "zig-out" / "bin" / "zxc-bootstrap"
DEFAULT_CACHE_O = ROOT / "packages" / "compiler" / ".zig-cache" / "o"


def find_latest_main_manifest(cache_o_dir: Path) -> Path | None:
    """Return the newest depth-1 */manifests/main.pkg.yaml inside cache_o_dir without recursive walking."""
    if not cache_o_dir.is_dir():
        return None
    candidates = []
    with os.scandir(cache_o_dir) as entries:
        for entry in entries:
            if not entry.is_dir(follow_symlinks=False):
                continue
            candidate = Path(entry.path) / "manifests" / "main.pkg.yaml"
            if candidate.is_file():
                candidates.append((candidate.stat().st_mtime_ns, candidate))

    if not candidates:
        return None

    _, newest = max(candidates)
    if len(candidates) > 1:
        print(
            f"[smoke_stage1] WARNING: {len(candidates)} cached manifests, selected {newest} "
            "by mtime then path. Use --manifest to select explicitly.",
            file=sys.stderr,
        )
    return newest


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run a bounded 30s single-manifest main.pkg.yaml smoke test against stage1 zxc-bootstrap."
    )
    parser.add_argument(
        "--bin",
        default=str(DEFAULT_BIN),
        help="Path to stage1 zxc-bootstrap binary (default: packages/compiler/zig-out/bin/zxc-bootstrap).",
    )
    parser.add_argument(
        "--manifest",
        default="",
        help="Explicit path to rewritten manifests/main.pkg.yaml (default: newest depth-1 packages/compiler/.zig-cache/o/*/manifests/main.pkg.yaml).",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=30.0,
        help="Hard wall-clock timeout in seconds (default: 30).",
    )
    parser.add_argument(
        "--max-rss-mb",
        type=float,
        default=1200.0,
        help="Hard peak RSS ceiling in MB for main.pkg.yaml smoke (default: 1200; 0 disables).",
    )
    parser.add_argument(
        "--max-wall-s",
        type=float,
        default=12.0,
        help="Hard wall-clock ceiling in seconds for main.pkg.yaml smoke (default: 12; 0 disables).",
    )
    parser.add_argument(
        "--max-bin-mb",
        type=float,
        default=0.0,
        help="Optional zxc-bootstrap binary size ceiling in MB (default: 0 disables; size is reported informatively).",
    )
    parser.add_argument(
        "--allow-perf-regression",
        action="store_true",
        help="Warn instead of failing when wall, binary size or peak RSS exceeds hard ceilings.",
    )
    parser.add_argument(
        "--skip-ast-check",
        action="store_true",
        help="Skip signature import and Zig syntax checks after generation.",
    )
    return parser.parse_args(argv)


def _parse_time_l_rss_mb(stderr_text: str) -> float | None:
    match = re.search(r"(\d+)\s+maximum resident set size", stderr_text)
    if not match:
        match = re.search(r"Maximum resident set size \(kbytes\):\s*(\d+)", stderr_text)
        return int(match.group(1)) / 1024.0 if match else None
    raw = int(match.group(1))
    # macOS `/usr/bin/time -l` reports bytes; Linux reports KiB.
    if sys.platform == "darwin":
        return raw / (1024.0 * 1024.0)
    return raw / 1024.0


def check_generated(out_dir: Path, env: dict[str, str]) -> bool:
    signatures = sorted([*out_dir.glob("signatures.zig"), *out_dir.glob("part_*/signatures.zig")])

    for path in signatures:
        source = path.read_bytes()
        if b"zx_abi." in source and b'@import("zxc_abi")' not in source:
            sys.stderr.write(f'[smoke_stage1] ERROR: {path} uses zx_abi. without @import("zxc_abi")\n')
            return False

    files = [out_dir / name for name in ("root.zig", "types.zig") if (out_dir / name).is_file()]
    files.extend(sorted(out_dir.glob("part_*/root.zig")))
    files.extend(signatures)

    modules = sorted([*out_dir.glob("mod_*.zig"), *out_dir.glob("part_*/mod_*.zig")])
    limit = 32
    if len(modules) > limit:
        modules = [modules[i * (len(modules) - 1) // (limit - 1)] for i in range(limit)]
    files.extend(modules)

    if not files:
        sys.stderr.write(f"[smoke_stage1] ERROR: no generated Zig files in {out_dir}\n")
        return False

    # Zig 0.17 accepts one file per ast-check. Share the timeout across the batch.
    deadline = time.monotonic() + 30
    for path in files:
        try:
            res = subprocess.run(
                ["zig", "ast-check", str(path)],
                env=env,
                capture_output=True,
                text=True,
                timeout=deadline - time.monotonic(),
            )
        except subprocess.TimeoutExpired:
            sys.stderr.write(f"[smoke_stage1] ERROR: ast-check exceeded 30s at {path}\n")
            return False
        except OSError as err:
            sys.stderr.write(f"[smoke_stage1] ERROR: cannot run zig ast-check: {err}\n")
            return False

        if res.returncode != 0:
            sys.stderr.write(res.stderr)
            return False

    print(f"[smoke_stage1] ast_check=PASS ({len(files)} files)")
    return True


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)

    bin_path = Path(args.bin)
    if not bin_path.is_absolute():
        bin_path = (ROOT / bin_path).resolve()
    if not bin_path.is_file():
        sys.stderr.write(f"[smoke_stage1] ERROR: stage1 binary not found: {bin_path}\n")
        return 2

    if args.manifest:
        manifest_path = Path(args.manifest)
        if not manifest_path.is_absolute():
            manifest_path = (ROOT / manifest_path).resolve()
    else:
        manifest_path = find_latest_main_manifest(DEFAULT_CACHE_O)
        if manifest_path is None:
            sys.stderr.write(
                f"[smoke_stage1] ERROR: no depth-1 */manifests/main.pkg.yaml found under {DEFAULT_CACHE_O}\n"
            )
            return 2

    if not manifest_path.is_file():
        sys.stderr.write(f"[smoke_stage1] ERROR: manifest not found: {manifest_path}\n")
        return 2

    tmp_root = ROOT / ".zig-cache" / "verification-tmp" / f"stage1-smoke-{os.getpid()}"
    out_dir = tmp_root / "out"
    cache_dir = tmp_root / "cache"
    out_dir.mkdir(parents=True, exist_ok=True)
    cache_dir.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"

    compiler_dir = ROOT / "packages" / "compiler"
    use_time_l = sys.platform == "darwin" and Path("/usr/bin/time").is_file()
    inner_cmd = [
        str(bin_path),
        "--manifest",
        str(manifest_path),
        str(out_dir),
        str(cache_dir),
    ]
    if use_time_l:
        inner_cmd = ["/usr/bin/time", "-l", *inner_cmd]

    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "run_bounded.py"),
        "--timeout",
        str(args.timeout),
        "--cwd",
        str(compiler_dir),
        "--",
        *inner_cmd,
    ]

    bin_mb = bin_path.stat().st_size / (1024.0 * 1024.0)
    print(f"[smoke_stage1] bin={bin_path} ({bin_mb:.2f}MB)")
    print(f"[smoke_stage1] manifest={manifest_path}")
    start = time.monotonic()
    try:
        res = subprocess.run(
            cmd,
            cwd=str(ROOT),
            env=env,
            capture_output=use_time_l,
            text=use_time_l,
            check=False,
        )
        elapsed = time.monotonic() - start

        if use_time_l:
            if res.stdout:
                sys.stdout.write(res.stdout)
            stderr_text = res.stderr or ""
            max_rss_mb = _parse_time_l_rss_mb(stderr_text)
            for line in stderr_text.splitlines():
                if line.strip().startswith("bootstrap:") or "error:" in line.lower():
                    sys.stderr.write(line + "\n")
        else:
            ru_max = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
            max_rss_mb = (
                ru_max / (1024.0 * 1024.0)
                if sys.platform == "darwin"
                else ru_max / 1024.0
            )

        if res.returncode != 0:
            if use_time_l and res.stderr:
                sys.stderr.write(res.stderr)
            sys.stderr.write(
                f"[smoke_stage1] FAILED (exit={res.returncode}, elapsed={elapsed:.1f}s)\n"
            )
            return res.returncode

        rss_label = f"{max_rss_mb:.0f}MB" if max_rss_mb is not None else "unknown"
        print(f"[smoke_stage1] wall={elapsed:.2f}s max_rss={rss_label} bin={bin_mb:.2f}MB")

        if not args.skip_ast_check and not check_generated(out_dir, env):
            print("STAGE1_SMOKE=FAIL")
            return 1
    finally:
        shutil.rmtree(tmp_root, ignore_errors=True)

    breaches: list[str] = []
    if args.max_rss_mb > 0 and max_rss_mb is not None and max_rss_mb > args.max_rss_mb:
        breaches.append(f"max_rss={max_rss_mb:.0f}MB > {args.max_rss_mb:.0f}MB")
    if args.max_wall_s > 0 and elapsed > args.max_wall_s:
        breaches.append(f"wall={elapsed:.2f}s > {args.max_wall_s:.2f}s")
    if args.max_bin_mb > 0 and bin_mb > args.max_bin_mb:
        breaches.append(f"bin={bin_mb:.2f}MB > {args.max_bin_mb:.2f}MB")
    if breaches:
        msg = f"[smoke_stage1] PERF/RSS GATE BREACH: {', '.join(breaches)}\n"
        if args.allow_perf_regression:
            sys.stderr.write(msg + "[smoke_stage1] bypassed via --allow-perf-regression\n")
            print("STAGE1_SMOKE=WARN")
            return 0

        sys.stderr.write(msg)
        print("STAGE1_SMOKE=FAIL")
        return 1

    print("STAGE1_SMOKE=PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
