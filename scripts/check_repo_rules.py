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
from dataclasses import dataclass
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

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

ZIG_NON_CODE = re.compile(r"""//[^\n]*|\\\\[^\n]*|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'""")
TS_NON_CODE = re.compile(r"""//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\x60(?:\\.|[^\x60\\])*\x60""")


def strip_non_code(text: str, pattern: re.Pattern = ZIG_NON_CODE) -> str:
    """Keep line numbers and token boundaries across comments and literals."""
    return pattern.sub(lambda m: " " + "\n" * m.group().count("\n"), text)


OVERFLOW_TO_OOM_RE = re.compile(
    r"\berror\s*\.\s*(?:(?:Integer)?Overflow|TableFull)\b"
    r"(?:[^;{}=]*=>\s*(?:\{\s*)?|\s*\)\s*)(?:return\s+)?error\s*\.\s*OutOfMemory\b"
)
ZIG_RULES = {
    "commit_fn": re.compile(r"\bpub\s+fn\s+commit\s*\("),
    "op_switch": re.compile(r"\bswitch\s*\([^);{}]*\.\s*(?:operation|step|kind|action)\b"),
    "entries": re.compile(r"\.\s*path\s*=(?!=)"),
    "constCast(anyopaque)": re.compile(r"@constCast\s*\([^);]*\banyopaque\b"),
    "RawCode": re.compile(r"\bRawCode\b"),
    "Overflow -> OutOfMemory": OVERFLOW_TO_OOM_RE,
}

TS_ANY_RE = re.compile(r"(:\s*any\b|\bas\s+any\b)")
TS_VOID_CALL_RE = re.compile(r"\bvoid\s+[A-Za-z_]\w*(?:\s*\.\s*[A-Za-z_]\w*)*\s*\(")
TS_HASH_PRIVATE_RE = re.compile(r"(?:^|[;{}])\s*(?:(?:readonly|static|async)\s+)*(#[A-Za-z_])", re.M)
INTERNAL_DOC_LEAK_RE = re.compile(
    r"(packages/compiler/src/|entries\.zig|zxc-bootstrap|zig build test)"
)
STD_META_FIELDS_RE = re.compile(r"\bstd\s*\.\s*meta\s*\.\s*fields\b")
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
        code = strip_non_code(txt, TS_NON_CODE)
        lines = txt.splitlines()
        for pattern, label in (
            (TS_ANY_RE, "'any' type"),
            (TS_VOID_CALL_RE, "'void fn()' statement"),
            (TS_HASH_PRIVATE_RE, "ECMAScript #private member"),
        ):
            for match in pattern.finditer(code):
                # A method return type can be followed by another signature without a semicolon.
                if pattern is TS_VOID_CALL_RE and code[:match.start()].rstrip().endswith(":"):
                    continue
                i = code.count("\n", 0, match.end()) + 1
                if pattern is TS_ANY_RE and "lint-allow-any" in lines[i - 1]:
                    continue
                errors.append(f"TS forbidden {label}: {rel}:{i}")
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
        if rel.startswith("packages/website/content/"):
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
            if STD_META_FIELDS_RE.search(strip_non_code(txt)):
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
    added = "\n".join(line[1:] for line in diff_text.splitlines() if line.startswith("+"))
    if OVERFLOW_TO_OOM_RE.search(strip_non_code(added)):
        return ["forbidden IntegerOverflow/Overflow -> OutOfMemory mapping added in Zig"]
    return []


def check_overflow_to_oom_files(workdir: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    for rel in files:
        if not rel.startswith("packages/") or not rel.endswith(".zig") or is_test_path(rel):
            continue
        txt = (workdir / rel).read_text(encoding="utf-8", errors="replace")
        code = strip_non_code(txt)
        for match in OVERFLOW_TO_OOM_RE.finditer(code):
            i = code.count("\n", 0, match.start()) + 1
            errors.append(f"forbidden IntegerOverflow/Overflow -> OutOfMemory mapping: {rel}:{i}")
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
        if rel.endswith(".zig"):
            for match in ZIG_NON_CODE.finditer(txt):
                if not match.group().startswith("//") and COMPILER_TEMPLATE_LITERAL_RE.search(match.group()):
                    i = txt.count("\n", 0, match.start()) + 1
                    errors.append(f"forbidden compiler source-template literal: {rel}:{i}")

            if rel.startswith("packages/compiler/src/rx/analysis/"):
                code = strip_non_code(txt)
                for match in RX_ANALYSIS_PARSE_MODULE_RE.finditer(code):
                    i = code.count("\n", 0, match.start()) + 1
                    errors.append(f"forbidden parseModule call in rx/analysis: {rel}:{i}")
        else:
            for i, ln in enumerate(txt.splitlines(), 1):
                if COMPILER_TEMPLATE_LITERAL_RE.search(ln):
                    errors.append(f"forbidden compiler source-template literal: {rel}:{i}")
    return errors


@dataclass(frozen=True)
class Change:
    old: str
    path: str
    added: int
    deleted: int
    status: str


def changes_since(workdir: Path, refs: list[str]) -> list[Change]:
    """Use NUL-separated paths so renamed files and untracked directories are counted once."""
    def fields(option: str):
        result = run_git(workdir, ["diff", "-M", "-z", option, *refs, "--"])
        return iter(result.stdout.split("\0"))

    names = fields("--name-status")
    stats = fields("--numstat")
    changes = []
    for status in names:
        if not status:
            break
        old = path = next(names)
        added, deleted, _ = next(stats).split("\t", 2)
        if status.startswith("R"):
            path = next(names)
            next(stats)
            next(stats)
        if added == "-":  # Binary files have no line counts.
            added = deleted = "0"
        changes.append(Change(old, path, int(added), int(deleted), status[0]))

    if len(refs) == 1:
        untracked = run_git(workdir, ["ls-files", "--others", "--exclude-standard", "-z"])
        for path in untracked.stdout.split("\0"):
            if path and (workdir / path).is_file():
                with (workdir / path).open("rb") as source:
                    changes.append(Change(path, path, sum(1 for _ in source), 0, "?"))
    return changes


def source_at(workdir: Path, ref: str, path: str) -> str:
    if ref:
        return run_git(workdir, ["show", f"{ref}:{path}"]).stdout
    return (workdir / path).read_text(encoding="utf-8", errors="replace")


def zig_counts(path: str, text: str) -> dict[str, int]:
    code = strip_non_code(text)
    return {
        name: len(pattern.findall(code))
        for name, pattern in ZIG_RULES.items()
        if (name != "entries" or path == "packages/compiler/build/entries.zig")
        and (name != "RawCode" or path.startswith("packages/genz/"))
    }


def diff_governance(
    workdir: Path, refs: list[str], changes: list[Change], *, files_checked: bool = False
) -> tuple[list[str], dict[str, int | bool]]:
    """Compare whole source files so unchanged context participates in multiline matches."""
    errors = []
    net = dict.fromkeys(("commit_fn", "op_switch", "entries", "cg_store"), 0)
    seed_net = 0
    diff_ok = run_git(workdir, ["diff", "--check", *refs], check=False).returncode == 0
    if not diff_ok:
        errors.append("git diff --check failed (whitespace/conflict markers)")

    for change in changes:
        path = change.path
        if path.startswith("packages/") and path.endswith(".zig") and not is_test_path(path) and is_seed_zig(path):
            growth = change.added - change.deleted
            seed_net += growth
            if growth > 0:
                errors.append(f"seed file grew ({growth:+d} lines): {path}")

        counts = {}
        for sign, path, ref in (
            (-1, change.old, refs[0]),
            (1, change.path, refs[1] if len(refs) > 1 else ""),
        ):
            if (sign < 0 and change.status in ("A", "?")) or (sign > 0 and change.status == "D"):
                continue
            if not path.startswith("packages/") or is_test_path(path):
                continue
            if path.startswith(("packages/compiler/", "packages/genz/")) and path.endswith(".state.zx"):
                net["cg_store"] += sign
            if path.endswith(".zig"):
                for key, count in zig_counts(path, source_at(workdir, ref, path)).items():
                    counts[key] = counts.get(key, 0) + sign * count

        for key, delta in counts.items():
            if key in net:
                net[key] += delta
            elif delta > 0:
                errors.append(f"forbidden {key} added in Zig: {change.path}")

    for key, delta in net.items():
        if delta > 0:
            errors.append(f"net increase in {key}: {delta:+d}")

    if len(refs) == 1 and not files_checked:
        paths = [c.path for c in changes if c.status != "D"]
        errors.extend(check_compiler_source_templates(workdir, paths))
        errors.extend(check_ts_conventions(workdir, paths))

    metrics = {f"{key}_net": value for key, value in net.items()}
    return errors, dict(metrics, seed_zig_net=seed_net, diff_check_ok=diff_ok)


def check_diff_governance(workdir: Path, base: str) -> list[str]:
    errors, _ = diff_governance(workdir, [base], changes_since(workdir, [base]))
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
        return ["could not list git worktrees"]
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
        return ["could not check lingering build/serve processes"]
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
    err_lines = [ln for ln in raw_lines if not ln.startswith(("warning[", "hint[", "hint:"))]
    return err_lines or raw_lines or [f"zxc lint failed (exit {res.returncode})"]


def changed_core_rxzx_targets(workdir: Path, changes: list[Change]) -> list[str]:
    candidates = {c.path for c in changes if c.status != "D"}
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


def check_unreferenced(report_paths: list[str], bin_path: str, workdir: Path) -> list[str]:
    existing = [str(Path(p).resolve()) for p in report_paths if Path(p).is_file()]
    if bin_path:
        resolved = Path(bin_path).resolve()
        if not resolved.is_file():
            return [f"unreferenced check generator not found: {resolved}"]
        cmd = [str(resolved), "--report-unreferenced", "--workspace"]
    elif existing:
        zxc_bin = _resolve_zxc_bin(workdir)
        if not zxc_bin:
            return ["unreferenced check binary not found (expected packages/cli/zig-out/bin/zxc or ZXC_BIN)"]
        cmd = [zxc_bin, "report-unreferenced"]
    else:
        return []

    if existing:
        cmd.extend(["--reports", *existing])
    return _run_native_unreferenced([*cmd, "--fail-on-findings"], workdir, timeout=300 if bin_path else 180)


def check_unreferenced_reports(report_paths: list[str], workdir: Path = REPO_ROOT) -> list[str]:
    return check_unreferenced(report_paths, "", workdir)


def check_unreferenced_via_bin(bin_path: str, workdir: Path = REPO_ROOT) -> list[str]:
    return check_unreferenced([], bin_path, workdir)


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
        changes = changes_since(workdir, [args.base])
        violations, _ = diff_governance(workdir, [args.base], changes, files_checked=args.files)
        errors.extend(violations)
        if not args.files:
            changed_targets = changed_core_rxzx_targets(workdir, changes)
            errors.extend(check_zxc_lint(workdir, changed_targets, args.zxc_bin, args.skip_zxc_lint))

    if args.check_serve:
        errors.extend(check_serve_procs())

    unref_findings = check_unreferenced(args.report_unreferenced_json, args.report_unreferenced_bin, workdir)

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
