import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { test } from 'node:test'
import createFixture from './fixture.ts'

const executable = resolve(process.argv[2])

for (const argv of [
    ['lint', 'main.zx', '--semantic', '--semantic'],
    ['lint', 'main.zx', '--project', 'pkg.yaml'],
    ['lint', 'main.zx', '--semantic', '--kind', 'manifest'],
    ['format', 'main.zx', '--semantic'],
    ['lint', 'main.zx', '--semantic', '--out', 'output']
]) {
    test(`semantic lint / invalid options / ${argv.join(' ')}`, () => {
        const fixture = createFixture({ 'main.zx': '', 'pkg.yaml': 'name: options\nversion: 1.0.0\n' })

        try {
            const result = fixture.run(argv)
            assert.notEqual(result.status, 0)
            assert.match(result.stderr, /^error: .+\nusage: zxc (lint|format) \[options\]/)
        } finally {
            fixture.cleanup()
        }
    })
}

test('semantic lint / multi-issue single-file style and naming violations', () => {
    const fixture = createFixture({
        'main.zx': `export const BadConst: u64 = 1

export type Input = u64

export type Output = u64

function beforeHelper(badParam: u64): u64 {
    return badParam
}

export default function (in: Input): Output {
    if (in == 1 && in == 2 && in == 3) {
        const bad_branch = in + 1

        if (bad_branch == 2) {
            return bad_branch
        }
    }

    const too_many = in == 1 && in == 2 && in == 3 && in == 4
    const badLocal = in == 1 ? (in == 2 ? 1 : 2) : 3
    const mapped = [in].map(badLambda => badLambda + 1).value

    if (too_many && badLocal == 1) {
        return mapped[0]
    }

    return BadAfter(badLocal)
}

function BadAfter(badArg: u64): u64 {
    return badArg
}
`
    })

    try {
        const result = fixture.run(['lint', 'main.zx'])
        assert.notEqual(result.status, 0, result.stderr)

        for (const pattern of [
            /main\.zx:1:\d+: .*value names must use snake_case/,
            /main\.zx:7:\d+: .*private functions must be placed after export default function/,
            /main\.zx:7:\d+: .*value names must use snake_case/,
            /main\.zx:12:\d+: .*if conditions with more than two terms must use a separate condition binding/,
            /main\.zx:20:\d+: .*boolean expressions with more than three terms must use a condition list/,
            /main\.zx:21:\d+: .*value names must use snake_case/,
            /main\.zx:21:\d+: .*ternary expressions must be simple and single-line/,
            /main\.zx:22:\d+: .*value names must use snake_case/,
            /main\.zx:31:\d+: .*function names must use camelCase/,
            /main\.zx:31:\d+: .*value names must use snake_case/
        ]) {
            assert.match(result.stderr, pattern)
        }

        const locations = [...result.stderr.matchAll(/^main\.zx:(\d+):(\d+): /gm)].map(entry => ({
            line: Number(entry[1]),
            column: Number(entry[2])
        }))
        assert.ok(locations.length >= 10, result.stderr)

        for (let index = 1; index < locations.length; index += 1) {
            const previous = locations[index - 1]
            const current = locations[index]
            assert.ok(
                previous.line < current.line || (previous.line === current.line && previous.column <= current.column),
                `diagnostics out of order:\n${result.stderr}`
            )
        }
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / multi-issue nested branch, lambda parameters, and bullet list termination', () => {
    const fixture = createFixture({
        'main.zx': `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    if (in == 1 && in == 2 && in == 3) {
        const badThen = in + 1

        if (badThen == 2) {
            return badThen
        }
    } else {
        const badElse = in + 2

        if (badElse == 3) {
            return badElse
        }
    }

    const mapped = [in].map((badFirst, badSecond) => badFirst + badSecond).value

    const nested_bullet = (
        - in == 1
        - and (
            - in == 2
            - or in == 3
        )
    )

    const badTrailing = mapped[0]

    if (nested_bullet) {
        return badTrailing
    }

    return badTrailing + 1
}
`
    })

    try {
        const result = fixture.run(['lint', 'main.zx'])
        assert.notEqual(result.status, 0, result.stderr)

        for (const pattern of [
            /main\.zx:6:\d+: .*if conditions with more than two terms must use a separate condition binding/,
            /main\.zx:7:\d+: .*value names must use snake_case/,
            /main\.zx:13:\d+: .*value names must use snake_case/,
            /main\.zx:2[45]:\d+: .*condition lists cannot be nested/,
            /main\.zx:30:\d+: .*value names must use snake_case/
        ]) {
            assert.match(result.stderr, pattern)
        }

        const lambda_diagnostics = result.stderr.match(/^main\.zx:20:\d+: .*value names must use snake_case$/gm) ?? []
        assert.equal(lambda_diagnostics.length, 2, result.stderr)
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / multi-issue semantic mode reporting', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: multi_lint\nversion: 1.0.0\nentry: main.rx\n',
        'main.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="./helper" in={$in} />

    <Return value={$ctx.helper} />
</Module>
`,
        'helper.zx': `export const BadConst: u64 = 1

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    if (in == 1 && in == 2 && in == 3) {
        return in + BadConst
    }

    const badLocal = in + 1

    return BadHelper(badLocal)
}

function BadHelper(badArg: u64): u64 {
    return badArg
}
`
    })

    try {
        const result = fixture.run(['lint', 'pkg.yaml', '--semantic'])
        assert.notEqual(result.status, 0, result.stderr)

        for (const pattern of [
            /helper\.zx:1:\d+: .*value names must use snake_case/,
            /helper\.zx:8:\d+: .*if conditions with more than two terms must use a separate condition binding/,
            /helper\.zx:12:\d+: .*value names must use snake_case/,
            /helper\.zx:17:\d+: .*function names must use camelCase/,
            /helper\.zx:17:\d+: .*value names must use snake_case/
        ]) {
            assert.match(result.stderr, pattern)
        }
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / CL-1 match-arm-complex-condition and multiline-logical-expression', () => {
    const fixture = createFixture({
        'main.zx': `export type Input = { a: bool, b: bool }

export type Output = u64

export default function (in: Input): Output {
    const wrapped = in.a &&
        in.b

    if (wrapped) {
        return match {
            in.a &&
                in.b => 1,
            _ => 0
        }
    }

    return 0
}
`,
        'clean.zx': `export type Input = { a: bool, b: bool }

export type Output = u64

export default function (in: Input): Output {
    return match {
        (
            - in.a
            - and in.b
        ) => 1,
        _ => 0
    }
}
`
    })

    try {
        const result = fixture.run(['lint', 'main.zx'])
        assert.notEqual(result.status, 0, result.stderr)

        for (const pattern of [
            /main\.zx:6:\d+: .*avoid line-wrapped logical expression/,
            /main\.zx:11:\d+: .*match arm condition wraps or exceeds 60 columns; use an inline condition list/
        ]) {
            assert.match(result.stderr, pattern)
        }

        const cleanResult = fixture.run(['lint', 'clean.zx'])
        assert.equal(cleanResult.status, 0, cleanResult.stderr)
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / CL-2 preserves vertical RX condition list formatting without flattening', () => {
    const fixture = createFixture({
        'main.rx': `<Module>
    <Args in={{ a: bool, b: bool }} out={u64} />

    <If
        on={(
            - $in.a
            - and $in.b
        )}
    >
        <Return value={1} />
    </If>

    <Return value={0} />
</Module>
`
    })

    try {
        const result = fixture.run(['lint', 'main.rx'])
        assert.equal(result.status, 0, result.stderr)
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / DX-91 format anchors condition list opening paren onto assignment line idempotently', () => {
    const expected = `export type Input = { a: bool, b: bool }

export type Output = bool

export default function (in: Input): Output {
    const x = (
        - in.a
        - and in.b
    )

    return x
}
`

    const fixture = createFixture({
        'main.zx': `export type Input = { a: bool, b: bool }

export type Output = bool

export default function (in: Input): Output {
    const x =
        (
            - in.a
            - and in.b
        )

    return x
}
`
    })

    try {
        const first = spawnSync(executable, ['format', '--write', 'main.zx'], {
            cwd: fixture.root,
            encoding: 'utf8',
            timeout: 60_000,
            env: { ...process.env, ZXC_CACHE_DIR: `${fixture.root}/cache` }
        })
        assert.ifError(first.error)
        assert.equal(first.status, 0, first.stderr)
        assert.equal(first.stderr, '')
        assert.equal(readFileSync(join(fixture.root, 'main.zx'), 'utf8'), expected)

        const second = spawnSync(executable, ['format', 'main.zx'], {
            cwd: fixture.root,
            encoding: 'utf8',
            timeout: 60_000,
            env: { ...process.env, ZXC_CACHE_DIR: `${fixture.root}/cache` }
        })
        assert.ifError(second.error)
        assert.equal(second.status, 0, second.stderr)
        assert.equal(second.stderr, '')
        assert.equal(second.stdout, expected)

        const linted = fixture.run(['lint', 'main.zx'])
        assert.equal(linted.status, 0, linted.stderr)
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / DX-91 format collapses if (( condition list )) to single-paren if ( condition list ) idempotently and passes lint', () => {
    const expected = `export type Input = { a: bool, b: bool }

export type Output = u64

export default function (in: Input): Output {
    if (
        - in.a
        - and in.b
    ) {
        return 1
    } else if (
        - !in.a
        - and in.b
    ) {
        return 2
    }

    return 0
}
`

    const fixture = createFixture({
        'main.zx': `export type Input = { a: bool, b: bool }

export type Output = u64

export default function (in: Input): Output {
    if ((
        - in.a
        - and in.b
    )) {
        return 1
    } else if ((
        - !in.a
        - and in.b
    )) {
        return 2
    }

    return 0
}
`
    })

    try {
        const first = spawnSync(executable, ['format', '--write', 'main.zx'], {
            cwd: fixture.root,
            encoding: 'utf8',
            timeout: 60_000,
            env: { ...process.env, ZXC_CACHE_DIR: `${fixture.root}/cache` }
        })
        assert.ifError(first.error)
        assert.equal(first.status, 0, first.stderr)
        assert.equal(first.stderr, '')
        assert.equal(readFileSync(join(fixture.root, 'main.zx'), 'utf8'), expected)

        const second = spawnSync(executable, ['format', 'main.zx'], {
            cwd: fixture.root,
            encoding: 'utf8',
            timeout: 60_000,
            env: { ...process.env, ZXC_CACHE_DIR: `${fixture.root}/cache` }
        })
        assert.ifError(second.error)
        assert.equal(second.status, 0, second.stderr)
        assert.equal(second.stderr, '')
        assert.equal(second.stdout, expected)

        const linted = fixture.run(['lint', 'main.zx'])
        assert.equal(linted.status, 0, linted.stderr)
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / DX-93 format collapses loop while, binding, and return double-paren condition lists idempotently and passes lint', () => {
    const expected = `export type Input = { a: bool, b: bool, c: bool }

export type Output = bool

export default function (in: Input): Output {
    const r = check((
        - in.a
        - and in.b
    ))

    const ok = (
        - in.a
        - and in.b
    )

    const total = loop({ i: 0 }, {
        while: s => (
            - s.i < 2
            - and ok
        ),
        next: s => {
            s.i += 1
        },
        return: s => s.i
    })

    return (
        - r.is_positive
        - or total.is_positive
    )
}

function check(flag: bool): u64 {
    return flag ? 1 : 0
}
`

    const fixture = createFixture({
        'main.zx': `export type Input = { a: bool, b: bool, c: bool }

export type Output = bool

export default function (in: Input): Output {
    const r = check((
        - in.a
        - and in.b
    ))

    const ok = ((
        - in.a
        - and in.b
    ))

    const total = loop({ i: 0 }, {
        while: s => ((
            - s.i < 2
            - and ok
        )),
        next: s => {
            s.i += 1
        },
        return: s => s.i
    })

    return ((
        - r.is_positive
        - or total.is_positive
    ))
}

function check(flag: bool): u64 {
    return flag ? 1 : 0
}
`
    })

    try {
        const first = spawnSync(executable, ['format', '--write', 'main.zx'], {
            cwd: fixture.root,
            encoding: 'utf8',
            timeout: 60_000,
            env: { ...process.env, ZXC_CACHE_DIR: `${fixture.root}/cache` }
        })
        assert.ifError(first.error)
        assert.equal(first.status, 0, first.stderr)
        assert.equal(first.stderr, '')
        assert.equal(readFileSync(join(fixture.root, 'main.zx'), 'utf8'), expected)

        const second = spawnSync(executable, ['format', 'main.zx'], {
            cwd: fixture.root,
            encoding: 'utf8',
            timeout: 60_000,
            env: { ...process.env, ZXC_CACHE_DIR: `${fixture.root}/cache` }
        })
        assert.ifError(second.error)
        assert.equal(second.status, 0, second.stderr)
        assert.equal(second.stderr, '')
        assert.equal(second.stdout, expected)

        const linted = fixture.run(['lint', 'main.zx'])
        assert.equal(linted.status, 0, linted.stderr)
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / DX-108 single-file --semantic accepts generic and non-generic Seq generator modules', () => {
    const fixture = createFixture({
        'model.zx': 'export type PairBox<K, V> = { keys: K[], values: V[] }\n',
        'iter_pairs.zx': `import type { PairBox } from "./model"

export default function iterPairs<K, V>(box: PairBox<K, V>): Seq<[K, V]> {
    loop({ i: 0 }, {
        while: s => s.i < box.keys.length,
        next: s => {
            yield [
                box.keys[s.i],
                box.values[s.i]
            ]
            s.i += 1
        }
    })
}
`,
        'iter_names.zx': `export default function iterNames(items: string[]): Seq<string> {
    loop({ i: 0 }, {
        while: s => s.i < items.length,
        next: s => {
            if (items[s.i].is_not_empty) {
                yield items[s.i]
            }

            s.i += 1
        }
    })
}
`
    })

    try {
        for (const file of ['iter_pairs.zx', 'iter_names.zx']) {
            const result = fixture.run(['lint', '--semantic', '--no-comments', file])
            assert.equal(result.status, 0, result.stderr)
            assert.equal(result.stderr, '')
        }
    } finally {
        fixture.cleanup()
    }
})
