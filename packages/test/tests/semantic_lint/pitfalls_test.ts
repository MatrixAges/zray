import assert from 'node:assert/strict'
import { test } from 'node:test'
import createFixture from './fixture.ts'

type Example = {
    source: string
    file?: string
    warns: boolean
    extraFiles?: Record<string, string>
}

function pitfall(rule: string, examples: Record<string, Example>) {
    for (const [name, { source, file = 'main.zx', warns, extraFiles }] of Object.entries(examples)) {
        test(`pitfall lint / ${rule} / ${name}`, () => {
            const semantic =
                rule === 'discarded-allocating-call' ||
                rule === 'redundant-manual-ref-dispose-try' ||
                rule === 'signed-try-unsigned-or-zero' ||
                rule === 'masked-try-unsigned-or-zero'
            const files: Record<string, string> = { ...extraFiles, [file]: source }

            if (semantic && !('pkg.yaml' in files)) {
                files['pkg.yaml'] = 'name: pitfalls\nversion: 1.0.0\n\nexports:\n  .: main.zx\n'
            }

            const fixture = createFixture(files)

            try {
                const result = semantic ? fixture.run(['lint', '--semantic', file]) : fixture.run(['lint', file])
                assert.equal(result.status, 0, result.stderr)

                const findings = result.stderr.match(/(?:warning|error)\[.*$/gm) ?? []
                assert.equal(findings.length, warns ? 1 : 0, result.stderr)

                if (warns) {
                    assert.match(result.stderr, new RegExp(`warning\\[pitfall\\]:.*\\b${rule}:`))
                } else {
                    assert.doesNotMatch(result.stderr, new RegExp(rule))
                }
            } finally {
                fixture.cleanup()
            }
        })
    }
}

function scalar(body: string): string {
    return `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    ${body}
}
`
}

pitfall('loop-transient-buffer', {
    'uses only the length': {
        warns: true,
        source: scalar(`return loop({ i: 0, sum: 0 }, {
        while: state => state.i < in,
        next: state => {
            const tmp: u64[] = []
            const next_tmp = tmp.push(state.i).value

            state.sum += next_tmp.length
            state.i += 1
        },
        return: state => state.sum
    })`)
    },
    'keeps the buffer in state': {
        warns: false,
        source: `export type Input = u64

export type Output = u64[]

export default function (in: Input): Output {
    const out: u64[] = []

    return loop({ i: 0, out }, {
        while: state => state.i < in,
        next: state => {
            const tmp: u64[] = []

            state.out = tmp.push(state.i).value
            state.i += 1
        },
        return: state => state.out
    })
}
`
    }
})

function queue(step: string): string {
    return `export type Input = u64[]

export type Output = u64

export default function (in: Input): Output {
    return loop({ items: copy(in), count: 0 }, {
        while: state => state.items.is_not_empty,
        next: state => {
            ${step}
            state.count += 1
        },
        return: state => state.count
    })
}
`
}

pitfall('remove-front-in-loop', {
    tail: { warns: true, source: queue('state.items = state.items.tail') },
    slice: { warns: true, source: queue('state.items = state.items.slice(1, state.items.length)') },
    splice: { warns: true, source: queue('state.items = state.items.splice(0, 1, []).value') },
    pop: { warns: false, source: queue('state.items = state.items.pop().value') },
    'reads the tail without writing it back': {
        warns: false,
        source: `export type Input = u64[]

export type Output = u64

export default function (in: Input): Output {
    return loop({ items: in, i: 0 }, {
        while: state => state.i < state.items.length,
        next: state => {
            const rest = state.items.tail

            state.i += rest.length + 1
        },
        return: state => state.i
    })
}
`
    }
})

function listCall(body: string): string {
    return `${scalar(body)}
function makeList(x: u64): u64[] {
    return [x]
}
`
}

pitfall('discarded-allocating-call', {
    'discards a list': {
        warns: true,
        source: listCall(`const unused = makeList(in)

    return in`)
    },
    'discards a string': {
        warns: true,
        source: `import strings from "std:string"

export type Input = string[]

export type Output = u64

export default function (in: Input): Output {
    const unused = strings.join(",", in)

    return in.length
}
`
    },
    'uses the allocated list': {
        warns: false,
        source: listCall(`const items = makeList(in)

    return items.length`)
    },
    'ignores a pure scalar': {
        warns: false,
        source: scalar(`const unused = in + 1

    return in`)
    },
    'calls a void function': {
        warns: false,
        source: `${scalar(`requirePositive(in)

    return in`)}
function requirePositive(x: u64): void {
    if (x.is_zero) {
        throw error.Empty
    }
}
`
    }
})

function attempt(body: string): string {
    return `${scalar(body)}
function fallible(x: u64): u64 {
    if (x.is_zero) {
        throw error.Empty
    }

    return x + 1
}
`
}

pitfall('silent-try-discard', {
    'drops the error': {
        warns: true,
        source: attempt(`const [_, _] = try fallible(in)

    return in`)
    },
    'never reads the error': {
        warns: true,
        source: attempt(`const [err, val] = try fallible(in)

    return val.or_zero`)
    },
    'uses fallback on the optional result': {
        warns: false,
        source: attempt(`const [_, val] = try fallible(in)

    return val.or_zero`)
    },
    'handles the error': {
        warns: false,
        source: attempt(`const [err, val] = try fallible(in)

    if (err.is_not_null) {
        return 0
    }

    return val.or_zero`)
    }
})

pitfall('swappable-str-params', {
    'four adjacent fields': {
        warns: true,
        source: `export type Input = {
    a: string,
    b: string,
    c: string,
    d: string
}

export type Output = u64

export default function (in: Input): Output {
    return in.a.length + in.b.length + in.c.length + in.d.length
}
`
    },
    'four positional parameters': {
        warns: true,
        source: `export type Input = string

export type Output = string

export default function (in: Input): Output {
    return combine(
        in,
        "b",
        "c",
        "d"
    )
}

function combine(
    a: string,
    b: string,
    c: string,
    d: string
): string {
    return \`\${a}\${b}\${c}\${d}\`
}
`
    },
    'three fields and parameters': {
        warns: false,
        source: `export type Input = { a: string, b: string, c: string }

export type Output = string

export default function (in: Input): Output {
    return combine(in.a, in.b, in.c)
}

function combine(a: string, b: string, c: string): string {
    return \`\${a}\${b}\${c}\`
}
`
    },
    'interleaved fields': {
        warns: false,
        source: `export type Input = {
    a: string,
    n: u64,
    b: string,
    c: string,
    d: string
}

export type Output = u64

export default function (in: Input): Output {
    return in.a.length + in.n + in.b.length + in.c.length + in.d.length
}
`
    }
})

function kindMatch(body: string): string {
    return `export enum Kind {
    A,
    B,
    C
}

export type Input = { kind: Kind, opt?: Kind }

export type Output = u64

export default function (in: Input): Output {
    ${body}
}
`
}

const match_kind = `if (in.kind == Kind.A || in.kind == Kind.B) {
        return match in.kind {
            Kind.A => 1,
            Kind.B => 2,
            _ => 0
        }
    }`

pitfall('redundant-check-before-match', {
    'rechecks enum values': {
        warns: true,
        source: kindMatch(`${match_kind}

    return 0`)
    },
    'rechecks presence': {
        warns: true,
        source: kindMatch(`if (in.opt.is_not_null) {
        return match {
            in.opt.is_not_null => 1,
            _ => 0
        }
    }

    return 0`)
    },
    'narrows an optional before matching its value': {
        warns: false,
        source: kindMatch(`if (in.opt.is_not_null) {
        return match in.opt {
            Kind.A => 1,
            _ => 0
        }
    }

    return 0`)
    },
    'has an else branch': {
        warns: false,
        source: kindMatch(`${match_kind} else {
        return 3
    }`)
    }
})

const increment = scalar(`const x = in + 1

    return x`)

pitfall('assertless-test', {
    'only computes a value': { warns: true, file: 'foo_test.zx', source: increment },
    'throws on failure': {
        warns: false,
        file: 'bar_test.zx',
        source: scalar(`if (in != 1) {
        throw error.Failed
    }

    return in`)
    },
    'checks through a local helper': {
        warns: false,
        file: 'baz_test.zx',
        source: `${scalar(`runCase(in)

    return in`)}
function runCase(value: u64): void {
    const x = value + 1

    expectEq(x, 2)
}

function expectEq(actual: u64, expected: u64): void {
    if (actual != expected) {
        throw error.Failed
    }
}
`
    },
    'ordinary module': { warns: false, file: 'math_util.zx', source: increment }
})

pitfall('unchecked-hash-mul', {
    'checked multiplication after mixing': {
        warns: true,
        source: scalar(`const h = in ^ (in >> 33)

    return h * 0x9e3779b97f4a7c15`)
    },
    'wrapping multiplication after mixing': {
        warns: false,
        source: scalar(`const h = in ^ (in >> 33)

    return h *% 0x9e3779b97f4a7c15`)
    },
    'ordinary multiplication': { warns: false, source: scalar('return in * 100001') }
})

pitfall('copy-map-get-then-set', {
    'copies loop map entry then sets same key': {
        warns: true,
        source: `export type Input = u64[]

export type Output = u64

export default function (in: Input): Output {
    const init: Map<u64, u64[]> = Map.empty()

    return loop({ i: 0, m: init }, {
        while: s => s.i < in.length,
        next: s => {
            const k = in[s.i]
            const bucket = copy(s.m.get(k).or_empty)
            const next_bucket = bucket.push(s.i).value

            s.m = s.m.set(k, next_bucket).value
            s.i += 1
        },
        return: s => s.m.length
    })
}
`
    },
    'copies raw map lookup variable then sets same key': {
        warns: true,
        source: `export type Input = u64[]

export type Output = u64

export default function (in: Input): Output {
    const init: Map<u64, u64[]> = Map.empty()

    return loop({ i: 0, m: init }, {
        while: s => s.i < in.length,
        next: s => {
            const k = in[s.i]
            const raw = s.m.get(k)
            const bucket = copy(raw.or_empty)
            const next_bucket = bucket.push(s.i).value

            s.m = s.m.set(k, next_bucket).value
            s.i += 1
        },
        return: s => s.m.length
    })
}
`
    },
    'read-only copy without set': {
        warns: false,
        source: `export type Input = { m: Map<u64, u64[]>, k: u64 }

export type Output = u64

export default function (in: Input): Output {
    const bucket = copy(in.m.get(in.k).or_empty)

    return bucket.length
}
`
    },
    'sets a different key': {
        warns: false,
        source: `export type Input = { a: u64, b: u64 }

export type Output = u64

export default function (in: Input): Output {
    const init: Map<u64, u64[]> = Map.empty()

    return loop({ i: 0, m: init }, {
        while: s => s.i < 2,
        next: s => {
            const bucket = copy(s.m.get(in.a).or_empty)

            s.m = s.m.set(in.b, bucket).value
            s.i += 1
        },
        return: s => s.m.length
    })
}
`
    },
    'uses mut bucket projection': {
        warns: false,
        source: `export type Input = u64[]

export type Output = u64

export default function (in: Input): Output {
    const init: Map<u64, u64[]> = Map.empty()

    return loop({ i: 0, m: init }, {
        while: s => s.i < in.length,
        next: s => {
            const k = in[s.i]

            mut bucket = s.m.get(k) ?? []
            bucket = bucket.push(s.i).value
            s.i += 1
        },
        return: s => s.m.length
    })
}
`
    }
})

pitfall('prefer-mut-struct-roundtrip', {
    'round-trips helper return back into input state': {
        warns: true,
        source: `export type Stats = { count: u64 }

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return loop({ i: 0, stats: { count: 0 } }, {
        while: s => s.i < in,
        next: s => {
            s.stats = bumpCount(s.stats, 1)
            s.i += 1
        },
        return: s => s.stats.count
    })
}

function bumpCount(st: Stats, delta: u64): Stats {
    return { ...st, count: st.count + delta }
}
`
    },
    'one-shot pure transform without reassignment': {
        warns: false,
        source: `export type Stats = { count: u64 }

export type Input = { stats: Stats }

export type Output = u64

export default function (in: Input): Output {
    const derived = bumpCount(in.stats, 1)

    return derived.count
}

function bumpCount(st: Stats, delta: u64): Stats {
    return { ...st, count: st.count + delta }
}
`
    },
    'helper already uses mut parameter': {
        warns: false,
        source: `export type Stats = { count: u64 }

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return loop({ i: 0, stats: { count: 0 } }, {
        while: s => s.i < in,
        next: s => {
            bumpCount(mut s.stats, 1)
            s.i += 1
        },
        return: s => s.stats.count
    })
}

function bumpCount(mut st: Stats, delta: u64): void {
    st.count += delta
}
`
    }
})

pitfall('prefer-typed-json-decode', {
    'json.parse matched to JsonValue.Object with members.find static key warns': {
        warns: true,
        source: `import json from "std:json"
import { JsonValue } from "std:json"

export type Input = u8[]

export type Output = bool

export default function (in: Input): Output {
    const doc = json.parse(in)

    return match doc {
        JsonValue.Object(members) => members.find(m => m.key == "id").is_not_null,
        _ => false
    }
}
`
    },
    'json.tryParse with null check and loop over extracted fields with static key warns': {
        warns: true,
        source: `import json from "std:json"
import { JsonValue } from "std:json"

export type Input = u8[]

export type Output = u8[]

export default function (in: Input): Output {
    const doc = json.tryParse(in)

    if (doc.is_null) {
        return ""
    }

    const fields = match doc {
        JsonValue.Object(m) => m,
        _ => []
    }

    return loop({ i: 0, name: "" }, {
        while: s => s.i < fields.length,
        next: s => {
            const m = fields[s.i]

            s.name = match m.key {
                "name" => match m.value {
                    JsonValue.String(v) => v,
                    _ => s.name
                },
                _ => s.name
            }

            s.i += 1
        },
        return: s => s.name
    })
}
`
    },
    'try json.parse destructure with switch on m.key inside Object match warns': {
        warns: true,
        source: `import json from "std:json"
import { JsonValue } from "std:json"

export type Input = u8[]

export type Output = bool

export default function (in: Input): Output {
    const [err, doc] = try json.parse(in)

    if (err.is_not_null) {
        return false
    }

    return match doc {
        JsonValue.Object(members) => loop({ i: 0, ok: false }, {
            while: s => s.i < members.length,
            next: s => {
                const m = members[s.i]

                switch (m.key) {
                    case "id":
                        s.ok = true
                    default:
                        s.ok = s.ok
                }

                s.i += 1
            },
            return: s => s.ok
        }),
        _ => false
    }
}
`
    },
    'direct return of json.parse does not warn': {
        warns: false,
        source: `import json from "std:json"

import type { JsonValue } from "std:json"

export type Input = u8[]

export type Output = JsonValue

export default function (in: Input): Output {
    return json.parse(in)
}
`
    },
    'returning parsed JsonValue binding does not warn': {
        warns: false,
        source: `import json from "std:json"

import type { JsonValue } from "std:json"

export type Input = u8[]

export type Output = JsonValue

export default function (in: Input): Output {
    const doc = json.parse(in)

    return doc
}
`
    },
    'passing parsed JsonValue to helper does not warn': {
        warns: false,
        source: `import json from "std:json"

import type { JsonValue } from "std:json"

export type Input = u8[]

export type Output = u8[]

export default function (in: Input): Output {
    const doc = json.parse(in)

    return json.stringify(transform(doc))
}

function transform(v: JsonValue): JsonValue {
    return v
}
`
    },
    'dynamic field key lookup does not warn': {
        warns: false,
        source: `import json from "std:json"
import { JsonValue } from "std:json"

export type Input = { raw: u8[], field: u8[] }

export type Output = bool

export default function (in: Input): Output {
    const doc = json.parse(in.raw)

    return match doc {
        JsonValue.Object(members) => members.find(m => m.key == in.field).is_not_null,
        _ => false
    }
}
`
    },
    'typed json.decode does not warn': {
        warns: false,
        source: `import json from "std:json"

export type Event = { id: u64 }

export type Input = u8[]

export type Output = u64

export default function (in: Input): Output {
    const ev: Event = json.decode(in)

    return ev.id
}
`
    }
})

const stream_extra_files: Record<string, string> = {
    'pkg.yaml': `name: pitfalls
version: 1.0.0

exports:
  .: main.zx
native_interfaces:
  - specifier: zig:stream
    path: stream.d.zx
    module: stream
`,
    'stream.d.zx': `export enum Error {
    IoFailure
}

export declare ref Stream {
    ownership: owned,
    dispose: closeStream,
    sync: false
}

export declare function openStream(id: u64): Stream
export declare function tryRead(s: Stream, fail: bool): u64 throws { IoFailure }
export declare function closeStream(s: Stream): void
export declare function logStream(s: Stream): void
`
}

function streamMain(body: string, named: string[] = []): string {
    const named_import = named.length > 0 ? `import { ${named.join(', ')} } from "zig:stream"\n` : ''

    return `import stream from "zig:stream"
${named_import}
export type Input = bool

export type Output = u64

export default function (in: Input): Output {
    ${body}
}
`
}

pitfall('redundant-manual-ref-dispose-try', {
    'single owned ref dispose and rethrow': {
        warns: true,
        extraFiles: stream_extra_files,
        source: streamMain(
            `const s = stream.openStream(1)

    const [err, n] = try stream.tryRead(s, in)

    if (err.is_not_null) {
        closeStream(s)

        throw err
    }

    return n`,
            ['closeStream']
        )
    },
    'two owned refs LIFO dispose and rethrow': {
        warns: true,
        extraFiles: stream_extra_files,
        source: streamMain(
            `const a = stream.openStream(1)
    const b = stream.openStream(2)

    const [err, n] = try stream.tryRead(b, in)

    if (err.is_not_null) {
        closeStream(b)
        closeStream(a)

        throw err
    }

    return n`,
            ['closeStream']
        )
    },
    'fallback return does not warn': {
        warns: false,
        extraFiles: stream_extra_files,
        source: streamMain(
            `const s = stream.openStream(1)

    const [err, n] = try stream.tryRead(s, in)

    if (err.is_not_null) {
        closeStream(s)

        return 0
    }

    return n`,
            ['closeStream']
        )
    },
    'extra non-dispose call in error branch does not warn': {
        warns: false,
        extraFiles: stream_extra_files,
        source: streamMain(
            `const s = stream.openStream(1)

    const [err, n] = try stream.tryRead(s, in)

    if (err.is_not_null) {
        logStream(s)
        closeStream(s)

        throw err
    }

    return n`,
            ['closeStream', 'logStream']
        )
    },
    'non-dispose call only does not warn': {
        warns: false,
        extraFiles: stream_extra_files,
        source: streamMain(
            `const s = stream.openStream(1)

    const [err, n] = try stream.tryRead(s, in)

    if (err.is_not_null) {
        logStream(s)

        throw err
    }

    return n`,
            ['logStream']
        )
    },
    'direct try! does not warn': {
        warns: false,
        extraFiles: stream_extra_files,
        source: streamMain(`const s = stream.openStream(1)

    return try! stream.tryRead(s, in)`)
    }
})

pitfall('signed-try-unsigned-or-zero', {
    'unguarded i64.try_u32.or_zero warns': {
        warns: true,
        source: `export type Input = i64

export type Output = u32

export default function (in: Input): Output {
    return in.try_u32.or_zero
}
`
    },
    'unguarded i32.try_u16.or_zero warns': {
        warns: true,
        source: `export type Input = i32

export type Output = u16

export default function (in: Input): Output {
    return in.try_u16.or_zero
}
`
    },
    'guarded >= 0 ternary does not warn': {
        warns: false,
        source: `export type Input = i64

export type Output = u32

export default function (in: Input): Output {
    return in.is_non_negative ? in.try_u32.or_zero : 0
}
`
    },
    'guarded < 0 false-branch ternary does not warn': {
        warns: false,
        source: `export type Input = i64

export type Output = u32

export default function (in: Input): Output {
    return in.is_negative ? 6 : in.try_u32.or_zero
}
`
    },
    'early return on < 0 does not warn': {
        warns: false,
        source: `export type Input = i64

export type Output = u32

export default function (in: Input): Output {
    if (in.is_negative) {
        return 0
    }

    return in.try_u32.or_zero
}
`
    },
    'unsigned u64.try_u32.or_zero does not warn': {
        warns: false,
        source: `export type Input = u64

export type Output = u32

export default function (in: Input): Output {
    return in.try_u32.or_zero
}
`
    }
})

pitfall('masked-try-unsigned-or-zero', {
    'u64 masked with 255 .try_u8.or_zero warns': {
        warns: true,
        source: `export type Input = u64

export type Output = u8

export default function (in: Input): Output {
    return (in & 255).try_u8.or_zero
}
`
    },
    'shifted u64 masked with 0xff .try_u8.or_zero warns': {
        warns: true,
        source: `export type Input = u64

export type Output = u8

export default function (in: Input): Output {
    return ((in >> 8) & 0xff).try_u8.or_zero
}
`
    },
    'u64 masked with 65535 .try_u16.or_zero warns': {
        warns: true,
        source: `export type Input = u64

export type Output = u16

export default function (in: Input): Output {
    return (in & 65535).try_u16.or_zero
}
`
    },
    'u64 masked with 0xffffffff .try_u32.or_zero warns': {
        warns: true,
        source: `export type Input = u64

export type Output = u32

export default function (in: Input): Output {
    return (in & 0xffffffff).try_u32.or_zero
}
`
    },
    'partial mask 7 .try_u8.or_zero does not warn': {
        warns: false,
        source: `export type Input = u64

export type Output = u8

export default function (in: Input): Output {
    return (in & 7).try_u8.or_zero
}
`
    },
    'direct u64.trunc_u8 does not warn': {
        warns: false,
        source: `export type Input = u64

export type Output = u8

export default function (in: Input): Output {
    return in.trunc_u8
}
`
    }
})

test('pitfall lint / masked-try-unsigned-or-zero / signed i64 masked with 255 does not trigger masked rule', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: pitfalls\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
        'main.zx': `export type Input = i64

export type Output = u8

export default function (in: Input): Output {
    return (in & 255).try_u8.or_zero
}
`
    })

    try {
        const result = fixture.run(['lint', '--semantic', 'main.zx'])
        assert.equal(result.status, 0, result.stderr)
        assert.doesNotMatch(result.stderr, /masked-try-unsigned-or-zero/)
    } finally {
        fixture.cleanup()
    }
})

function duplicateBodyModule(linesCount: number, commentSuffix = ''): string {
    const bodyLines: string[] = []

    for (let i = 0; i < linesCount; i++) {
        bodyLines.push(`    const v${i}: u64 = in + ${i}`)
    }

    const extraComment = commentSuffix.length > 0 ? `\n\n    ${commentSuffix}` : ''
    const lastIdx = linesCount - 1

    return `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
${bodyLines.join('\n')}${extraComment}

    return v${lastIdx}
}
`
}

test('batch lint / cross-file duplicate function body > 20 lines warns', () => {
    const fixture = createFixture({
        'a.zx': duplicateBodyModule(20),
        'b.zx': duplicateBodyModule(20, '// extra comment')
    })

    try {
        const result = fixture.run(['lint', 'a.zx', 'b.zx'])
        assert.equal(result.status, 0, result.stderr)
        assert.match(
            result.stderr,
            /warning\[duplicate\]: b\.zx:\d+:1: function body \(\d+ lines\) duplicates a\.zx:\d+/
        )
    } finally {
        fixture.cleanup()
    }
})

test('batch lint / cross-file duplicate function body <= 20 lines does not warn', () => {
    const fixture = createFixture({
        'a.zx': duplicateBodyModule(19),
        'b.zx': duplicateBodyModule(19, '// extra comment')
    })

    try {
        const result = fixture.run(['lint', 'a.zx', 'b.zx'])
        assert.equal(result.status, 0, result.stderr)
        assert.doesNotMatch(result.stderr, /warning\[duplicate\]/)
    } finally {
        fixture.cleanup()
    }
})
