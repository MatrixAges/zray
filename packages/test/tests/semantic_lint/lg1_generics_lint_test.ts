import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { join, resolve } from 'node:path'
import { test } from 'node:test'
import createFixture from './fixture.ts'

const executable = resolve(process.argv[2])

function runFormat(root: string, argv: Array<string>, status = 0) {
    const result = spawnSync(executable, argv, {
        cwd: root,
        encoding: 'utf8',
        timeout: 60_000,
        env: { ...process.env, ZXC_CACHE_DIR: join(root, 'cache'), ZXC_RESIDENT_GENERATOR: '0' }
    })

    assert.ifError(result.error)
    assert.equal(result.signal, null, result.stderr)
    assert.equal(result.status, status, `${argv.join(' ')}\n${result.stderr}\n${result.stdout}`)

    return result
}

test('lg1 format / idempotency on generic types and named multi-arg/generic function headers', () => {
    const unformatted = `export type Box<T> = {
    value: T
}

export type Pair<K, V> = {
    first: K,
    second: V
}

export type LinkedList<T> = {
    nodes: u32[],
    values: T?[]
}

export default function pushBack<T>(mut list: LinkedList<T>, item: T): u32 {
    return allocSlot(mut list, item)
}

function allocSlot<T>(mut list: LinkedList<T>, item: T): u32 {
    const [next, id] = list.values.append(item)

    list.values = next

    return id
}
`
    const expected = `export type Box<T> = { value: T }

export type Pair<K, V> = { first: K, second: V }

export type LinkedList<T> = { nodes: u32[], values: T?[] }

export default function pushBack<T>(mut list: LinkedList<T>, item: T): u32 {
    return allocSlot(mut list, item)
}

function allocSlot<T>(mut list: LinkedList<T>, item: T): u32 {
    const [next, id] = list.values.append(item)

    list.values = next

    return id
}
`
    const empty_fn = `export type LinkedList<T> = { nodes: u32[], values: T?[] }

export default function empty<T>(): LinkedList<T> {
    return { nodes: [], values: [] }
}
`
    const add_fn = `export default function add(a: u64, b: u64): u64 {
    return a + b
}
`
    const fixture = createFixture({
        'pkg.yaml': 'name: lg1-format\nversion: 1.0.0\n\nexports:\n    .: src/main.zx\n',
        'src/main.zx': unformatted,
        'src/empty.zx': empty_fn,
        'src/add.zx': add_fn
    })

    try {
        const first = runFormat(fixture.root, ['format', 'src/main.zx'])
        assert.equal(first.stdout, expected)

        runFormat(fixture.root, ['format', '--write', 'src/main.zx'])
        const second = runFormat(fixture.root, ['format', 'src/main.zx'])
        assert.equal(second.stdout, expected)
        runFormat(fixture.root, ['format', '--check', 'src/main.zx'])

        for (const [file, source] of [
            ['src/empty.zx', empty_fn],
            ['src/add.zx', add_fn]
        ] as const) {
            const fmt = runFormat(fixture.root, ['format', file])
            assert.equal(fmt.stdout, source)
            runFormat(fixture.root, ['format', '--check', file])
        }
    } finally {
        fixture.cleanup()
    }
})

test('lg1 lint / positive generic declarations and named multi-arg default export pass cleanly', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: lg1-lint-ok\nversion: 1.0.0\n\nexports:\n    .: src/main.zx\n',
        'src/main.zx': `export type Box<T> = { value: T }

export type Pair<K, V> = { first: K, second: V }

export type LinkedList<T> = { nodes: u32[], values: T?[] }

export enum LookupResult<T> {
    Found(T),
    Missing
}

export default function pushBack<T>(mut list: LinkedList<T>, item: T): u32 {
    return allocSlot(mut list, item)
}

function allocSlot<T>(mut list: LinkedList<T>, item: T): u32 {
    const [next, id] = list.values.append(item)

    list.values = next

    return id
}
`,
        'src/empty.zx': `export type LinkedList<T> = { nodes: u32[], values: T?[] }

export default function empty<T>(): LinkedList<T> {
    return { nodes: [], values: [] }
}
`,
        'src/add.zx': `export default function add(a: u64, b: u64): u64 {
    return a + b
}
`
    })

    try {
        for (const file of ['src/main.zx', 'src/empty.zx', 'src/add.zx']) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 0, `${file}: ${res.stderr}`)
            assert.equal(res.stderr, '', file)
        }
    } finally {
        fixture.cleanup()
    }
})

test('lg1 lint / rejects lowercase type params, unused-type-param, and call-site-type-args', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: lg1-lint-bad\nversion: 1.0.0\n\nexports:\n    .: src/lower.zx\n',
        'src/lower.zx': `export type Box<t> = { value: t }

export type Input = Box<u64>

export type Output = u64

export default function (in: Input): Output {
    return in.value
}
`,
        'src/unused_type.zx': `export type Bad<T, U> = { x: T }

export type Input = Bad<u64, u8>

export type Output = u64

export default function (in: Input): Output {
    return in.x
}
`,
        'src/unused_default_fn.zx': `export default function bad<T, U>(x: T): T {
    return x
}
`,
        'src/unused_private_fn.zx': `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return helper(in)
}

function helper<T, U>(x: T): T {
    return x
}
`,
        'src/call_site_args.zx': `export type Box<T> = { value: T }

export type Input = u64

export type Output = Box<u64>

export default function (in: Input): Output {
    return empty<u64>()
}

function empty<T>(): Box<T> {
    return { value: 0 }
}
`
    })

    try {
        const lower = fixture.run(['lint', 'src/lower.zx'])
        assert.equal(lower.status, 1, lower.stderr)
        assert.match(lower.stderr, /PascalCase/, lower.stderr)

        for (const file of ['src/unused_type.zx', 'src/unused_default_fn.zx', 'src/unused_private_fn.zx']) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, /unused-type-param/, `${file}: ${res.stderr}`)
        }

        const call_args = fixture.run(['lint', 'src/call_site_args.zx'])
        assert.equal(call_args.status, 1, call_args.stderr)
        assert.match(call_args.stderr, /call-site-type-args/, call_args.stderr)
    } finally {
        fixture.cleanup()
    }
})

test('dx103 lint / call-site-type-args allows std:state bindings (including aliases) and rejects user functions named useState/createRef', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: dx103-lint-state\nversion: 1.0.0\n\nexports:\n    .: src/ok_alias.zx\n',
        'src/local_use_state.zx': `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return useState<u64>(in)
}

function useState<T>(x: T): T {
    return x
}
`,
        'src/shadowed_fn.zx': `import { useState } from "std:state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return useState<u64>(in)
}

function useState<T>(x: T): T {
    return x
}
`,
        'src/shadowed_param.zx': `import { useState } from "std:state"

export default function shadowed(useState: u64): u64 {
    return useState<u64>(useState)
}
`,
        'src/ok_alias.zx': `import { useRef, useState as useLocalState } from "std:state"

import type { Input, Output } from "./types"

export default function (in: Input): Output {
    const r = useRef<u64>(in)

    const [v] = useLocalState<u64>(0)

    return r.current + v
}
`,
        'src/types.zx': `export type Input = u64

export type Output = u64
`
    })

    try {
        for (const file of ['src/local_use_state.zx', 'src/shadowed_fn.zx', 'src/shadowed_param.zx']) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, /call-site-type-args/, `${file}: ${res.stderr}`)
        }

        const ok = fixture.run(['lint', 'src/ok_alias.zx'])
        assert.equal(ok.status, 0, ok.stderr)
        assert.equal(ok.stderr, '')
    } finally {
        fixture.cleanup()
    }
})
