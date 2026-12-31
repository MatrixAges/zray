#!/usr/bin/env python3
"""Report self-hosting changes and apply repository, plan and migration checks."""

import argparse
import json
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))

import check_repo_rules as rules
from check_repo_rules import is_test_path, run_git


MONOLITH_FILES = (
    "packages/genz/src/zx/uniqueness/function.zig",
)

COHESIVE_HOST_CAP = 200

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


def _norm_rel_path(path: str) -> str:
    norm = os.path.normpath(path.strip()).replace(os.sep, "/")
    return norm[2:] if norm.startswith("./") else norm


def _path_in_plan_texts(path: str, plan_texts: list[str]) -> bool:
    pattern = re.compile(rf"(?<![A-Za-z0-9_.-]){re.escape(path)}(?![A-Za-z0-9_.-])")
    return any(pattern.search(text) for text in plan_texts)


def main() -> int:
    ap = argparse.ArgumentParser(description="Compact wave self-hosting compliance audit")
    ap.add_argument("-C", "--workdir", default=os.getcwd(), help="Repository directory")
    ap.add_argument("--base", default="HEAD", help="Git baseline ref/SHA (default: HEAD)")
    ap.add_argument("--commit", default="", help="Audit a specific historical commit (compares <commit>~1..<commit>)")
    ap.add_argument("--cap", type=int, default=0, help="Optional max allowed net add per prod .zig file (default: 0 = disabled)")
    ap.add_argument("--max-ratio", type=float, default=0.0, help="Max allowed prod Zig add/del ratio (default: 0 disables ratio gating; observational only)")
    ap.add_argument("--wave-gate", action="store_true", help="Require a changed plan and enforce optional diff thresholds")
    ap.add_argument("--diagnosis-gate", action="store_true", help="Diagnosis/feature/perf gate: enforce architecture/governance/hygiene/unref checks and block mixing Zig-to-RX/ZX migrations into diagnosis commits")
    ap.add_argument("--allow-retire-only", action="store_true", help="With --diagnosis-gate, allow post-stage0 Zig retirement + minor edits to existing RX/ZX (still rejects any newly added .rx/.zx files)")
    ap.add_argument("--min-eff-rxzx", type=int, default=0, help="PoW floor: net effective RX/ZX lines added (default: 0, disabled per DeepThink Phase 1)")
    ap.add_argument("--min-rxzx-add", type=int, default=0, help="Optional production .rx/.zx added-line floor (default: 0 = disabled; the 3000-line commit floor was removed)")
    ap.add_argument("--no-require-plan", action="store_true", help="Disable requiring an independent plan file under docs/自举执行计划/plans/ in --wave-gate")
    ap.add_argument("--min-zig-cut", type=int, default=0, help="Optional PoW floor: prod Zig net lines removed (default: 0, disabled; evaluated via module Proof-of-Work)")
    ap.add_argument("--min-del-zig-files", type=int, default=0, help="Optional PoW floor: prod .zig files physically deleted (default: 0, disabled; evaluated via module Proof-of-Work)")
    ap.add_argument("--monolith-exempt", action="store_true", help="Explicitly exempt +50 single-file cap for monolith assault")
    ap.add_argument(
        "--cohesive-host",
        action="append",
        default=[],
        help=f"Cohesive host/debug prod .zig file approved in the active plan to raise single-file cap to +{COHESIVE_HOST_CAP} under --diagnosis-gate (repeatable)",
    )
    ap.add_argument("--verbose", action="store_true", help="Print every modified prod .zig file")
    ap.add_argument("--check-serve", action="store_true", help="Reject lingering build or serve processes")
    ap.add_argument("--unreferenced-json", nargs="*", default=[], help="Fail gate if compiler-graph unreferenced JSON reports have findings")
    ap.add_argument("--unreferenced-bin", default="", help="Run zxc-bootstrap --report-unreferenced --workspace and fail if any findings exist")
    ap.add_argument("--json", action="store_true", help="Emit JSON report")
    args = ap.parse_args()

    workdir = Path(args.workdir).resolve()
    diff_range = [f"{args.commit}~1", args.commit] if args.commit else [args.base]
    changes = rules.changes_since(workdir, diff_range)
    hard_fails, governance = rules.diff_governance(workdir, diff_range, changes)
    if not args.commit:
        targets = rules.changed_core_rxzx_targets(workdir, changes)
        hard_fails.extend(rules.check_zxc_lint(workdir, targets))

    plan_files = []
    plan_texts = []
    prod_files = []
    deleted_prod_zig = []
    deleted_zig_lines_by_dir: dict[str, int] = {}
    added_prod_zig = []
    del_rx = []
    new_rxzx_files = []
    z_a = z_d = tz_a = tz_d = rx_a = rx_d = prod_rx_a = 0
    changed_files = 0

    for change in changes:
        p = change.path
        a, d = change.added, change.deleted
        if p.startswith("docs/自举执行计划/plans/") and p.endswith(".md"):
            if change.status != "D" and (a or d):
                plan_text = rules.source_at(workdir, args.commit, p)
                if plan_text.strip():
                    plan_files.append(p)
                    plan_texts.append(plan_text)
            continue
        if a or d:
            changed_files += 1
        if not p.startswith("packages/"):
            continue

        if p.endswith(".zig"):
            if is_test_path(p):
                tz_a += a
                tz_d += d
                continue
            z_a += a
            z_d += d
            prod_files.append((a - d, a, d, p))
            if change.status == "D":
                deleted_prod_zig.append(p)
                d_dir = os.path.dirname(p)
                deleted_zig_lines_by_dir[d_dir] = deleted_zig_lines_by_dir.get(d_dir, 0) + d
            elif change.status in ("A", "?"):
                added_prod_zig.append(p)
        elif p.endswith((".rx", ".zx")):
            rx_a += a
            rx_d += d
            if not is_test_path(p):
                prod_rx_a += a
            if change.status in ("A", "?"):
                new_rxzx_files.append(p)
            elif change.status == "D" and p.endswith(".rx"):
                del_rx.append(p)

    diff_pkg = run_git(workdir, ["diff", "-U0", "-M", *diff_range, "--", "packages/"]).stdout
    eff_rx_a = eff_rx_d = ptrcast_plus = ptrcast_minus = 0
    current = ""
    for line in diff_pkg.splitlines():
        if line.startswith("diff --git "):
            current = ""
        elif line.startswith(("--- a/", "+++ b/")):
            current = line[6:]
        elif line.startswith(("+", "-")) and not line.startswith(("+++", "---")):
            if is_substantive_rxzx_file(current) and is_effective_rxzx_line(line[1:]):
                if line.startswith("+"):
                    eff_rx_a += 1
                else:
                    eff_rx_d += 1
            if current.endswith(".zig") and "@ptrCast" in rules.strip_non_code(line[1:]):
                if line.startswith("+"):
                    ptrcast_plus += 1
                else:
                    ptrcast_minus += 1

    for change in changes:
        if change.status != "?" or not change.path.startswith("packages/"):
            continue
        if is_substantive_rxzx_file(change.path):
            lines = rules.source_at(workdir, "", change.path).splitlines()
            eff_rx_a += sum(map(is_effective_rxzx_line, lines))
        elif change.path.endswith(".zig"):
            code = rules.strip_non_code(rules.source_at(workdir, "", change.path))
            ptrcast_plus += sum("@ptrCast" in line for line in code.splitlines())

    prod_files.sort(key=lambda x: (-x[0], x[3]))
    max_single_net, _, _, max_single_file = prod_files[0] if prod_files else (0, 0, 0, "-")
    seed_net = governance["seed_zig_net"]
    prod_zig_net = z_a - z_d
    eff_rx_net = eff_rx_a - eff_rx_d

    same_dir_consolidation = bool(deleted_prod_zig) and prod_zig_net <= 0 and seed_net <= 0
    cohesive_hosts = {_norm_rel_path(p) for p in args.cohesive_host if p.strip()}
    approved_cohesive_hosts = (
        {p for p in cohesive_hosts if _path_in_plan_texts(p, plan_texts)}
        if args.diagnosis_gate and seed_net <= 0
        else set()
    )

    def single_file_cap(path: str) -> int | None:
        if args.cap <= 0:
            return None
        if same_dir_consolidation and os.path.dirname(path) in deleted_zig_lines_by_dir:
            return args.cap + deleted_zig_lines_by_dir[os.path.dirname(path)]
        if path in approved_cohesive_hosts:
            return max(args.cap, COHESIVE_HOST_CAP)
        return args.cap

    cap_violations = []
    for net, _, _, p in prod_files:
        file_cap = single_file_cap(p)
        if file_cap is not None and net > file_cap:
            cap_violations.append(f"{p} ({net:+d})")

    entries_net = governance["entries_net"]
    cg_store_net = governance["cg_store_net"]
    threshold_failures = []
    zig_cut = -prod_zig_net
    if args.min_rxzx_add > 0 and prod_rx_a < args.min_rxzx_add:
        threshold_failures.append(f"prod_rxzx_add({prod_rx_a}<{args.min_rxzx_add}; do not git commit until >= {args.min_rxzx_add})")
    min_eff_rxzx_add = args.min_rxzx_add // 2
    if args.min_rxzx_add > 0 and eff_rx_a < min_eff_rxzx_add:
        threshold_failures.append(
            f"anti_padding_eff_rxzx_add({eff_rx_a}<{min_eff_rxzx_add}; "
            f"no blank/import/brace/barrel/.d.zx padding to game {args.min_rxzx_add})"
        )
    if args.min_eff_rxzx > 0 and eff_rx_net < args.min_eff_rxzx:
        threshold_failures.append(f"eff_rxzx({eff_rx_net:+d}<+{args.min_eff_rxzx})")

    if args.min_zig_cut > 0 and zig_cut < args.min_zig_cut:
        threshold_failures.append(f"prod_zig_cut({zig_cut}<{args.min_zig_cut})")

    monolith_exempt = (zig_cut >= 1800 and (args.min_eff_rxzx <= 0 or eff_rx_net >= args.min_eff_rxzx))
    if args.min_del_zig_files > 0 and len(deleted_prod_zig) < args.min_del_zig_files and not monolith_exempt:
        threshold_failures.append(
            f"del_zig_files({len(deleted_prod_zig)}<{args.min_del_zig_files}; "
            f"monolith exempt needs zig_cut>=1800)"
        )

    monolith_cap_exempt = args.monolith_exempt or (
        any(p in MONOLITH_FILES and net < 0 for net, _, _, p in prod_files)
        and entries_net < 0
        and cg_store_net < 0
    )

    if cap_violations and not monolith_cap_exempt:
        cap_hint = (
            f"; cohesive host/debug files up to {COHESIVE_HOST_CAP} lines can use --cohesive-host <path> once approved in the plan"
            if args.diagnosis_gate
            else ""
        )
        hard_fails.append(f"single_zig_cap(>{args.cap}): {', '.join(cap_violations[:5])}{cap_hint}")
    if args.max_ratio > 0:
        if z_a > 0 and z_d == 0:
            hard_fails.append(f"prod_zig_ratio(inf>{args.max_ratio:.2f}, +{z_a}/-0)")
        elif z_d > 0 and (z_a / z_d) > args.max_ratio:
            hard_fails.append(f"prod_zig_ratio({z_a / z_d:.4f}>{args.max_ratio:.2f}, +{z_a}/-{z_d})")
    if args.unreferenced_bin or args.unreferenced_json:
        hard_fails.extend(rules.check_unreferenced(args.unreferenced_json, args.unreferenced_bin, workdir))

    if args.wave_gate or args.diagnosis_gate:
        if not changed_files:
            hard_fails.append("empty_diff")
        if not args.no_require_plan and not plan_files:
            hard_fails.append("missing_plan_file(docs/自举执行计划/plans/*.md)")
    if args.wave_gate:
        hard_fails.extend(threshold_failures)

    if args.diagnosis_gate:
        new_prod_rxzx = [p for p in new_rxzx_files if not is_test_path(p) and not p.endswith(".d.zx")]
        migration_in_diagnosis = (
            z_d >= 50 or bool(deleted_prod_zig)
            or (z_d > 0 and (new_prod_rxzx or prod_rx_a >= 150))
        )
        retire_only_ok = args.allow_retire_only and not new_prod_rxzx and prod_rx_a < 150
        if migration_in_diagnosis and not retire_only_ok:
            hard_fails.append(
                f"diagnosis_gate_migration_bypass(prod_zig_net={prod_zig_net:+d}, del_zig={len(deleted_prod_zig)}, "
                f"new_prod_rxzx={len(new_prod_rxzx)}, prod_rxzx_add={prod_rx_a}; "
                f"Zig-to-RX/ZX migration must use --wave-gate instead of --diagnosis-gate)"
            )

    hard_fails.extend(rules.check_no_extra_worktrees(workdir))
    if args.check_serve:
        hard_fails.extend(rules.check_serve_procs())

    gate_mode = "diagnosis" if args.diagnosis_gate else ("wave" if args.wave_gate else "pass")
    report = {
        "audit_status": "FAIL" if hard_fails else "PASS",
        "plan_status": "OK" if plan_files else "FAIL",
        "changed_files_excluding_plans": changed_files,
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
        "governance": governance,
        "threshold_failures": threshold_failures,
        "hard_fails": hard_fails,
    }

    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 1 if hard_fails else 0

    ratio_s = f"{z_a / z_d:.4f}" if z_d else "inf"
    print(f"AUDIT={report['audit_status']} PLAN={report['plan_status']} DIFF={changed_files or 'EMPTY'} GATE={gate_mode} BASE={report['base']} FILES_ZIG={len(prod_files)}")
    print(f"PROD_ZIG: +{z_a} -{z_d} NET={prod_zig_net:+d} RATIO={ratio_s} DEL_FILES={len(deleted_prod_zig)}")
    cap_desc = f"CAP<={args.cap}" if args.cap > 0 else "CAP=off"
    print(f"MAX_SINGLE: {max_single_net:+d} ({max_single_file}) {cap_desc}{' (monolith_exempt)' if monolith_cap_exempt else ''} | SEED_NET: {seed_net:+d}")
    print(
        f"EFF_RX_ZX: {eff_rx_net:+d} "
        f"(prod_add=+{prod_rx_a}, eff +{eff_rx_a}/-{eff_rx_d}, raw +{rx_a}/-{rx_d} net {rx_a - rx_d:+d}, new_files={len(new_rxzx_files)}"
        + ")"
    )
    if plan_files:
        print(f"PLAN_FILES({len(plan_files)}): {', '.join(plan_files[:5])}")
    print(
        f"GOV: ptrCast={ptrcast_plus - ptrcast_minus:+d}(+{ptrcast_plus}/-{ptrcast_minus}) "
        f"commit_fn={governance['commit_fn_net']:+d} cg_store={cg_store_net:+d} "
        f"op_switch={governance['op_switch_net']:+d} entries={entries_net:+d} "
        f"diff_check={'ok' if governance['diff_check_ok'] else 'FAIL'}"
    )
    if deleted_prod_zig:
        print(f"DELETED_PROD_ZIG({len(deleted_prod_zig)}): {', '.join(deleted_prod_zig[:8])}")
    if added_prod_zig:
        print(f"ADDED_PROD_ZIG({len(added_prod_zig)}): {', '.join(added_prod_zig[:8])}")
    if del_rx:
        print(f"DELETED_RX({len(del_rx)}): {', '.join(del_rx[:8])}")
    if threshold_failures and not args.wave_gate:
        print(f"THRESHOLDS_PENDING: {'; '.join(threshold_failures)}")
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
