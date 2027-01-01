const h = @import("../helpers.zig");

test "positive analyze: void explicit return" {
    try h.analyzeCase("export type Input = void\n export type Output = void\n export default function (in: Input): Output { return }", null);
}

test "positive analyze: void implicit return" {
    try h.analyzeCase("export type Input = void\n export type Output = void\n export default function (in: Input): Output {  }", null);
}

test "positive analyze: else if exhaustive" {
    try h.analyzeCase("export type Input = i64\n export type Output = u64\n export default function (in: Input): Output { if (in < 0) { return 1 } else if (in == 0) { return 2 } else { return 3 } }", null);
}

test "positive analyze: nested scope shadows outer" {
    try h.analyzeCase("export type Input = bool\n export type Output = u64\n export default function (in: Input): Output { const value = 1\n if (in) { const value = 2\n return value } return value }", null);
}

test "positive analyze: object shorthand" {
    try h.analyzeCase("export type Input = u64\n export type Output = { value: u64 }\n export default function (in: Input): Output { const value = in\n return { value } }", null);
}

test "positive analyze: typed empty tuple" {
    try h.analyzeCase("export type Input = void\n export type Output = void\n export default function (in: Input): Output { const pair: [] = []\n const [] = pair\n return }", null);
}

test "positive analyze: typed nested lists" {
    try h.analyzeCase("export type Input = void\n export type Output = u64[][]\n export default function (in: Input): Output { return [[], [1, 2]] }", null);
}

test "positive analyze: optional tuple payload" {
    try h.analyzeCase("export type Input = void\n export type Output = [u64?, bool]\n export default function (in: Input): Output { return [null, true] }", null);
}

test "positive analyze: empty map" {
    try h.analyzeCase("export type Input = void\n export type Output = u64[]\n export default function (in: Input): Output { const values: u64[] = []\n return values.map(item => item + 1)[0] }", null);
}

test "positive analyze: empty reduce" {
    try h.analyzeCase("export type Input = void\n export type Output = u64\n export default function (in: Input): Output { const values: u64[] = []\n return values.reduce((sum, item) => sum + item, 9)[1] }", null);
}

test "positive analyze: string length" {
    try h.analyzeCase("export type Input = string\n export type Output = u64\n export default function (in: Input): Output { return in.length }", null);
}

test "positive analyze: block lambda" {
    try h.analyzeCase("export type Input = u64[]\n export type Output = u64[]\n export default function (in: Input): Output { return in.map(item => { return item })[0] }", null);
}

test "positive analyze: dotted object spread two and three levels" {
    try h.analyzeCase(
        \\export type Input = { control: { phase: u64, depth: u64 }, a: { b: { c: u64, d: bool } } }
        \\export type Output = Input
        \\export default function (in: Input): Output {
        \\  const inferred = { ...in, control.phase: 2 }
        \\  return { ...inferred, a.b.c: 99 }
        \\}
    , null);
}

test "positive analyze: multiple sibling dotted updates and optional coercion" {
    try h.analyzeCase(
        \\export type Input = { control: { phase: u64, depth: u64, opt?: u64 }, count: u64 }
        \\export type Output = Input
        \\export default function (in: Input): Output {
        \\  return { ...in, control.phase: 2, control.depth: 7, control.opt: 5 }
        \\}
    , null);
}

test "positive analyze: chained optional coalesce T? ?? T? -> T? and final fallback T" {
    try h.analyzeCase(
        \\export type Input = { a?: u64, b?: u64, c?: u64, fallback: u64 }
        \\export type Output = { opt: u64?, val: u64 }
        \\export default function (in: Input): Output {
        \\  const opt = in.a ?? in.b ?? in.c
        \\  const val = in.a ?? in.b ?? in.fallback
        \\  return { opt, val }
        \\}
    , null);
}

test "positive analyze: coalesce preserves empty list literal, integer literal, map mut projection, and match arm probing" {
    try h.analyzeCase(
        \\export type Input = { xs?: u32[], b?: u8, m: Map<string, u32[]>, flag: bool, other?: u32[] }
        \\export type Output = u32[]
        \\export default function (in: Input): Output {
        \\  const list = in.xs ?? []
        \\  const byte_val: u8 = in.b ?? 1
        \\  const maybe_list: u32[]? = match in.flag { true => in.xs ?? in.other, _ => null }
        \\  const copy_m = copy(in.m)
        \\  mut bucket = copy_m.get("k") ?? []
        \\  bucket = bucket.push(byte_val).value
        \\  return (maybe_list ?? list).concat(bucket).value
        \\}
    , null);
}

test "positive analyze: Map.values, Map.keys, Set.values borrowed views and filter" {
    try h.analyzeCase(
        \\export type Input = { m: Map<string, u64>, s: Set<u32> }
        \\export type Output = { vals: u64[], keys: string[], svals: u32[], pos: u64 }
        \\export default function (in: Input): Output {
        \\  const vals = in.m.values
        \\  const keys = in.m.keys
        \\  const svals = in.s.values
        \\  const pos = in.m.values.filter(v => v > 0).value.length
        \\  return { vals, keys, svals, pos }
        \\}
    , null);
}

test "positive analyze: Map.values.length released before mut map projection" {
    try h.analyzeCase(
        \\export type Input = { m: Map<string, u64> }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\  const m = copy(in.m)
        \\  const n = m.values.length
        \\  mut slot = m.get("a") ?? 0
        \\  slot += 1
        \\  return n + slot
        \\}
    , null);
}

test "positive analyze: bounded unsigned narrowing proofs" {
    try h.analyzeCase(
        \\export type Input = { hash: u64, shift: u32, limit_u32: u32, val_u32: u32, u8_a: u8, u8_b: u8, u16_start: u16, u16_end: u16, cond: bool, x: u64, y: u64 }
        \\export type Output = { chunk32: u32, chunk8: u8, ring: u32, hi16: u16, lo16: u16, or8: u8, diff16: u16, branch8: u8 }
        \\export default function (in: Input): Output {
        \\  const h64: u64 = in.limit_u32
        \\  const max64: u64 = in.limit_u32
        \\  const chunk32: u32 = (in.hash >> in.shift) & 31
        \\  const chunk8: u8 = (in.hash >> in.shift) & 31
        \\  const ring: u32 = (h64 + 1) % max64
        \\  const hi16: u16 = in.val_u32 >> 16
        \\  const lo16: u16 = in.val_u32 & 65535
        \\  const a32: u32 = in.u8_a
        \\  const b32: u32 = in.u8_b
        \\  const or8: u8 = a32 | b32
        \\  const s32: u32 = in.u16_start
        \\  const e32: u32 = in.u16_end
        \\  const diff16: u16 = e32 - s32
        \\  const branch_tmp = in.cond ? (in.x & 7) : (in.y & 15)
        \\  const branch8: u8 = branch_tmp
        \\  return { chunk32, chunk8, ring, hi16, lo16, or8, diff16, branch8 }
        \\}
    , null);
}

test "positive analyze: bounded loop induction variable unsigned narrowing" {
    try h.analyzeCase(
        \\export type Input = { cond: bool, end16: u16, w1: u16 }
        \\export type Output = { a: u64, b: u64, c: u64, last: u64 }
        \\export default function (in: Input): Output {
        \\  const a = loop({ wi: 0, count: 0 }, {
        \\    while: s => s.wi < 1024,
        \\    next: s => {
        \\      s.count += 1
        \\      if (in.cond) {
        \\        const base: u16 = s.wi << 6
        \\        s.count += base
        \\      }
        \\      s.wi += 1
        \\    },
        \\    return: s => s.count
        \\  })
        \\  const e32: u32 = in.end16
        \\  const b = loop({ v: 0, acc: 0 }, {
        \\    while: s => s.v <= e32,
        \\    next: s => {
        \\      const cur16: u16 = s.v
        \\      s.acc += cur16
        \\      s.v = s.v + 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\  const c = loop({ wi: 0, sum: 0 }, {
        \\    while: s => s.wi <= in.w1 && s.wi < 1024,
        \\    next: s => {
        \\      const b16: u16 = s.wi << 6
        \\      s.sum += b16
        \\      s.wi += 1
        \\    },
        \\    return: s => s.sum
        \\  })
        \\  const last = loop(0, {
        \\    while: i => i < 200,
        \\    next: i => {
        \\      if (in.cond) {
        \\        const byte: u8 = i
        \\        if (byte.is_zero) {
        \\          i += 1
        \\        } else {
        \\          i += 1
        \\        }
        \\      } else {
        \\        i += 1
        \\      }
        \\    }
        \\  })
        \\  return { a, b, c, last }
        \\}
    , null);
}
