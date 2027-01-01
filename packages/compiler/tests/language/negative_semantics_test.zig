const h = @import("../helpers.zig");

test "negative analyze: numeric if condition" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { if (in) { return 1 } return 0 }", .type_mismatch);
}

test "negative analyze: missing return path" {
    try h.analyzeCase("export type Input = bool\n export type Output = u64\n export default function (in: Input): Output { if (in) { return 1 } }", .return_path);
}

test "negative analyze: bare return needs void" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return }", .type_mismatch);
}

test "negative analyze: value returned as void" {
    try h.analyzeCase("export type Input = void\n export type Output = void\n export default function (in: Input): Output { return 1 }", .type_mismatch);
}

test "negative analyze: unreachable after return" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in\n const value = 1 }", .return_path);
}

test "negative analyze: duplicate local" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { const value = 1\n const value = 2\n return value }", .name);
}

test "negative analyze: unknown name" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return absent }", .name);
}

test "negative analyze: branch local cannot escape" {
    try h.analyzeCase("export type Input = bool\n export type Output = u64\n export default function (in: Input): Output { if (in) { const local = 1 } return local }", .name);
}

test "negative analyze: annotation mismatch" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { const value: bool = 1\n return in }", .type_mismatch);
}

test "negative analyze: object unknown field" {
    try h.analyzeCase("export type Input = void\n export type Output = { value?: u64 }\n export default function (in: Input): Output { return { extra: 1 } }", .name);
}

test "negative analyze: object missing required field" {
    try h.analyzeCase("export type Input = void\n export type Output = { value: u64 }\n export default function (in: Input): Output { return {} }", .type_mismatch);
}

test "negative analyze: invalid spread operand" {
    try h.analyzeCase("export type Input = u64\n export type Output = { value: u64 }\n export default function (in: Input): Output { return { ...in } }", .type_mismatch);
}

test "negative analyze: mixed list elements" {
    try h.analyzeCase("export type Input = void\n export type Output = u64[]\n export default function (in: Input): Output { return [1, true] }", .type_mismatch);
}

test "negative analyze: noninteger index" {
    try h.analyzeCase("export type Input = u64[]\n export type Output = u64\n export default function (in: Input): Output { return in[true] }", .type_mismatch);
}

test "negative analyze: unknown object member" {
    try h.analyzeCase("export type Input = { value: u64 }\n export type Output = u64\n export default function (in: Input): Output { return in.missing }", .name);
}

test "negative analyze: scalar length" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in.length }", .type_mismatch);
}

test "negative analyze: null requires optional" {
    try h.analyzeCase("export type Input = void\n export type Output = u64\n export default function (in: Input): Output { return null }", .type_mismatch);
}

test "negative analyze: coalesce requires optional" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in ?? 1 }", .type_mismatch);
}

test "negative analyze: conditional branches must agree" {
    try h.analyzeCase("export type Input = bool\n export type Output = u64\n export default function (in: Input): Output { return in ? 1 : false }", .type_mismatch);
}

test "negative analyze: map argument arity" {
    try h.analyzeCase("export type Input = u64[]\n export type Output = u64[]\n export default function (in: Input): Output { return in.map()[0] }", .type_mismatch);
}

test "negative analyze: map requires lambda" {
    try h.analyzeCase("export type Input = u64[]\n export type Output = u64[]\n export default function (in: Input): Output { return in.map(1)[0] }", .type_mismatch);
}

test "negative analyze: array map rejects excess parameters" {
    try h.analyzeCase("export type Input = u64[]\n export type Output = u64[]\n export default function (in: Input): Output { return in.map((item, index, source, extra) => item)[0] }", .type_mismatch);
}

test "negative analyze: filter predicate bool" {
    try h.analyzeCase("export type Input = u64[]\n export type Output = u64[]\n export default function (in: Input): Output { return in.filter(item => item)[0] }", .type_mismatch);
}

test "negative analyze: array reduce rejects extra arguments" {
    try h.analyzeCase("export type Input = u64[]\n export type Output = u64\n export default function (in: Input): Output { return in.reduce((sum, item) => sum + item, 0, 1)[1] }", .type_mismatch);
}

test "negative analyze: clone remains unsupported with arguments" {
    try h.analyzeCase("export type Input = u64[]\n export type Output = u64[]\n export default function (in: Input): Output { return in.clone(1) }", .unsupported);
}

test "negative analyze: push element mismatch" {
    try h.analyzeCase("export type Input = void\n export type Output = u64[]\n export default function (in: Input): Output { const values = [1]\n const [next, _] = values.push(true)\n return next }", .type_mismatch);
}

test "negative analyze: pop no arguments" {
    try h.analyzeCase("export type Input = void\n export type Output = u64[]\n export default function (in: Input): Output { const values = [1]\n const [next, _] = values.pop(1)\n return next }", .type_mismatch);
}

test "negative analyze: void tuple slot discarded" {
    try h.analyzeCase("export type Input = void\n export type Output = u64[]\n export default function (in: Input): Output { const values = [1]\n const [next, result] = values.push(2)\n return next }", .type_mismatch);
}

test "negative analyze: concat element type" {
    try h.analyzeCase("export type Input = void\n export type Output = u64[]\n export default function (in: Input): Output { const values = [1]\n const [next, _] = values.concat([true])\n return next }", .type_mismatch);
}

test "negative analyze: splice argument arity" {
    try h.analyzeCase("export type Input = void\n export type Output = u64[]\n export default function (in: Input): Output { const values = [1]\n const [next, _] = values.splice(0)\n return next }", .type_mismatch);
}

test "negative analyze: switch label type" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { switch (in) { case true: return 1\n default: return 0 } }", .type_mismatch);
}

test "negative analyze: dotted object update missing base field" {
    try h.analyzeCase("export type Input = { control: { phase: u64 } }\n export type Output = Input\n export default function (in: Input): Output { return { control.phase: 1 } }", .name);
}

test "negative analyze: dotted object update non-object intermediate" {
    try h.analyzeCase("export type Input = { count: u64 }\n export type Output = Input\n export default function (in: Input): Output { return { ...in, count.sub: 1 } }", .type_mismatch);
}

test "negative analyze: dotted object update unknown nested field" {
    try h.analyzeCase("export type Input = { inner: { x: u64 } }\n export type Output = Input\n export default function (in: Input): Output { return { ...in, inner.missing: 1 } }", .name);
}

test "negative analyze: optional coalesce T? ?? T? rejected when assigned to non-optional T" {
    try h.analyzeCase("export type Input = { a?: u64, b?: u64 }\n export type Output = u64\n export default function (in: Input): Output { return in.a ?? in.b }", .type_mismatch);
}

test "negative analyze: optional coalesce rejects mismatched optional peer T? ?? U?" {
    try h.analyzeCase("export type Input = { a?: u64, b?: string }\n export type Output = u64?\n export default function (in: Input): Output { return in.a ?? in.b }", .type_mismatch);
}

test "negative analyze: Set.keys is rejected" {
    try h.analyzeCase("export type Input = Set<u32>\n export type Output = u32[]\n export default function (in: Input): Output { return in.keys }", .type_mismatch);
}

test "negative analyze: mut projection on Map.values read-only view fails ownership" {
    try h.analyzeCase(
        \\export type Input = { m: Map<string, u64> }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\  const m = copy(in.m)
        \\  mut vs = m.values
        \\  vs[0] = 1
        \\  return vs[0]
        \\}
    , .ownership);
}

test "negative analyze: live Map.values view conflicts with mut map projection" {
    try h.analyzeCase(
        \\export type Input = { m: Map<string, u64> }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\  const m = copy(in.m)
        \\  const vs = m.values
        \\  mut slot = m.get("a") ?? 0
        \\  slot += 1
        \\  return vs.length + slot
        \\}
    , .ownership);
}

test "negative analyze: unproven u64 to u32 direct rejected" {
    try h.analyzeCase("export type Input = { x: u64 }\n export type Output = u32\n export default function (in: Input): Output { return in.x }", .type_mismatch);
}

test "negative analyze: unproven u64 shift right 16 to u32 rejected" {
    try h.analyzeCase("export type Input = { x: u64 }\n export type Output = u32\n export default function (in: Input): Output { return in.x >> 16 }", .type_mismatch);
}

test "negative analyze: unproven u64 remainder by u64 to u32 rejected" {
    try h.analyzeCase("export type Input = { x: u64, y_u64: u64 }\n export type Output = u32\n export default function (in: Input): Output { return in.x % in.y_u64 }", .type_mismatch);
}

test "negative analyze: mutable u64 binding reassigned cannot narrow to u8" {
    try h.analyzeCase(
        \\export type Input = { big: u64 }
        \\export type Output = u8
        \\export default function (in: Input): Output {
        \\  const box = { v: 31 }
        \\  mut m = box.v
        \\  m = in.big
        \\  const res: u8 = m
        \\  return res
        \\}
    , .type_mismatch);
}

test "negative analyze: wrapping subtract cannot prove bounded unsigned narrowing" {
    try h.analyzeCase(
        \\export type Input = { u16_a: u16, u16_b: u16 }
        \\export type Output = u16
        \\export default function (in: Input): Output {
        \\  const a32: u32 = in.u16_a
        \\  const b32: u32 = in.u16_b
        \\  return a32 -% b32
        \\}
    , .type_mismatch);
}

test "negative analyze: bounded loop rejects read after s.wi += 1 in same iteration" {
    try h.analyzeCase(
        \\export type Input = void
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\  return loop({ wi: 0, acc: 0 }, {
        \\    while: s => s.wi < 1024,
        \\    next: s => {
        \\      s.wi += 1
        \\      const bad: u16 = s.wi << 6
        \\      s.acc += bad
        \\    },
        \\    return: s => s.acc
        \\  })
        \\}
    , .type_mismatch);
}

test "negative analyze: bounded loop rejects non-monotonic write to induction variable" {
    try h.analyzeCase(
        \\export type Input = { next_wi: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\  return loop({ wi: 0, acc: 0 }, {
        \\    while: s => s.wi < 1024,
        \\    next: s => {
        \\      const bad: u16 = s.wi << 6
        \\      s.acc += bad
        \\      s.wi = in.next_wi
        \\    },
        \\    return: s => s.acc
        \\  })
        \\}
    , .type_mismatch);
}

test "negative analyze: loop return callback does not inherit while condition upper bound" {
    try h.analyzeCase(
        \\export type Input = void
        \\export type Output = u16
        \\export default function (in: Input): Output {
        \\  return loop({ wi: 0 }, {
        \\    while: s => s.wi < 1024,
        \\    next: s => { s.wi += 1 },
        \\    return: s => s.wi << 6
        \\  })
        \\}
    , .type_mismatch);
}
