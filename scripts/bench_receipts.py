"""Validate benchmark receipts and synchronize their Markdown summaries."""

import argparse
import html
import json
import math
import os
from pathlib import Path, PureWindowsPath
import re
import subprocess
import sys
from datetime import datetime


SLUG = r"[a-z0-9_-]+"
BEGIN = re.compile(rf"<!-- bench:begin ({SLUG}) -->")
END = "<!-- bench:end -->"
LEAK = re.compile(
    r"/(?:users|home)/|[a-z]:[\\/]+users[\\/]+|\.(?:local|internal|corp|lan)\b"
    r"|(?<!\d)(?:192\.168|10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01]))\.",
    re.I,
)


def require(condition, field):
    if not condition:
        raise ValueError(f"missing or invalid {field}")


def string(value):
    return isinstance(value, str) and value.strip()


def number(value):
    return type(value) is int or (type(value) is float and math.isfinite(value))


def validate(data):
    require(isinstance(data, dict), "receipt object")
    version = data.get("schema_version")
    require(type(version) is int and version == 1, "schema_version (expected integer 1)")
    require(string(data.get("suite")), "suite")

    for key, pattern in (("id", SLUG), ("commit", r"[a-f0-9]{40}"),
                         ("date_utc", r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")):
        require(string(data.get(key)) and re.fullmatch(pattern, data[key]), key)

    try:
        datetime.strptime(data["date_utc"], "%Y-%m-%dT%H:%M:%SZ")
    except ValueError as error:
        raise ValueError("invalid date_utc") from error

    machine = data.get("machine")
    require(isinstance(machine, dict) and set(machine) == {"arch", "os", "cpu", "cores", "memory_gb"}, "machine")
    for key in ("arch", "os", "cpu"):
        require(string(machine[key]), f"machine.{key}")

    require(type(machine["cores"]) is int and machine["cores"] > 0, "machine.cores")
    require(number(machine["memory_gb"]) and machine["memory_gb"] > 0, "machine.memory_gb")

    tools = data.get("toolchains")
    require(isinstance(tools, dict) and tools and all(string(k) and string(v) for k, v in tools.items()), "toolchains")

    for key in ("watch_paths", "results", "caveats"):
        require(isinstance(data.get(key), list) and data[key], key)

    for path in data["watch_paths"]:
        require(string(path) and not PureWindowsPath(path).anchor and ".." not in path
                and "\\" not in path and "\0" not in path, "watch_paths")

    require(all(map(string, data["caveats"])), "caveats")
    for i, row in enumerate(data["results"]):
        require(isinstance(row, dict), f"results[{i}]")
        for key in ("name", "metric", "unit", "checksum", "notes"):
            if key in row or key in ("name", "metric", "unit"):
                require(string(row.get(key)), f"results[{i}].{key}")

        for key in ("value", "baseline", "ratio", "rss_mib"):
            if key in row or key == "value":
                require(number(row.get(key)), f"results[{i}].{key}")

    status = data.get("status", "current")
    historical = data.get("historical", False)
    require(status in ("current", "historical"), "status")
    require(type(historical) is bool and (not historical or status == "historical"), "historical/status")
    if "historical_reason" in data:
        require(string(data["historical_reason"]), "historical_reason")


def check_privacy(data):
    user = os.getenv("USER", "").strip().lower()
    identifier = None
    if len(user) >= 3 and user not in {"root", "user", "mac", "arm", "runner", "admin", "unknown"}:
        identifier = re.compile(rf"(?<!\w){re.escape(user)}(?!\w)", re.I)

    def scan(value, location):
        if isinstance(value, dict):
            for index, (key, item) in enumerate(value.items()):
                scan(key, f"{location} key #{index + 1}")
                scan(item, f"{location}.{key}")
        elif isinstance(value, list):
            for index, item in enumerate(value):
                scan(item, f"{location}[{index}]")
        elif isinstance(value, str) and (LEAK.search(value) or (identifier and identifier.search(value))):
            raise ValueError(f"possible private path, host or username in {location}")

    scan(data, "receipt")


def git(root, *args):
    return subprocess.run(["git", *args], cwd=root, text=True, capture_output=True)


def stale(root, data):
    if data.get("historical"):
        return False

    commit = data["commit"]
    result = git(root, "--literal-pathspecs", "diff", "--name-only", f"{commit}..HEAD", "--", *data["watch_paths"])
    if result.returncode:
        if git(root, "rev-parse", "--verify", "HEAD").returncode == 0 and git(
            root, "cat-file", "-e", f"{commit}^{{commit}}"
        ).returncode:
            print(f"{data['id']}: unknown commit {commit}, skipping freshness check", file=sys.stderr)
            return False

        raise ValueError(result.stderr.strip())

    return bool(result.stdout)


def escape(value):
    text = html.escape(str(value), quote=False)
    return text.replace("\\", "\\\\").replace("|", "\\|").replace("\r", "").replace("\n", "<br>")


def render(data):
    machine = data["machine"]
    tools = ", ".join(f"{k} {v}" for k, v in sorted(data["toolchains"].items()))
    profile = f"{machine['os']} {machine['arch']}, {machine['cpu']}, {machine['cores']} cores, {machine['memory_gb']} GB"
    header = (
        f"**Suite** {escape(data['suite'])} · **Commit** `{data['commit'][:9]}` `{data.get('status', 'current')}`"
        f" · **Date UTC** {data['date_utc']} · **Machine** {escape(profile)} · **Toolchains** {escape(tools)}"
    )

    rows = data["results"]
    columns = {"name": "Name", "metric": "Metric", "value": "Value", "unit": "Unit"}
    for key, label in (("baseline", "Baseline"), ("ratio", "Ratio"), ("rss_mib", "RSS (MiB)"),
                       ("checksum", "Checksum"), ("notes", "Notes")):
        if any(key in row for row in rows):
            columns[key] = label

    numeric = {"value", "baseline", "ratio", "rss_mib", "checksum"}
    table = [list(columns.values())]
    table.extend([escape(row.get(key, "")) for key in columns] for row in rows)
    widths = [max(4, *map(len, cells)) for cells in zip(*table)]
    lines = [header, ""]
    for index, cells in enumerate(table):
        aligned = [cell.rjust(w) if key in numeric else cell.ljust(w)
                   for key, cell, w in zip(columns, cells, widths)]
        lines.append("| " + " | ".join(aligned) + " |")
        if index == 0:
            rules = ["-" * (w - 1) + ":" if key in numeric else "-" * w for key, w in zip(columns, widths)]
            lines.append("| " + " | ".join(rules) + " |")

    lines.extend(["", "**Caveats**", ""])
    lines.extend(f"- {escape(item)}" for item in data["caveats"])
    if "historical_reason" in data:
        lines.append("- " + escape(data["historical_reason"]))

    return "\n" + "\n".join(lines) + "\n\n"


def sections(text):
    active = None
    offset = 0
    for line in text.splitlines(keepends=True):
        marker = line.strip()
        if marker.startswith("<!-- bench:"):
            match = BEGIN.fullmatch(marker)
            if match and active is None:
                active = match[1], offset + len(line)
            elif marker == END and active:
                yield active[0], active[1], offset
                active = None
            else:
                raise ValueError(f"unbalanced or malformed anchor {marker}")

        offset += len(line)

    if active:
        raise ValueError(f"missing end anchor for {active[0]}")


def run(args):
    root = args.repo_root
    if root is None:
        repo = git(None, "rev-parse", "--show-toplevel")
        if repo.returncode:
            raise ValueError(repo.stderr.strip())
        root = Path(repo.stdout.strip())

    docs = {}
    references = set()
    if args.render or args.check or args.docs or (root / "benchmarks/README.md").exists():
        for name in args.docs or ["benchmarks/README.md"]:
            path = root / name
            text = path.read_bytes().decode()
            try:
                blocks = list(sections(text))
            except ValueError as error:
                raise ValueError(f"{path}: {error}") from error

            docs[path] = text, blocks
            references.update(key for key, _, _ in blocks)

    receipts = {}
    files = sorted((root / "benchmarks/receipts").glob("*.json"))
    require(files, "benchmarks/receipts/*.json")
    for path in files:
        try:
            data = json.loads(path.read_bytes())
            if args.privacy_check or args.render or args.check or args.mark_stale:
                check_privacy(data)

            validate(data)
            key = data["id"]
            require(key == path.stem or key in references, f"id {key} for filename")
            require(key not in receipts, f"duplicate id {key}")
            receipts[key] = path, data
        except ValueError as error:
            raise ValueError(f"{path}: {error}") from error

    updates = {}
    failed = False
    if args.check_stale or args.mark_stale:
        for key, (path, data) in receipts.items():
            if stale(root, data):
                if args.mark_stale:
                    data.update(status="historical", historical=True)
                    updates[path] = json.dumps(data, indent=4, ensure_ascii=False) + "\n"
                else:
                    print(f"{path}: stale receipt {key}", file=sys.stderr)
                    failed = True

    if args.render or args.check:
        for path, (text, blocks) in docs.items():
            for key, start, end in reversed(blocks):
                require(key in receipts, f"receipt {key} referenced by {path}")
                expected = render(receipts[key][1])
                if text[start:end] != expected:
                    if args.render:
                        text = text[:start] + expected + text[end:]
                        updates[path] = text
                    else:
                        print(f"{path}: drift in {key}", file=sys.stderr)
                        failed = True

    if not failed:
        for path, content in updates.items():
            path.write_bytes(content.encode())

    return int(failed)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path)
    parser.add_argument("--docs", nargs="+", help="Markdown files relative to the repository")
    parser.add_argument("--validate", action="store_true")
    parser.add_argument("--privacy-check", action="store_true")

    for read, write in (("--check", "--render"), ("--check-stale", "--mark-stale")):
        group = parser.add_mutually_exclusive_group()
        group.add_argument(read, action="store_true")
        group.add_argument(write, action="store_true")

    try:
        return run(parser.parse_args(argv))
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
