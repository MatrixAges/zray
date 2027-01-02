import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { test } from 'node:test'
import createFixture from './fixture.ts'

const executable = resolve(process.argv[2])

function identityFn(body = 'return in'): string {
    return `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    ${body}
}
`
}

test('policy lint / .d.zx ref order and 360-line limit match built-in rules', () => {
    const valid_dzx = `export type Handle = u64

export enum Kind {
    Fast,
    Slow
}

export declare ref Conn {
    ownership: borrowed
}

export declare function read(c: Conn, x: Handle): Handle concurrent
`
    const type_after_ref = `export declare ref Conn {
    ownership: borrowed
}

export type Handle = u64

export declare function read(c: Conn): Handle concurrent
`
    const long_lines = Array.from({ length: 365 }, (_, i) => `export type T${i} = u64`).join('\n')

    const fixture = createFixture({
        'ok.d.zx': valid_dzx,
        'after_ref.d.zx': type_after_ref,
        'too_long.d.zx': `${long_lines}\n`
    })

    try {
        const ok = fixture.run(['lint', 'ok.d.zx'])
        assert.equal(ok.status, 0, ok.stderr)

        const bad_order = fixture.run(['lint', 'after_ref.d.zx'])
        assert.equal(bad_order.status, 1, bad_order.stderr)
        assert.match(bad_order.stderr, /interface types must precede function declarations/)

        const bad_len = fixture.run(['lint', 'too_long.d.zx'])
        assert.equal(bad_len.status, 1, bad_len.stderr)
        assert.match(bad_len.stderr, /exceed the lint limit of 360/)
    } finally {
        fixture.cleanup()
    }
})

test('policy lint / filename enforces snake_case and valid multi-dot suffixes across single, semantic, and workspace', () => {
    const valid_state = `import { createState } from "std:state"

export type Counter = {
    count: u64
}

export const counter = createState<Counter>({
    name: "counter",
    initialState: { count: 0 }
})
`
    const valid_rx = `<Module>
    <Args in={u64} out={u64} />

    <Return value={$in} />
</Module>
`
    const ok_fixture = createFixture({
        'pkg.yaml': 'name: valid-names\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
        'main.zx': `import helper from "./sub_helper"

${identityFn('return helper(in) + 1')}`,
        'sub_helper.zx': identityFn(),
        'native_api.d.zx': 'export declare function ping(in: u64): u64 concurrent\n',
        'app.state.zx': valid_state,
        'flow.rx': valid_rx,
        'app.entry.rx': valid_rx,
        'labels/PascalLabel.zx': identityFn()
    })

    try {
        for (const f of [
            'main.zx',
            'sub_helper.zx',
            'native_api.d.zx',
            'app.state.zx',
            'flow.rx',
            'app.entry.rx',
            'labels/PascalLabel.zx'
        ]) {
            const res = ok_fixture.run(['lint', f])
            assert.equal(res.status, 0, `${f}: ${res.stderr}`)
        }
    } finally {
        ok_fixture.cleanup()
    }

    for (const bad_name of ['BadName.zx', 'kebab-case.rx', 'foo.bar.zx', 'foo.state.rx', 'foo.store.zx']) {
        const bad_fixture = createFixture({
            [bad_name]: bad_name.endsWith('.rx') ? valid_rx : identityFn()
        })

        try {
            const res = bad_fixture.run(['lint', bad_name])
            assert.equal(res.status, 1, `${bad_name}: ${res.stderr}`)
            assert.match(res.stderr, /error\[filename\]:.*snake_case/, `${bad_name}: ${res.stderr}`)
        } finally {
            bad_fixture.cleanup()
        }
    }

    const removed_store_fixture = createFixture({
        'legacy.store.rx':
            '<Store name="legacy" version={1}><Object name="box"><Field name="n" type={u64} value={1} /></Object></Store>\n'
    })

    try {
        const res = removed_store_fixture.run(['lint', 'legacy.store.rx'])
        assert.equal(res.status, 1, res.stderr)
        assert.match(res.stderr, /\.store\.rx has been removed/, res.stderr)
    } finally {
        removed_store_fixture.cleanup()
    }

    const sem_bad = createFixture({
        'pkg.yaml': 'name: sem-names\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
        'main.zx': `import badHelper from "./BadHelper"

${identityFn('return badHelper(in) + 1')}`,
        'BadHelper.zx': identityFn()
    })

    try {
        const res = sem_bad.run(['lint', 'main.zx', '--semantic'])
        assert.equal(res.status, 1, res.stderr)
        assert.match(res.stderr, /error\[filename\]:.*BadHelper\.zx:/)
    } finally {
        sem_bad.cleanup()
    }
})

test('policy lint / AST micro-wrapper rejects pure intra-package forwarders and exempts adapters and non-trivial modules', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: micro-wrap\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
        'helper.zx': identityFn('return in + 1'),
        'other.zx': identityFn('return in + 2'),
        'make_box.zx': `export type Input = u64

export type Output = { x: u64 }

export default function (in: Input): Output {
    return { x: in + 1 }
}
`,
        'take.zx': `export type Input = { b: u64 }

export type Output = u64

export default function (in: Input): Output {
    return in.b + 1
}
`,
        'wrap.zx': `import helper from "./helper"

${identityFn('return helper(in)')}`,
        'wrap_field_in.zx': `import helper from "./helper"

export type Input = { x: u64 }

export type Output = u64

export default function (in: Input): Output {
    return helper(in.x)
}
`,
        'wrap_field_out.zx': `import makeBox from "./make_box"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return makeBox(in).x
}
`,
        'wrap_comp.zx': `import helper from "./helper"
import other from "./other"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return other(helper(in))
}
`,
        'wrap_rename.zx': `import take from "./take"

export type Input = { a: u64 }

export type Output = u64

export default function (in: Input): Output {
    return take({ b: in.a })
}
`,
        'main.zx': `import helper from "./helper"

${identityFn('return helper(in)')}`,
        'const.zx': `import helper from "./helper"

${identityFn('return helper(in)')}`,
        'model.zx': `import helper from "./helper"

${identityFn('return helper(in)')}`,
        'types.zx': `import helper from "./helper"

${identityFn('return helper(in)')}`,
        'packages/std/src/trim.zx': `import helper from "./helper"

${identityFn('return helper(in)')}`,
        'index.zx': `export { default as helper } from "./helper"
export { default as wrap } from "./wrap"
`,
        'plus_one.zx': `import helper from "./helper"

${identityFn('return helper(in) + 1')}`,
        'compute.zx': `import take from "./take"

export type Input = { a: u64 }

export type Output = u64

export default function (in: Input): Output {
    return take({ b: in.a + 1 })
}
`,
        'branch.zx': `import helper from "./helper"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    if (in.is_zero) {
        return 0
    }

    return helper(in)
}
`,
        'std_adapter.zx': `import strings from "std:string"

export type Input = string

export type Output = string

export default function (in: Input): Output {
    return strings.copy(in)
}
`
    })

    try {
        const bad = fixture.run(['lint', 'wrap.zx'])
        assert.equal(bad.status, 1, bad.stderr)
        assert.match(bad.stderr, /error\[micro-wrapper\]: wrap\.zx:.*helper/)

        const sem = fixture.run(['lint', 'wrap.zx', '--semantic'])
        assert.equal(sem.status, 1, sem.stderr)
        assert.match(sem.stderr, /error\[micro-wrapper\]:.*wrap\.zx:/)

        for (const [file, pattern] of [
            ['wrap_field_in.zx', /error\[micro-wrapper\]: wrap_field_in\.zx:.*helper/],
            ['wrap_field_out.zx', /error\[micro-wrapper\]: wrap_field_out\.zx:.*makeBox/],
            ['wrap_comp.zx', /error\[micro-wrapper\]: wrap_comp\.zx:.*other/],
            ['wrap_rename.zx', /error\[micro-wrapper\]: wrap_rename\.zx:.*take/]
        ] as const) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, pattern, `${file}: ${res.stderr}`)
        }

        for (const allowed of [
            'main.zx',
            'packages/std/src/trim.zx',
            'const.zx',
            'model.zx',
            'types.zx',
            'plus_one.zx',
            'compute.zx',
            'branch.zx',
            'std_adapter.zx'
        ]) {
            const res = fixture.run(['lint', allowed])
            assert.equal(res.status, 0, `${allowed}: ${res.stderr}`)
        }
    } finally {
        fixture.cleanup()
    }
})

test('policy lint / AR-26 warns with non-blocking hint on single-Call fake RX and exempts entries, pipelines, and control flows', () => {
    const single_call = `<Module>
    <Args in={u64} out={u64} />

    <Call fn="step" in={$in} />

    <Return value={$ctx.step} />
</Module>
`
    const fixture = createFixture({
        'step.zx': identityFn('return in + 1'),
        'other.zx': identityFn('return in + 2'),
        'build.zx': identityFn('return in'),
        'fake_single.rx': single_call,
        'delegate.rx': '<Module fn="step" />\n',
        'app.entry.rx': single_call,
        'entry.rx': single_call,
        'main.rx': single_call,
        'examples/demo.rx': single_call,
        'build_wrap.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="build" in={$in} />

    <Return value={$ctx.build} />
</Module>
`,
        'with_branch.rx': `<Module>
    <Args in={u64} out={u64} />

    <If on={$in.is_zero}>
        <Return value={0} />
    </If>

    <Call fn="step" in={$in} />

    <Return value={$ctx.step} />
</Module>
`,
        'two_calls.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="step" in={$in} />

    <Call fn="other" />

    <Return value={$ctx.other} />
</Module>
`,
        'module_call.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call module="sub_flow" in={$in} />

    <Return value={$ctx.sub_flow} />
</Module>
`
    })

    try {
        const fake_res = fixture.run(['lint', 'fake_single.rx'])
        assert.equal(fake_res.status, 0, fake_res.stderr)
        assert.match(fake_res.stderr, /hint\[fake-rx\]: fake_single\.rx:/)

        for (const exempt of [
            'delegate.rx',
            'app.entry.rx',
            'entry.rx',
            'main.rx',
            'examples/demo.rx',
            'build_wrap.rx',
            'with_branch.rx',
            'two_calls.rx',
            'module_call.rx'
        ]) {
            const res = fixture.run(['lint', exempt])
            assert.equal(res.status, 0, `${exempt}: ${res.stderr}`)
            assert.doesNotMatch(res.stderr, /hint\[fake-rx\]/, `${exempt}: ${res.stderr}`)
        }
    } finally {
        fixture.cleanup()
    }
})

test('policy lint / boundary enforces zig:* rules, memory/atomic escapes, RX memory.*, and std opaque/atomic rules', () => {
    const fixture = createFixture({
        'raw.d.zx': 'export declare function rawOp(in: u64): u64 concurrent\n',
        'user_with_iface.zx': `import { rawOp } from "zig:raw"

${identityFn('return rawOp(in)')}`,
        'user_no_iface.zx': `import { rawOp } from "zig:missing"

${identityFn('return rawOp(in)')}`,
        'packages/compiler/src/raw.d.zx': 'export declare function rawOp(in: u64): u64 concurrent\n',
        'packages/compiler/src/core_zig.zx': `import { rawOp } from "zig:raw"

${identityFn('return rawOp(in)')}`,
        'bad_mem_write.zx': `import memory from "std:memory"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    memory.writeU64(0, in)

    return in
}
`,
        'bad_mem_atomic.zx': `import mem from "std:memory"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return mem.loadAtomic(in)
}
`,
        'bad_bytes_atomic.zx': `import bytes from "std:bytes"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return bytes.loadAtomic(in)
}
`,
        'bad_rx_mem.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="memory.writeU64" in={$in} />

    <Return value={$in} />
</Module>
`,
        'packages/std/interfaces/bad_std.d.zx': `export type Box = mutable_opaque

export declare function loadAtomicU64(ptr: Box): u64 concurrent
`
    })

    try {
        const user_ok = fixture.run(['lint', 'user_with_iface.zx'])
        assert.equal(user_ok.status, 0, user_ok.stderr)

        const no_iface = fixture.run(['lint', 'user_no_iface.zx'])
        assert.equal(no_iface.status, 1, no_iface.stderr)
        assert.match(no_iface.stderr, /error\[boundary\]:.*zig:missing/)

        const core_zig = fixture.run(['lint', 'packages/compiler/src/core_zig.zx'])
        assert.equal(core_zig.status, 1, core_zig.stderr)
        assert.match(core_zig.stderr, /error\[boundary\]:.*zig:raw/)

        for (const [file, pattern] of [
            ['bad_mem_write.zx', /error\[boundary\]:.*memory\.writeU64/],
            ['bad_mem_atomic.zx', /error\[boundary\]:.*mem\.loadAtomic/],
            ['bad_bytes_atomic.zx', /error\[boundary\]:.*bytes\.loadAtomic/],
            ['bad_rx_mem.rx', /error\[boundary\]:.*memory\.writeU64/],
            ['packages/std/interfaces/bad_std.d.zx', /error\[boundary\]:.*mutable_opaque/]
        ] as const) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, pattern, `${file}: ${res.stderr}`)
        }
    } finally {
        fixture.cleanup()
    }
})

test('policy lint / DX-142 allows multi-named export functions, enforces camelCase and const-file, and runs E2E', () => {
    const fixture = createFixture({
        'pkg.yaml': `name: dx142-policy
version: 1.0.0

entry: main.rx
`,
        'lib.zx': `export type Input = u64

export type Output = u64

export function beforeDefault(x: u64): u64 {
    return x + 1
}

export default function (in: Input): Output {
    return beforeDefault(in) + add(in, 2)
}

export function add(a: u64, b: u64): u64 {
    return a + b
}

export function pushItem(mut items: u32[], v: u32): void {
    items = items.push(v).value
}

export function pickFirst<T>(a: T, b: T): T {
    return a
}
`,
        'barrel/index.zx': 'export { add, pickFirst, pushItem } from "../lib"\n',
        'compute.zx': `import { add, pickFirst, pushItem } from "./barrel"

export type Input = { a: u64, b: u64, item: u32 }

export type Output = u64

export default function (in: Input): Output {
    const seed: u32[] = []

    mut items = seed

    pushItem(mut items, in.item)

    const chosen = pickFirst(in.a, in.b)
    const label = pickFirst("ok", "no")

    return add(chosen, label.length + items.length)
}
`,
        'main.rx': `<Module>
    <Args in={{ a: u64, b: u64, item: u32 }} out={{ direct_sum: u64, total: u64 }} />

    <Call fn="lib.add" in={[$in.a, $in.b]} />

    <Call fn="compute" in={$in} />

    <Return value={{ direct_sum: $ctx.add, total: $ctx.compute }} />
</Module>
`,
        'bad_name.zx': `export function bad_snake_case(x: u64): u64 {
    return x
}
`,
        'tables.const.zx': `export function notAllowedInConst(x: u64): u64 {
    return x
}
`
    })

    try {
        const libOk = fixture.run(['lint', 'lib.zx'])
        assert.equal(libOk.status, 0, libOk.stderr)

        const badName = fixture.run(['lint', 'bad_name.zx'])
        assert.equal(badName.status, 1, badName.stderr)
        assert.match(badName.stderr, /naming: function names must use camelCase/)

        const badConst = fixture.run(['lint', 'tables.const.zx'])
        assert.equal(badConst.status, 1, badConst.stderr)
        assert.match(badConst.stderr, /error\[const-file\]:.*tables\.const\.zx/)

        const binPath = join(fixture.root, process.platform === 'win32' ? 'app.exe' : 'app')
        const buildRes = spawnSync(executable, ['build', 'main.rx', '--out', binPath], {
            cwd: fixture.root,
            encoding: 'utf8',
            timeout: 180_000,
            env: { ...process.env, ZXC_CACHE_DIR: join(fixture.root, 'cache') }
        })
        assert.ifError(buildRes.error)
        assert.equal(buildRes.signal, null, buildRes.stderr)
        assert.equal(buildRes.status, 0, `${buildRes.stderr}\n${buildRes.stdout}`)
        assert.ok(existsSync(binPath), 'built native binary should exist')

        const execRes = spawnSync(binPath, [JSON.stringify({ a: 10, b: 32, item: 7 })], {
            cwd: fixture.root,
            encoding: 'utf8',
            timeout: 60_000
        })
        assert.ifError(execRes.error)
        assert.equal(execRes.signal, null, execRes.stderr)
        assert.equal(execRes.status, 0, execRes.stderr)
        assert.deepEqual(JSON.parse(execRes.stdout), { direct_sum: 42, total: 13 })
    } finally {
        fixture.cleanup()
    }
})
