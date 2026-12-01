#!/usr/bin/env python3
"""
Local zero-token dynamic queue runner, append-only status.md logger, and change-notifier
for skills/codex-executor/scripts/run_codex.sh.

Two usage modes (both maintain a strictly APPEND-ONLY temporary Markdown status log):

1. Event-driven append-only notification mode (zero prefix mutation, zero straggler wait):
   # Step A: Start finite queue supervisor (returns immediately with QUEUE_DIR & STATUS_MD)
   python3 skills/codex-executor/scripts/run_codex_batch.py start \
     -C /path/to/repo --concurrency 4 --stall-sec 900 --max-sec 2700 \
     --status-md /tmp/wave137_queue.md \
     --job 'topic=w137-a,prompt=/tmp/a.md,owns=packages/genz/src/foo' \
     --job 'topic=w137-b,prompt=/tmp/b.md,owns=packages/compiler/src/bar'

   # Step B: Run lightweight background waiter; exits with 4-line tail notice on state change
   python3 skills/codex-executor/scripts/run_codex_batch.py wait \
     --queue-dir /tmp/codex-q-... --after-seq 0 --on change --coalesce-sec 15

   # Step C: Main agent reads ONLY the newly appended lines of STATUS_MD (StartLine..EndLine),
   #         optionally enqueues a follow-up/fix job while other slots keep running, then waits again:
   python3 skills/codex-executor/scripts/run_codex_batch.py enqueue \
     --queue-dir /tmp/codex-q-... --job 'topic=w137-fix,prompt=/tmp/fix.md,owns=packages/genz/src/foo'

   # Inspect or stop:
   python3 skills/codex-executor/scripts/run_codex_batch.py status --queue-dir /tmp/codex-q-...
   python3 skills/codex-executor/scripts/run_codex_batch.py stop --queue-dir /tmp/codex-q-...

2. Direct one-shot batch mode (backward-compatible; 1 wakeup when all queued jobs finish):
   python3 skills/codex-executor/scripts/run_codex_batch.py \
     -C /path/to/repo --concurrency 4 --stall-sec 900 --max-sec 2700 \
     --job 'topic=w137-a,prompt=/tmp/a.md,owns=packages/genz/src/foo' \
     --job 'topic=w137-b,prompt=/tmp/b.md,owns=packages/compiler/src/bar'
"""

import argparse
import datetime
import fcntl
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path


SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent.parent.parent
RUN_CODEX_SH = SCRIPT_DIR / "run_codex.sh"
LOCK_DIR = Path(os.environ.get("CODEX_EXECUTOR_LOCK_DIR", os.path.expanduser("~/.cache/codex-executor/locks")))
SUBCOMMANDS = {"start", "wait", "enqueue", "status", "stop", "_supervise"}


def read_agents_codex_config(workdir: str) -> dict:
    """Read CODEX_DELEGATION, CODEX_SPEED_TIER, CODEX_CONCURRENT from AGENTS.md."""
    cfg = {"delegation": "on", "speed_tier": "default", "concurrent": 6}
    for cand in (Path(workdir) / "AGENTS.md", REPO_ROOT / "AGENTS.md"):
        if cand.is_file():
            try:
                text = cand.read_text(encoding="utf-8", errors="replace")
            except OSError:
                continue
            m = re.search(r"\bCODEX_DELEGATION\s*=\s*(on|off)\b", text, re.I)
            if m:
                cfg["delegation"] = m.group(1).lower()
            m = re.search(r"\bCODEX_SPEED_TIER\s*=\s*([A-Za-z0-9_-]+)\b", text, re.I)
            if m:
                cfg["speed_tier"] = m.group(1).lower()
            m = re.search(r"\bCODEX_CONCURRENT\s*=\s*(\d+)\b", text, re.I)
            if m:
                cfg["concurrent"] = max(1, min(12, int(m.group(1))))
            break
    return cfg


def utc_now_str() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%H:%M:%SZ")


def utc_iso_str() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_job_kv(spec: str) -> dict:
    job = {"owns": [], "extra_configs": []}
    for part in spec.split(","):
        part = part.strip()
        if not part:
            continue
        if "=" not in part:
            raise ValueError(f"Invalid --job segment (expected key=val): {part!r}")
        k, v = part.split("=", 1)
        k = k.strip()
        v = v.strip()
        if k == "owns":
            job["owns"].extend([p for p in v.split(":") if p])
        elif k in ("new_session", "research", "ephemeral", "skip_git_check"):
            job[k] = v.lower() in ("1", "true", "yes")
        elif k == "extra_config":
            job["extra_configs"].append(v)
        else:
            job[k] = v
    if not job.get("prompt"):
        raise ValueError(f"Job missing prompt=<file>: {spec!r}")
    return job


def load_jobs(args, max_jobs: int = 24) -> list[dict]:
    jobs = []
    if getattr(args, "spec", None):
        with open(args.spec, "r", encoding="utf-8") as f:
            raw = json.load(f)
        if not isinstance(raw, list):
            raise ValueError("--spec JSON must be a list of job objects")
        for item in raw:
            if not isinstance(item, dict) or not item.get("prompt"):
                raise ValueError(f"Invalid job object in --spec: {item!r}")
            item.setdefault("owns", [])
            item.setdefault("extra_configs", [])
            jobs.append(item)
    for js in getattr(args, "job", None) or []:
        jobs.append(parse_job_kv(js))
    if not jobs:
        raise ValueError("Provide at least one --job or --spec")
    if len(jobs) > max_jobs:
        raise ValueError(f"At most {max_jobs} jobs allowed per call (got {len(jobs)})")
    for j in jobs:
        if not os.path.isfile(j["prompt"]):
            raise ValueError(f"Prompt file not found: {j['prompt']}")
    return jobs


def _norm_owns(owns: list[str], workdir: str) -> list[str]:
    out = []
    for p in owns:
        joined = p if os.path.isabs(p) else os.path.join(workdir, p)
        out.append(os.path.realpath(joined))
    return out


def _paths_overlap(a: str, b: str) -> bool:
    if a == b:
        return True
    try:
        common = os.path.commonpath([a, b])
        return common == a or common == b
    except ValueError:
        return False


def _job_conflicts_active(job_owns_norm: list[str], job_topic: str, active_workers: list[dict]) -> bool:
    for aw in active_workers:
        if job_topic and aw["topic"] == job_topic:
            return True
        for a in job_owns_norm:
            for b in aw["owns_norm"]:
                if _paths_overlap(a, b):
                    return True
    return False


def _pid_alive(pid: int | None) -> bool:
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


def descendant_pids(root_pid: int) -> list[int]:
    try:
        out = subprocess.check_output(
            ["ps", "-axo", "pid=,ppid="], text=True, stderr=subprocess.DEVNULL
        )
    except Exception:
        return []
    children: dict[int, list[int]] = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) != 2:
            continue
        try:
            pid, ppid = int(parts[0]), int(parts[1])
        except ValueError:
            continue
        children.setdefault(ppid, []).append(pid)
    res = []
    stack = list(children.get(root_pid, []))
    while stack:
        p = stack.pop()
        res.append(p)
        stack.extend(children.get(p, []))
    return res


def has_active_build_or_cpu(root_pid: int) -> tuple[bool, str]:
    pids = descendant_pids(root_pid)
    if not pids:
        return False, ""
    try:
        out = subprocess.check_output(
            ["ps", "-p", ",".join(str(p) for p in pids), "-o", "pid=,pcpu=,comm=,args="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except Exception:
        return False, ""
    active_hints = []
    for line in out.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 3)
        if len(parts) < 3:
            continue
        try:
            pcpu = float(parts[1])
        except ValueError:
            pcpu = 0.0
        comm = parts[2]
        cmd_args = parts[3] if len(parts) > 3 else comm
        if any(tok in cmd_args for tok in ("zig ", "/zig", "zxc", "llvm", "ld.lld")):
            active_hints.append(f"{comm}({pcpu:.0f}%)")
        elif pcpu >= 5.0 and "codex-code-mode-host" not in cmd_args:
            active_hints.append(f"{comm}({pcpu:.0f}%)")
    return bool(active_hints), ",".join(active_hints[:3])


def kill_process_tree(proc: subprocess.Popen) -> None:
    pids = descendant_pids(proc.pid)
    try:
        proc.terminate()
    except OSError:
        pass
    for p in reversed(pids):
        try:
            os.kill(p, signal.SIGTERM)
        except OSError:
            pass
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.2)
    try:
        proc.kill()
    except OSError:
        pass
    for p in reversed(pids):
        try:
            os.kill(p, signal.SIGKILL)
        except OSError:
            pass


def extract_outcome(last_msg_path: str) -> tuple[str, str]:
    if not last_msg_path or not os.path.isfile(last_msg_path):
        return "-", "(no last_message)"
    try:
        text = Path(last_msg_path).read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return "-", "(unreadable last_message)"
    if not text:
        return "-", "(empty last_message)"
    outcome = "-"
    summary = ""
    m_out = re.search(r"(?m)^OUTCOME:\s*(.+)$", text)
    if m_out:
        outcome = m_out.group(1).strip()
    m_sum = re.search(r"(?m)^SUMMARY:\s*(.+)$", text)
    if m_sum:
        summary = m_sum.group(1).strip()
    if not summary:
        lines = [ln.strip() for ln in text.splitlines() if ln.strip() and not ln.strip().startswith("```")]
        summary = lines[-1] if lines else ""
    if len(summary) > 160:
        summary = summary[:157] + "..."
    return outcome, summary


def find_slot_events(topic: str, started_after: float, max_slots: int = 12) -> tuple[str, int, float | None]:
    if not LOCK_DIR.is_dir():
        return "", 0, None
    for slot in range(1, max_slots + 1):
        lp = LOCK_DIR / f"slot-{slot}.lock"
        if not lp.is_file():
            continue
        try:
            raw = lp.read_text(encoding="utf-8", errors="replace").strip()
            if not raw:
                continue
            meta = json.loads(raw)
        except Exception:
            continue
        if topic and meta.get("topic") != topic:
            continue
        ef = meta.get("events_file") or ""
        if ef and os.path.isfile(ef):
            try:
                st = os.stat(ef)
                if st.st_mtime >= started_after - 5:
                    return ef, st.st_size, st.st_mtime
            except OSError:
                pass
    return "", 0, None


def build_cmd(job: dict, workdir: str) -> list[str]:
    override = os.environ.get("CODEX_BATCH_RUNNER_OVERRIDE", "").strip()
    if override:
        base = shlex.split(override)
        return base + [job.get("topic") or "job", str(job["prompt"])]
    cmd = ["bash", str(RUN_CODEX_SH), "-C", workdir, "--json-summary"]
    if job.get("topic"):
        cmd += ["-t", str(job["topic"])]
    if job.get("resume"):
        cmd += ["-r", str(job["resume"])]
    if job.get("new_session"):
        cmd.append("--new-session")
    if job.get("research"):
        cmd.append("--research")
    if job.get("model"):
        cmd += ["-m", str(job["model"])]
    if job.get("effort"):
        cmd += ["-e", str(job["effort"])]
    if job.get("service_tier"):
        cmd += ["--service-tier", str(job["service_tier"])]
    if job.get("ephemeral"):
        cmd.append("--ephemeral")
    if job.get("skip_git_check"):
        cmd.append("--skip-git-repo-check")
    for own in job.get("owns", []):
        cmd += ["--owns", str(own)]
    for cfg in job.get("extra_configs", []):
        cmd += ["--extra-config", str(cfg)]
    cmd += ["-p", str(job["prompt"])]
    return cmd


def check_serve_procs() -> int:
    try:
        out = subprocess.check_output(["pgrep", "-f", "[z]xc-bootstrap --serve"], text=True)
        return len([ln for ln in out.splitlines() if ln.strip()])
    except subprocess.CalledProcessError:
        return 0
    except Exception:
        return -1


class AppendOnlyQueueLog:
    """
    Strictly append-only temporary Markdown status log + atomic JSON cursor state.
    Prior bytes of `status_md` are NEVER modified after write, so readers can fetch
    exact delta ranges (`StartLine..EndLine`) without invalidating prompt prefixes.
    """

    def __init__(self, queue_dir: Path, status_md: Path, workdir: str, concurrency: int):
        self.queue_dir = queue_dir
        self.status_md = status_md
        self.state_path = queue_dir / "state.json"
        self.workdir = workdir
        self.concurrency = concurrency
        self.seq = 0
        self.line_count = 0
        self.events: list[dict] = []

        self.status_md.parent.mkdir(parents=True, exist_ok=True)
        header = (
            "# Codex Queue Status (Append-Only)\n"
            "\n"
            f"- queue_dir: `{queue_dir}`\n"
            f"- workdir: `{workdir}`\n"
            f"- concurrency: `{concurrency}`\n"
            f"- started_at: `{utc_iso_str()}`\n"
            "\n"
            "<!-- APPEND-ONLY LOG BELOW: PRIOR LINES ARE IMMUTABLE -->\n"
        )
        with open(self.status_md, "w", encoding="utf-8") as f:
            f.write(header)
        self.line_count = header.count("\n")

    def append_event(
        self,
        kind: str,
        headline: str,
        bullets: list[str],
        *,
        topic: str = "",
        status: str = "",
        duration_sec: float | None = None,
        counts: dict,
        all_done: bool = False,
        supervisor_pid: int | None = None,
    ) -> dict:
        self.seq += 1
        ts = utc_now_str()
        lines = ["", f"## [seq={self.seq}] {ts} {kind} {headline}".rstrip()]
        for b in bullets:
            lines.append(f"- {b}")
        block = "\n".join(lines) + "\n"
        line_start = self.line_count + 2  # first non-blank heading line (1-indexed)
        with open(self.status_md, "a", encoding="utf-8") as f:
            f.write(block)
            f.flush()
        self.line_count += block.count("\n")
        line_end = self.line_count

        ev = {
            "seq": self.seq,
            "ts": ts,
            "kind": kind,
            "topic": topic,
            "status": status,
            "duration_sec": duration_sec,
            "line_start": line_start,
            "line_end": line_end,
        }
        self.events.append(ev)
        self._write_state(counts=counts, all_done=all_done, supervisor_pid=supervisor_pid)
        return ev

    def _write_state(self, *, counts: dict, all_done: bool, supervisor_pid: int | None) -> None:
        state = {
            "queue_dir": str(self.queue_dir),
            "status_md": str(self.status_md),
            "workdir": self.workdir,
            "concurrency": self.concurrency,
            "supervisor_pid": supervisor_pid or os.getpid(),
            "seq": self.seq,
            "line_count": self.line_count,
            "all_done": all_done,
            "updated_at": utc_iso_str(),
            "counts": counts,
            "events": self.events,
        }
        tmp = self.queue_dir / f".state.{os.getpid()}.tmp"
        tmp.write_text(json.dumps(state, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        os.replace(tmp, self.state_path)


def finalize_worker_result(w: dict) -> dict:
    receipt = None
    if w["out_path"] and os.path.isfile(w["out_path"]):
        try:
            raw_out = Path(w["out_path"]).read_text(encoding="utf-8", errors="replace").strip()
            if raw_out:
                receipt = json.loads(raw_out)
        except Exception:
            receipt = None

    files = (receipt or {}).get("files") or {}
    last_msg_file = files.get("last_message_file") or ""
    receipt_file = files.get("receipt_file") or ""
    outcome, summary = extract_outcome(last_msg_file)
    usage = (receipt or {}).get("usage") or {}
    status = (receipt or {}).get("status") or ("ok" if w["rc"] == 0 else "failed")
    if w["killed_reason"]:
        status = "killed"
        summary = w["killed_reason"]
    elif w["rc"] != 0 and not receipt:
        err_tail = ""
        if w["err_path"] and os.path.isfile(w["err_path"]):
            try:
                err_lines = Path(w["err_path"]).read_text(encoding="utf-8", errors="replace").strip().splitlines()
                err_tail = err_lines[-1][:140] if err_lines else ""
            except OSError:
                pass
        if err_tail:
            summary = err_tail
    if outcome.lower() in ("failed", "blocked") and status == "ok":
        status = outcome.lower()

    return {
        "index": w["index"],
        "topic": w["topic"],
        "status": status,
        "rc": w["rc"],
        "duration_sec": (receipt or {}).get("duration_sec") or w["duration_sec"],
        "session_mode": (receipt or {}).get("session_mode") or "-",
        "session_id": (receipt or {}).get("session_id") or "-",
        "outcome": outcome,
        "summary": summary,
        "usage": {
            "in": usage.get("input_tokens", 0),
            "cached": usage.get("cached_input_tokens", 0),
            "out": usage.get("output_tokens", 0),
        },
        "receipt_file": receipt_file,
        "last_message_file": last_msg_file,
        "stderr_file": files.get("stderr_file") or w["err_path"],
    }


def drain_inbox(queue_dir: Path, workdir: str, next_index: int) -> tuple[list[dict], int]:
    inbox_path = queue_dir / "inbox.jsonl"
    lock_path = queue_dir / "inbox.lock"
    if not inbox_path.is_file():
        return [], next_index
    added = []
    with open(lock_path, "a+", encoding="utf-8") as lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
        if inbox_path.is_file() and inbox_path.stat().st_size > 0:
            raw_lines = inbox_path.read_text(encoding="utf-8", errors="replace").splitlines()
            inbox_path.write_text("", encoding="utf-8")
            for ln in raw_lines:
                ln = ln.strip()
                if not ln:
                    continue
                try:
                    job = json.loads(ln)
                except Exception:
                    continue
                if not isinstance(job, dict) or not job.get("prompt"):
                    continue
                job.setdefault("owns", [])
                job.setdefault("extra_configs", [])
                added.append({
                    "index": next_index,
                    "topic": job.get("topic") or f"job-{next_index}",
                    "job": job,
                    "owns_norm": _norm_owns(job.get("owns", []), workdir),
                })
                next_index += 1
    return added, next_index


def run_queue_loop(
    *,
    workdir: str,
    jobs: list[dict],
    queue_dir: Path,
    status_md: Path,
    concurrency: int,
    poll_sec: int,
    stall_sec: int,
    max_sec: int,
    stagger_sec: float,
    emit_stdout: bool,
    json_out: bool,
) -> int:
    agents_cfg = read_agents_codex_config(workdir)
    max_conc = max(1, min(agents_cfg["concurrent"], concurrency))
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"

    qlog = AppendOnlyQueueLog(queue_dir, status_md, workdir, max_conc)

    pending = [
        {
            "index": idx + 1,
            "topic": job.get("topic") or f"job-{idx+1}",
            "job": job,
            "owns_norm": _norm_owns(job.get("owns", []), workdir),
        }
        for idx, job in enumerate(jobs)
    ]
    next_index = len(pending) + 1
    workers: list[dict] = []
    batch_start = time.monotonic()
    wall_start = time.time()
    stop_requested = False

    def _counts() -> dict:
        done_w = [w for w in workers if w["done"]]
        active_w = [w for w in workers if not w["done"]]
        failed_w = [w for w in done_w if (w.get("result") or {}).get("status") not in ("ok",)]
        total = len(workers) + len(pending)
        return {
            "total": total,
            "done": len(done_w),
            "active": len(active_w),
            "pending": len(pending),
            "failed": len(failed_w),
        }

    qlog.append_event(
        "INIT",
        f"(queued={len(pending)}, concurrency={max_conc})",
        [f"queued: {', '.join(p['topic'] for p in pending)}"],
        counts=_counts(),
    )

    def _handle_sig(signum, _frame):
        nonlocal stop_requested
        stop_requested = True
        for w in workers:
            if w["proc"] is not None and w["proc"].poll() is None:
                kill_process_tree(w["proc"])
        qlog.append_event(
            "STOPPED",
            f"(signal={signum})",
            ["Queue stopped by signal."],
            counts=_counts(),
            all_done=True,
        )
        sys.exit(128 + signum)

    signal.signal(signal.SIGTERM, _handle_sig)
    signal.signal(signal.SIGINT, _handle_sig)

    def _launch_ready() -> list[str]:
        launched_topics: list[str] = []
        while pending:
            active = [w for w in workers if not w["done"]]
            if len(active) >= max_conc:
                break
            pick_i = None
            for i, item in enumerate(pending):
                if not _job_conflicts_active(item["owns_norm"], item["topic"], active):
                    pick_i = i
                    break
            if pick_i is None:
                break
            if launched_topics and stagger_sec > 0:
                time.sleep(stagger_sec)
            item = pending.pop(pick_i)
            idx = item["index"]
            topic = item["topic"]
            job = item["job"]
            out_path = queue_dir / f"{idx}-{re.sub(r'[^A-Za-z0-9_.-]', '_', topic)}.stdout"
            err_path = queue_dir / f"{idx}-{re.sub(r'[^A-Za-z0-9_.-]', '_', topic)}.stderr"
            out_f = open(out_path, "wb")
            err_f = open(err_path, "wb")
            cmd = build_cmd(job, workdir)
            proc = subprocess.Popen(cmd, cwd=workdir, stdout=out_f, stderr=err_f, env=env)
            now_m = time.monotonic()
            workers.append({
                "index": idx,
                "topic": topic,
                "job": job,
                "owns_norm": item["owns_norm"],
                "proc": proc,
                "out_f": out_f,
                "err_f": err_f,
                "out_path": str(out_path),
                "err_path": str(err_path),
                "started_mono": now_m,
                "last_activity_mono": now_m,
                "last_events_size": 0,
                "done": False,
                "rc": None,
                "killed_reason": None,
                "duration_sec": None,
                "result": None,
            })
            launched_topics.append(topic)
        return launched_topics

    initial_started = _launch_ready()
    if initial_started:
        c = _counts()
        qlog.append_event(
            "LAUNCH",
            f"(active={c['active']}, pending={c['pending']}, done={c['done']}/{c['total']})",
            [f"started: {', '.join(initial_started)}"],
            counts=c,
        )

    # Local zero-token watchdog & dynamic queue-refill loop
    sleep_step = max(1, min(5, poll_sec))
    last_liveness_check = time.monotonic()

    while not stop_requested:
        now_mono = time.monotonic()
        batch_elapsed = now_mono - batch_start

        # Pick up dynamically enqueued jobs from inbox.jsonl
        new_items, next_index = drain_inbox(queue_dir, workdir, next_index)
        if new_items:
            pending.extend(new_items)
            started_new = _launch_ready()
            c = _counts()
            bullets = [f"enqueued: {', '.join(x['topic'] for x in new_items)}"]
            if started_new:
                bullets.append(f"started: {', '.join(started_new)}")
            qlog.append_event(
                "ENQUEUE",
                f"(active={c['active']}, pending={c['pending']}, done={c['done']}/{c['total']})",
                bullets,
                counts=c,
            )

        do_liveness = (now_mono - last_liveness_check) >= poll_sec
        if do_liveness:
            last_liveness_check = now_mono

        newly_finished: list[dict] = []
        for w in workers:
            if w["done"]:
                continue
            rc = w["proc"].poll()
            if rc is not None:
                w["done"] = True
                w["rc"] = rc
                w["duration_sec"] = round(now_mono - w["started_mono"], 1)
                w["out_f"].close()
                w["err_f"].close()
                w["result"] = finalize_worker_result(w)
                newly_finished.append(w)
                continue

            if batch_elapsed >= max_sec:
                w["killed_reason"] = f"max_sec_exceeded({max_sec}s)"
                kill_process_tree(w["proc"])
                w["done"] = True
                w["rc"] = 124
                w["duration_sec"] = round(now_mono - w["started_mono"], 1)
                w["out_f"].close()
                w["err_f"].close()
                w["result"] = finalize_worker_result(w)
                newly_finished.append(w)
                continue

            if do_liveness:
                _ef, esize, emtime = find_slot_events(w["topic"], wall_start, max_slots=agents_cfg["concurrent"])
                if esize > w["last_events_size"]:
                    w["last_events_size"] = esize
                    w["last_activity_mono"] = now_mono
                elif emtime is not None and (time.time() - emtime) < poll_sec * 2:
                    w["last_activity_mono"] = now_mono
                else:
                    active_cpu, _hint = has_active_build_or_cpu(w["proc"].pid)
                    if active_cpu:
                        w["last_activity_mono"] = now_mono

                idle_sec = now_mono - w["last_activity_mono"]
                if idle_sec >= stall_sec:
                    w["killed_reason"] = f"stalled_no_events_or_cpu({int(idle_sec)}s)"
                    kill_process_tree(w["proc"])
                    w["done"] = True
                    w["rc"] = 124
                    w["duration_sec"] = round(now_mono - w["started_mono"], 1)
                    w["out_f"].close()
                    w["err_f"].close()
                    w["result"] = finalize_worker_result(w)
                    newly_finished.append(w)

        if newly_finished:
            backfilled = _launch_ready() if batch_elapsed < max_sec else []
            c = _counts()
            for idx_f, w in enumerate(newly_finished):
                r = w["result"]
                ev_kind = "DONE" if r["status"] == "ok" else ("KILLED" if r["status"] == "killed" else "FAIL")
                bullets = [f"summary: {r['summary']}"]
                if idx_f == len(newly_finished) - 1 and backfilled:
                    bullets.append(f"backfilled: {', '.join(backfilled)}")
                if r["last_message_file"]:
                    bullets.append(f"files: msg=`{r['last_message_file']}` receipt=`{r['receipt_file']}`")
                elif r["stderr_file"]:
                    bullets.append(f"stderr: `{r['stderr_file']}`")
                qlog.append_event(
                    ev_kind,
                    f"`{r['topic']}` | {r['status']}(rc={r['rc']}) | {r['duration_sec']}s | done={c['done']}/{c['total']} active={c['active']} pending={c['pending']}",
                    bullets,
                    topic=r["topic"],
                    status=r["status"],
                    duration_sec=r["duration_sec"],
                    counts=c,
                )

        # Drain inbox one last time before deciding queue is done
        active_now = [w for w in workers if not w["done"]]
        if not active_now and (not pending or batch_elapsed >= max_sec):
            for item in pending:
                w_un = {
                    "index": item["index"],
                    "topic": item["topic"],
                    "job": item["job"],
                    "owns_norm": item["owns_norm"],
                    "proc": None,
                    "out_f": None,
                    "err_f": None,
                    "out_path": "",
                    "err_path": "",
                    "started_mono": now_mono,
                    "last_activity_mono": now_mono,
                    "last_events_size": 0,
                    "done": True,
                    "rc": 124,
                    "killed_reason": f"queued_not_started_max_sec({max_sec}s)",
                    "duration_sec": 0.0,
                }
                w_un["result"] = finalize_worker_result(w_un)
                workers.append(w_un)
            pending.clear()
            break

        time.sleep(sleep_step)

    workers.sort(key=lambda x: x["index"])
    results = [w["result"] for w in workers]
    any_fail = any(r["status"] != "ok" for r in results)
    serve_procs = check_serve_procs()
    batch_duration = round(time.monotonic() - batch_start, 1)
    final_counts = _counts()

    qlog.append_event(
        "ALL_DONE",
        f"({'failed' if any_fail else 'ok'}) | done={final_counts['done']}/{final_counts['total']} failed={final_counts['failed']} duration={batch_duration}s serve_procs={serve_procs}",
        [f"{r['topic']}: {r['status']}({r['duration_sec']}s)" for r in results],
        status="failed" if any_fail else "ok",
        duration_sec=batch_duration,
        counts=final_counts,
        all_done=True,
    )

    if emit_stdout:
        if json_out:
            print(json.dumps({
                "batch_status": "failed" if any_fail else "ok",
                "batch_duration_sec": batch_duration,
                "serve_procs": serve_procs,
                "queue_dir": str(queue_dir),
                "status_md": str(status_md),
                "workers": results,
            }, indent=2, ensure_ascii=False))
        else:
            print(f"BATCH_STATUS={'failed' if any_fail else 'ok'} WORKERS={len(results)} DURATION={batch_duration}s SERVE_PROCS={serve_procs}")
            print(f"STATUS_MD={status_md}")
            for r in results:
                u = r["usage"]
                print(
                    f"- {r['topic']} | {r['status']}(rc={r['rc']}) | {r['duration_sec']}s | "
                    f"mode={r['session_mode']} | out={r['outcome']} | "
                    f"tok(in={u['in']},cached={u['cached']},out={u['out']})"
                )
                print(f"  summary: {r['summary']}")
                if r["last_message_file"]:
                    print(f"  files: msg={r['last_message_file']} receipt={r['receipt_file']}")
                elif r["stderr_file"]:
                    print(f"  stderr: {r['stderr_file']}")

    return 1 if any_fail else 0


def cmd_start(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="run_codex_batch.py start", description="Start detached finite queue supervisor with append-only status.md")
    ap.add_argument("-C", "--workdir", default=os.getcwd())
    ap.add_argument("--job", action="append")
    ap.add_argument("--spec")
    ap.add_argument("--queue-dir", help="Queue state directory (default: auto /tmp/codex-q-*)")
    ap.add_argument("--status-md", help="Append-only status Markdown path (default: <queue-dir>/status.md)")
    ap.add_argument("--concurrency", type=int, default=0, help="Max simultaneous slots (0 = read CODEX_CONCURRENT from AGENTS.md)")
    ap.add_argument("--poll-sec", type=int, default=15)
    ap.add_argument("--stall-sec", type=int, default=1200)
    ap.add_argument("--max-sec", type=int, default=5400)
    ap.add_argument("--stagger-sec", type=float, default=1.0)
    args = ap.parse_args(argv)

    workdir = os.path.realpath(args.workdir)
    agents_cfg = read_agents_codex_config(workdir)
    if agents_cfg["delegation"] == "off":
        sys.stderr.write("ERROR: CODEX_DELEGATION=off in AGENTS.md; Codex delegation is disabled.\n")
        return 2
    eff_conc = agents_cfg["concurrent"] if args.concurrency <= 0 else max(1, min(agents_cfg["concurrent"], args.concurrency))
    try:
        jobs = load_jobs(args)
    except ValueError as exc:
        sys.stderr.write(f"ERROR: {exc}\n")
        return 2

    if args.queue_dir:
        queue_dir = Path(os.path.realpath(args.queue_dir))
        queue_dir.mkdir(parents=True, exist_ok=True)
    else:
        ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        queue_dir = Path(tempfile.mkdtemp(prefix=f"codex-q-{ts}-", dir="/tmp"))

    status_md = Path(os.path.realpath(args.status_md)) if args.status_md else (queue_dir / "status.md")
    cfg = {
        "workdir": workdir,
        "jobs": jobs,
        "queue_dir": str(queue_dir),
        "status_md": str(status_md),
        "concurrency": eff_conc,
        "poll_sec": args.poll_sec,
        "stall_sec": args.stall_sec,
        "max_sec": args.max_sec,
        "stagger_sec": args.stagger_sec,
    }
    cfg_path = queue_dir / "config.json"
    cfg_path.write_text(json.dumps(cfg, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    sup_log = open(queue_dir / "supervisor.log", "wb")
    proc = subprocess.Popen(
        [sys.executable, str(Path(__file__).resolve()), "_supervise", "--config", str(cfg_path)],
        cwd=workdir,
        stdin=subprocess.DEVNULL,
        stdout=sup_log,
        stderr=sup_log,
        start_new_session=True,
    )
    sup_log.close()

    # Wait briefly for state.json (INIT + LAUNCH) to appear
    state_path = queue_dir / "state.json"
    deadline = time.monotonic() + 10.0
    state = None
    while time.monotonic() < deadline:
        if state_path.is_file():
            try:
                st = json.loads(state_path.read_text(encoding="utf-8"))
                if st.get("seq", 0) >= 2 or st.get("all_done"):
                    state = st
                    break
                state = st
            except Exception:
                pass
        if proc.poll() is not None:
            break
        time.sleep(0.2)

    seq = (state or {}).get("seq", 0)
    print(f"QUEUE_STARTED pid={proc.pid} seq={seq} jobs={len(jobs)} concurrency={cfg['concurrency']}")
    print(f"QUEUE_DIR={queue_dir}")
    print(f"STATUS_MD={status_md}")
    print(f"WAIT_CMD=python3 skills/codex-executor/scripts/run_codex_batch.py wait --queue-dir {queue_dir} --after-seq {seq}")
    return 0


def cmd_supervise(argv: list[str]) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True)
    args = ap.parse_args(argv)
    cfg = json.loads(Path(args.config).read_text(encoding="utf-8"))
    return run_queue_loop(
        workdir=cfg["workdir"],
        jobs=cfg["jobs"],
        queue_dir=Path(cfg["queue_dir"]),
        status_md=Path(cfg["status_md"]),
        concurrency=cfg["concurrency"],
        poll_sec=cfg["poll_sec"],
        stall_sec=cfg["stall_sec"],
        max_sec=cfg["max_sec"],
        stagger_sec=cfg["stagger_sec"],
        emit_stdout=False,
        json_out=False,
    )


def cmd_enqueue(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="run_codex_batch.py enqueue", description="Append new job(s) to a live queue")
    ap.add_argument("--queue-dir", required=True)
    ap.add_argument("--job", action="append")
    ap.add_argument("--spec")
    args = ap.parse_args(argv)

    queue_dir = Path(os.path.realpath(args.queue_dir))
    state_path = queue_dir / "state.json"
    if not state_path.is_file():
        sys.stderr.write(f"ERROR: Queue not found: {queue_dir}\n")
        return 2
    state = json.loads(state_path.read_text(encoding="utf-8"))
    if state.get("all_done") or not _pid_alive(state.get("supervisor_pid")):
        sys.stderr.write("ERROR: Queue supervisor is already finished; start a new queue instead.\n")
        return 3

    try:
        jobs = load_jobs(args)
    except ValueError as exc:
        sys.stderr.write(f"ERROR: {exc}\n")
        return 2

    inbox_path = queue_dir / "inbox.jsonl"
    lock_path = queue_dir / "inbox.lock"
    with open(lock_path, "a+", encoding="utf-8") as lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
        with open(inbox_path, "a", encoding="utf-8") as inf:
            for j in jobs:
                inf.write(json.dumps(j, ensure_ascii=False) + "\n")
    topics = [j.get("topic") or "job" for j in jobs]
    print(f"ENQUEUED={len(jobs)} TOPICS={','.join(topics)} QUEUE_DIR={queue_dir}")
    return 0


def _matching_events(events: list[dict], after_seq: int, mode: str) -> list[dict]:
    newer = [e for e in events if e.get("seq", 0) > after_seq]
    if not newer:
        return []
    if mode == "all-done":
        return [e for e in newer if e.get("kind") in ("ALL_DONE", "STOPPED")]
    if mode == "fail-or-done":
        return [e for e in newer if e.get("kind") in ("FAIL", "KILLED", "ALL_DONE", "STOPPED")]
    # mode == "change": wake on any worker finish/fail/kill or queue completion
    return [e for e in newer if e.get("kind") in ("DONE", "FAIL", "KILLED", "ALL_DONE", "STOPPED")]


def cmd_wait(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="run_codex_batch.py wait", description="Block locally until append-only status.md records a matching state change")
    ap.add_argument("--queue-dir", required=True)
    ap.add_argument("--after-seq", type=int, default=0, help="Wake on events with seq > after-seq")
    ap.add_argument("--on", choices=("change", "fail-or-done", "all-done"), default="change", help="Wake condition (default: change)")
    ap.add_argument("--coalesce-sec", type=int, default=15, help="Coalesce window after first matching event to batch simultaneous finishes (default: 15)")
    ap.add_argument("--timeout-sec", type=int, default=2700, help="Max wait seconds before returning timeout checkpoint (default: 2700)")
    args = ap.parse_args(argv)

    queue_dir = Path(os.path.realpath(args.queue_dir))
    state_path = queue_dir / "state.json"
    if not state_path.is_file():
        sys.stderr.write(f"ERROR: Queue state not found: {state_path}\n")
        return 2

    start_mono = time.monotonic()
    first_hit_mono: float | None = None
    last_state: dict = {}

    while True:
        try:
            state = json.loads(state_path.read_text(encoding="utf-8"))
            last_state = state
        except Exception:
            time.sleep(1.0)
            continue

        events = state.get("events") or []
        matched = _matching_events(events, args.after_seq, args.on)
        all_done = bool(state.get("all_done"))
        sup_alive = _pid_alive(state.get("supervisor_pid"))

        if matched or all_done or not sup_alive:
            if all_done or not sup_alive or args.coalesce_sec <= 0:
                break
            if first_hit_mono is None:
                first_hit_mono = time.monotonic()
            elif (time.monotonic() - first_hit_mono) >= args.coalesce_sec:
                break

        if (time.monotonic() - start_mono) >= args.timeout_sec:
            c = last_state.get("counts") or {}
            print(
                f"QUEUE_TIMEOUT seq={last_state.get('seq', 0)} all_done=no "
                f"done={c.get('done', 0)}/{c.get('total', 0)} active={c.get('active', 0)} pending={c.get('pending', 0)}"
            )
            print(f"STATUS_MD={last_state.get('status_md', '')}")
            return 124

        time.sleep(1.5)

    # Re-read freshest state after coalesce window
    try:
        last_state = json.loads(state_path.read_text(encoding="utf-8"))
    except Exception:
        pass

    events = last_state.get("events") or []
    newer = [e for e in events if e.get("seq", 0) > args.after_seq]
    line_start = newer[0]["line_start"] if newer else last_state.get("line_count", 1)
    line_end = newer[-1]["line_end"] if newer else last_state.get("line_count", 1)
    changed_desc = []
    for e in newer:
        if e.get("topic"):
            dur = f",{e['duration_sec']}s" if e.get("duration_sec") is not None else ""
            changed_desc.append(f"{e['topic']}({e.get('status') or e.get('kind')}{dur})")
        elif e.get("kind") in ("ALL_DONE", "STOPPED"):
            changed_desc.append(e["kind"])

    c = last_state.get("counts") or {}
    new_seq = last_state.get("seq", args.after_seq)
    all_done = bool(last_state.get("all_done"))
    sup_alive = _pid_alive(last_state.get("supervisor_pid"))

    print(
        f"QUEUE_EVENT seq={new_seq} prev_seq={args.after_seq} "
        f"all_done={'yes' if all_done else 'no'} sup_alive={'yes' if sup_alive else 'no'} "
        f"done={c.get('done', 0)}/{c.get('total', 0)} active={c.get('active', 0)} "
        f"pending={c.get('pending', 0)} failed={c.get('failed', 0)}"
    )
    if changed_desc:
        print(f"CHANGED: {', '.join(changed_desc)}")
    print(f"STATUS_MD={last_state.get('status_md', '')} READ_LINES={line_start}-{line_end}")
    if not all_done and sup_alive:
        print(f"NEXT_WAIT=python3 skills/codex-executor/scripts/run_codex_batch.py wait --queue-dir {queue_dir} --after-seq {new_seq} --on {args.on}")
    return 0


def cmd_status(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="run_codex_batch.py status")
    ap.add_argument("--queue-dir", required=True)
    args = ap.parse_args(argv)
    state_path = Path(os.path.realpath(args.queue_dir)) / "state.json"
    if not state_path.is_file():
        sys.stderr.write(f"ERROR: Queue state not found: {state_path}\n")
        return 2
    st = json.loads(state_path.read_text(encoding="utf-8"))
    c = st.get("counts") or {}
    print(
        f"QUEUE_STATUS seq={st.get('seq', 0)} all_done={'yes' if st.get('all_done') else 'no'} "
        f"sup_alive={'yes' if _pid_alive(st.get('supervisor_pid')) else 'no'} "
        f"done={c.get('done', 0)}/{c.get('total', 0)} active={c.get('active', 0)} "
        f"pending={c.get('pending', 0)} failed={c.get('failed', 0)}"
    )
    print(f"STATUS_MD={st.get('status_md', '')} TOTAL_LINES={st.get('line_count', 0)}")
    return 0


def cmd_stop(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="run_codex_batch.py stop")
    ap.add_argument("--queue-dir", required=True)
    args = ap.parse_args(argv)
    state_path = Path(os.path.realpath(args.queue_dir)) / "state.json"
    if not state_path.is_file():
        sys.stderr.write(f"ERROR: Queue state not found: {state_path}\n")
        return 2
    st = json.loads(state_path.read_text(encoding="utf-8"))
    pid = st.get("supervisor_pid")
    if _pid_alive(pid):
        try:
            os.kill(pid, signal.SIGTERM)
            print(f"STOP_SENT pid={pid} queue_dir={args.queue_dir}")
        except OSError as exc:
            sys.stderr.write(f"ERROR: Failed to stop pid {pid}: {exc}\n")
            return 1
    else:
        print(f"ALREADY_STOPPED queue_dir={args.queue_dir}")
    return 0


def cmd_direct(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description="Zero-token dynamic queue batch runner & local watchdog for run_codex.sh")
    ap.add_argument("-C", "--workdir", default=os.getcwd(), help="Repository working directory")
    ap.add_argument("--job", action="append", help="Job spec: topic=...,prompt=...,owns=a:b[,new_session=1][,research=1]")
    ap.add_argument("--spec", help="JSON file containing list of job objects")
    ap.add_argument("--status-md", help="Append-only status Markdown path (default: <batch-dir>/status.md)")
    ap.add_argument("--poll-sec", type=int, default=15, help="Local watchdog & queue-refill poll interval in seconds (default: 15)")
    ap.add_argument("--concurrency", type=int, default=0, help="Max simultaneous Codex slots (0 = read CODEX_CONCURRENT from AGENTS.md)")
    ap.add_argument("--stall-sec", type=int, default=1200, help="Kill worker after N seconds of zero events AND no active build/CPU (default: 1200)")
    ap.add_argument("--max-sec", type=int, default=5400, help="Hard batch wall-clock cap in seconds (default: 5400)")
    ap.add_argument("--stagger-sec", type=float, default=1.0, help="Delay between launching parallel workers (default: 1.0)")
    ap.add_argument("--json", action="store_true", help="Emit JSON batch report instead of compact table")
    args = ap.parse_args(argv)

    workdir = os.path.realpath(args.workdir)
    agents_cfg = read_agents_codex_config(workdir)
    if agents_cfg["delegation"] == "off":
        sys.stderr.write("ERROR: CODEX_DELEGATION=off in AGENTS.md; Codex delegation is disabled.\n")
        return 2
    eff_conc = agents_cfg["concurrent"] if args.concurrency <= 0 else max(1, min(agents_cfg["concurrent"], args.concurrency))
    try:
        jobs = load_jobs(args)
    except ValueError as exc:
        sys.stderr.write(f"ERROR: {exc}\n")
        return 2

    queue_dir = Path(tempfile.mkdtemp(prefix="codex-batch-", dir="/tmp"))
    status_md = Path(os.path.realpath(args.status_md)) if args.status_md else (queue_dir / "status.md")
    return run_queue_loop(
        workdir=workdir,
        jobs=jobs,
        queue_dir=queue_dir,
        status_md=status_md,
        concurrency=eff_conc,
        poll_sec=args.poll_sec,
        stall_sec=args.stall_sec,
        max_sec=args.max_sec,
        stagger_sec=args.stagger_sec,
        emit_stdout=True,
        json_out=args.json,
    )


def main() -> int:
    if len(sys.argv) >= 2 and sys.argv[1] in SUBCOMMANDS:
        sub = sys.argv[1]
        rest = sys.argv[2:]
        if sub == "start":
            return cmd_start(rest)
        if sub == "_supervise":
            return cmd_supervise(rest)
        if sub == "wait":
            return cmd_wait(rest)
        if sub == "enqueue":
            return cmd_enqueue(rest)
        if sub == "status":
            return cmd_status(rest)
        if sub == "stop":
            return cmd_stop(rest)
    return cmd_direct(sys.argv[1:])


if __name__ == "__main__":
    sys.exit(main())
