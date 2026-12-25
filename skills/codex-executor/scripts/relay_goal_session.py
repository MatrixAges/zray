#!/usr/bin/env python3
"""
Automatic /goal session relay after every committed & pushed bootstrap wave (1 wave per session).

Calls Antigravity's local ConversationService (`CreateConversation` + `GetConversation`)
to launch a fresh `/goal` session in the same project once the current session finishes
its wave, handing off context via a fixed Markdown handoff doc (`docs/自举执行计划/HANDOFF.md`)
instead of bloated inline relay prompts.

Safety gates enforced before creating the relay session:
  1. Git working tree is clean (no uncommitted/untracked changes) and HEAD is pushed
     (unless --allow-dirty / --allow-unpushed is passed for testing).
  2. Handoff Markdown doc exists in workdir (default: docs/自举执行计划/HANDOFF.md).
  3. Zero active Codex executor slots (`run_codex.sh --list-active --json`) and zero
     `zxc-bootstrap --serve` processes.
  4. Idempotency lock keyed by `ANTIGRAVITY_CONVERSATION_ID` so the same session cannot
     accidentally spawn duplicate concurrent relay sessions.

Usage:
  python3 skills/codex-executor/scripts/relay_goal_session.py
"""

import argparse
import datetime
import fcntl
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path


SCRIPT_DIR = Path(__file__).resolve().parent
RUN_CODEX_SH = SCRIPT_DIR / "run_codex.sh"
RELAY_STATE_PATH = Path(
    os.environ.get(
        "CODEX_EXECUTOR_RELAYS_FILE",
        os.path.expanduser("~/.cache/codex-executor/relays.json"),
    )
)


def run_cmd(cmd: list[str], cwd: str, check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(
        cmd,
        cwd=cwd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
        timeout=60,
        check=check,
    )


def preflight_git(workdir: str, allow_dirty: bool, allow_unpushed: bool) -> tuple[str, str, str]:
    wt_proc = run_cmd(["git", "worktree", "list", "--porcelain"], cwd=workdir, check=False)
    if wt_proc.returncode == 0:
        wts = [
            ln[len("worktree ") :].strip()
            for ln in wt_proc.stdout.splitlines()
            if ln.startswith("worktree ")
        ]
        if len(wts) > 1:
            extra = wts[1:]
            raise RuntimeError(
                f"Found {len(extra)} forbidden extra git worktree(s): {', '.join(extra)}. "
                "Remove all worktrees before relaying."
            )

    st = run_cmd(["git", "status", "--porcelain"], cwd=workdir).stdout.strip()
    if st and not allow_dirty:
        lines = st.splitlines()
        preview = "; ".join(lines[:5])
        raise RuntimeError(f"Working tree is not clean ({len(lines)} paths): {preview}")

    branch = run_cmd(["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd=workdir).stdout.strip()
    head_sha = run_cmd(["git", "rev-parse", "--short=9", "HEAD"], cwd=workdir).stdout.strip()
    head_subject = run_cmd(["git", "log", "-1", "--pretty=%s"], cwd=workdir).stdout.strip()

    if not allow_unpushed:
        ahead_proc = run_cmd(["git", "rev-list", "--count", "@{u}..HEAD"], cwd=workdir, check=False)
        if ahead_proc.returncode == 0:
            ahead = int(ahead_proc.stdout.strip() or "0")
            if ahead > 0:
                raise RuntimeError(f"Branch '{branch}' has {ahead} unpushed commit(s). Push before relaying.")
    return branch, head_sha, head_subject


def _find_matching_processes() -> list[tuple[str, str]]:
    proc_ps = subprocess.run(
        ["ps", "-eo", "pid=,args="],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=15,
    )
    if proc_ps.returncode != 0:
        return []
    hits: list[tuple[str, str]] = []
    for raw in proc_ps.stdout.splitlines():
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
            hits.append(("zxc-bootstrap --serve", pid))
        elif exe == "partition-objects":
            hits.append(("partition-objects", pid))
        elif exe == "zig" and len(tokens) > 1 and tokens[1] in (
            "build",
            "test",
            "build-obj",
            "build-exe",
            "build-lib",
        ):
            hits.append(("zig build/test", pid))
    return hits


def preflight_executors(workdir: str) -> None:
    proc = run_cmd(["bash", str(RUN_CODEX_SH), "--list-active", "--json"], cwd=workdir, check=False)
    if proc.returncode == 0 and proc.stdout.strip():
        try:
            data = json.loads(proc.stdout)
            active = data.get("active") or []
            if active:
                topics = [f"slot-{a.get('slot')}:{a.get('topic') or '-'}" for a in active]
                raise RuntimeError(f"Active Codex executor(s) still running: {', '.join(topics)}")
        except json.JSONDecodeError:
            pass

    by_label: dict[str, list[str]] = {}
    for label, pid in _find_matching_processes():
        by_label.setdefault(label, []).append(pid)
    for label in ("zxc-bootstrap --serve", "partition-objects", "zig build/test"):
        pids = by_label.get(label)
        if pids:
            raise RuntimeError(f"Found {len(pids)} lingering {label} process(es): {', '.join(pids)}")


def call_conversation_service(ls_addr: str, csrf: str, method: str, payload: dict) -> dict:
    url = f"http://{ls_addr}/product.v1.ConversationService/{method}"
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        method="POST",
        headers={
            "Content-Type": "application/json",
            "Connect-Protocol-Version": "1",
            "x-antigravity-csrf-token": csrf,
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            return json.loads(raw) if raw.strip() else {}
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"ConversationService/{method} HTTP {exc.code}: {err_body}") from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(f"ConversationService/{method} failed: {exc}") from exc


DEFAULT_HANDOFF_DOC = "docs/自举执行计划/HANDOFF.md"


def build_relay_prompt(
    head_sha: str,
    branch: str,
    handoff_doc: str,
) -> str:
    return "\n".join([
        "/goal 继续自举，直到完成",
        "",
        (
            f"按 `AGENTS.md`、`{handoff_doc}` 及任务清单 `docs/todos_self_hosted.md`（基线 `{branch}@{head_sha}`）执行单一聚焦波次："
            "按前置条件选取 1–2 条正交轨道（高危 ABI/性能波严控 1 条聚焦轨道且绝不与新功能/无关重构混做）；涉及 ABI/布局/内存/Facade 改造必须先用 1 个最小代表性切片试点并立即跑 `smoke_stage1.py` 实测 RSS/wall/bin 净收益后再扩面，严禁先全量改 100+ 文件再事后救火；"
            "保持 `CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=default` 并按 `skills/codex-executor/ORCHESTRATOR.md` 使用 `run_codex.sh` 调度 Codex 执行者（worker 默认 `gpt-6.3-astra` `high` + `default` 档，已移除 Codex research，深度研究由主控负责，最多 `CODEX_CONCURRENT=6` 并发且 `--owns` 互斥，worker 禁 `zig build`，严禁调用 `swarm`）；"
            "所有构建与测试必须带 `-Dgenerated-partitions=4`，严禁调宽 `scripts/smoke_stage1.py` 默认红线（`<=12s wall` + RSS 历史曲线防爬坡监控，已废除 `1200MB` 固定上限）或使用 `--allow-perf-regression`/`--skip-rss-curve` 带病合入/刷引导器；"
            "常规波走 Tier 1 快验（3–5 分钟，未改生成 ABI 时下游复用固定 `stage0` 缓存），严禁连续多波跑清缓存 3 阶段 Tier 2 全编；"
            "遇不合理项先修订 Todo 再实行，验收通过后勾选 `[x]`；目标 45–60 分钟，硬上限 120 分钟、4 次压缩或 1200 步。"
            "若触及上限时核心门禁仍未达标，严禁超时滞留循环救火或带病提交源码，立即确认零活跃 Codex 槽位（`run_codex.sh --list-active`）、清 `[PROBE]`、导存 `.zig-cache/verification-tmp/` 补丁后干净还原未达标源码并在 `HANDOFF.md` 拆小最小试点后止损停机。"
            f"正常验收通过、更新 `{handoff_doc}` 并全量提交推送后，运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 交棒并立即停止。"
        ),
    ])


def load_relay_state() -> dict:
    if not RELAY_STATE_PATH.is_file():
        return {"relays": {}}
    try:
        data = json.loads(RELAY_STATE_PATH.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {"relays": {}}
    except Exception:
        return {"relays": {}}


def save_relay_state(data: dict) -> None:
    RELAY_STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    tmp = RELAY_STATE_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(tmp, RELAY_STATE_PATH)


def main() -> int:
    ap = argparse.ArgumentParser(description="Relay unattended /goal bootstrap work to a fresh session after each wave commit via HANDOFF.md.")
    ap.add_argument("-C", "--workdir", default=os.getcwd(), help="Repository directory")
    ap.add_argument("--handoff", default=DEFAULT_HANDOFF_DOC, help=f"Relative path to handoff Markdown doc (default: {DEFAULT_HANDOFF_DOC})")
    ap.add_argument("--waves", default="", help="Optional deprecated flag (ignored; write handoff details in HANDOFF.md)")
    ap.add_argument("--next-hint", default="", help="Optional deprecated flag (ignored; write next-wave plan in HANDOFF.md)")
    ap.add_argument("--title", default="", help="Custom title for the new conversation")
    ap.add_argument("--model", default="pro", help="Model tier alias or ID for CreateConversation (default: pro)")
    ap.add_argument("--waves-per-session", type=int, default=1, help="Fixed waves per session (default: 1)")
    ap.add_argument("--allow-dirty", action="store_true", help="Skip clean working-tree check (for testing only)")
    ap.add_argument("--allow-unpushed", action="store_true", help="Skip unpushed commits check (for testing only)")
    ap.add_argument("--force", action="store_true", help="Bypass per-conversation idempotency check")
    ap.add_argument("--dry-run", action="store_true", help="Run all preflights and print payload without creating a conversation")
    args = ap.parse_args()

    workdir = os.path.realpath(args.workdir)
    ls_addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS", "").strip()
    csrf = os.environ.get("ANTIGRAVITY_CSRF_TOKEN", "").strip()
    project_id = os.environ.get("ANTIGRAVITY_PROJECT_ID", "").strip()
    prev_conv_id = os.environ.get("ANTIGRAVITY_CONVERSATION_ID", "").strip()

    handoff_doc = args.handoff.strip() or DEFAULT_HANDOFF_DOC
    handoff_abs = Path(workdir) / handoff_doc
    if not handoff_abs.is_file():
        sys.stderr.write(f"RELAY_BLOCKED: Handoff doc not found: {handoff_abs}\n")
        return 2

    try:
        branch, head_sha, _ = preflight_git(workdir, args.allow_dirty, args.allow_unpushed)
        preflight_executors(workdir)
    except RuntimeError as exc:
        sys.stderr.write(f"RELAY_BLOCKED: {exc}\n")
        return 2

    title = args.title.strip() or f"Bootstrap /goal Relay ({head_sha})"
    prompt_text = build_relay_prompt(
        head_sha=head_sha,
        branch=branch,
        handoff_doc=handoff_doc,
    )

    payload = {
        "title": title,
        "model": args.model,
        "tags": ["bootstrap-relay", "goal"],
        "prompt": [{"text": prompt_text}],
    }
    if project_id:
        payload["projectId"] = project_id

    if args.dry_run:
        print("RELAY_STATUS=dry_run")
        print(f"HEAD={head_sha} BRANCH={branch} PREV_CONVERSATION_ID={prev_conv_id or '-'}")
        print(f"LS_ADDRESS={'set' if ls_addr else 'MISSING'} PROJECT_ID={project_id or 'MISSING'}")
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 0

    if not ls_addr or not csrf:
        sys.stderr.write("RELAY_ERROR: ANTIGRAVITY_LS_ADDRESS or ANTIGRAVITY_CSRF_TOKEN not set in environment.\n")
        return 3

    RELAY_STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    lock_path = str(RELAY_STATE_PATH) + ".lock"
    with open(lock_path, "a+", encoding="utf-8") as lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
        state = load_relay_state()
        relays = state.setdefault("relays", {})

        if prev_conv_id and not args.force and prev_conv_id in relays:
            prev_rec = relays[prev_conv_id]
            existing_id = prev_rec.get("new_conversation_id", "")
            print(f"RELAY_STATUS=already_relayed NEW_CONVERSATION_ID={existing_id} OLD_CONVERSATION_ID={prev_conv_id} HEAD={head_sha}")
            return 0

        try:
            created = call_conversation_service(ls_addr, csrf, "CreateConversation", payload)
        except RuntimeError as exc:
            sys.stderr.write(f"RELAY_ERROR: {exc}\n")
            return 4

        conv = created.get("conversation") or created
        new_id = conv.get("id") or ""
        if not new_id:
            sys.stderr.write(f"RELAY_ERROR: CreateConversation returned no conversation id: {created}\n")
            return 4

        run_state = ((conv.get("state") or {}).get("runState")) or "unknown"
        try:
            verified = call_conversation_service(ls_addr, csrf, "GetConversation", {"conversationId": new_id})
            v_conv = verified.get("conversation") or verified
            run_state = ((v_conv.get("state") or {}).get("runState")) or run_state
        except RuntimeError:
            pass

        if prev_conv_id:
            relays[prev_conv_id] = {
                "new_conversation_id": new_id,
                "head_sha": head_sha,
                "title": title,
                "model": args.model,
                "created_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            }
            save_relay_state(state)

    print(f"RELAY_STATUS=ok NEW_CONVERSATION_ID={new_id} RUN_STATE={run_state} OLD_CONVERSATION_ID={prev_conv_id or '-'} HEAD={head_sha}")
    print("ACTION: Handoff verified. Stop this session immediately without dispatching further waves or timers.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
