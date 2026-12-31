import argparse
import json
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parent
repo_root = root.parents[5]
parser = argparse.ArgumentParser()
parser.add_argument("--formatter", type=Path, default=None)
parser.add_argument("--no-format", action="store_true")
parser.add_argument("--skip-format", action="store_true")
args = parser.parse_args()


def resolve_formatter():
    if args.no_format or args.skip_format:
        return None
    if args.formatter is not None:
        candidate = args.formatter.resolve()
        return candidate if candidate.exists() else None
    for candidate in (
        repo_root / "zig-out/bin/zxc",
        repo_root / "packages/cli/zig-out/bin/zxc",
    ):
        if candidate.exists():
            return candidate
    return None


formatter = resolve_formatter()
keywords = json.loads((root / "keywords.json").read_text())
words = keywords + json.loads((root / "contextual_words.json").read_text())
unique_words = sorted(set(words))
max_len = max(len(word) for word in unique_words)
if max_len > 11:
    raise ValueError(f"Keyword exceeds 11-byte packed limit: {max_len}")


def symbol(word):
    if word == "_":
        return "Underscore"

    if word[0].isupper():
        return "Upper" + word

    return word[0].upper() + word[1:]


def pack_le(chunk):
    return int.from_bytes(chunk.encode("ascii"), "little")


def write_source(path, lines):
    source = "\n".join(lines)

    if len(source.splitlines()) > 360:
        raise ValueError(f"ZX source exceeds 360 lines: {path}")

    path.write_text(source)
    if formatter is not None:
        subprocess.run([str(formatter), "format", str(path), "--write"], check=True)


members = ["Root", "Dead"] + [symbol(word) for word in unique_words]
write_source(
    root / "keyword_model.zx",
    ["export enum Keyword {", "    " + ",\n    ".join(members), "}", ""],
)

arms = ",\n        ".join(f"Keyword.{symbol(word)} => true" for word in keywords)
is_keyword_source = f'''import {{ Keyword }} from "./keyword_model"

export type Input = Keyword

export type Output = bool

export default function (in: Input): Output {{
    return (
        match in {{
        {arms},
        _ => false
        }}
    )
}}
'''
write_source(root / "is_keyword.zx", [is_keyword_source])

short_entries = sorted(
    ((pack_le(word), len(word), symbol(word)) for word in unique_words if len(word) <= 8),
    key=lambda entry: entry[0],
)
long_entries = sorted(
    (
        (len(word), pack_le(word[:8]), pack_le(word[8:]), symbol(word))
        for word in unique_words
        if len(word) > 8
    ),
    key=lambda entry: (entry[0], entry[1], entry[2]),
)

word_lines = [
    'import { Keyword } from "./keyword_model"',
    "",
    "export type Input = {",
    "    word: u64,",
    "    tail: u64,",
    "    len: u64",
    "}",
    "",
    "export type Output = Keyword",
    "",
    "export default function (in: Input): Output {",
    "    if (in.len.is_zero || in.len > " + str(max_len) + ") {",
    "        return Keyword.Dead",
    "    }",
    "",
    "    if (in.len <= 8) {",
    "        return matchShort(in.word, in.len)",
    "    }",
    "",
    "    return matchLong(in.word, in.tail, in.len)",
    "}",
    "",
    "function matchShort(word: u64, len: u64): Keyword {",
    "    if (len.is_zero || (word >> ((len - 1) << 3)).is_zero) {",
    "        return Keyword.Dead",
    "    }",
    "",
    "    switch (word) {",
]

for val, _, sym in short_entries:
    word_lines.append(f"        case {val}: return Keyword.{sym}")

word_lines.extend(
    [
        "        default: return Keyword.Dead",
        "    }",
        "}",
        "",
        "function matchLong(lo: u64, tail: u64, len: u64): Keyword {",
    ]
)

long_by_len = {}
for length, lo, tail, sym in long_entries:
    long_by_len.setdefault(length, []).append((lo, tail, sym))

for length, items in sorted(long_by_len.items()):
    if len(items) == 1:
        lo, tail, sym = items[0]
        word_lines.extend(
            [
                f"    if (len == {length}) {{",
                f"        if (lo == {lo} && tail == {tail}) {{",
                f"            return Keyword.{sym}",
                "        }",
                "",
                "        return Keyword.Dead",
                "    }",
                "",
            ]
        )
    else:
        word_lines.append(f"    if (len == {length}) {{")
        word_lines.append("        return match {")
        for lo, tail, sym in items:
            word_lines.append(
                f"            lo == {lo} && tail == {tail} => Keyword.{sym},"
            )
        word_lines.extend(["            _ => Keyword.Dead", "        }", "    }", ""])

word_lines.extend(["    return Keyword.Dead", "}", ""])
write_source(root / "match_keyword_word.zx", word_lines)

span_lines = [
    'import bytes from "std:bytes"',
    "",
    'import { Keyword } from "./keyword_model"',
    'import matchKeywordWord from "./match_keyword_word"',
    "",
    "export type Input = {",
    "    source: u8[],",
    "    start: u64,",
    "    end: u64",
    "}",
    "",
    "export type Output = Keyword",
    "",
    "export default function (in: Input): Output {",
    "    if (in.end <= in.start) {",
    "        return Keyword.Dead",
    "    }",
    "",
    "    const len = in.end - in.start",
    "",
    f"    if (len > {max_len}) {{",
    "        return Keyword.Dead",
    "    }",
    "",
    "    if (len <= 8) {",
    "        const mask = 18446744073709551615 >> ((8 - len) << 3)",
    "",
    "        const word = match {",
    "            in.start + 8 <= in.source.length =>",
    "                bytes.readU64LeOrZero(in.source, in.start) & mask,",
    "            _ => packShort(in.source, in.start, len)",
    "        }",
    "",
    "        return matchKeywordWord({",
    "            word,",
    "            tail: 0,",
    "            len",
    "        })",
    "    }",
    "",
    "    const lo = bytes.readU64LeOrZero(in.source, in.start)",
    "    const b8: u64 = in.source[in.start + 8]",
    "    const b9: u64 = len >= 10 ? in.source[in.start + 9] : 0",
    "    const b10: u64 = len == 11 ? in.source[in.start + 10] : 0",
    "    const tail = b8 | (b9 << 8) | (b10 << 16)",
    "",
    "    return matchKeywordWord({",
    "        word: lo,",
    "        tail,",
    "        len",
    "    })",
    "}",
    "",
    "function packShort(source: u8[], start: u64, len: u64): u64 {",
    "    const empty: u64 = 0",
    "",
    "    const packed = loop({",
    "        index: empty,",
    "        word: empty",
    "    }, {",
    "        while: current => current.index < len,",
    "        next: current => {",
    "            const byte64: u64 = source[start + current.index]",
    "            current.word = current.word | (byte64 << (current.index << 3))",
    "            current.index += 1",
    "        }",
    "    })",
    "",
    "    return packed.word",
    "}",
    "",
]
write_source(root / "match_keyword.zx", span_lines)

packed_lines = [
    'import { Keyword } from "./keyword_model"',
    'import matchKeywordWord from "./match_keyword_word"',
    "",
    "export type Input = {",
    "    lo: u64,",
    "    hi: u64",
    "}",
    "",
    "export type Output = Keyword",
    "",
    "export default function (in: Input): Output {",
    "    const len = in.hi >> 24",
    "",
    f"    if (len.is_zero || len > {max_len}) {{",
    "        return Keyword.Dead",
    "    }",
    "",
    "    if (len <= 8) {",
    "        return matchKeywordWord({",
    "            word: in.lo,",
    "            tail: 0,",
    "            len",
    "        })",
    "    }",
    "",
    "    return matchKeywordWord({",
    "        word: in.lo,",
    "        tail: in.hi & 16777215,",
    "        len",
    "    })",
    "}",
    "",
]
write_source(root / "match_keyword_packed.zx", packed_lines)
