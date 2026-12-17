#!/usr/bin/env python3
"""Run a command with hard wall-clock timeout, process-group kill, build serialization, and OOM guardrails."""

from __future__ import annotations

import argparse
import fcntl
import os
import platform
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import TextIO

BANNED_DEBUGGERS = {"lldb", "gdb", "debugserver", "sample"}
SHELL_BINARIES = {"sh", "bash", "zsh", "dash", "ksh"}
DEBUGGER_IN_SHELL_RE = re.compile(r"(?:^|[;&|(\s])(?:[^\s/;]+/)?(?:lldb|gdb|debugserver|sample)(?:$|\s)")
GIT_WORKTREE_ADD_RE = re.compile(
    r"(?:^|[;&|(\s])(?:[^\s/;]+/)?git(?:\s+(?:-[Cc]\s+\S+|--[a-z-]+(?:=\S+)?))*\s+worktree\s+add(?:$|\s)"
)
ZIG_CACHE_O_RE = re.compile(r"(?:^|[/\s])\.zig-cache/o(?:/|$|\s)")
NODE_MODULES_RE = re.compile(r"(?:^|[/\s])node_modules(?:/|$|\s)")
ZIG_CACHE_ARGS_RE = re.compile(r"\.zig-cache/args/")
BUILD_LOCK_IN_SHELL_RE = re.compile(
    r"(?:^|[;&|(\s])(?:[^\s/;]+/)?(?:"
    r"zig\s+(?:build|test|build-obj|build-exe|build-lib)"
    r"|zxc-bootstrap"
    r"|zxc\s+build"
    r"|(?:python3?\s+(?:[^\s;&|]+/)?)?(?:smoke_stage1|verify_tier1)\.py"
    r")(?:$|\s)"
)
GIT_OPTS_WITH_ARG = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env"}
HEAVY_ZIG_SUBCOMMANDS = {"build", "test", "build-obj", "build-exe", "build-lib"}
HEAVY_BUILD_SCRIPTS = {"smoke_stage1.py", "verify_tier1.py"}

WORKTREE_BLOCK_MSG = (
    "Blocked 'git worktree add': creating Git worktrees is forbidden in this repository "
    "(causes duplicate .zig-cache and memory exhaustion). Work directly in the shared workspace "
    "with disjoint file ownership."
)


def _basename(token: str) -> str:
    return os.path.basename(token)


def _iter_shell_scripts(cmd: list[str]) -> list[str]:
    scripts: list[str] = []
    if not cmd or _basename(cmd[0]) not in SHELL_BINARIES:
        return scripts
    for idx, arg in enumerate(cmd[1:], start=1):
        if arg in {"-c", "-lc", "-ec", "-euo"} or (
            arg.startswith("-") and "c" in arg[1:] and not arg.startswith("--")
        ):
            if idx + 1 < len(cmd):
                scripts.append(cmd[idx + 1])
    return scripts


def _is_darwin_arm64() -> bool:
    return platform.system() == "Darwin" and platform.machine().lower() in {"arm64", "aarch64"}


def _extract_zig_target(args: list[str]) -> str | None:
    idx = 0
    while idx < len(args):
        tok = args[idx]
        if tok in {"-target", "--target"}:
            return args[idx + 1] if idx + 1 < len(args) else ""
        if tok.startswith("-target="):
            return tok.split("=", 1)[1]
        if tok.startswith("--target="):
            return tok.split("=", 1)[1]
        idx += 1
    return None


def _is_host_darwin_arm64_target(target: str | None) -> bool:
    if target is None:
        return True
    norm = target.strip().lower()
    if not norm or norm == "native" or norm.startswith("native-"):
        return True
    parts = norm.split("-")
    arch = parts[0]
    if arch not in {"arm64", "aarch64"}:
        return False
    if len(parts) == 1:
        return True
    os_part = parts[1]
    return os_part.startswith("macos") or os_part.startswith("darwin")


def _check_darwin_arm64_no_llvm_direct(
    cmd: list[str],
    *,
    max_rss_mb: float,
    timeout: float,
    allow_no_llvm_host: bool,
) -> str | None:
    if allow_no_llvm_host or not _is_darwin_arm64():
        return None
    if not cmd or _basename(cmd[0]) != "zig" or len(cmd) < 2:
        return None
    subcmd = cmd[1]
    rest = cmd[2:]
    if "-fno-llvm" not in rest:
        return None
    if not _is_host_darwin_arm64_target(_extract_zig_target(rest)):
        return None
    if subcmd == "test":
        return (
            "Blocked host 'zig test -fno-llvm' on Apple Silicon macOS: "
            "Zig 0.17.1 self-hosted aarch64 Mach-O test linking can exhaust 60+ GB RAM/swap. "
            "Use 'zig build-obj -fno-llvm', cross-target '-target x86_64-linux', "
            "or pass '--allow-no-llvm-host' with strict '--max-rss-mb'."
        )
    if subcmd in {"build-exe", "run"}:
        if 0 < max_rss_mb <= 2048.0 and timeout <= 30.0:
            return None
        return (
            f"Blocked unbounded host 'zig {subcmd} -fno-llvm' on Apple Silicon macOS: "
            "requires strict bounds ('--timeout <= 30 --max-rss-mb <= 2048'), "
            "a cross-target, or explicit '--allow-no-llvm-host'."
        )
    return None


def _check_darwin_arm64_no_llvm_shell(
    script: str,
    *,
    max_rss_mb: float,
    timeout: float,
    allow_no_llvm_host: bool,
) -> str | None:
    if allow_no_llvm_host or not _is_darwin_arm64():
        return None
    for raw_seg in re.split(r"[;\n|]+|&&", script):
        seg = raw_seg.strip()
        if not seg:
            continue
        try:
            tokens = shlex.split(seg)
        except ValueError:
            tokens = seg.split()
        idx = 0
        matched_token = False
        while idx < len(tokens):
            tok = tokens[idx]
            if idx == 0 and ("=" in tok and not tok.startswith("-")):
                idx += 1
                continue
            if _basename(tok) == "env":
                idx += 1
                continue
            if _basename(tok) == "zig":
                matched_token = True
                err = _check_darwin_arm64_no_llvm_direct(
                    tokens[idx:],
                    max_rss_mb=max_rss_mb,
                    timeout=timeout,
                    allow_no_llvm_host=allow_no_llvm_host,
                )
                if err:
                    return err
                break
            break
        if not matched_token:
            m = re.search(r"(?:^|\s)(?:[^\s/;]+/)?zig\s+(test|build-exe|run)\b", seg)
            if m and re.search(r"(?:^|\s)-fno-llvm(?:\s|$)", seg):
                subcmd = m.group(1)
                if subcmd == "test":
                    return (
                        "Blocked host 'zig test -fno-llvm' on Apple Silicon macOS: "
                        "Zig 0.17.1 self-hosted aarch64 Mach-O test linking can exhaust 60+ GB RAM/swap. "
                        "Use 'zig build-obj -fno-llvm', cross-target '-target x86_64-linux', "
                        "or pass '--allow-no-llvm-host' with strict '--max-rss-mb'."
                    )
                if not (0 < max_rss_mb <= 2048.0 and timeout <= 30.0):
                    return (
                        f"Blocked unbounded host 'zig {subcmd} -fno-llvm' on Apple Silicon macOS: "
                        "requires strict bounds ('--timeout <= 30 --max-rss-mb <= 2048'), "
                        "a cross-target, or explicit '--allow-no-llvm-host'."
                    )
    return None


def _is_git_worktree_add(cmd: list[str]) -> bool:
    if not cmd or _basename(cmd[0]) != "git":
        return False
    idx = 1
    while idx < len(cmd):
        tok = cmd[idx]
        if tok in GIT_OPTS_WITH_ARG:
            idx += 2
            continue
        if tok.startswith("--") and "=" in tok:
            idx += 1
            continue
        if tok.startswith("-"):
            idx += 1
            continue
        if tok == "worktree":
            return idx + 1 < len(cmd) and cmd[idx + 1] == "add"
        return False
    return False


def _needs_build_lock(cmd: list[str]) -> bool:
    if not cmd:
        return False
    exe = _basename(cmd[0])
    if exe == "zig" and len(cmd) >= 2 and cmd[1] in HEAVY_ZIG_SUBCOMMANDS:
        return True
    if exe == "zxc-bootstrap":
        return True
    if exe == "zxc" and len(cmd) >= 2 and cmd[1] == "build":
        return True
    if exe in HEAVY_BUILD_SCRIPTS:
        return True
    if exe.startswith("python"):
        for arg in cmd[1:]:
            if arg.startswith("-"):
                continue
            if _basename(arg) in HEAVY_BUILD_SCRIPTS:
                return True
            break
    for script in _iter_shell_scripts(cmd):
        if BUILD_LOCK_IN_SHELL_RE.search(script):
            return True
    return False


def _check_shell_script(
    script: str,
    *,
    max_rss_mb: float = 8192.0,
    timeout: float = 300.0,
    allow_no_llvm_host: bool = False,
) -> str | None:
    if DEBUGGER_IN_SHELL_RE.search(script):
        return (
            "Blocked debugger/profiler invocation (lldb/gdb/debugserver/sample) in sandbox: "
            "macOS SIP/symbol resolution on -fstrip binaries can hang 30+ minutes. "
            "Use minimal std.debug.print breadcrumbs in ReleaseSafe or isolated zig test instead."
        )
    if GIT_WORKTREE_ADD_RE.search(script):
        return WORKTREE_BLOCK_MSG
    if ZIG_CACHE_ARGS_RE.search(script) and "--listen=-" in script:
        return (
            "Blocked direct execution of .zig-cache/args/* with --listen=-: "
            "Zig build server protocol hangs without a parent runner."
        )
    if re.search(r"(?:^|[;&|(\s])find\s+", script):
        if (ZIG_CACHE_O_RE.search(script) or NODE_MODULES_RE.search(script)) and "-maxdepth" not in script:
            return (
                "Blocked un-pruned find targeting .zig-cache/o or node_modules: "
                "use git ls-files, rg, targeted paths, or explicit -maxdepth."
            )
    err = _check_darwin_arm64_no_llvm_shell(
        script,
        max_rss_mb=max_rss_mb,
        timeout=timeout,
        allow_no_llvm_host=allow_no_llvm_host,
    )
    if err:
        return err
    return None


def validate_command(
    cmd: list[str],
    *,
    max_rss_mb: float = 8192.0,
    timeout: float = 300.0,
    allow_no_llvm_host: bool = False,
) -> str | None:
    if not cmd:
        return "No command specified."

    exe = _basename(cmd[0])

    if exe in BANNED_DEBUGGERS:
        return (
            f"Blocked '{exe}' in sandbox: macOS SIP/symbol resolution on -fstrip binaries can hang 30+ minutes. "
            "Use minimal std.debug.print breadcrumbs in ReleaseSafe or isolated zig test instead."
        )

    if _is_git_worktree_add(cmd):
        return WORKTREE_BLOCK_MSG

    if any(ZIG_CACHE_ARGS_RE.search(arg) for arg in cmd) and "--listen=-" in cmd:
        return (
            "Blocked direct execution of .zig-cache/args/* with --listen=-: "
            "Zig build server protocol hangs without a parent runner."
        )

    if exe == "find":
        has_maxdepth = "-maxdepth" in cmd
        targets_cache = any(ZIG_CACHE_O_RE.search(arg) or NODE_MODULES_RE.search(arg) for arg in cmd[1:])
        if targets_cache and not has_maxdepth:
            return (
                "Blocked un-pruned 'find' targeting .zig-cache/o or node_modules: "
                "use git ls-files, rg, targeted paths, or explicit -maxdepth."
            )

    err = _check_darwin_arm64_no_llvm_direct(
        cmd,
        max_rss_mb=max_rss_mb,
        timeout=timeout,
        allow_no_llvm_host=allow_no_llvm_host,
    )
    if err:
        return err

    for script in _iter_shell_scripts(cmd):
        err = _check_shell_script(
            script,
            max_rss_mb=max_rss_mb,
            timeout=timeout,
            allow_no_llvm_host=allow_no_llvm_host,
        )
        if err:
            return err

    return None


def _pgid_rss_kb(pgid: int) -> int:
    try:
        out = subprocess.check_output(
            ["ps", "-axo", "pgid=,rss="],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=5,
        )
    except Exception:
        return 0
    total = 0
    for line in out.splitlines():
        parts = line.split()
        if len(parts) != 2:
            continue
        try:
            if int(parts[0]) == pgid:
                total += int(parts[1])
        except ValueError:
            continue
    return total


def _parse_darwin_swap_used_mb(raw: str) -> float | None:
    match = re.search(r"\bused\s*=\s*([0-9]+(?:\.[0-9]+)?)\s*([KMGTPE]?)(?:B)?\b", raw, re.IGNORECASE)
    if not match:
        return None
    value = float(match.group(1))
    unit = match.group(2).upper()
    scale = {
        "": 1.0,
        "M": 1.0,
        "K": 1.0 / 1024.0,
        "G": 1024.0,
        "T": 1024.0 * 1024.0,
        "P": 1024.0 * 1024.0 * 1024.0,
    }.get(unit)
    if scale is None:
        return None
    return value * scale


def _darwin_swap_used_mb() -> float | None:
    if platform.system() != "Darwin":
        return None
    try:
        out = subprocess.check_output(
            ["sysctl", "-n", "vm.swapusage"],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=2,
        )
    except Exception:
        return None
    return _parse_darwin_swap_used_mb(out)


def _evaluate_memory_guard(
    *,
    pgid: int,
    rss_mb: float,
    max_rss_mb: float,
    baseline_swap_mb: float | None,
    current_swap_mb: float | None,
    max_swap_growth_mb: float,
) -> str | None:
    if max_rss_mb > 0 and rss_mb > max_rss_mb:
        return f"process group {pgid} exceeded max RSS {max_rss_mb:g} MB (observed {rss_mb:.1f} MB)"
    if max_swap_growth_mb > 0 and baseline_swap_mb is not None and current_swap_mb is not None:
        growth_mb = current_swap_mb - baseline_swap_mb
        min_pgid_rss_mb = min(256.0, max(16.0, max_swap_growth_mb / 8.0))
        if growth_mb > max_swap_growth_mb and rss_mb >= min_pgid_rss_mb:
            return (
                f"system swap grew by {growth_mb:.1f} MB "
                f"(limit {max_swap_growth_mb:g} MB; swap {baseline_swap_mb:.1f} -> {current_swap_mb:.1f} MB, "
                f"pgid RSS {rss_mb:.1f} MB)"
            )
    return None


def _kill_process_group(proc: subprocess.Popen[bytes], *, immediate: bool = False) -> None:
    try:
        pgid = os.getpgid(proc.pid)
    except ProcessLookupError:
        return

    if not immediate:
        try:
            os.killpg(pgid, signal.SIGTERM)
        except ProcessLookupError:
            return

        try:
            proc.wait(timeout=3.0)
            return
        except subprocess.TimeoutExpired:
            pass

    try:
        os.killpg(pgid, signal.SIGKILL)
    except ProcessLookupError:
        return

    try:
        proc.wait(timeout=2.0)
    except subprocess.TimeoutExpired:
        pass


def _acquire_build_lock(lock_path: str, lock_timeout: float) -> TextIO | None:
    lock_file = Path(lock_path)
    lock_file.parent.mkdir(parents=True, exist_ok=True)
    fh = lock_file.open("a+", encoding="utf-8")
    deadline = time.monotonic() + lock_timeout
    announced = False
    while True:
        try:
            fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            return fh
        except BlockingIOError:
            if not announced:
                sys.stderr.write(f"[run_bounded] Waiting for global build lock: {lock_path}\n")
                sys.stderr.flush()
                announced = True
            if time.monotonic() >= deadline:
                fh.close()
                return None
            time.sleep(0.2)


def _default_max_rss_mb() -> float:
    raw = os.environ.get("ZXC_MAX_RSS_MB", "8192").strip()
    try:
        return float(raw)
    except ValueError:
        return 8192.0


def _default_max_swap_growth_mb() -> float:
    raw = os.environ.get("ZXC_MAX_SWAP_GROWTH_MB", "2048").strip()
    try:
        return float(raw)
    except ValueError:
        return 2048.0


def parse_args(argv: list[str]) -> argparse.Namespace:
    default_lock = os.environ.get(
        "ZXC_BUILD_LOCK_FILE",
        os.path.join(tempfile.gettempdir(), "zxc-zig-build.lock"),
    )
    parser = argparse.ArgumentParser(
        description="Run a command with hard timeout, process-group cleanup, build serialization, and OOM guardrails."
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=300.0,
        help="Hard wall-clock timeout in seconds (default: 300).",
    )
    parser.add_argument(
        "--cwd",
        default="",
        help="Optional working directory for the child command.",
    )
    parser.add_argument(
        "--allow-resident",
        action="store_true",
        help="Do not force ZXC_RESIDENT_GENERATOR=0 in the child environment.",
    )
    parser.add_argument(
        "--lock-file",
        default=default_lock,
        help=f"Global build mutex lock file path (default: {default_lock}).",
    )
    parser.add_argument(
        "--no-lock",
        action="store_true",
        help="Disable global build mutex lock even for heavy zig/zxc build commands.",
    )
    parser.add_argument(
        "--force-lock",
        action="store_true",
        help="Acquire global build mutex lock even for non-build commands.",
    )
    parser.add_argument(
        "--lock-timeout",
        type=float,
        default=0.0,
        help="Max seconds to wait for the global build lock (default: max(timeout, 600)).",
    )
    parser.add_argument(
        "--max-rss-mb",
        type=float,
        default=_default_max_rss_mb(),
        help="Kill child process group if total RSS exceeds this limit in MB (default: 8192; 0 disables).",
    )
    parser.add_argument(
        "--max-swap-growth-mb",
        type=float,
        default=_default_max_swap_growth_mb(),
        help="Kill child process group on macOS if system swap grows by more than this MB while running (default: 2048; 0 disables).",
    )
    parser.add_argument(
        "--allow-no-llvm-host",
        action="store_true",
        help="Allow Apple Silicon host zig test/build-exe/run -fno-llvm commands (normally blocked due to Zig 0.17.1 OOM/swap bug).",
    )
    parser.add_argument(
        "command",
        nargs=argparse.REMAINDER,
        help="Command to execute (prefix with --).",
    )
    ns = parser.parse_args(argv)
    if ns.command and ns.command[0] == "--":
        ns.command = ns.command[1:]
    return ns


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)

    if args.timeout <= 0:
        sys.stderr.write("[run_bounded] ERROR: --timeout must be > 0\n")
        return 2
    if args.max_rss_mb < 0:
        sys.stderr.write("[run_bounded] ERROR: --max-rss-mb must be >= 0\n")
        return 2
    if args.max_swap_growth_mb < 0:
        sys.stderr.write("[run_bounded] ERROR: --max-swap-growth-mb must be >= 0\n")
        return 2

    violation = validate_command(
        args.command,
        max_rss_mb=args.max_rss_mb,
        timeout=args.timeout,
        allow_no_llvm_host=args.allow_no_llvm_host,
    )
    if violation:
        sys.stderr.write(f"[run_bounded] BLOCKED: {violation}\n")
        return 2

    env = os.environ.copy()
    if not args.allow_resident:
        env["ZXC_RESIDENT_GENERATOR"] = "0"

    cwd: str | None = None
    if args.cwd:
        cwd_path = Path(args.cwd).resolve()
        if not cwd_path.is_dir():
            sys.stderr.write(f"[run_bounded] ERROR: --cwd does not exist: {args.cwd}\n")
            return 2
        cwd = str(cwd_path)

    lock_fh: TextIO | None = None
    lock_path = str(Path(args.lock_file).resolve())
    should_lock = (not args.no_lock) and (args.force_lock or _needs_build_lock(args.command))
    already_held = (
        os.environ.get("ZXC_BUILD_LOCK_HELD") == "1"
        and os.environ.get("ZXC_BUILD_LOCK_PATH") == lock_path
    )

    if should_lock and not already_held:
        lock_timeout = args.lock_timeout if args.lock_timeout > 0 else max(args.timeout, 600.0)
        lock_fh = _acquire_build_lock(lock_path, lock_timeout)
        if lock_fh is None:
            sys.stderr.write(
                f"[run_bounded] TIMEOUT waiting {lock_timeout:g}s for global build lock: {lock_path}\n"
            )
            return 124
        env["ZXC_BUILD_LOCK_HELD"] = "1"
        env["ZXC_BUILD_LOCK_PATH"] = lock_path

    rendered = " ".join(shlex.quote(part) for part in args.command)
    stop_event = threading.Event()
    oom_state: dict[str, str | None] = {"reason": None}
    watchdog_thread: threading.Thread | None = None
    baseline_swap_mb = _darwin_swap_used_mb() if args.max_swap_growth_mb > 0 else None

    try:
        proc = subprocess.Popen(
            args.command,
            cwd=cwd,
            env=env,
            start_new_session=True,
        )

        def _handle_signal(signum: int, _frame: object) -> None:
            stop_event.set()
            _kill_process_group(proc)
            sys.exit(128 + signum)

        prev_int = signal.signal(signal.SIGINT, _handle_signal)
        prev_term = signal.signal(signal.SIGTERM, _handle_signal)
        prev_hup = signal.signal(signal.SIGHUP, _handle_signal)

        if args.max_rss_mb > 0 or args.max_swap_growth_mb > 0:
            poll_interval = 0.2 if (0 < args.max_rss_mb <= 256.0) else 0.25
            pgid = proc.pid

            def _watch_memory() -> None:
                while not stop_event.wait(poll_interval):
                    if proc.poll() is not None:
                        return
                    rss_mb = _pgid_rss_kb(pgid) / 1024.0
                    current_swap_mb = _darwin_swap_used_mb() if baseline_swap_mb is not None else None
                    reason = _evaluate_memory_guard(
                        pgid=pgid,
                        rss_mb=rss_mb,
                        max_rss_mb=args.max_rss_mb,
                        baseline_swap_mb=baseline_swap_mb,
                        current_swap_mb=current_swap_mb,
                        max_swap_growth_mb=args.max_swap_growth_mb,
                    )
                    if reason is not None:
                        oom_state["reason"] = reason
                        _kill_process_group(proc, immediate=True)
                        return

            watchdog_thread = threading.Thread(target=_watch_memory, name="memory-watchdog", daemon=True)
            watchdog_thread.start()

        try:
            rc = proc.wait(timeout=args.timeout)
            if oom_state["reason"] is not None:
                sys.stderr.write(
                    f"[run_bounded] OOM_GUARD: {oom_state['reason']}; "
                    f"killed process group: {rendered}\n"
                )
                return 137
            return rc
        except subprocess.TimeoutExpired:
            pgid = proc.pid
            stop_event.set()
            _kill_process_group(proc)
            if oom_state["reason"] is not None:
                sys.stderr.write(
                    f"[run_bounded] OOM_GUARD: {oom_state['reason']}; "
                    f"killed process group: {rendered}\n"
                )
                return 137
            sys.stderr.write(
                f"[run_bounded] TIMEOUT after {args.timeout:g}s (killed process group {pgid}): {rendered}\n"
            )
            return 124
        finally:
            stop_event.set()
            if watchdog_thread is not None:
                watchdog_thread.join(timeout=1.0)
            signal.signal(signal.SIGINT, prev_int)
            signal.signal(signal.SIGTERM, prev_term)
            signal.signal(signal.SIGHUP, prev_hup)
    finally:
        if lock_fh is not None:
            try:
                fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)
            except OSError:
                pass
            lock_fh.close()


if __name__ == "__main__":
    raise SystemExit(main())
