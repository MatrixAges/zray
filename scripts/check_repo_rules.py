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
import subprocess
import sys
from pathlib import Path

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

CORE_NO_COMMENT_PREFIXES = (
    "packages/cli/",
    "packages/compiler/",
    "packages/core/",
    "packages/genz/",
    "packages/lint/",
    "packages/pkgs/",
    "packages/std/",
)
CORE_MAX_ZX_LINES = 360

SNAKE_SRC_RE = re.compile(r"^[a-z0-9_]+(\.(d|store|gateway|entry))?\.(zig|rx|zx)$")
INLINE_TEST_RE = re.compile(r'^\s*test\s+"', re.M)

COMMIT_HEADER_RE = re.compile(
    r"^(feat|fix|refactor|docs|test|build|ci|perf|revert|chore)"
    r"(\([a-z0-9_./,-]+\))?!?: [A-Za-z0-9][^\r\n]*$"
)
WAVE_NOISE_RE = re.compile(r"\bwave\s+\d+\b", re.I)
NON_ASCII_RE = re.compile(r"[^\x00-\x7f]")

BAD_MEM_RE = re.compile(
    r"^\+.*(?:"
    r"memory\.(?:write|copyBytes|fill|selectAllocator|resetArena|releaseArena|rewindScratch|"
    r"loadAtomic|storeAtomic|fetchAdd|compareExchange|waitU32|wake|"
    r"[A-Za-z0-9_]*(?:Relaxed|Acquire|Release|Sequential))"
    r"|bytes\.loadAtomic"
    r'|<Call\b[^>]*\bfn="memory\.'
    r")",
    re.M,
)
BAD_ZIG_IMP_RE = re.compile(r'^\+.*\bfrom\s+"zig:', re.M)
STD_OPAQUE_RE = re.compile(
    r"^\+.*\b(?:mutable_opaque|loadAtomic|storeAtomic|fetchAdd|compareExchange|waitU32|wake)\b",
    re.M,
)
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
RX_STORE_TAG_RE = re.compile(r"<Store\b")
RX_CALL_FN_RE = re.compile(r'<Call\b[^>]*\bfn="([^"]+)"')
ZX_CONTRACT_RE = re.compile(r"^\s*(?:requires|ensures)\s*\(", re.M)
MD_LINK_RE = re.compile(r"\[[^\]]+\]\(([^)]+)\)")
BARREL_HEADER_SPEC_RE = re.compile(
    r'^(?:import|export)\s+(?:type\s+)?(?:\*\s+|\{[^}]*\}\s+|[A-Za-z_][A-Za-z0-9_]*\s+)from\s+"([^"\n]+)"',
    re.M,
)
RX_ATTR_STRING_RE = re.compile(r'\b(from|module|fn)\s*=\s*"([^"\n]*)"')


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
    errors: list[str] = []
    for rel in files:
        parts = Path(rel).parts
        if len(parts) >= 4 and parts[0] == "packages" and parts[2] == "src":
            if rel.endswith((".zig", ".rx", ".zx")):
                if "labels" in parts[:-1]:
                    continue
                if not SNAKE_SRC_RE.match(parts[-1]):
                    errors.append(f"non-snake_case source filename outside labels/: {rel}")
    return errors


def check_inline_zig_tests(workdir: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    for rel in files:
        if rel.startswith("packages/") and "/src/" in rel and rel.endswith(".zig"):
            txt = (workdir / rel).read_text(encoding="utf-8", errors="replace")
            if INLINE_TEST_RE.search(txt):
                errors.append(f"inline Zig test block in src/ (move to tests/): {rel}")
    return errors


def check_dzx_declaration_order(workdir: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    for rel in files:
        if not rel.endswith(".d.zx") or not rel.startswith("packages/"):
            continue
        seen_fn = False
        for i, ln in enumerate(
            (workdir / rel).read_text(encoding="utf-8", errors="replace").splitlines(), 1
        ):
            s = ln.strip()
            if s.startswith("export declare function"):
                seen_fn = True
            elif seen_fn and (s.startswith("export type ") or s.startswith("export enum ")):
                errors.append(
                    f".d.zx declares type/enum after 'export declare function': {rel}:{i}"
                )
                break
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


def check_store_contract_mixing(workdir: Path, files: list[str]) -> list[str]:
    """Flags <Store>-bearing .rx modules that directly call a sibling .zx file with requires/ensures contracts."""
    errors: list[str] = []
    for rel in files:
        if not rel.endswith(".rx") or rel.endswith((".store.rx", ".gateway.rx")) or rel.startswith("docs/"):
            continue
        rx_path = workdir / rel
        txt = rx_path.read_text(encoding="utf-8", errors="replace")
        if not RX_STORE_TAG_RE.search(txt):
            continue
        for fn_ref in RX_CALL_FN_RE.findall(txt):
            base_ref = fn_ref.lstrip("./")
            cand = rx_path.parent / (base_ref if base_ref.endswith(".zx") else f"{base_ref}.zx")
            if cand.is_file():
                zx_txt = cand.read_text(encoding="utf-8", errors="replace")
                if ZX_CONTRACT_RE.search(zx_txt):
                    errors.append(
                        f"<Store> module {rel} calls contract-bearing ZX {cand.name} "
                        f"(zxc build rejects contract verification with Store capabilities)"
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


def _locate_line_col(source: str, offset: int) -> tuple[int, int]:
    prefix = source[:offset]
    line = prefix.count("\n") + 1
    last_nl = prefix.rfind("\n")
    return line, offset - last_nl


def _scan_zx_code_comment(
    source: str, start: int = 0, stop_on_closing_brace: bool = False
) -> tuple[tuple[int, int, str] | None, int]:
    n = len(source)
    i = start
    quote = ""
    escaped = False
    in_template = False
    brace_stack: list[bool] = []
    while i < n:
        ch = source[i]
        if quote:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == quote:
                quote = ""
            i += 1
        elif in_template:
            if escaped:
                escaped = False
                i += 1
            elif ch == "\\":
                escaped = True
                i += 1
            elif ch == "`":
                in_template = False
                i += 1
            elif ch == "$" and i + 1 < n and source[i + 1] == "{":
                brace_stack.append(True)
                in_template = False
                i += 2
            else:
                i += 1
        elif ch == "/" and i + 1 < n and source[i + 1] in ("/", "*"):
            line, col = _locate_line_col(source, i)
            kind = "line" if source[i + 1] == "/" else "block"
            return (line, col, kind), i
        elif ch in ('"', "'"):
            quote = ch
            escaped = False
            i += 1
        elif ch == "`":
            in_template = True
            escaped = False
            i += 1
        elif ch == "{":
            brace_stack.append(False)
            i += 1
        elif ch == "}":
            if not brace_stack:
                if stop_on_closing_brace:
                    return None, i + 1
                i += 1
            else:
                in_template = brace_stack.pop()
                i += 1
        else:
            i += 1
    return None, n


def find_first_zx_comment(source: str) -> tuple[int, int, str] | None:
    finding, _ = _scan_zx_code_comment(source, 0, False)
    return finding


def find_first_rx_comment(source: str) -> tuple[int, int, str] | None:
    n = len(source)
    i = 0
    in_tag = False
    quote = ""
    while i < n:
        ch = source[i]
        if quote:
            if ch == quote:
                quote = ""
            i += 1
        elif in_tag:
            if ch in ('"', "'"):
                quote = ch
                i += 1
            elif ch == "{":
                finding, resume = _scan_zx_code_comment(source, i + 1, True)
                if finding is not None:
                    return finding
                i = resume
            elif ch == ">":
                in_tag = False
                i += 1
            else:
                i += 1
        elif source.startswith("<!--", i):
            line, col = _locate_line_col(source, i)
            return line, col, "html"
        elif ch == "<":
            in_tag = True
            i += 1
        elif ch == "{":
            finding, resume = _scan_zx_code_comment(source, i + 1, True)
            if finding is not None:
                return finding
            i = resume
        else:
            i += 1
    return None


def _scan_zx_byte_string(
    source: str, start: int = 0, stop_on_closing_brace: bool = False
) -> tuple[tuple[int, int] | None, int]:
    n = len(source)
    i = start
    quote = ""
    escaped = False
    in_template = False
    brace_stack: list[bool] = []
    while i < n:
        ch = source[i]
        if quote:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == quote:
                quote = ""
            i += 1
        elif in_template:
            if escaped:
                escaped = False
                i += 1
            elif ch == "\\":
                escaped = True
                i += 1
            elif ch == "`":
                in_template = False
                i += 1
            elif ch == "$" and i + 1 < n and source[i + 1] == "{":
                brace_stack.append(True)
                in_template = False
                i += 2
            else:
                i += 1
        elif ch == "b" and i + 1 < n and source[i + 1] == '"' and (
            i == 0 or not (source[i - 1].isalnum() or source[i - 1] == "_")
        ):
            return _locate_line_col(source, i), i
        elif ch in ('"', "'"):
            quote = ch
            escaped = False
            i += 1
        elif ch == "`":
            in_template = True
            escaped = False
            i += 1
        elif ch == "{":
            brace_stack.append(False)
            i += 1
        elif ch == "}":
            if not brace_stack:
                if stop_on_closing_brace:
                    return None, i + 1
                i += 1
            else:
                in_template = brace_stack.pop()
                i += 1
        else:
            i += 1
    return None, n


def find_first_zx_byte_string(source: str) -> tuple[int, int] | None:
    finding, _ = _scan_zx_byte_string(source, 0, False)
    return finding


def find_first_rx_byte_string(source: str) -> tuple[int, int] | None:
    n = len(source)
    i = 0
    in_tag = False
    quote = ""
    while i < n:
        ch = source[i]
        if quote:
            if ch == quote:
                quote = ""
            i += 1
        elif in_tag:
            if ch in ('"', "'"):
                quote = ch
                i += 1
            elif ch == "{":
                finding, resume = _scan_zx_byte_string(source, i + 1, True)
                if finding is not None:
                    return finding
                i = resume
            elif ch == ">":
                in_tag = False
                i += 1
            else:
                i += 1
        elif ch == "<":
            in_tag = True
            i += 1
        elif ch == "{":
            finding, resume = _scan_zx_byte_string(source, i + 1, True)
            if finding is not None:
                return finding
            i = resume
        else:
            i += 1
    return None


def check_core_no_byte_strings(workdir: Path, files: list[str]) -> list[str]:
    """Enforces zero retired b\"...\" literals across core ZX/D.ZX/RX packages."""
    errors: list[str] = []
    for rel in files:
        if not rel.startswith(CORE_NO_COMMENT_PREFIXES) or is_test_path(rel):
            continue
        if not rel.endswith((".zx", ".rx")):
            continue
        fp = workdir / rel
        if not fp.is_file():
            continue
        txt = fp.read_text(encoding="utf-8", errors="replace")
        finding = (
            find_first_rx_byte_string(txt)
            if rel.endswith(".rx")
            else find_first_zx_byte_string(txt)
        )
        if finding is not None:
            line, col = finding
            errors.append(
                f"{rel}:{line}:{col}: core source must not use retired b\"...\" byte string literals "
                '(use "..." with u8[] target type, explicit : u8[], or .bytes)'
            )
    return errors


def count_physical_lines(txt: str) -> int:
    if not txt:
        return 0
    trailing = 0 if txt.endswith("\n") else 1
    return txt.count("\n") + trailing


def check_core_zx_line_limit(workdir: Path, files: list[str]) -> list[str]:
    """Enforces <= 360 physical lines for non-.d.zx .zx files across core packages."""
    errors: list[str] = []
    for rel in files:
        if not rel.startswith(CORE_NO_COMMENT_PREFIXES) or is_test_path(rel):
            continue
        if not rel.endswith(".zx") or rel.endswith(".d.zx"):
            continue
        fp = workdir / rel
        if not fp.is_file():
            continue
        count = count_physical_lines(fp.read_text(encoding="utf-8", errors="replace"))
        if count > CORE_MAX_ZX_LINES:
            errors.append(
                f"{rel}: length: {count} lines exceed the {CORE_MAX_ZX_LINES}-line limit "
                "(split by responsibility; never pass --max-lines)"
            )
    return errors


def _barrel_norm_spec(raw: str) -> str:
    return raw[:-3] if len(raw) > 3 and raw.endswith(".zx") else raw


def _barrel_is_local_export(norm: str) -> bool:
    if not norm.startswith("./"):
        return False
    tail = norm[2:]
    if not tail:
        return False
    return "../" not in tail and not tail.endswith("/..") and tail != ".."


def _barrel_is_ancestor_or_equal(ancestor: Path, candidate: Path) -> bool:
    return ancestor == candidate or ancestor in candidate.parents


def _barrel_resolve_alias_roots(current_dir: Path) -> tuple[Path, Path | None]:
    for cursor in (current_dir, *current_dir.parents):
        if (cursor / "pkg.yaml").is_file():
            pkg_src = cursor / "src"
            if _barrel_is_ancestor_or_equal(pkg_src, current_dir):
                return pkg_src, cursor
            return cursor, None
    for cursor in (current_dir, *current_dir.parents):
        if cursor.name == "src":
            try:
                rel_parts = current_dir.relative_to(cursor).parts
            except ValueError:
                rel_parts = ()
            if rel_parts:
                return cursor, cursor / rel_parts[0]
            return cursor, None
    return current_dir, None


def _barrel_module_exists(base: Path) -> bool:
    return Path(f"{base}.zx").is_file() or (base / "index.zx").is_file()


def _barrel_resolve_target(current_dir: Path, norm: str) -> Path | None:
    if norm.startswith("@/"):
        primary, secondary = _barrel_resolve_alias_roots(current_dir)
        tail = norm[2:]
        cand = Path(os.path.normpath(primary / tail))
        if not _barrel_is_ancestor_or_equal(primary, cand):
            return None
        if secondary is not None and not _barrel_module_exists(cand):
            sec_cand = Path(os.path.normpath(secondary / tail))
            if _barrel_is_ancestor_or_equal(secondary, sec_cand) and _barrel_module_exists(sec_cand):
                return sec_cand
        return cand
    if norm.startswith(("./", "../")):
        return Path(os.path.normpath(current_dir / norm))
    return None


def _barrel_has_workspace_index(current_dir: Path, norm: str) -> bool:
    if norm.startswith(("./", "@/")):
        return False
    stripped = norm
    while stripped.startswith("../"):
        stripped = stripped[3:]
    if "/" not in stripped:
        return False
    pkg_name, sub_path = stripped.split("/", 1)
    if not pkg_name or not sub_path:
        return False
    for cursor in (current_dir, *current_dir.parents):
        if (cursor / "packages" / pkg_name / "src" / sub_path / "index.zx").is_file():
            return True
    return False


def _extract_zx_header_specs(source: str) -> list[tuple[int, str]]:
    specs: list[tuple[int, str]] = []
    for m in BARREL_HEADER_SPEC_RE.finditer(source):
        line = source[: m.start()].count("\n") + 1
        specs.append((line, m.group(1)))
    return specs


def check_core_barrel_rules(workdir: Path, files: list[str]) -> list[str]:
    """Enforces the 6 barrel import/export rules across core ZX/RX packages."""
    errors: list[str] = []
    for rel in files:
        if not rel.startswith(CORE_NO_COMMENT_PREFIXES) or is_test_path(rel):
            continue
        if rel.endswith(".d.zx") or not rel.endswith((".zx", ".rx")):
            continue
        fp = workdir / rel
        if not fp.is_file():
            continue
        txt = fp.read_text(encoding="utf-8", errors="replace")

        if rel.endswith(".rx"):
            in_tag = False
            quote = ""
            pos = 0
            n = len(txt)
            while pos < n:
                ch = txt[pos]
                if quote:
                    if ch == quote:
                        quote = ""
                    pos += 1
                elif in_tag:
                    m_attr = RX_ATTR_STRING_RE.match(txt, pos)
                    if m_attr:
                        val = m_attr.group(2)
                        line, col = _locate_line_col(txt, m_attr.start(2))
                        if val in (".", "./", "index", "./index") or val.startswith(("index.", "./index.")):
                            errors.append(f"{rel}:{line}:{col}: barrel-self-import")
                        elif val.endswith("/index") or "/index." in val:
                            errors.append(f"{rel}:{line}:{col}: barrel-explicit-index")
                        pos = m_attr.end()
                        continue
                    if ch in ('"', "'"):
                        quote = ch
                    elif ch == ">":
                        in_tag = False
                    pos += 1
                elif ch == "<":
                    in_tag = True
                    pos += 1
                else:
                    pos += 1
            continue

        current_dir = fp.resolve().parent
        header_specs = _extract_zx_header_specs(txt)
        is_index = fp.name == "index.zx"

        if is_index:
            local_sources: set[str] = set()
            for line, raw in header_specs:
                norm = _barrel_norm_spec(raw)
                if not _barrel_is_local_export(norm):
                    errors.append(f"{rel}:{line}: barrel-local-exports-only: {raw!r}")
                else:
                    local_sources.add(norm)
            if len(local_sources) < 2:
                errors.append(f"{rel}:1: barrel-min-sources: found {len(local_sources)} local source(s)")
            continue

        seen_targets: set[Path] = set()
        dir_counts: dict[Path, int] = {}
        for line, raw in header_specs:
            norm = _barrel_norm_spec(raw)
            if norm.startswith(("std:", "zig:", "c:")):
                continue
            if norm in (".", "./"):
                errors.append(f"{rel}:{line}: barrel-self-import: {raw!r}")
                continue
            if norm == "./index":
                if not (current_dir / "index" / "index.zx").is_file():
                    errors.append(f"{rel}:{line}: barrel-self-import: {raw!r}")
                continue
            if norm.endswith("/index"):
                tgt = _barrel_resolve_target(current_dir, norm)
                exempt = (tgt is not None and (tgt / "index.zx").is_file()) or _barrel_has_workspace_index(
                    current_dir, norm
                )
                if not exempt:
                    errors.append(f"{rel}:{line}: barrel-explicit-index: {raw!r}")
                continue

            target = _barrel_resolve_target(current_dir, norm)
            if target is None:
                continue
            is_direct_file = Path(f"{target}.zx").is_file()
            if target == current_dir and not is_direct_file:
                errors.append(f"{rel}:{line}: barrel-self-import: {raw!r}")
                continue
            target_dir = target.parent
            if _barrel_is_ancestor_or_equal(target_dir, current_dir):
                continue
            if not is_direct_file and (
                (target / "index.zx").is_file() or _barrel_has_workspace_index(current_dir, norm)
            ):
                continue
            if (target_dir / "index.zx").is_file():
                errors.append(f"{rel}:{line}: no-barrel-bypass: {raw!r}")
                continue
            if target in seen_targets:
                continue
            seen_targets.add(target)
            count = dir_counts.get(target_dir, 0) + 1
            dir_counts[target_dir] = count
            if count == 2:
                errors.append(f"{rel}:{line}: prefer-barrel-import: {raw!r}")
    return errors


def check_core_no_comments(workdir: Path, files: list[str]) -> list[str]:
    """Enforces zero comments across core ZX/D.ZX/RX packages."""
    errors: list[str] = []
    for rel in files:
        if not rel.startswith(CORE_NO_COMMENT_PREFIXES) or is_test_path(rel):
            continue
        if not rel.endswith((".zx", ".rx")):
            continue
        fp = workdir / rel
        if not fp.is_file():
            continue
        txt = fp.read_text(encoding="utf-8", errors="replace")
        finding = find_first_rx_comment(txt) if rel.endswith(".rx") else find_first_zx_comment(txt)
        if finding is not None:
            line, col, kind = finding
            errors.append(
                f"{rel}:{line}:{col}: core source must not contain {kind} comments "
                "(use self-documenting names/structure; enforced by zxc lint --no-comments)"
            )
    return errors


def check_diff_governance(workdir: Path, base: str) -> list[str]:
    errors: list[str] = []
    diff_pkg = run_git(workdir, ["diff", base, "--", "packages/"], check=False).stdout
    diff_rxzx = run_git(
        workdir, ["diff", base, "--", "packages/**/*.rx", "packages/**/*.zx"], check=False
    ).stdout
    diff_std = run_git(workdir, ["diff", base, "--", "packages/std"], check=False).stdout
    diff_genz = run_git(workdir, ["diff", base, "--", "packages/genz"], check=False).stdout
    prot_diff = run_git(workdir, ["diff", base, "--"] + list(PROTECTED_PATHS), check=False).stdout
    diff_check = run_git(workdir, ["diff", "--check"], check=False)

    if diff_check.returncode != 0:
        errors.append("git diff --check failed (whitespace/conflict markers)")
    if prot_diff.strip():
        errors.append(f"protected directory modified: {', '.join(PROTECTED_PATHS)}")
    if BAD_MEM_RE.search(diff_rxzx):
        errors.append("forbidden memory write/atomic/arena escape added in RX/ZX")
    if BAD_ZIG_IMP_RE.search(diff_rxzx):
        errors.append("forbidden 'zig:*' import added in RX/ZX")
    if STD_OPAQUE_RE.search(diff_std):
        errors.append("forbidden mutable_opaque or atomic primitive added in packages/std")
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
        prefixed = "\n".join(
            "+" + ln for ln in fp.read_text(encoding="utf-8", errors="replace").splitlines()
        )
        if rel.endswith((".rx", ".zx")):
            if BAD_MEM_RE.search(prefixed):
                errors.append(f"forbidden memory escape in new file: {rel}")
            if BAD_ZIG_IMP_RE.search(prefixed):
                errors.append(f"forbidden 'zig:*' import in new file: {rel}")
            if rel.startswith("packages/std/") and STD_OPAQUE_RE.search(prefixed):
                errors.append(f"forbidden mutable_opaque/atomic in new std file: {rel}")
        elif rel.endswith(".zig") and not is_test_path(rel):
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


def summarize_unreferenced_reports(report_paths: list[str]) -> list[str]:
    """Read ZXC_REPORT_UNREFERENCED / report_unreferenced JSON files and return warning lines."""
    return [f"WARN: {line}" for line in check_unreferenced_reports(report_paths)]


def _load_merged_unreferenced_reports(report_paths: list[str]) -> dict | None:
    import report_unreferenced

    payloads = [
        json.loads(Path(p).read_text(encoding="utf-8"))
        for p in report_paths
        if Path(p).is_file()
    ]
    if not payloads:
        return None
    if len(payloads) == 1 and "unreferenced_files" in payloads[0] and "unreferenced_exports" in payloads[0]:
        return payloads[0]
    return report_unreferenced.merge_reports(payloads)


def check_unreferenced_reports(report_paths: list[str]) -> list[str]:
    """Read report_unreferenced JSON files (raw or merged) and return finding lines."""
    import report_unreferenced

    merged = _load_merged_unreferenced_reports(report_paths)
    if merged is None:
        return []
    return report_unreferenced.format_findings(merged)


def check_unreferenced_via_bin(bin_path: str) -> list[str]:
    """Run report_unreferenced.py across workspace manifests using bin_path and return finding lines."""
    import report_unreferenced

    resolved = Path(bin_path).resolve()
    if not resolved.is_file():
        return [f"unreferenced check generator not found: {resolved}"]
    manifests = report_unreferenced.find_latest_manifests(report_unreferenced.DEFAULT_COMPILER_CACHE_O)
    if not manifests:
        return [f"no compiler manifests found under {report_unreferenced.DEFAULT_COMPILER_CACHE_O}"]
    extra: list[tuple[str, Path, Path]] = []
    cli_manifest = report_unreferenced.find_latest_package_manifest(
        report_unreferenced.DEFAULT_CLI_CACHE_O, ("arguments", "compiler_path")
    )
    if cli_manifest is not None:
        extra.append(("cli", cli_manifest, cli_manifest.parent))
    pkgs_manifest = report_unreferenced.find_latest_package_manifest(
        report_unreferenced.DEFAULT_PKGS_CACHE_O, ("version", "lock"), forbidden_dirs=("arguments",)
    )
    if pkgs_manifest is not None:
        extra.append(("pkgs", pkgs_manifest, pkgs_manifest.parent))
    payloads = report_unreferenced.collect_via_generator(
        resolved, manifests, extra, include_test_entries=("main" in manifests)
    )
    merged = report_unreferenced.merge_reports(payloads)
    return report_unreferenced.format_findings(merged)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Executable repository rules & invariants checker")
    ap.add_argument("-C", "--workdir", default=os.getcwd(), help="Repository root")
    ap.add_argument("--files", action="store_true", help="Run repo-wide static file checks")
    ap.add_argument("--base", default="", help="Run diff governance checks against git base ref")
    ap.add_argument("--check-serve", action="store_true", help="Fail if lingering zxc-bootstrap --serve or zig build/test processes are running")
    ap.add_argument("--check-worktrees", action="store_true", help="Fail if any extra git worktree exists")
    ap.add_argument("--check-commit-msg", default="", help="Validate commit message file")
    ap.add_argument("--report-unreferenced-json", nargs="*", default=[], help="Enforce zero unreferenced files/exports from JSON reports")
    ap.add_argument("--report-unreferenced-bin", default="", help="Run report_unreferenced.py with zxc-bootstrap binary and enforce zero findings")
    ap.add_argument("--unreferenced-warn-only", action="store_true", help="Emit unreferenced findings as warnings instead of failing")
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
        errors.extend(check_dzx_declaration_order(workdir, files))
        errors.extend(check_ts_conventions(workdir, files))
        errors.extend(check_user_request_log(workdir))
        errors.extend(check_user_docs_boundary(workdir, files))
        errors.extend(check_deprecated_zig_reflection(workdir, files))
        errors.extend(check_overflow_to_oom_files(workdir, files))
        errors.extend(check_compiler_source_templates(workdir, files))
        errors.extend(check_core_no_comments(workdir, files))
        errors.extend(check_core_no_byte_strings(workdir, files))
        errors.extend(check_core_zx_line_limit(workdir, files))
        errors.extend(check_core_barrel_rules(workdir, files))
        errors.extend(check_store_contract_mixing(workdir, files))
        errors.extend(check_readme_local_links(workdir))
        errors.extend(check_no_extra_worktrees(workdir))
    elif args.check_worktrees:
        errors.extend(check_no_extra_worktrees(workdir))

    if args.base:
        errors.extend(check_diff_governance(workdir, args.base))

    if args.check_serve:
        errors.extend(check_serve_procs())

    unref_findings: list[str] = []
    if args.report_unreferenced_json:
        unref_findings.extend(check_unreferenced_reports(args.report_unreferenced_json))
    if args.report_unreferenced_bin:
        unref_findings.extend(check_unreferenced_via_bin(args.report_unreferenced_bin))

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
