#!/usr/bin/env python3
"""Run a bounded single-manifest smoke test on a built stage1 zxc-bootstrap binary."""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BIN = ROOT / "packages" / "compiler" / "zig-out" / "bin" / "zxc-bootstrap"
DEFAULT_CACHE_O = ROOT / "packages" / "compiler" / ".zig-cache" / "o"


def find_latest_main_manifest(cache_o_dir: Path) -> Path | None:
    """Return the newest depth-1 */manifests/main.json inside cache_o_dir without recursive walking."""
    if not cache_o_dir.is_dir():
        return None
    newest_path: Path | None = None
    newest_mtime = -1.0
    with os.scandir(cache_o_dir) as entries:
        for entry in entries:
            if not entry.is_dir(follow_symlinks=False):
                continue
            candidate = Path(entry.path) / "manifests" / "main.json"
            try:
                st = candidate.stat()
            except OSError:
                continue
            if st.st_mtime > newest_mtime:
                newest_mtime = st.st_mtime
                newest_path = candidate
    return newest_path


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run a bounded 30s single-manifest main.json smoke test against stage1 zxc-bootstrap."
    )
    parser.add_argument(
        "--bin",
        default=str(DEFAULT_BIN),
        help="Path to stage1 zxc-bootstrap binary (default: packages/compiler/zig-out/bin/zxc-bootstrap).",
    )
    parser.add_argument(
        "--manifest",
        default="",
        help="Explicit path to rewritten manifests/main.json (default: newest depth-1 packages/compiler/.zig-cache/o/*/manifests/main.json).",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=30.0,
        help="Hard wall-clock timeout in seconds (default: 30).",
    )
    return parser.parse_args(argv)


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
                f"[smoke_stage1] ERROR: no depth-1 */manifests/main.json found under {DEFAULT_CACHE_O}\n"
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
    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "run_bounded.py"),
        "--timeout",
        str(args.timeout),
        "--cwd",
        str(compiler_dir),
        "--",
        str(bin_path),
        "--manifest",
        str(manifest_path),
        str(out_dir),
        str(cache_dir),
    ]

    print(f"[smoke_stage1] bin={bin_path}")
    print(f"[smoke_stage1] manifest={manifest_path}")
    start = time.monotonic()
    try:
        res = subprocess.run(cmd, cwd=str(ROOT), env=env, check=False)
    finally:
        shutil.rmtree(tmp_root, ignore_errors=True)

    elapsed = time.monotonic() - start
    if res.returncode != 0:
        sys.stderr.write(
            f"[smoke_stage1] FAILED (exit={res.returncode}, elapsed={elapsed:.1f}s)\n"
        )
        return res.returncode

    print(f"[smoke_stage1] elapsed={elapsed:.1f}s")
    print("STAGE1_SMOKE=PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
