#!/usr/bin/env python3
"""
Compact self-hosting compliance, governance, and Proof-of-Work (PoW) audit for zxc bootstrap waves.

Hard gates always enforced:
  - MAX_SINGLE_ZIG_NET_ADD <= +50 (per retained/new non-test .zig under packages/)
  - SEED_ZIG_NET <= 0 (all *seed*.zig files, overall and per-file)
  - PROD_ZIG add/del RATIO is observational only by default (--max-ratio 0 disables;
    Orchestrator evaluates absolute workload and positive migration direction instead)
  - Language/boundary escapes (memory write/atomic/arena, zig:* in rx/zx, std atomics/mutable_opaque)
    are enforced natively by zxc lint via check_repo_rules.py
  - Protected directory untouched (packages/genz/src/analysis/uniqueness/atomic)
  - Clean `git diff --check`

Proof-of-Work & governance release gate (`--wave-gate`, required before solo
closeout and before commit/push — fails with exit code 1 if unmet):
  - Production .rx/.zx added lines (--min-rxzx-add, default 3000): total added lines across
      non-test .rx/.zx files under packages/ (with -M rename detection so moves/renames cannot
      inflate added lines); blocks --wave-gate (do not git commit) if < 3000
  - Anti-cheating / anti-padding floor: substantive effective RX/ZX added lines (excluding
      blanks, comments, braces, pure imports, barrels, and .d.zx declarations) MUST be at
      least half of --min-rxzx-add (1500 when default 3000), blocking boilerplate/wrapper/blank padding
  - Independent plan file (--no-require-plan disables, enabled by default on --wave-gate
      working-tree mode): requires at least one added/modified .md plan file under
      docs/自举执行计划/plans/ (created before implementation begins and kept updated based
      on real execution feedback; never backfilled right before commit)
  - Effective RX/ZX net lines (--min-eff-rxzx, default 0; legacy floor removed per DeepThink Phase 1):
      counts non-test, non-.d.zx, non-index.zx substantive lines for reporting/audit
  - Mechanical Zig line-count (`--min-zig-cut`, default 0) and deleted-file-count (`--min-del-zig-files`,
      default 0) hard floors are removed and observational only unless explicitly passed; closeout
      instead enforces substantive Proof-of-Work and module/subsystem-based progression verification
      (banning scattered Zig-internal helper deduplication)
  - Optional full-repo compiler graph check (`--unreferenced-bin` / `--unreferenced-json` -> `unref == 0`)

Always-on architectural anti-regression gates (HARD_FAIL):
  - Zero net increase in custom host `pub fn commit(` across non-test .zig under packages/
  - Zero net increase in `.state.zx` (or retired `.store.rx`) files under `packages/compiler/` or `packages/genz/`
  - Zero net increase in opcode `switch (x.operation/step/kind/action)` across non-test .zig
  - Zero net increase in registered entry count (`.path =`) in `packages/compiler/build/entries.zig`
  - Monolith assault (`analyzer.zig`/`parser.zig`/`uniqueness/function.zig` net < 0 with
    entries.zig net < 0 and compiler/genz `.state.zx` net < 0, or `--monolith-exempt`) exempts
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
import shutil
import subprocess
import sys
from pathlib import Path


PROTECTED_PATHS = [
    "packages/genz/src/analysis/uniqueness/atomic",
]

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


def _resolve_zxc_bin(workdir: str) -> str | None:
    env_bin = os.environ.get("ZXC_BIN", "").strip()
    if env_bin:
        p = Path(env_bin)
        return str(p) if p.is_file() else None
    local = Path(workdir) / "packages" / "cli" / "zig-out" / "bin" / "zxc"
    if local.is_file():
        return str(local)
    return shutil.which("zxc")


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


def main() -> int:
    ap = argparse.ArgumentParser(description="Compact wave self-hosting compliance & PoW audit")
    ap.add_argument("-C", "--workdir", default=os.getcwd(), help="Repository directory")
    ap.add_argument("--base", default="HEAD", help="Git baseline ref/SHA (default: HEAD)")
    ap.add_argument("--commit", default="", help="Audit a specific historical commit (compares <commit>~1..<commit>)")
    ap.add_argument("--cap", type=int, default=50, help="Max allowed net add per prod .zig file (default: 50)")
    ap.add_argument("--max-ratio", type=float, default=0.0, help="Max allowed prod Zig add/del ratio (default: 0 disables ratio gating; observational only)")
    ap.add_argument("--wave-gate", action="store_true", help="Enforce Proof-of-Work & whole-file retirement release gate (blocks if unmet)")
    ap.add_argument("--diagnosis-gate", action="store_true", help="Diagnosis/feature/perf gate: enforce architecture/governance/hygiene/unref checks while exempting 3000-line PoW ONLY when no Zig-to-RX/ZX migration is mixed in")
    ap.add_argument("--allow-retire-only", action="store_true", help="With --diagnosis-gate, allow post-stage0 Zig retirement + minor edits to existing RX/ZX (still rejects any newly added .rx/.zx files)")
    ap.add_argument("--min-eff-rxzx", type=int, default=0, help="PoW floor: net effective RX/ZX lines added (default: 0, disabled per DeepThink Phase 1)")
    ap.add_argument("--min-rxzx-add", type=int, default=3000, help="PoW commit floor: production .rx/.zx added lines required before git commit (default: 3000; 0 disables)")
    ap.add_argument("--no-require-plan", action="store_true", help="Disable requiring an independent plan file under docs/自举执行计划/plans/ in --wave-gate")
    ap.add_argument("--min-zig-cut", type=int, default=0, help="Optional PoW floor: prod Zig net lines removed (default: 0, disabled; evaluated via module Proof-of-Work)")
    ap.add_argument("--min-del-zig-files", type=int, default=0, help="Optional PoW floor: prod .zig files physically deleted (default: 0, disabled; evaluated via module Proof-of-Work)")
    ap.add_argument("--monolith-exempt", action="store_true", help="Explicitly exempt +50 single-file cap for monolith assault")
    ap.add_argument("--verbose", action="store_true", help="Print every modified prod .zig file")
    ap.add_argument("--check-serve", action="store_true", help="Also report zxc-bootstrap --serve process count")
    ap.add_argument("--unreferenced-json", nargs="*", default=[], help="Fail gate if compiler-graph unreferenced JSON reports have findings")
    ap.add_argument("--unreferenced-bin", default="", help="Run zxc-bootstrap --report-unreferenced --workspace and fail if any findings exist")
    ap.add_argument("--json", action="store_true", help="Emit JSON report")
    args = ap.parse_args()

    workdir = os.path.realpath(args.workdir)
    diff_range = [f"{args.commit}~1", args.commit] if args.commit else [args.base]

    ns_out = run_git(workdir, ["diff", "--numstat", "-M"] + diff_range + ["--", "packages/"]).stdout.splitlines()
    name_status_out = run_git(workdir, ["diff", "--name-status", "-M"] + diff_range + ["--", "packages/"]).stdout.splitlines()
    st_out = [] if args.commit else run_git(workdir, ["status", "--porcelain", "--", "packages/"]).stdout.splitlines()

    def normalize_rename_path(raw_path: str) -> str:
        if "=>" not in raw_path:
            return raw_path
        normalized = re.sub(r"\{[^{}]* => ([^{}]*)\}", r"\1", raw_path)
        if " => " in normalized:
            normalized = normalized.split(" => ", 1)[1]
        return normalized.replace("//", "/")

    prod_files: list[tuple[int, int, int, str]] = []
    seed_files: list[tuple[int, int, int, str]] = []
    z_a = z_d = s_a = s_d = tz_a = tz_d = rx_a = rx_d = prod_rx_a = 0
    seen_paths = set()

    for line in ns_out:
        parts = line.split("\t", 2)
        if len(parts) != 3:
            continue
        a_s, d_s, raw_p = parts
        p = normalize_rename_path(raw_p)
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
            if not is_test_path(p):
                prod_rx_a += a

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

    # Compute effective RX/ZX added/deleted lines from unified -U0 diff (with -M rename protection)
    diff_u0 = run_git(workdir, ["diff", "-U0", "-M"] + diff_range + ["--", "packages/"]).stdout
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
                        if not is_test_path(p):
                            prod_rx_a += n_lines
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
    prot_diff = run_git(workdir, ["diff"] + diff_range + ["--"] + PROTECTED_PATHS, check=False).stdout
    diff_check_proc = run_git(workdir, ["diff", "--check"] + (diff_range if args.commit else []), check=False)

    ptrcast_plus = len(re.findall(r"^\+.*@ptrCast", diff_pkg, re.M))
    ptrcast_minus = len(re.findall(r"^-.*@ptrCast", diff_pkg, re.M))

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
        if p.endswith(".zig") and not is_test_path(p):
            prefixed = "\n".join("+" + ln for ln in txt.splitlines())
            commit_plus += len(COMMIT_FN_PLUS_RE.findall(prefixed))
            op_switch_plus += len(OP_SWITCH_RE.findall(prefixed))

    commit_fn_net = commit_plus - commit_minus
    cg_store_net = cg_store_add - cg_store_del
    op_switch_net = op_switch_plus - op_switch_minus
    entries_net = entries_plus - entries_minus

    plan_ns = run_git(workdir, ["-c", "core.quotePath=false", "diff", "--name-status"] + diff_range + ["--", "docs/自举执行计划/plans/"], check=False).stdout.splitlines()
    plan_st = [] if args.commit else run_git(workdir, ["-c", "core.quotePath=false", "status", "--porcelain", "--", "docs/自举执行计划/plans/"], check=False).stdout.splitlines()
    plan_files: list[str] = []
    for line in plan_ns:
        parts = line.split("\t")
        if len(parts) >= 2 and not parts[0].startswith("D"):
            pf = parts[-1].strip()
            if pf.endswith(".md") and pf not in plan_files:
                plan_files.append(pf)
    for line in plan_st:
        if len(line) < 4:
            continue
        xy = line[:2]
        pf = line[3:].strip()
        if " -> " in pf:
            pf = pf.split(" -> ", 1)[1]
        if "D" not in xy and pf.endswith(".md") and (Path(workdir) / pf).is_file() and pf not in plan_files:
            plan_files.append(pf)

    # Evaluate Proof-of-Work & Whole-File Retirement criteria (strict net floor, no backdoor)
    pow_fails = []
    zig_cut = -prod_zig_net
    if args.min_rxzx_add > 0 and prod_rx_a < args.min_rxzx_add:
        pow_fails.append(f"prod_rxzx_add({prod_rx_a}<{args.min_rxzx_add}; do not git commit until >= {args.min_rxzx_add})")
    min_eff_rxzx_add = args.min_rxzx_add // 2
    if args.min_rxzx_add > 0 and eff_rx_a < min_eff_rxzx_add:
        pow_fails.append(
            f"anti_padding_eff_rxzx_add({eff_rx_a}<{min_eff_rxzx_add}; "
            f"no blank/import/brace/barrel/.d.zx padding to game {args.min_rxzx_add})"
        )
    if not args.no_require_plan and not args.commit and not plan_files:
        pow_fails.append("missing_plan_file(docs/自举执行计划/plans/*.md)")
    if args.min_eff_rxzx > 0 and eff_rx_net < args.min_eff_rxzx:
        pow_fails.append(f"eff_rxzx({eff_rx_net:+d}<+{args.min_eff_rxzx})")

    if args.min_zig_cut > 0 and zig_cut < args.min_zig_cut:
        pow_fails.append(f"prod_zig_cut({zig_cut}<{args.min_zig_cut})")

    monolith_exempt = (zig_cut >= 1800 and (args.min_eff_rxzx <= 0 or eff_rx_net >= args.min_eff_rxzx))
    if args.min_del_zig_files > 0 and len(deleted_prod_zig) < args.min_del_zig_files and not monolith_exempt:
        pow_fails.append(
            f"del_zig_files({len(deleted_prod_zig)}<{args.min_del_zig_files}; "
            f"monolith exempt needs zig_cut>=1800)"
        )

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
    if prot_diff.strip():
        hard_fails.append("protected_dir_modified")
    if diff_check_proc.returncode != 0:
        hard_fails.append("git_diff_check_failed")

    unref_repo_summary: tuple[int, int] | None = None
    existing_reports = [str(Path(p)) for p in args.unreferenced_json if Path(p).is_file()]
    if existing_reports or args.unreferenced_bin:
        env = os.environ.copy()
        env["ZXC_RESIDENT_GENERATOR"] = "0"
        cmd: list[str] | None = None
        if args.unreferenced_bin:
            bin_resolved = Path(args.unreferenced_bin).resolve()
            if not bin_resolved.is_file():
                hard_fails.append(f"unref_bin_missing({bin_resolved})")
            else:
                cmd = [str(bin_resolved), "--report-unreferenced", "--workspace", "--json", "--fail-on-findings"]
                if existing_reports:
                    cmd.extend(["--reports", *existing_reports])
        elif existing_reports:
            zxc_bin = _resolve_zxc_bin(workdir)
            if not zxc_bin:
                hard_fails.append("unref_zxc_missing")
            else:
                cmd = [zxc_bin, "report-unreferenced", "--reports", *existing_reports, "--json", "--fail-on-findings"]
        if cmd is not None:
            res = subprocess.run(cmd, cwd=workdir, env=env, text=True, capture_output=True, timeout=300, check=False)
            try:
                merged_repo = json.loads(res.stdout) if res.stdout.strip() else None
            except json.JSONDecodeError:
                merged_repo = None
            if isinstance(merged_repo, dict) and ("unreferenced_files" in merged_repo or "unreferenced_exports" in merged_repo):
                rf = len(merged_repo.get("unreferenced_files", ()))
                re_cnt = len(merged_repo.get("unreferenced_exports", ()))
                unref_repo_summary = (rf, re_cnt)
                if rf or re_cnt or res.returncode != 0:
                    hard_fails.append(f"unref_repo({rf}f/{re_cnt}e)")
            elif res.returncode != 0:
                hard_fails.append(f"unref_repo_failed(exit={res.returncode})")

    if args.wave_gate and not args.diagnosis_gate and pow_fails:
        hard_fails.extend(pow_fails)

    diagnosis_migration_bypass = False
    if args.diagnosis_gate:
        if not args.no_require_plan and not args.commit and not plan_files:
            hard_fails.append("missing_plan_file(docs/自举执行计划/plans/*.md)")
        new_prod_rxzx = [p for p in new_rxzx_files if not is_test_path(p) and not p.endswith(".d.zx")]
        migration_in_diagnosis = (
            (prod_zig_net <= -50 or len(deleted_prod_zig) > 0)
            and (len(new_prod_rxzx) > 0 or prod_rx_a >= 150)
        )
        retire_only_ok = args.allow_retire_only and len(new_prod_rxzx) == 0
        if migration_in_diagnosis and not retire_only_ok and pow_fails:
            diagnosis_migration_bypass = True
            hard_fails.append(
                f"diagnosis_gate_migration_bypass(prod_zig_net={prod_zig_net:+d}, del_zig={len(deleted_prod_zig)}, "
                f"new_prod_rxzx={len(new_prod_rxzx)}, prod_rxzx_add={prod_rx_a}<{args.min_rxzx_add}; "
                f"Zig-to-RX/ZX migration cannot bypass the {args.min_rxzx_add}-line floor via --diagnosis-gate)"
            )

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
    if args.diagnosis_gate:
        pow_status = "FAIL(migration-bypass)" if diagnosis_migration_bypass else ("PASS" if not pow_fails else "EXEMPT(diagnosis)")
    else:
        pow_status = "PASS" if not pow_fails else "UNMET"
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
            "prod_add": prod_rx_a,
            "eff_rxzx": eff_rx_net,
            "new_files": len(new_rxzx_files),
        },
        "plan_files": plan_files,
        "added_prod_zig": added_prod_zig,
        "deleted_rx": del_rx,
        "ptrcast_delta": {"net": ptrcast_plus - ptrcast_minus, "add": ptrcast_plus, "del": ptrcast_minus},
        "governance": {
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
        f"(prod_add=+{prod_rx_a}, eff +{eff_rx_a}/-{eff_rx_d}, raw +{rx_a}/-{rx_d} net {rx_a - rx_d:+d}, new_files={len(new_rxzx_files)}"
        + (f", unref_repo={unref_repo_summary[0]}f/{unref_repo_summary[1]}e" if unref_repo_summary is not None else "")
        + ")"
    )
    if plan_files:
        print(f"PLAN_FILES({len(plan_files)}): {', '.join(plan_files[:5])}")
    print(
        f"GOV: ptrCast={ptrcast_plus - ptrcast_minus:+d}(+{ptrcast_plus}/-{ptrcast_minus}) "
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
