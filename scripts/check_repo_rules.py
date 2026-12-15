#!/usr/bin/env python3
"""
Unified executable rule enforcer for the zray / zxc repository.

Replaces unstructured prose rules in AGENTS.md / WAY.md / rules/*.md with fast,
deterministic checks runnable locally, in git hooks, and in CI.

Usage:
  python3 scripts/check_repo_rules.py --files --check-serve
  python3 scripts/check_repo_rules.py --base HEAD --check-serve
  python3 scripts/check_repo_rules.py --check-commit-msg .git/COMMIT_EDITMSG
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

PROTECTED_PATHS = (
    "packages/genz/src/analysis/uniqueness/atomic",
)

SELF_HOSTED_PKGS = (
    "packages/compiler/",
    "packages/genz/",
    "packages/core/",
    "packages/lint/",
    "packages/cli/",
    "packages/pkgs/",
)

CORE_LINT_TARGETS = (
    "packages/cli/src",
    "packages/compiler/src",
    "packages/core/src",
    "packages/core/interfaces",
    "packages/genz/src",
    "packages/lint/src",
    "packages/pkgs/src",
    "packages/std/interfaces",
)

SNAKE_ZIG_RE = re.compile(r"^[a-z0-9_]+\.zig$")
INLINE_TEST_RE = re.compile(r'^\s*test\s+"', re.M)

COMMIT_HEADER_RE = re.compile(
    r"^(feat|fix|refactor|docs|test|build|ci|perf|revert|chore)"
    r"(\([a-z0-9_./,-]+\))?!?: [A-Za-z0-9][^\r\n]*$"
)
WAVE_NOISE_RE = re.compile(r"\bwave\s+\d+\b", re.I)
NON_ASCII_RE = re.compile(r"[^\x00-\x7f]")

CONSTCAST_ANYOPAQUE_RE = re.compile(r"^\+.*@constCast\([^)]*anyopaque", re.M)
RAWCODE_BYPASS_RE = re.compile(r"^\+.*\bRawCode\b", re.M)
OVERFLOW_TO_OOM_LINE_PATTERN = (
    r"\berror\.(?:(?:Integer)?Overflow|TableFull)\b[^\n]*(?:=>[^\n]*|\)\s*(?:return\s+)?)\berror\.OutOfMemory\b"
)
OVERFLOW_TO_OOM_RE = re.compile(r"^\+.*" + OVERFLOW_TO_OOM_LINE_PATTERN, re.M)
OVERFLOW_TO_OOM_LINE_RE = re.compile(OVERFLOW_TO_OOM_LINE_PATTERN)
OP_SWITCH_PLUS_RE = re.compile(r"^\+.*switch\s*\([^)]*\.(?:operation|step|kind|action)\b", re.M)
OP_SWITCH_MINUS_RE = re.compile(r"^-.*switch\s*\([^)]*\.(?:operation|step|kind|action)\b", re.M)
COMMIT_FN_PLUS_RE = re.compile(r"^\+\s*pub\s+fn\s+commit\s*\(", re.M)
COMMIT_FN_MINUS_RE = re.compile(r"^-\s*pub\s+fn\s+commit\s*\(", re.M)
ENTRIES_PATH_PLUS_RE = re.compile(r"^\+.*\.path\s*=", re.M)
ENTRIES_PATH_MINUS_RE = re.compile(r"^-.*\.path\s*=", re.M)

TS_ANY_RE = re.compile(r"(:\s*any\b|\bas\s+any\b)")
TS_VOID_CALL_RE = re.compile(r"\bvoid\s+[A-Za-z_][A-Za-z0-9_.]*\s*\(")
TS_HASH_PRIVATE_RE = re.compile(r"^\s*(?:readonly\s+|static\s+|async\s+)?#[A-Za-z_]")
INTERNAL_DOC_LEAK_RE = re.compile(
    r"(packages/compiler/src/|entries\.zig|zxc-bootstrap|zig build test)"
)
STD_META_FIELDS_RE = re.compile(r"\bstd\.meta\.fields\b")
COMPILER_TEMPLATE_LITERAL_RE = re.compile(
    r'(?:["`]|\\\\)[^\n]*(?:'
    r"export default function|export type Input =|export type Output =|"
    r"import type \{|// __ZX_|std:synthetic|__zx_apply_types|__zx_ctx_types|"
    r"__zx_state_helper_|use__zx_ref_cap|__zx_adapter_entity|__zx_adapter_key"
    r")"
)
RX_ANALYSIS_PARSE_MODULE_RE = re.compile(r"\bparseModule\s*\(")
MD_LINK_RE = re.compile(r"\[[^\]]+\]\(([^)]+)\)")


def run_git(workdir: Path, args: list[str], check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", str(workdir), "-c", "core.quotepath=false"] + args,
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


def list_repo_files(workdir: Path) -> list[str]:
    out = run_git(workdir, ["ls-files", "--cached", "--others", "--exclude-standard"]).stdout
    files = []
    for rel in out.splitlines():
        if rel and (workdir / rel).is_file():
            files.append(rel)
    return files


def check_commit_message_text(msg: str, staged_files: list[str] | None = None) -> list[str]:
    errors: list[str] = []
    lines = [ln for ln in msg.splitlines() if not ln.startswith("#")]
    while lines and not lines[0].strip():
        lines.pop(0)
    if not lines:
        return ["commit message is empty"]
    header = lines[0].strip()
    body = "\n".join(lines)
    if header.startswith(("Merge ", "Revert ")):
        return []
    if NON_ASCII_RE.search(body):
        errors.append("commit message must be English ASCII only")
    if not COMMIT_HEADER_RE.match(header):
        errors.append(
            f"commit header does not match conventional commit format: {header!r}"
        )
    if WAVE_NOISE_RE.search(body):
        errors.append("commit message must not contain 'Wave NNN' / wave number labels")
    if staged_files and header.startswith("chore("):
        if any(f.startswith(SELF_HOSTED_PKGS) for f in staged_files):
            errors.append(
                "self-hosting changes under packages/{compiler,genz,core,lint,cli,pkgs} "
                "must not use chore(...); use feat(...) or fix(...)"
            )
    return errors


def check_file_naming(files: list[str]) -> list[str]:
    """Enforce lowercase snake_case naming on .zig source files (excluding labels/)."""
    errors: list[str] = []
    for rel in files:
        parts = Path(rel).parts
        if len(parts) >= 4 and parts[0] == "packages" and parts[2] == "src":
            if rel.endswith(".zig"):
                if "labels" in parts[:-1]:
                    continue
                if not SNAKE_ZIG_RE.match(parts[-1]):
                    errors.append(f"non-snake_case .zig source filename outside labels/: {rel}")
    return errors


def check_inline_zig_tests(workdir: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    for rel in files:
        if rel.startswith("packages/") and "/src/" in rel and rel.endswith(".zig"):
            txt = (workdir / rel).read_text(encoding="utf-8", errors="replace")
            if INLINE_TEST_RE.search(txt):
                errors.append(f"inline Zig test block in src/ (move to tests/): {rel}")
    return errors


def check_ts_conventions(workdir: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    for rel in files:
        if not rel.endswith((".ts", ".tsx")):
            continue
        if rel.startswith(("docs/", "skills/")) or "upstream/" in rel or "node_modules/" in rel:
            continue
        txt = (workdir / rel).read_text(encoding="utf-8", errors="replace")
        for i, ln in enumerate(txt.splitlines(), 1):
            if "lint-allow-any" not in ln and TS_ANY_RE.search(ln):
                errors.append(f"TS forbidden 'any' type: {rel}:{i}")
            if TS_VOID_CALL_RE.search(ln):
                errors.append(f"TS forbidden 'void fn()' statement: {rel}:{i}")
            if TS_HASH_PRIVATE_RE.search(ln):
                errors.append(f"TS forbidden ECMAScript #private member: {rel}:{i}")
    return errors


def check_user_request_log(workdir: Path) -> list[str]:
    errors: list[str] = []
    legacy = workdir / "docs" / "user_request.jsonl"
    if legacy.is_file():
        errors.append("docs/user_request.jsonl: legacy format must be migrated to docs/user_request.log")
    p = workdir / "docs" / "user_request.log"
    if not p.is_file():
        return errors
    for i, ln in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
        stripped = ln.strip()
        if not stripped:
            errors.append(f"docs/user_request.log:{i}: blank line")
            continue
        if stripped.startswith("{") and stripped.endswith("}"):
            try:
                obj = json.loads(stripped)
            except json.JSONDecodeError:
                obj = None
            if isinstance(obj, dict) and "text" in obj:
                errors.append(f"docs/user_request.log:{i}: plain text required (remove JSON wrapper)")
    return errors


def check_user_docs_boundary(workdir: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    for rel in files:
        if not rel.endswith(".md"):
            continue
        if rel.startswith(("packages/website/content/", "packages/skills/")):
            txt = (workdir / rel).read_text(encoding="utf-8", errors="replace")
            m = INTERNAL_DOC_LEAK_RE.search(txt)
            if m:
                errors.append(f"internal repo reference {m.group(0)!r} in user-facing doc: {rel}")
    return errors


def check_deprecated_zig_reflection(workdir: Path, files: list[str]) -> list[str]:
    """Forbids deprecated Zig std.meta.fields; use @typeInfo(T).@\"struct\".field_names + @FieldType."""
    errors: list[str] = []
    for rel in files:
        if rel.startswith("packages/") and rel.endswith(".zig"):
            txt = (workdir / rel).read_text(encoding="utf-8", errors="replace")
            if STD_META_FIELDS_RE.search(txt):
                errors.append(
                    f"deprecated std.meta.fields in Zig 0.17.1 (use @typeInfo(T).@\"struct\".field_names): {rel}"
                )
    return errors


def check_readme_local_links(workdir: Path) -> list[str]:
    readme = workdir / "README.md"
    if not readme.is_file():
        return []
    errors: list[str] = []
    txt = readme.read_text(encoding="utf-8", errors="replace")
    for m in MD_LINK_RE.finditer(txt):
        href = m.group(1).strip()
        if href.startswith(("http://", "https://", "#", "mailto:")):
            continue
        target = href.split("#", 1)[0]
        if target and not (workdir / target).exists():
            errors.append(f"broken local link in README.md: {href}")
    return errors


def check_overflow_to_oom_diff(diff_text: str) -> list[str]:
    if OVERFLOW_TO_OOM_RE.search(diff_text):
        return ["forbidden IntegerOverflow/Overflow -> OutOfMemory mapping added in Zig"]
    return []


def check_overflow_to_oom_files(workdir: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    for rel in files:
        if not rel.startswith("packages/") or not rel.endswith(".zig") or is_test_path(rel):
            continue
        txt = (workdir / rel).read_text(encoding="utf-8", errors="replace")
        for i, ln in enumerate(txt.splitlines(), 1):
            if OVERFLOW_TO_OOM_LINE_RE.search(ln):
                errors.append(
                    f"forbidden IntegerOverflow/Overflow -> OutOfMemory mapping: {rel}:{i}"
                )
    return errors


def check_compiler_source_templates(workdir: Path, files: list[str]) -> list[str]:
    """Forbids ZX/RX source-string template builders and rx/analysis parseModule calls."""
    errors: list[str] = []
    for rel in files:
        if not rel.startswith("packages/compiler/src/") or is_test_path(rel):
            continue
        if not rel.endswith((".zig", ".zx", ".rx")):
            continue
        fp = workdir / rel
        if not fp.is_file():
            continue
        txt = fp.read_text(encoding="utf-8", errors="replace")
        for i, ln in enumerate(txt.splitlines(), 1):
            if COMPILER_TEMPLATE_LITERAL_RE.search(ln):
                errors.append(f"forbidden compiler source-template literal: {rel}:{i}")
            if rel.startswith("packages/compiler/src/rx/analysis/") and rel.endswith(".zig"):
                if RX_ANALYSIS_PARSE_MODULE_RE.search(ln):
                    errors.append(f"forbidden parseModule call in rx/analysis: {rel}:{i}")
    return errors


def check_diff_governance(workdir: Path, base: str) -> list[str]:
    errors: list[str] = []
    diff_pkg = run_git(workdir, ["diff", base, "--", "packages/"], check=False).stdout
    diff_genz = run_git(workdir, ["diff", base, "--", "packages/genz"], check=False).stdout
    prot_diff = run_git(workdir, ["diff", base, "--"] + list(PROTECTED_PATHS), check=False).stdout
    diff_check = run_git(workdir, ["diff", "--check"], check=False)

    if diff_check.returncode != 0:
        errors.append("git diff --check failed (whitespace/conflict markers)")
    if prot_diff.strip():
        errors.append(f"protected directory modified: {', '.join(PROTECTED_PATHS)}")
    if CONSTCAST_ANYOPAQUE_RE.search(diff_pkg):
        errors.append("forbidden @constCast on anyopaque added in Zig")
    if RAWCODE_BYPASS_RE.search(diff_genz):
        errors.append("forbidden RawCode bypass added in packages/genz")
    errors.extend(check_overflow_to_oom_diff(diff_pkg))

    # Check untracked files under packages/
    st_out = run_git(workdir, ["status", "--porcelain", "--", "packages/"], check=False).stdout
    for line in st_out.splitlines():
        if not line.startswith("?? "):
            continue
        rel = line[3:].strip()
        fp = workdir / rel
        if not fp.is_file():
            continue
        if rel.endswith(".zig") and not is_test_path(rel):
            prefixed = "\n".join(
                "+" + ln for ln in fp.read_text(encoding="utf-8", errors="replace").splitlines()
            )
            if CONSTCAST_ANYOPAQUE_RE.search(prefixed):
                errors.append(f"forbidden @constCast(anyopaque) in new file: {rel}")
            if rel.startswith("packages/genz/") and RAWCODE_BYPASS_RE.search(prefixed):
                errors.append(f"forbidden RawCode in new genz file: {rel}")
            if OVERFLOW_TO_OOM_RE.search(prefixed):
                errors.append(f"forbidden IntegerOverflow/Overflow -> OutOfMemory mapping in new file: {rel}")

    changed_compiler = run_git(
        workdir,
        ["diff", "--name-only", base, "--", "packages/compiler/src/"],
        check=False,
    ).stdout.splitlines()
    for line in st_out.splitlines():
        if line.startswith("?? "):
            rel = line[3:].strip()
            if rel.startswith("packages/compiler/src/"):
                changed_compiler.append(rel)
    errors.extend(check_compiler_source_templates(workdir, sorted(set(changed_compiler))))

    # Seed freeze & architectural anti-regression
    ns_out = run_git(workdir, ["diff", "--numstat", base, "--", "packages/"], check=False).stdout
    for line in ns_out.splitlines():
        parts = line.split("\t", 2)
        if len(parts) != 3:
            continue
        a_s, d_s, rel = parts
        if rel.endswith(".zig") and not is_test_path(rel) and is_seed_zig(rel):
            a = 0 if a_s == "-" else int(a_s)
            d = 0 if d_s == "-" else int(d_s)
            if a - d > 0:
                errors.append(f"seed file grew ({a - d:+d} lines): {rel}")

    commit_net = len(COMMIT_FN_PLUS_RE.findall(diff_pkg)) - len(COMMIT_FN_MINUS_RE.findall(diff_pkg))
    if commit_net > 0:
        errors.append(f"net increase in custom host 'pub fn commit(': {commit_net:+d}")
    op_net = len(OP_SWITCH_PLUS_RE.findall(diff_pkg)) - len(OP_SWITCH_MINUS_RE.findall(diff_pkg))
    if op_net > 0:
        errors.append(f"net increase in Zig opcode switches: {op_net:+d}")
    entries_diff = run_git(
        workdir, ["diff", base, "--", "packages/compiler/build/entries.zig"], check=False
    ).stdout
    entries_net = len(ENTRIES_PATH_PLUS_RE.findall(entries_diff)) - len(
        ENTRIES_PATH_MINUS_RE.findall(entries_diff)
    )
    if entries_net > 0:
        errors.append(f"net increase in entries.zig paths: {entries_net:+d}")

    return errors


def parse_extra_worktrees(porcelain: str) -> list[str]:
    worktrees = [
        ln[len("worktree ") :].strip()
        for ln in porcelain.splitlines()
        if ln.startswith("worktree ")
    ]
    return worktrees[1:] if len(worktrees) > 1 else []


def check_no_extra_worktrees(workdir: Path) -> list[str]:
    proc = run_git(workdir, ["worktree", "list", "--porcelain"], check=False)
    if proc.returncode != 0:
        return []
    extra = parse_extra_worktrees(proc.stdout)
    if extra:
        return [
            f"forbidden extra git worktree(s) detected ({len(extra)}): {', '.join(extra)}"
        ]
    return []


def _ps_process_pids() -> dict[str, list[str]] | None:
    try:
        out = subprocess.check_output(["ps", "-eo", "pid=,args="], text=True, timeout=15)
    except subprocess.TimeoutExpired:
        return None
    except (subprocess.CalledProcessError, FileNotFoundError):
        return {}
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
            by_label.setdefault("zxc-bootstrap --serve", []).append(pid)
        elif exe == "partition-objects":
            by_label.setdefault("partition-objects", []).append(pid)
        elif exe == "zig" and len(tokens) > 1 and tokens[1] in (
            "build",
            "test",
            "build-obj",
            "build-exe",
            "build-lib",
        ):
            by_label.setdefault("zig build/test", []).append(pid)
    return by_label


def check_serve_procs() -> list[str]:
    by_label = _ps_process_pids()
    if by_label is None:
        return ["timed out checking lingering build/serve processes"]
    errors: list[str] = []
    for label in ("zxc-bootstrap --serve", "partition-objects", "zig build/test"):
        pids = by_label.get(label, [])
        if pids:
            errors.append(f"lingering {label} processes: {', '.join(pids)}")
    return errors


def _resolve_zxc_bin(workdir: Path, override: str = "") -> str | None:
    if override:
        p = Path(override)
        if not p.is_absolute():
            p = workdir / p
        return str(p) if p.is_file() else None
    env_bin = os.environ.get("ZXC_BIN", "").strip()
    if env_bin:
        p = Path(env_bin)
        return str(p) if p.is_file() else None
    local = workdir / "packages" / "cli" / "zig-out" / "bin" / "zxc"
    if local.is_file():
        return str(local)
    return shutil.which("zxc")


def check_zxc_lint(
    workdir: Path,
    targets: list[str],
    zxc_bin: str = "",
    skip: bool = False,
) -> list[str]:
    """Thin delegation to native `zxc lint --no-comments` as the single source of truth."""
    if skip or not targets:
        return []
    resolved = _resolve_zxc_bin(workdir, zxc_bin)
    if not resolved:
        return [
            "zxc binary not found (build packages/cli, pass --zxc-bin, set ZXC_BIN, or pass --skip-zxc-lint)"
        ]
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"
    res = subprocess.run(
        [resolved, "lint", *targets, "--no-comments"],
        cwd=str(workdir),
        env=env,
        text=True,
        capture_output=True,
        timeout=120,
        check=False,
    )
    if res.returncode == 0:
        return []
    raw_lines = [ln for ln in (res.stderr.splitlines() + res.stdout.splitlines()) if ln.strip()]
    err_lines = [ln for ln in raw_lines if not ln.startswith("warning[")]
    return err_lines or raw_lines or [f"zxc lint failed (exit {res.returncode})"]


def _changed_core_rxzx_targets(workdir: Path, base: str) -> list[str]:
    candidates: set[str] = set()
    changed = run_git(workdir, ["diff", "--name-only", base, "--", "packages/"], check=False).stdout
    for rel in changed.splitlines():
        if rel:
            candidates.add(rel)
    st = run_git(workdir, ["status", "--porcelain", "--", "packages/"], check=False).stdout
    for line in st.splitlines():
        if line.startswith("?? "):
            rel = line[3:].strip()
            if rel:
                candidates.add(rel)
    prefixes = tuple(f"{p}/" for p in CORE_LINT_TARGETS)
    targets = [
        rel
        for rel in sorted(candidates)
        if rel.startswith(prefixes)
        and rel.endswith((".zx", ".rx"))
        and not is_test_path(rel)
        and (workdir / rel).is_file()
    ]
    return targets


def _run_native_unreferenced(cmd: list[str], workdir: Path, timeout: int = 180) -> list[str]:
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"
    res = subprocess.run(cmd, cwd=str(workdir), env=env, text=True, capture_output=True, timeout=timeout, check=False)
    if res.returncode == 0:
        return []
    lines = [
        ln
        for ln in (res.stdout.splitlines() + res.stderr.splitlines())
        if ln.strip() and not ln.startswith("UNREFERENCED_SUMMARY:")
    ]
    return lines or [f"unreferenced check failed (exit {res.returncode})"]


def summarize_unreferenced_reports(report_paths: list[str]) -> list[str]:
    """Read ZXC_REPORT_UNREFERENCED / report_unreferenced JSON files via native zxc and return warning lines."""
    return [f"WARN: {line}" for line in check_unreferenced_reports(report_paths)]


def check_unreferenced_reports(report_paths: list[str], workdir: Path = REPO_ROOT) -> list[str]:
    """Run native `zxc report-unreferenced` across JSON report files and return finding lines."""
    existing = [str(Path(p)) for p in report_paths if Path(p).is_file()]
    if not existing:
        return []
    zxc_bin = _resolve_zxc_bin(workdir)
    if not zxc_bin:
        return ["unreferenced check binary not found (expected packages/cli/zig-out/bin/zxc or ZXC_BIN)"]
    return _run_native_unreferenced([zxc_bin, "report-unreferenced", "--reports", *existing, "--fail-on-findings"], workdir)


def check_unreferenced_via_bin(bin_path: str, workdir: Path = REPO_ROOT) -> list[str]:
    """Run native multi-manifest workspace unreferenced report using zxc-bootstrap binary."""
    resolved = Path(bin_path).resolve()
    if not resolved.is_file():
        return [f"unreferenced check generator not found: {resolved}"]
    return _run_native_unreferenced([str(resolved), "--report-unreferenced", "--workspace", "--fail-on-findings"], workdir, timeout=300)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Executable repository rules & invariants checker")
    ap.add_argument("-C", "--workdir", default=os.getcwd(), help="Repository root")
    ap.add_argument("--files", action="store_true", help="Run repo-wide static file checks")
    ap.add_argument("--base", default="", help="Run diff governance checks against git base ref")
    ap.add_argument("--check-serve", action="store_true", help="Fail if lingering zxc-bootstrap --serve or zig build/test processes are running")
    ap.add_argument("--check-worktrees", action="store_true", help="Fail if any extra git worktree exists")
    ap.add_argument("--check-commit-msg", default="", help="Validate commit message file")
    ap.add_argument("--report-unreferenced-json", nargs="*", default=[], help="Enforce zero unreferenced files/exports from JSON reports")
    ap.add_argument("--report-unreferenced-bin", default="", help="Run zxc-bootstrap --report-unreferenced --workspace and enforce zero findings")
    ap.add_argument("--unreferenced-warn-only", action="store_true", help="Emit unreferenced findings as warnings instead of failing")
    ap.add_argument("--zxc-bin", default="", help="Path to zxc CLI binary for native zray lint delegation")
    ap.add_argument("--skip-zxc-lint", action="store_true", help="Skip native zxc lint delegation (explicit docs-only escape)")
    args = ap.parse_args(argv)

    workdir = Path(args.workdir).resolve()
    errors: list[str] = []

    if args.check_commit_msg:
        msg = Path(args.check_commit_msg).read_text(encoding="utf-8", errors="replace")
        staged = run_git(workdir, ["diff", "--cached", "--name-only"], check=False).stdout.splitlines()
        errors.extend(check_commit_message_text(msg, staged))

    if args.files:
        files = list_repo_files(workdir)
        errors.extend(check_file_naming(files))
        errors.extend(check_inline_zig_tests(workdir, files))
        errors.extend(check_ts_conventions(workdir, files))
        errors.extend(check_user_request_log(workdir))
        errors.extend(check_user_docs_boundary(workdir, files))
        errors.extend(check_deprecated_zig_reflection(workdir, files))
        errors.extend(check_overflow_to_oom_files(workdir, files))
        errors.extend(check_compiler_source_templates(workdir, files))
        errors.extend(check_readme_local_links(workdir))
        errors.extend(check_no_extra_worktrees(workdir))
        lint_targets = [t for t in CORE_LINT_TARGETS if (workdir / t).exists()]
        errors.extend(check_zxc_lint(workdir, lint_targets, args.zxc_bin, args.skip_zxc_lint))
    elif args.check_worktrees:
        errors.extend(check_no_extra_worktrees(workdir))

    if args.base:
        errors.extend(check_diff_governance(workdir, args.base))
        if not args.files:
            changed_targets = _changed_core_rxzx_targets(workdir, args.base)
            errors.extend(check_zxc_lint(workdir, changed_targets, args.zxc_bin, args.skip_zxc_lint))

    if args.check_serve:
        errors.extend(check_serve_procs())

    unref_findings: list[str] = []
    if args.report_unreferenced_json:
        unref_findings.extend(check_unreferenced_reports(args.report_unreferenced_json, workdir))
    if args.report_unreferenced_bin:
        unref_findings.extend(check_unreferenced_via_bin(args.report_unreferenced_bin, workdir))

    if unref_findings:
        if args.unreferenced_warn_only:
            for line in unref_findings:
                print(f"WARN: {line}", file=sys.stderr)
        else:
            errors.extend(unref_findings)

    if errors:
        for e in errors:
            print(f"FAIL: {e}", file=sys.stderr)
        print(f"REPO_RULES=FAIL ({len(errors)} violation(s))", file=sys.stderr)
        return 1

    print("REPO_RULES=PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
