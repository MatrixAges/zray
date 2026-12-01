#!/usr/bin/env python3
"""
Compact self-hosting compliance & governance audit for zxc bootstrap waves.

Replaces repetitive 2KB inline `python3 -c` audit commands in orchestrator sessions
to keep LLM context lean while enforcing AGENTS.md hard gates:
  - MAX_SINGLE_ZIG_NET_ADD <= +50 (per retained/new non-test .zig under packages/)
  - SEED_ZIG_NET <= 0 (all *seed*.zig files)
  - Zero new governance escapes (memory write/atomic/arena, zig:* imports in rx/zx,
    mutable_opaque in packages/std)
  - Protected directory untouched (packages/genz/src/analysis/uniqueness/atomic)
  - Clean `git diff --check`

Usage:
  python3 skills/codex-executor/scripts/audit_wave.py [--base HEAD] [--verbose] [--check-serve] [--json]
"""

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path


PROTECTED_PATHS = [
    "packages/genz/src/analysis/uniqueness/atomic",
]

BAD_MEM_RE = re.compile(
    r"^\+.*(?:"
    r"memory\.(?:write|copyBytes|fill|selectAllocator|resetArena|releaseArena|rewindScratch|"
    r"loadAtomic|storeAtomic|fetchAdd|compareExchange|waitU32|wake|"
    r"[A-Za-z0-9_]*(?:Relaxed|Acquire|Release|Sequential))"
    r"|bytes\.loadAtomic"
    r"|<Call\b[^>]*\bfn=\"memory\."
    r")",
    re.M,
)
BAD_ZIG_IMP_RE = re.compile(r'^\+.*\bfrom\s+"zig:', re.M)
OP_SWITCH_RE = re.compile(r"^\+.*switch\s*\([^)]*\.(?:operation|step|kind|action)\b", re.M)
STD_OPAQUE_RE = re.compile(r"^\+.*\b(?:mutable_opaque|loadAtomic|storeAtomic|fetchAdd|compareExchange|waitU32|wake)\b", re.M)


def run_git(workdir: str, args: list[str], check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", "-C", workdir] + args,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
        check=check,
    )


def is_test_zig(path: str) -> bool:
    return (
        "/tests/" in path
        or path.startswith("packages/test/")
        or path.endswith("_test.zig")
    )


def is_seed_zig(path: str) -> bool:
    return "seed" in os.path.basename(path)


def count_file_lines(workdir: str, rel_path: str) -> int:
    fp = Path(workdir) / rel_path
    if not fp.is_file():
        return 0
    try:
        with fp.open("rb") as f:
            return sum(1 for _ in f)
    except OSError:
        return 0


def check_serve_procs() -> int:
    try:
        out = subprocess.check_output(["pgrep", "-f", "[z]xc-bootstrap --serve"], text=True)
        return len([ln for ln in out.splitlines() if ln.strip()])
    except subprocess.CalledProcessError:
        return 0
    except Exception:
        return -1


def main() -> int:
    ap = argparse.ArgumentParser(description="Compact wave self-hosting compliance audit")
    ap.add_argument("-C", "--workdir", default=os.getcwd(), help="Repository directory")
    ap.add_argument("--base", default="HEAD", help="Git baseline ref/SHA (default: HEAD)")
    ap.add_argument("--cap", type=int, default=50, help="Max allowed net add per prod .zig file (default: 50)")
    ap.add_argument("--max-ratio", type=float, default=0.25, help="Max allowed prod Zig add/del ratio (default: 0.25; 0 disables)")
    ap.add_argument("--verbose", action="store_true", help="Print every modified prod .zig file")
    ap.add_argument("--check-serve", action="store_true", help="Also report zxc-bootstrap --serve process count")
    ap.add_argument("--json", action="store_true", help="Emit JSON report")
    args = ap.parse_args()

    workdir = os.path.realpath(args.workdir)

    ns_out = run_git(workdir, ["diff", "--numstat", args.base, "--", "packages/"]).stdout.splitlines()
    st_out = run_git(workdir, ["status", "--porcelain", "--", "packages/"]).stdout.splitlines()

    prod_files: list[tuple[int, int, int, str]] = []
    seed_files: list[tuple[int, int, int, str]] = []
    z_a = z_d = s_a = s_d = tz_a = tz_d = rx_a = rx_d = 0
    seen_paths = set()

    for line in ns_out:
        parts = line.split("\t", 2)
        if len(parts) != 3:
            continue
        a_s, d_s, p = parts
        a = 0 if a_s == "-" else int(a_s)
        d = 0 if d_s == "-" else int(d_s)
        seen_paths.add(p)
        if p.endswith(".zig"):
            if is_test_zig(p):
                tz_a += a
                tz_d += d
            else:
                z_a += a
                z_d += d
                prod_files.append((a - d, a, d, p))
                if is_seed_zig(p):
                    s_a += a
                    s_d += d
                    seed_files.append((a - d, a, d, p))
        elif p.endswith((".rx", ".zx")):
            rx_a += a
            rx_d += d

    # Include untracked files under packages/
    added_prod_zig = []
    del_rx = []
    for line in st_out:
        if len(line) < 4:
            continue
        xy = line[:2]
        p = line[3:].strip()
        if " -> " in p:
            p = p.split(" -> ", 1)[1]
        if "D" in xy and p.endswith((".rx", ".store.rx")):
            del_rx.append(p)
        if xy.strip() in ("??", "A") and p.endswith(".zig") and not is_test_zig(p):
            added_prod_zig.append(p)
        if xy == "??" and p not in seen_paths:
            lines = count_file_lines(workdir, p)
            if p.endswith(".zig"):
                if is_test_zig(p):
                    tz_a += lines
                else:
                    z_a += lines
                    prod_files.append((lines, lines, 0, p))
                    if is_seed_zig(p):
                        s_a += lines
                        seed_files.append((lines, lines, 0, p))
            elif p.endswith((".rx", ".zx")):
                rx_a += lines

    prod_files.sort(key=lambda x: (-x[0], x[3]))
    max_single_net, _, _, max_single_file = prod_files[0] if prod_files else (0, 0, 0, "-")
    cap_violations = [f"{p} ({net:+d})" for net, _, _, p in prod_files if net > args.cap]
    seed_net = s_a - s_d
    seed_violations = [f"{p} ({net:+d})" for net, _, _, p in seed_files if net > 0]

    diff_pkg = run_git(workdir, ["diff", args.base, "--", "packages/"]).stdout
    diff_rxzx = run_git(workdir, ["diff", args.base, "--", "packages/**/*.rx", "packages/**/*.zx"], check=False).stdout
    diff_std = run_git(workdir, ["diff", args.base, "--", "packages/std"], check=False).stdout
    prot_diff = run_git(workdir, ["diff", args.base, "--"] + PROTECTED_PATHS, check=False).stdout
    diff_check_proc = run_git(workdir, ["diff", "--check"], check=False)

    ptrcast_plus = len(re.findall(r"^\+.*@ptrCast", diff_pkg, re.M))
    ptrcast_minus = len(re.findall(r"^-.*@ptrCast", diff_pkg, re.M))
    bad_mem = BAD_MEM_RE.findall(diff_rxzx)
    bad_zig_imp = BAD_ZIG_IMP_RE.findall(diff_rxzx)
    op_switch = OP_SWITCH_RE.findall(diff_pkg)
    std_opaque = STD_OPAQUE_RE.findall(diff_std)

    # Also scan untracked .rx/.zx files for bad memory or zig:* imports
    for line in st_out:
        if not line.startswith("?? "):
            continue
        p = line[3:].strip()
        if not p.endswith((".rx", ".zx")):
            continue
        fp = Path(workdir) / p
        if not fp.is_file():
            continue
        txt = fp.read_text(encoding="utf-8", errors="replace")
        prefixed = "\n".join("+" + ln for ln in txt.splitlines())
        bad_mem.extend(BAD_MEM_RE.findall(prefixed))
        bad_zig_imp.extend(BAD_ZIG_IMP_RE.findall(prefixed))
        if p.startswith("packages/std/"):
            std_opaque.extend(STD_OPAQUE_RE.findall(prefixed))

    hard_fails = []
    if cap_violations:
        hard_fails.append(f"single_zig_cap(>{args.cap}): {', '.join(cap_violations[:5])}")
    if seed_net > 0 or seed_violations:
        hard_fails.append(f"seed_net({seed_net:+d}): {', '.join(seed_violations[:5])}")
    if args.max_ratio > 0:
        if z_a > 0 and z_d == 0:
            hard_fails.append(f"prod_zig_ratio(inf>{args.max_ratio:.2f}, +{z_a}/-0)")
        elif z_d > 0 and (z_a / z_d) > args.max_ratio:
            hard_fails.append(f"prod_zig_ratio({z_a / z_d:.4f}>{args.max_ratio:.2f}, +{z_a}/-{z_d})")
    if bad_mem:
        hard_fails.append(f"bad_mem({len(bad_mem)})")
    if bad_zig_imp:
        hard_fails.append(f"zig_import_in_rxzx({len(bad_zig_imp)})")
    if std_opaque:
        hard_fails.append(f"std_opaque_or_atomic({len(std_opaque)})")
    if prot_diff.strip():
        hard_fails.append("protected_dir_modified")
    if diff_check_proc.returncode != 0:
        hard_fails.append("git_diff_check_failed")

    serve_count = check_serve_procs() if args.check_serve else None

    report = {
        "audit_status": "FAIL" if hard_fails else "PASS",
        "base": args.base,
        "prod_zig": {
            "add": z_a,
            "del": z_d,
            "net": z_a - z_d,
            "ratio": round(z_a / z_d, 4) if z_d else None,
            "files_changed": len(prod_files),
        },
        "max_single_zig": {"net": max_single_net, "file": max_single_file, "cap": args.cap},
        "cap_violations": cap_violations,
        "seed_zig_net": seed_net,
        "test_zig": {"add": tz_a, "del": tz_d, "net": tz_a - tz_d},
        "rx_zx": {"add": rx_a, "del": rx_d, "net": rx_a - rx_d},
        "added_prod_zig": added_prod_zig,
        "deleted_rx": del_rx,
        "ptrcast_delta": {"net": ptrcast_plus - ptrcast_minus, "add": ptrcast_plus, "del": ptrcast_minus},
        "governance": {
            "bad_mem": len(bad_mem),
            "bad_zig_imp": len(bad_zig_imp),
            "std_opaque": len(std_opaque),
            "op_switch_warn": len(op_switch),
            "prot_empty": not bool(prot_diff.strip()),
            "diff_check_ok": diff_check_proc.returncode == 0,
        },
        "hard_fails": hard_fails,
    }
    if serve_count is not None:
        report["serve_procs"] = serve_count

    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 1 if hard_fails else 0

    ratio_s = f"{z_a / z_d:.4f}" if z_d else "inf"
    print(f"AUDIT={report['audit_status']} BASE={args.base} FILES_ZIG={len(prod_files)}")
    print(f"PROD_ZIG: +{z_a} -{z_d} NET={z_a - z_d:+d} RATIO={ratio_s}")
    print(f"MAX_SINGLE: {max_single_net:+d} ({max_single_file}) CAP<={args.cap} | SEED_NET: {seed_net:+d}")
    print(f"RX_ZX: +{rx_a} -{rx_d} NET={rx_a - rx_d:+d} | TEST_ZIG: +{tz_a} -{tz_d} NET={tz_a - tz_d:+d}")
    print(
        f"GOV: ptrCast={ptrcast_plus - ptrcast_minus:+d}(+{ptrcast_plus}/-{ptrcast_minus}) "
        f"bad_mem={len(bad_mem)} zig_imp={len(bad_zig_imp)} std_opaque={len(std_opaque)} "
        f"op_switch_warn={len(op_switch)} prot_empty={not bool(prot_diff.strip())} "
        f"diff_check={'ok' if diff_check_proc.returncode == 0 else 'FAIL'}"
        + (f" serve_procs={serve_count}" if serve_count is not None else "")
    )
    if added_prod_zig:
        print(f"ADDED_PROD_ZIG({len(added_prod_zig)}): {', '.join(added_prod_zig[:8])}")
    if del_rx:
        print(f"DELETED_RX({len(del_rx)}): {', '.join(del_rx[:8])}")
    if hard_fails:
        print(f"HARD_FAILS: {'; '.join(hard_fails)}")

    if args.verbose:
        print("--- PROD ZIG FILES ---")
        for net, a, d, p in prod_files:
            print(f"  {net:+5d} (+{a:3d}/-{d:3d})  {p}")
    elif prod_files:
        gainers = [x for x in prod_files if x[0] > 0][:5]
        losers = list(reversed(prod_files[-5:]))
        if gainers:
            print("TOP_ZIG_GAIN: " + ", ".join(f"{p}({net:+d})" for net, _, _, p in gainers))
        print("TOP_ZIG_CUT : " + ", ".join(f"{p}({net:+d})" for net, _, _, p in losers))

    return 1 if hard_fails else 0


if __name__ == "__main__":
    sys.exit(main())
