#!/usr/bin/env python3
"""
Compact self-hosting compliance, governance, and Proof-of-Work (PoW) audit for zxc bootstrap waves.

Hard gates always enforced:
  - MAX_SINGLE_ZIG_NET_ADD <= +50 (per retained/new non-test .zig under packages/)
  - SEED_ZIG_NET <= 0 (all *seed*.zig files, overall and per-file)
  - PROD_ZIG add/del RATIO is observational only by default (--max-ratio 0 disables;
    Orchestrator evaluates absolute workload and positive migration direction instead)
  - Zero new governance escapes (memory write/atomic/arena, zig:* imports in rx/zx,
    mutable_opaque/atomic in packages/std)
  - Protected directory untouched (packages/genz/src/analysis/uniqueness/atomic)
  - Clean `git diff --check`

Proof-of-Work & whole-file retirement release gate (`--wave-gate`, required before solo
closeout and before commit/push — fails with exit code 1 if unmet):
  - Effective RX/ZX net lines (--min-eff-rxzx, default 0; legacy floor removed per DeepThink Phase 1):
      counts non-test, non-.d.zx, non-index.zx substantive lines for reporting/audit
  - Genuine prod Zig net reduction: prod_zig_net <= -150 (post-97% thin-host-floor empirical update)
  - Whole-file retirement (anti-onion-peeling): physically deleted prod .zig files >= 2
      (exempt only for monolith assault when prod_zig_net <= -1800)
  - Anti-gaming: zero unreferenced newly added .rx/.zx files (`unref_new_rxzx == 0`)

Always-on architectural anti-regression gates (HARD_FAIL):
  - Zero net increase in custom host `pub fn commit(` across non-test .zig under packages/
  - Zero net increase in `.store.rx` files under `packages/compiler/` or `packages/genz/`
  - Zero net increase in opcode `switch (x.operation/step/kind/action)` across non-test .zig
  - Zero net increase in registered entry count (`.path =`) in `packages/compiler/build/entries.zig`
  - Monolith assault (`analyzer.zig`/`parser.zig`/`uniqueness/function.zig` net < 0 with
    entries.zig net < 0 and compiler/genz .store.rx net < 0, or `--monolith-exempt`) exempts
    the +50 single-file cap for transitional bridges.

Usage:
  # Mid-wave pass audit (shows live POW progress without blocking mid-wave):
  python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve

  # Pre-closeout & closeout release gate (blocks if PoW or governance fails):
  python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve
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
OP_SWITCH_MINUS_RE = re.compile(r"^-.*switch\s*\([^)]*\.(?:operation|step|kind|action)\b", re.M)
COMMIT_FN_PLUS_RE = re.compile(r"^\+\s*pub\s+fn\s+commit\s*\(", re.M)
COMMIT_FN_MINUS_RE = re.compile(r"^-\s*pub\s+fn\s+commit\s*\(", re.M)
ENTRIES_PATH_PLUS_RE = re.compile(r"^\+.*\.path\s*=", re.M)
ENTRIES_PATH_MINUS_RE = re.compile(r"^-.*\.path\s*=", re.M)
MONOLITH_FILES = (
    "packages/compiler/src/zx/analysis/analyzer.zig",
    "packages/compiler/src/zx/frontend/parser.zig",
    "packages/genz/src/zx/uniqueness/function.zig",
)
STD_OPAQUE_RE = re.compile(
    r"^\+.*\b(?:mutable_opaque|loadAtomic|storeAtomic|fetchAdd|compareExchange|waitU32|wake)\b",
    re.M,
)

# Effective RX/ZX line filter: exclude blanks, comments, pure punctuation/braces, closing tags,
# pure imports, and barrel re-exports.
NON_EFFECTIVE_RXZX_RE = re.compile(
    r"^(?:"
    r"$"
    r"|//.*"
    r"|/\*.*|\*.*|\*/.*"
    r"|[\{\}\[\]\(\),;]+"
    r"|/>"
    r"|</[A-Za-z0-9_.:-]+>"
    r"|import\b.*"
    r"|from\s+[\"'].*[\"'];?"
    r"|export\s+(?:type\s+)?(?:\*|\{[^}]*\})\s+from\b.*"
    r"|export\s*\{?\s*$"
    r")$"
)

GENERIC_RXZX_STEMS = {
    "root",
    "run",
    "model",
    "const",
    "types",
    "state",
    "flow",
    "entry",
    "index",
    "helpers",
    "util",
    "common",
}


def run_git(workdir: str, args: list[str], check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", "-C", workdir] + args,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
        timeout=60,
        check=check,
    )


def is_test_path(path: str) -> bool:
    return (
        "/tests/" in path
        or path.startswith("packages/test/")
        or path.endswith("_test.zig")
    )


def is_seed_zig(path: str) -> bool:
    return "seed" in os.path.basename(path)


def is_substantive_rxzx_file(path: str) -> bool:
    if not path.startswith("packages/") or is_test_path(path):
        return False
    if not path.endswith((".rx", ".zx")):
        return False
    if path.endswith(".d.zx"):
        return False
    if os.path.basename(path) == "index.zx":
        return False
    return True


def is_effective_rxzx_line(line: str) -> bool:
    s = line.strip()
    return bool(s) and not bool(NON_EFFECTIVE_RXZX_RE.match(s))


def count_file_lines(workdir: str, rel_path: str) -> int:
    fp = Path(workdir) / rel_path
    if not fp.is_file():
        return 0
    try:
        with fp.open("rb") as f:
            return sum(1 for _ in f)
    except OSError:
        return 0


def _scan_executable_pids() -> dict[str, list[str]] | None:
    try:
        out = subprocess.check_output(["ps", "-eo", "pid=,args="], text=True, timeout=15)
    except Exception:
        return None
    by_label: dict[str, list[str]] = {}
    for raw in out.splitlines():
        line = raw.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) < 2:
            continue
        pid, cmdline = parts
        tokens = cmdline.split()
        if not tokens:
            continue
        exe = os.path.basename(tokens[0])
        if exe == "zxc-bootstrap" and "--serve" in tokens[1:]:
            by_label.setdefault("serve", []).append(pid)
        elif exe == "partition-objects":
            by_label.setdefault("zig", []).append(pid)
        elif exe == "zig" and len(tokens) > 1 and tokens[1] in (
            "build",
            "test",
            "build-obj",
            "build-exe",
            "build-lib",
        ):
            by_label.setdefault("zig", []).append(pid)
    return by_label


def check_serve_procs() -> int:
    by_label = _scan_executable_pids()
    if by_label is None:
        return -1
    return len(by_label.get("serve", []))


def check_lingering_zig_procs() -> int:
    by_label = _scan_executable_pids()
    if by_label is None:
        return -1
    return len(set(by_label.get("zig", [])))


def check_extra_worktrees(workdir: str) -> list[str]:
    proc = run_git(workdir, ["worktree", "list", "--porcelain"], check=False)
    if proc.returncode != 0:
        return []
    wts = [
        ln[len("worktree ") :].strip()
        for ln in proc.stdout.splitlines()
        if ln.startswith("worktree ")
    ]
    return wts[1:] if len(wts) > 1 else []


def check_unreferenced_new_rxzx(workdir: str, new_rxzx_paths: list[str]) -> list[str]:
    """
    Verify newly added non-auto-rooted .rx/.zx files are referenced somewhere else under packages/.
    Auto-rooted files (*.store.rx, *.state.zx, *.entry.rx, *.d.zx, index.zx) are skipped.
    """
    candidates = []
    for p in new_rxzx_paths:
        if not is_substantive_rxzx_file(p):
            continue
        base = os.path.basename(p)
        if base.endswith((".store.rx", ".state.zx", ".entry.rx")):
            continue
        candidates.append(p)
    if not candidates:
        return []

    # Single-pass pure-Python search across packages/ (works for tracked & untracked files, no external rg needed)
    search_tokens: dict[str, list[str]] = {}
    for p in candidates:
        path_obj = Path(p)
        stem = path_obj.stem
        parent_name = path_obj.parent.name
        if stem in GENERIC_RXZX_STEMS and parent_name and parent_name != "src":
            tokens = [f"{parent_name}/{stem}", parent_name]
        else:
            tokens = [stem]
            if parent_name and parent_name != "src":
                tokens.append(f"{parent_name}/{stem}")
        search_tokens[p] = tokens

    remaining = set(candidates)
    pkg_root = Path(workdir) / "packages"
    skip_dirs = {".zig-cache", "zig-out", "node_modules", ".git", "dist", ".next"}
    if pkg_root.is_dir():
        for dirpath, dirnames, filenames in os.walk(pkg_root):
            if not remaining:
                break
            dirnames[:] = [d for d in dirnames if d not in skip_dirs]
            for fname in filenames:
                if not remaining:
                    break
                if not fname.endswith((".rx", ".zx", ".zig", ".json")):
                    continue
                fp = Path(dirpath) / fname
                rel = os.path.relpath(fp, workdir).replace(os.sep, "/")
                try:
                    content = fp.read_text(encoding="utf-8", errors="replace")
                except OSError:
                    continue
                matched_here = []
                for cand in remaining:
                    if cand == rel:
                        continue
                    if any(tok in content for tok in search_tokens[cand]):
                        matched_here.append(cand)
                for m in matched_here:
                    remaining.discard(m)
    return sorted(remaining)


def check_micro_wrappers(workdir: str, new_rxzx_paths: list[str]) -> list[str]:
    """Flag tiny newly added pure-forwarding .zx wrapper files (<= 6 effective lines, pure pass-through)."""
    flagged = []
    for p in new_rxzx_paths:
        if not p.endswith(".zx") or not is_substantive_rxzx_file(p):
            continue
        base = os.path.basename(p)
        if base in ("const.zx", "model.zx", "types.zx"):
            continue
        fp = Path(workdir) / p
        if not fp.is_file():
            continue
        txt = fp.read_text(encoding="utf-8", errors="replace")
        eff_lines = [ln.strip() for ln in txt.splitlines() if is_effective_rxzx_line(ln)]
        if 0 < len(eff_lines) <= 6:
            joined = " ".join(eff_lines)
            has_logic = any(k in joined for k in ("if ", "match ", "loop(", "while ", "for ", "type ", "enum ", "struct "))
            if not has_logic and "return " in joined:
                flagged.append(f"{p}({len(eff_lines)}L)")
    return flagged


def main() -> int:
    ap = argparse.ArgumentParser(description="Compact wave self-hosting compliance & PoW audit")
    ap.add_argument("-C", "--workdir", default=os.getcwd(), help="Repository directory")
    ap.add_argument("--base", default="HEAD", help="Git baseline ref/SHA (default: HEAD)")
    ap.add_argument("--commit", default="", help="Audit a specific historical commit (compares <commit>~1..<commit>)")
    ap.add_argument("--cap", type=int, default=50, help="Max allowed net add per prod .zig file (default: 50)")
    ap.add_argument("--max-ratio", type=float, default=0.0, help="Max allowed prod Zig add/del ratio (default: 0 disables ratio gating; observational only)")
    ap.add_argument("--wave-gate", action="store_true", help="Enforce Proof-of-Work & whole-file retirement release gate (blocks if unmet)")
    ap.add_argument("--diagnosis-gate", action="store_true", help="Carbon diagnosis phase gate: enforce architecture/governance/hygiene/unref checks while exempting self-hosting Zig-cut, deleted-file count, and +50 single-file cap")
    ap.add_argument("--min-eff-rxzx", type=int, default=0, help="PoW floor: net effective RX/ZX lines added (default: 0, disabled per DeepThink Phase 1)")
    ap.add_argument("--min-zig-cut", type=int, default=150, help="PoW floor: prod Zig net lines removed (default: 150)")
    ap.add_argument("--min-del-zig-files", type=int, default=2, help="PoW floor: prod .zig files physically deleted (default: 2)")
    ap.add_argument("--monolith-exempt", action="store_true", help="Explicitly exempt +50 single-file cap for monolith assault")
    ap.add_argument("--verbose", action="store_true", help="Print every modified prod .zig file")
    ap.add_argument("--check-serve", action="store_true", help="Also report zxc-bootstrap --serve process count")
    ap.add_argument("--unreferenced-json", nargs="*", default=[], help="Fail gate if compiler-graph unreferenced JSON reports have findings")
    ap.add_argument("--unreferenced-bin", default="", help="Run report_unreferenced.py with zxc-bootstrap and fail if any findings exist")
    ap.add_argument("--json", action="store_true", help="Emit JSON report")
    args = ap.parse_args()

    workdir = os.path.realpath(args.workdir)
    diff_range = [f"{args.commit}~1", args.commit] if args.commit else [args.base]

    ns_out = run_git(workdir, ["diff", "--numstat"] + diff_range + ["--", "packages/"]).stdout.splitlines()
    name_status_out = run_git(workdir, ["diff", "--name-status"] + diff_range + ["--", "packages/"]).stdout.splitlines()
    st_out = [] if args.commit else run_git(workdir, ["status", "--porcelain", "--", "packages/"]).stdout.splitlines()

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
            if is_test_path(p):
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

    deleted_prod_zig: list[str] = []
    added_prod_zig: list[str] = []
    del_rx: list[str] = []
    new_rxzx_files: list[str] = []
    cg_store_add = 0
    cg_store_del = 0

    def is_cg_store_rx(path: str) -> bool:
        return (
            path.endswith((".store.rx", ".state.zx"))
            and (path.startswith("packages/compiler/") or path.startswith("packages/genz/"))
            and not is_test_path(path)
        )

    for line in name_status_out:
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        code = parts[0]
        p = parts[-1]
        if code.startswith("D"):
            if p.endswith(".zig") and not is_test_path(p):
                deleted_prod_zig.append(p)
            elif p.endswith((".rx", ".store.rx")):
                del_rx.append(p)
            if is_cg_store_rx(p):
                cg_store_del += 1
        elif code.startswith("A"):
            if p.endswith(".zig") and not is_test_path(p):
                added_prod_zig.append(p)
            elif p.endswith((".rx", ".zx")):
                new_rxzx_files.append(p)
            if is_cg_store_rx(p):
                cg_store_add += 1

    # Compute effective RX/ZX added/deleted lines from unified -U0 diff
    diff_u0 = run_git(workdir, ["diff", "-U0"] + diff_range + ["--", "packages/"]).stdout
    eff_rx_a = 0
    eff_rx_d = 0
    cur_file = ""
    for line in diff_u0.splitlines():
        if line.startswith("+++ b/"):
            cur_file = line[6:]
            continue
        if line.startswith("+++ /dev/null"):
            cur_file = ""
            continue
        if not cur_file or not is_substantive_rxzx_file(cur_file):
            continue
        if line.startswith("+") and not line.startswith("+++"):
            if is_effective_rxzx_line(line[1:]):
                eff_rx_a += 1
        elif line.startswith("-") and not line.startswith("---"):
            if is_effective_rxzx_line(line[1:]):
                eff_rx_d += 1

    # Include untracked files under packages/ (working tree mode only)
    for line in st_out:
        if len(line) < 4:
            continue
        xy = line[:2]
        p = line[3:].strip()
        if " -> " in p:
            p = p.split(" -> ", 1)[1]
        if xy == "??":
            if p.endswith(".zig") and not is_test_path(p):
                if p not in added_prod_zig:
                    added_prod_zig.append(p)
            elif p.endswith((".rx", ".zx")):
                if p not in new_rxzx_files:
                    new_rxzx_files.append(p)
                if is_cg_store_rx(p):
                    cg_store_add += 1
            if p not in seen_paths:
                fp = Path(workdir) / p
                if fp.is_file():
                    raw_lines = fp.read_text(encoding="utf-8", errors="replace").splitlines()
                    n_lines = len(raw_lines)
                    if p.endswith(".zig"):
                        if is_test_path(p):
                            tz_a += n_lines
                        else:
                            z_a += n_lines
                            prod_files.append((n_lines, n_lines, 0, p))
                            if is_seed_zig(p):
                                s_a += n_lines
                                seed_files.append((n_lines, n_lines, 0, p))
                    elif p.endswith((".rx", ".zx")):
                        rx_a += n_lines
                        if is_substantive_rxzx_file(p):
                            eff_rx_a += sum(1 for ln in raw_lines if is_effective_rxzx_line(ln))

    prod_files.sort(key=lambda x: (-x[0], x[3]))
    max_single_net, _, _, max_single_file = prod_files[0] if prod_files else (0, 0, 0, "-")
    cap_violations = [f"{p} ({net:+d})" for net, _, _, p in prod_files if net > args.cap]
    seed_net = s_a - s_d
    seed_violations = [f"{p} ({net:+d})" for net, _, _, p in seed_files if net > 0]
    prod_zig_net = z_a - z_d
    eff_rx_net = eff_rx_a - eff_rx_d

    diff_pkg = run_git(workdir, ["diff"] + diff_range + ["--", "packages/"]).stdout
    diff_rxzx = run_git(workdir, ["diff"] + diff_range + ["--", "packages/**/*.rx", "packages/**/*.zx"], check=False).stdout
    diff_std = run_git(workdir, ["diff"] + diff_range + ["--", "packages/std"], check=False).stdout
    prot_diff = run_git(workdir, ["diff"] + diff_range + ["--"] + PROTECTED_PATHS, check=False).stdout
    diff_check_proc = run_git(workdir, ["diff", "--check"] + (diff_range if args.commit else []), check=False)

    ptrcast_plus = len(re.findall(r"^\+.*@ptrCast", diff_pkg, re.M))
    ptrcast_minus = len(re.findall(r"^-.*@ptrCast", diff_pkg, re.M))
    bad_mem = BAD_MEM_RE.findall(diff_rxzx)
    bad_zig_imp = BAD_ZIG_IMP_RE.findall(diff_rxzx)
    std_opaque = STD_OPAQUE_RE.findall(diff_std)

    commit_plus = 0
    commit_minus = 0
    op_switch_plus = 0
    op_switch_minus = 0
    entries_plus = 0
    entries_minus = 0
    diff_file = ""
    diff_old_file = ""
    for line in diff_pkg.splitlines():
        if line.startswith("diff --git "):
            diff_file = ""
            diff_old_file = ""
            continue
        if line.startswith("--- a/"):
            diff_old_file = line[6:]
            continue
        if line.startswith("--- /dev/null"):
            diff_old_file = ""
            continue
        if line.startswith("+++ b/"):
            diff_file = line[6:]
            continue
        if line.startswith("+++ /dev/null"):
            diff_file = diff_old_file
            continue
        if not diff_file:
            continue
        if diff_file.endswith(".zig") and not is_test_path(diff_file):
            if line.startswith("+") and not line.startswith("+++"):
                if COMMIT_FN_PLUS_RE.match(line):
                    commit_plus += 1
                if OP_SWITCH_RE.match(line):
                    op_switch_plus += 1
            elif line.startswith("-") and not line.startswith("---"):
                if COMMIT_FN_MINUS_RE.match(line):
                    commit_minus += 1
                if OP_SWITCH_MINUS_RE.match(line):
                    op_switch_minus += 1
        if diff_file == "packages/compiler/build/entries.zig":
            if line.startswith("+") and not line.startswith("+++") and ENTRIES_PATH_PLUS_RE.match(line):
                entries_plus += 1
            elif line.startswith("-") and not line.startswith("---") and ENTRIES_PATH_MINUS_RE.match(line):
                entries_minus += 1

    for line in st_out:
        if not line.startswith("?? "):
            continue
        p = line[3:].strip()
        if not p.endswith((".rx", ".zx", ".zig")):
            continue
        fp = Path(workdir) / p
        if not fp.is_file():
            continue
        txt = fp.read_text(encoding="utf-8", errors="replace")
        prefixed = "\n".join("+" + ln for ln in txt.splitlines())
        if p.endswith((".rx", ".zx")):
            bad_mem.extend(BAD_MEM_RE.findall(prefixed))
            bad_zig_imp.extend(BAD_ZIG_IMP_RE.findall(prefixed))
            if p.startswith("packages/std/"):
                std_opaque.extend(STD_OPAQUE_RE.findall(prefixed))
        elif p.endswith(".zig") and not is_test_path(p):
            commit_plus += len(COMMIT_FN_PLUS_RE.findall(prefixed))
            op_switch_plus += len(OP_SWITCH_RE.findall(prefixed))

    commit_fn_net = commit_plus - commit_minus
    cg_store_net = cg_store_add - cg_store_del
    op_switch_net = op_switch_plus - op_switch_minus
    entries_net = entries_plus - entries_minus

    unref_new_rxzx = [] if args.commit else check_unreferenced_new_rxzx(workdir, new_rxzx_files)
    micro_wrappers = [] if args.commit else check_micro_wrappers(workdir, new_rxzx_files)

    # Evaluate Proof-of-Work & Whole-File Retirement criteria (strict net floor, no backdoor)
    pow_fails = []
    zig_cut = -prod_zig_net
    if args.min_eff_rxzx > 0 and eff_rx_net < args.min_eff_rxzx:
        pow_fails.append(f"eff_rxzx({eff_rx_net:+d}<+{args.min_eff_rxzx})")

    if zig_cut < args.min_zig_cut:
        pow_fails.append(f"prod_zig_cut({zig_cut}<{args.min_zig_cut})")

    monolith_exempt = (zig_cut >= 1800 and (args.min_eff_rxzx <= 0 or eff_rx_net >= args.min_eff_rxzx))
    if len(deleted_prod_zig) < args.min_del_zig_files and not monolith_exempt:
        pow_fails.append(
            f"del_zig_files({len(deleted_prod_zig)}<{args.min_del_zig_files}; "
            f"monolith exempt needs zig_cut>=1800)"
        )

    if unref_new_rxzx:
        pow_fails.append(f"unref_new_rxzx({len(unref_new_rxzx)}: {', '.join(unref_new_rxzx[:4])})")

    monolith_cap_exempt = args.monolith_exempt or (
        any(p in MONOLITH_FILES and net < 0 for net, _, _, p in prod_files)
        and entries_net < 0
        and cg_store_net < 0
    )

    hard_fails = []
    if cap_violations and not monolith_cap_exempt and not args.diagnosis_gate:
        hard_fails.append(f"single_zig_cap(>{args.cap}): {', '.join(cap_violations[:5])}")
    if seed_net > 0 or seed_violations:
        hard_fails.append(f"seed_net({seed_net:+d}): {', '.join(seed_violations[:5])}")
    if args.max_ratio > 0:
        if z_a > 0 and z_d == 0:
            hard_fails.append(f"prod_zig_ratio(inf>{args.max_ratio:.2f}, +{z_a}/-0)")
        elif z_d > 0 and (z_a / z_d) > args.max_ratio:
            hard_fails.append(f"prod_zig_ratio({z_a / z_d:.4f}>{args.max_ratio:.2f}, +{z_a}/-{z_d})")
    if commit_fn_net > 0:
        hard_fails.append(f"new_host_commit_fn({commit_fn_net:+d}, +{commit_plus}/-{commit_minus})")
    if cg_store_net > 0:
        hard_fails.append(f"compiler_genz_store_rx_net({cg_store_net:+d}, +{cg_store_add}/-{cg_store_del})")
    if op_switch_net > 0:
        hard_fails.append(f"op_switch_net({op_switch_net:+d}, +{op_switch_plus}/-{op_switch_minus})")
    if entries_net > 0:
        hard_fails.append(f"entries_zig_net({entries_net:+d}, +{entries_plus}/-{entries_minus})")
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
    if args.diagnosis_gate and unref_new_rxzx:
        hard_fails.append(f"unref_new_rxzx({len(unref_new_rxzx)}: {', '.join(unref_new_rxzx[:4])})")

    unref_repo_summary: tuple[int, int] | None = None
    if args.unreferenced_json or args.unreferenced_bin:
        scripts_dir = str(Path(workdir) / "scripts")
        if scripts_dir not in sys.path:
            sys.path.insert(0, scripts_dir)
        import report_unreferenced

        repo_payloads: list[dict] = []
        merged_direct: dict | None = None
        for raw_json in args.unreferenced_json:
            jp = Path(raw_json)
            if jp.is_file():
                d = json.loads(jp.read_text(encoding="utf-8"))
                if "unreferenced_files" in d and "unreferenced_exports" in d and not args.unreferenced_bin and len(args.unreferenced_json) == 1:
                    merged_direct = d
                else:
                    repo_payloads.append(d)
        if args.unreferenced_bin:
            manifests = report_unreferenced.find_latest_manifests(Path(workdir) / "packages" / "compiler" / ".zig-cache" / "o")
            extra: list[tuple[str, Path, Path]] = []
            cli_m = report_unreferenced.find_latest_package_manifest(Path(workdir) / "packages" / "cli" / ".zig-cache" / "o", ("arguments", "compiler_path"))
            if cli_m is not None:
                extra.append(("cli", cli_m, cli_m.parent))
            pkgs_m = report_unreferenced.find_latest_package_manifest(Path(workdir) / "packages" / "pkgs" / ".zig-cache" / "o", ("version", "lock"), forbidden_dirs=("arguments",))
            if pkgs_m is not None:
                extra.append(("pkgs", pkgs_m, pkgs_m.parent))
            repo_payloads.extend(
                report_unreferenced.collect_via_generator(
                    Path(args.unreferenced_bin).resolve(),
                    manifests,
                    extra,
                    include_test_entries=("main" in manifests),
                )
            )
        merged_repo = merged_direct if merged_direct is not None else (report_unreferenced.merge_reports(repo_payloads) if repo_payloads else {"unreferenced_files": [], "unreferenced_exports": []})
        rf = len(merged_repo.get("unreferenced_files", ()))
        re_cnt = len(merged_repo.get("unreferenced_exports", ()))
        unref_repo_summary = (rf, re_cnt)
        if rf or re_cnt:
            hard_fails.append(f"unref_repo({rf}f/{re_cnt}e)")

    if args.wave_gate and not args.diagnosis_gate and pow_fails:
        hard_fails.extend(pow_fails)

    extra_worktrees = check_extra_worktrees(workdir)
    if extra_worktrees:
        hard_fails.append(f"extra_worktrees({len(extra_worktrees)}): {', '.join(extra_worktrees[:3])}")

    serve_count = check_serve_procs() if args.check_serve else None
    zig_proc_count = check_lingering_zig_procs() if args.check_serve else None
    if serve_count is not None and serve_count > 0:
        hard_fails.append(f"lingering_serve_procs({serve_count})")
    if zig_proc_count is not None and zig_proc_count > 0:
        hard_fails.append(f"lingering_zig_procs({zig_proc_count})")

    gate_mode = "diagnosis" if args.diagnosis_gate else ("wave" if args.wave_gate else "pass")
    pow_status = "EXEMPT(diagnosis)" if args.diagnosis_gate else ("PASS" if not pow_fails else "UNMET")
    report = {
        "audit_status": "FAIL" if hard_fails else "PASS",
        "pow_status": pow_status,
        "wave_gate": args.wave_gate,
        "diagnosis_gate": args.diagnosis_gate,
        "base": args.commit or args.base,
        "prod_zig": {
            "add": z_a,
            "del": z_d,
            "net": prod_zig_net,
            "ratio": round(z_a / z_d, 4) if z_d else None,
            "files_changed": len(prod_files),
            "deleted_files": deleted_prod_zig,
        },
        "max_single_zig": {"net": max_single_net, "file": max_single_file, "cap": args.cap},
        "cap_violations": cap_violations,
        "monolith_cap_exempt": monolith_cap_exempt,
        "seed_zig_net": seed_net,
        "test_zig": {"add": tz_a, "del": tz_d, "net": tz_a - tz_d},
        "rx_zx": {
            "raw_add": rx_a,
            "raw_del": rx_d,
            "raw_net": rx_a - rx_d,
            "eff_rxzx": eff_rx_net,
            "new_files": len(new_rxzx_files),
            "unref_new": unref_new_rxzx,
            "micro_wrappers": micro_wrappers,
        },
        "added_prod_zig": added_prod_zig,
        "deleted_rx": del_rx,
        "ptrcast_delta": {"net": ptrcast_plus - ptrcast_minus, "add": ptrcast_plus, "del": ptrcast_minus},
        "governance": {
            "bad_mem": len(bad_mem),
            "bad_zig_imp": len(bad_zig_imp),
            "std_opaque": len(std_opaque),
            "commit_fn_net": commit_fn_net,
            "cg_store_net": cg_store_net,
            "op_switch_net": op_switch_net,
            "op_switch_warn": op_switch_plus,
            "entries_net": entries_net,
            "prot_empty": not bool(prot_diff.strip()),
            "diff_check_ok": diff_check_proc.returncode == 0,
        },
        "pow_fails": pow_fails,
        "hard_fails": hard_fails,
    }
    report["extra_worktrees"] = extra_worktrees
    if serve_count is not None:
        report["serve_procs"] = serve_count
    if zig_proc_count is not None:
        report["zig_procs"] = zig_proc_count

    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 1 if hard_fails else 0

    ratio_s = f"{z_a / z_d:.4f}" if z_d else "inf"
    print(f"AUDIT={report['audit_status']} POW={report['pow_status']} GATE={gate_mode} BASE={report['base']} FILES_ZIG={len(prod_files)}")
    print(f"PROD_ZIG: +{z_a} -{z_d} NET={prod_zig_net:+d} RATIO={ratio_s} DEL_FILES={len(deleted_prod_zig)}")
    print(f"MAX_SINGLE: {max_single_net:+d} ({max_single_file}) CAP<={args.cap}{' (monolith_exempt)' if monolith_cap_exempt else ''} | SEED_NET: {seed_net:+d}")
    print(
        f"EFF_RX_ZX: {eff_rx_net:+d} "
        f"(eff +{eff_rx_a}/-{eff_rx_d}, raw +{rx_a}/-{rx_d} net {rx_a - rx_d:+d}, new_files={len(new_rxzx_files)}, "
        f"unref={len(unref_new_rxzx)}, micro_wrap={len(micro_wrappers)}"
        + (f", unref_repo={unref_repo_summary[0]}f/{unref_repo_summary[1]}e" if unref_repo_summary is not None else "")
        + ")"
    )
    print(
        f"GOV: ptrCast={ptrcast_plus - ptrcast_minus:+d}(+{ptrcast_plus}/-{ptrcast_minus}) "
        f"bad_mem={len(bad_mem)} zig_imp={len(bad_zig_imp)} std_opaque={len(std_opaque)} "
        f"commit_fn={commit_fn_net:+d} cg_store={cg_store_net:+d} op_switch={op_switch_net:+d}(+{op_switch_plus}/-{op_switch_minus}) entries={entries_net:+d} "
        f"prot_empty={not bool(prot_diff.strip())} "
        f"diff_check={'ok' if diff_check_proc.returncode == 0 else 'FAIL'} "
        f"extra_wt={len(extra_worktrees)}"
        + (f" serve_procs={serve_count}" if serve_count is not None else "")
        + (f" zig_procs={zig_proc_count}" if zig_proc_count is not None else "")
    )
    if deleted_prod_zig:
        print(f"DELETED_PROD_ZIG({len(deleted_prod_zig)}): {', '.join(deleted_prod_zig[:8])}")
    if added_prod_zig:
        print(f"ADDED_PROD_ZIG({len(added_prod_zig)}): {', '.join(added_prod_zig[:8])}")
    if del_rx:
        print(f"DELETED_RX({len(del_rx)}): {', '.join(del_rx[:8])}")
    if micro_wrappers:
        print(f"MICRO_WRAPPER_WARN({len(micro_wrappers)}): {', '.join(micro_wrappers[:6])}")
    if pow_fails and not args.wave_gate:
        print(f"POW_PENDING: {'; '.join(pow_fails)}")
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
