#!/usr/bin/env python3
"""Check Zig's self-hosted backend without changing project build settings."""

from __future__ import annotations

import argparse
import json
import os
import platform
import subprocess
import sys
import tempfile
import time
from pathlib import Path

RUN_BOUNDED = Path(__file__).resolve().with_name("run_bounded.py")

CASES = (
    ("main_exe", "build-exe", "main.zig", "main_probe", "pub fn main() void {}"),
    (
        "vector_reduce",
        "build-obj",
        "vector_reduce.zig",
        "vector_reduce.o",
        """export fn probeVector(a: @Vector(16, u8), b: @Vector(16, u8)) bool {
    return @reduce(.Or, a == b);
}""",
    ),
    (
        "std_hash",
        "build-obj",
        "std_hash.zig",
        "std_hash.o",
        """const std = @import("std");

export fn probeHash(ptr: [*]const u8, len: usize) u64 {
    return std.hash.Wyhash.hash(0, ptr[0..len]);
}""",
    ),
)


def target_name(machine: str, system: str) -> str:
    machine = machine.lower()
    arch = {"arm64": "aarch64", "amd64": "x86_64"}.get(machine, machine)
    system = system.lower()
    os_name = "macos" if system == "darwin" else system
    return f"{arch}-{os_name}"


def run_probes(zig: str, target: str | None, *, cases=CASES) -> list[dict]:
    if os.path.dirname(zig):
        zig = os.path.abspath(zig)

    workspace = tempfile.TemporaryDirectory(prefix="zig-self-hosted-")
    try:
        root = Path(workspace.name)
        env = dict(
            os.environ,
            ZIG_GLOBAL_CACHE_DIR=str(root / "global-cache"),
            ZIG_LOCAL_CACHE_DIR=str(root / "local-cache"),
            ZXC_RESIDENT_GENERATOR="0",
        )

        results = []
        for name, action, source, output, code in cases:
            (root / source).write_text(code + "\n", encoding="utf-8")
            cmd = [
                sys.executable, str(RUN_BOUNDED),
                "--timeout", "15", "--max-rss-mb", "2048", "--",
                zig, action, source, "-fno-llvm", f"-femit-bin={root / output}",
            ]
            if target:
                cmd.extend(["-target", target])

            start = time.monotonic()
            proc = subprocess.run(cmd, cwd=root, env=env, capture_output=True, text=True, errors="replace")
            elapsed = time.monotonic() - start

            result = {
                "name": name,
                "status": "PASS" if proc.returncode == 0 else "FAIL",
                "elapsed_seconds": round(elapsed, 3),
                "exit_code": proc.returncode,
            }
            if proc.returncode:
                message = " ".join(proc.stderr.split())
                result["stderr"] = message[:237] + "..." if len(message) > 240 else message
            results.append(result)

        return results
    finally:
        workspace.cleanup()


def parse_args(argv: list[str] | None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig", default="zig", help="Zig executable")
    parser.add_argument("--target", help="Zig target triple (default: host)")
    parser.add_argument("--json", action="store_true", help="Print a JSON report")
    parser.add_argument("--require-pass", action="store_true", help="Exit 1 if any probe fails")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    target = args.target or target_name(platform.machine(), platform.system())
    arch = target.partition("-")[0]
    cases = run_probes(args.zig, args.target)
    passed = all(case["exit_code"] == 0 for case in cases)
    verdicts = {
        "SELF_HOSTED_PROBE": "PASS" if passed else "FAIL",
        "UNLOCK_AARCH64_FNO_LLVM": "yes" if arch == "aarch64" and passed else "no",
    }

    if args.json:
        print(json.dumps({"target": target, "arch": arch, "cases": cases, **verdicts}))
    else:
        print(f"target={target}")
        for case in cases:
            print(
                f"{case['name']} {case['status']} elapsed={case['elapsed_seconds']:.3f}s "
                f"exit={case['exit_code']}"
            )
            if case.get("stderr"):
                print(f"  stderr: {case['stderr']}")
        for key, value in verdicts.items():
            print(f"{key}={value}")

    return 1 if args.require_pass and not passed else 0


if __name__ == "__main__":
    raise SystemExit(main())
