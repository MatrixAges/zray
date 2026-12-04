#!/usr/bin/env python3
"""Run a command with hard wall-clock timeout, process-group kill, and anti-hang guardrails."""

from __future__ import annotations

import argparse
import os
import re
import shlex
import signal
import subprocess
import sys
from pathlib import Path

BANNED_DEBUGGERS = {"lldb", "gdb", "debugserver", "sample"}
SHELL_BINARIES = {"sh", "bash", "zsh", "dash", "ksh"}
DEBUGGER_IN_SHELL_RE = re.compile(r"(?:^|[;&|(\s])(?:[^\s/;]+/)?(?:lldb|gdb|debugserver|sample)(?:$|\s)")
ZIG_CACHE_O_RE = re.compile(r"(?:^|[/\s])\.zig-cache/o(?:/|$|\s)")
NODE_MODULES_RE = re.compile(r"(?:^|[/\s])node_modules(?:/|$|\s)")
ZIG_CACHE_ARGS_RE = re.compile(r"\.zig-cache/args/")


def _basename(token: str) -> str:
    return os.path.basename(token)


def _check_shell_script(script: str) -> str | None:
    if DEBUGGER_IN_SHELL_RE.search(script):
        return (
            "Blocked debugger/profiler invocation (lldb/gdb/debugserver/sample) in sandbox: "
            "macOS SIP/symbol resolution on -fstrip binaries can hang 30+ minutes. "
            "Use minimal std.debug.print breadcrumbs in ReleaseSafe or isolated zig test instead."
        )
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
    return None


def validate_command(cmd: list[str]) -> str | None:
    if not cmd:
        return "No command specified."

    exe = _basename(cmd[0])

    if exe in BANNED_DEBUGGERS:
        return (
            f"Blocked '{exe}' in sandbox: macOS SIP/symbol resolution on -fstrip binaries can hang 30+ minutes. "
            "Use minimal std.debug.print breadcrumbs in ReleaseSafe or isolated zig test instead."
        )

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

    if exe in SHELL_BINARIES:
        for idx, arg in enumerate(cmd[1:], start=1):
            if arg in {"-c", "-lc", "-ec", "-euo"} or (arg.startswith("-") and "c" in arg[1:] and not arg.startswith("--")):
                if idx + 1 < len(cmd):
                    err = _check_shell_script(cmd[idx + 1])
                    if err:
                        return err

    return None


def _kill_process_group(proc: subprocess.Popen[bytes]) -> None:
    try:
        pgid = os.getpgid(proc.pid)
    except ProcessLookupError:
        return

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


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run a command with hard timeout, process-group cleanup, and anti-hang guardrails."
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

    violation = validate_command(args.command)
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

    proc = subprocess.Popen(
        args.command,
        cwd=cwd,
        env=env,
        start_new_session=True,
    )

    def _handle_signal(signum: int, _frame: object) -> None:
        _kill_process_group(proc)
        sys.exit(128 + signum)

    prev_int = signal.signal(signal.SIGINT, _handle_signal)
    prev_term = signal.signal(signal.SIGTERM, _handle_signal)

    try:
        return proc.wait(timeout=args.timeout)
    except subprocess.TimeoutExpired:
        pgid = proc.pid
        _kill_process_group(proc)
        rendered = " ".join(shlex.quote(part) for part in args.command)
        sys.stderr.write(
            f"[run_bounded] TIMEOUT after {args.timeout:g}s (killed process group {pgid}): {rendered}\n"
        )
        return 124
    finally:
        signal.signal(signal.SIGINT, prev_int)
        signal.signal(signal.SIGTERM, prev_term)


if __name__ == "__main__":
    raise SystemExit(main())
