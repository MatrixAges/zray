import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync, rmSync, unlinkSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { test } from 'node:test'
import createFixture from './fixture.ts'

const executable = resolve(process.argv[2])

const identity = `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in
}
`

function runRaw(cwd: string, argv: Array<string>) {
    const result = spawnSync(executable, argv, {
        cwd,
        encoding: 'utf8',
        timeout: 60_000,
        env: { ...process.env, ZXC_CACHE_DIR: join(cwd, 'cache'), ZXC_RESIDENT_GENERATOR: '0' }
    })

    assert.ifError(result.error)
    assert.equal(result.signal, null, result.stderr)

    return result
}

test('workspace lint / --report-unreferenced and --fail-on-findings', () => {
    const fixture = createFixture({
        'pkg.yaml': `name: unref-workspace
version: 1.0.0
private: true

workspace:
    packages: ['packages/*', '!packages/ignored']
`,
        'packages/app/pkg.yaml': `name: unref-app
version: 1.0.0

exports:
  .: main.zx

dependencies:
    unref-numbers: workspace:*
`,
        'packages/app/main.zx': `import numbers from "unref-numbers"

${identity.replace('return in', 'return numbers(in)')}`,
        'packages/app/private.zx': 'export const dead_app_const: u64 = 1\n',
        'packages/numbers/pkg.yaml': 'name: unref-numbers\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
        'packages/numbers/helper.zx': `export const used_in_numbers: u64 = 10

export const dead_export: u64 = 20

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in + used_in_numbers
}
`,
        'packages/numbers/main.zx': `import helper from "./helper"
import { used_in_numbers } from "./helper"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return helper(in) + used_in_numbers
}
`,
        'packages/numbers/orphan.zx': 'export const dead_orphan: u64 = 30\n',
        'packages/ignored/pkg.yaml': 'invalid excluded manifest\n'
    })

    try {
        const warnOnly = fixture.run(['lint', 'pkg.yaml', '--workspace', '--report-unreferenced'])
        assert.equal(warnOnly.status, 0, warnOnly.stderr)
        assert.match(warnOnly.stderr, /packages\/app\/private\.zx:1:1: warning\[unreferenced-file\]/)
        assert.match(warnOnly.stderr, /packages\/numbers\/orphan\.zx:1:1: warning\[unreferenced-file\]/)
        assert.match(
            warnOnly.stderr,
            /packages\/numbers\/helper\.zx:.*warning\[unreferenced-export\]: exported constant 'dead_export'/
        )
        assert.doesNotMatch(warnOnly.stderr, /used_in_numbers/)
        assert.doesNotMatch(warnOnly.stderr, /packages\/numbers\/helper\.zx:1:1: warning\[unreferenced-file\]/)

        const failRes = fixture.run(['lint', 'pkg.yaml', '--workspace', '--report-unreferenced', '--fail-on-findings'])
        assert.equal(failRes.status, 1, failRes.stderr)
        assert.match(failRes.stderr, /warning\[unreferenced-export\]: exported constant 'dead_export'/)

        unlinkSync(join(fixture.root, 'packages/app/private.zx'))
        unlinkSync(join(fixture.root, 'packages/numbers/orphan.zx'))
        writeFileSync(
            join(fixture.root, 'packages/numbers/helper.zx'),
            `export const used_in_numbers: u64 = 10

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in + used_in_numbers
}
`
        )

        const cleanRes = fixture.run(['lint', 'pkg.yaml', '--workspace', '--report-unreferenced', '--fail-on-findings'])
        assert.equal(cleanRes.status, 0, cleanRes.stderr)
        assert.equal(cleanRes.stderr, '')
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / --report-unreferenced and --fail-on-findings for zx and rx', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: semantic-unref\nversion: 1.0.0\nentry: main.rx\n',
        'dep.zx': `export const used_val: u64 = 1

export const unused_val: u64 = 2

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in + used_val
}
`,
        'unused.zx': 'export type OrphanType = u64\n',
        'main.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="dep" in={$in} />

    <Return value={$ctx.dep} />
</Module>
`
    })

    try {
        const warnRes = fixture.run(['lint', 'pkg.yaml', '--semantic', '--report-unreferenced'])
        assert.equal(warnRes.status, 0, warnRes.stderr)
        assert.match(warnRes.stderr, /unused\.zx:1:1: warning\[unreferenced-file\]/)
        assert.match(warnRes.stderr, /dep\.zx:.*warning\[unreferenced-export\]: exported constant 'unused_val'/)
        assert.doesNotMatch(warnRes.stderr, /'used_val'/)

        const failRes = fixture.run(['lint', 'pkg.yaml', '--semantic', '--report-unreferenced', '--fail-on-findings'])
        assert.equal(failRes.status, 1, failRes.stderr)

        unlinkSync(join(fixture.root, 'unused.zx'))
        writeFileSync(
            join(fixture.root, 'dep.zx'),
            `export const used_val: u64 = 1

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in + used_val
}
`
        )

        const cleanRes = fixture.run(['lint', 'pkg.yaml', '--semantic', '--report-unreferenced', '--fail-on-findings'])
        assert.equal(cleanRes.status, 0, cleanRes.stderr)
        assert.equal(cleanRes.stderr, '')
    } finally {
        fixture.cleanup()
    }
})

for (const argv of [
    ['lint', 'main.zx', '--report-unreferenced'],
    ['lint', 'pkg.yaml', '--workspace', '--fail-on-findings'],
    ['lint', 'pkg.yaml', '--semantic', '--fail-on-findings']
]) {
    test(`unreferenced lint / rejects invalid options / ${argv.join(' ')}`, () => {
        const fixture = createFixture({
            'pkg.yaml': 'name: invalid-unref\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
            'main.zx': identity
        })

        try {
            const result = fixture.run(argv)
            assert.notEqual(result.status, 0)
            assert.match(result.stderr, /^error: .+\nusage: zxc lint \[options\]/)
        } finally {
            fixture.cleanup()
        }
    })
}

test('report-unreferenced / multi-manifest union, scope normalization, --out-json and --fail-on-findings', () => {
    const fixture = createFixture({
        'comp.json': JSON.stringify({
            all_files: ['zx/modules/shared.zx', 'compiler_orphan.zx', 'shared.d.zx'],
            reachable_files: ['zx/modules/shared.zx'],
            entry_files: [],
            wildcards: [],
            referenced: [{ path: 'zx/modules/shared.zx', name: 'used_in_comp' }],
            exports: [
                {
                    path: 'zx/modules/shared.zx',
                    kind: 'constant',
                    name: 'used_in_comp',
                    line: 1,
                    col: 14,
                    self_used: false
                },
                {
                    path: 'zx/modules/shared.zx',
                    kind: 'constant',
                    name: 'used_in_cli',
                    line: 2,
                    col: 14,
                    self_used: false
                },
                {
                    path: 'zx/modules/shared.zx',
                    kind: 'type',
                    name: 'DeadSharedType',
                    line: 3,
                    col: 13,
                    self_used: false
                }
            ]
        }),
        'cli.json': JSON.stringify({
            all_files: ['compiler_rules/shared.zx', 'arguments/entry.zx'],
            reachable_files: ['compiler_rules/shared.zx', 'arguments/entry.zx'],
            entry_files: ['arguments/entry.zx'],
            wildcards: [],
            referenced: [{ path: 'compiler_rules/shared.zx', name: 'used_in_cli' }],
            exports: []
        }),
        'test.json': JSON.stringify({
            all_files: ['fixtures/ignored.rx'],
            reachable_files: [],
            entry_files: [],
            wildcards: [],
            referenced: [],
            exports: []
        })
    })

    try {
        const outJsonPath = join(fixture.root, 'out', 'merged.json')
        const res = runRaw(fixture.root, [
            'report-unreferenced',
            '--reports',
            'comp.json',
            'cli=cli.json',
            'test=test.json',
            '--out-json',
            outJsonPath,
            '--fail-on-findings'
        ])

        assert.equal(res.status, 1, res.stderr)
        assert.match(res.stdout, /compiler_orphan\.zx:1:1: warning\[unreferenced-file\]/)
        assert.match(
            res.stdout,
            /zx\/modules\/shared\.zx:3:13: warning\[unreferenced-export\]: exported type 'DeadSharedType'/
        )
        assert.doesNotMatch(res.stdout, /used_in_comp/)
        assert.doesNotMatch(res.stdout, /used_in_cli/)
        assert.doesNotMatch(res.stdout, /fixtures\/ignored\.rx/)
        assert.match(res.stdout, /UNREFERENCED_SUMMARY: manifests=3 files=1 exports=1/)
        assert.ok(existsSync(outJsonPath))

        const parsed = JSON.parse(readFileSync(outJsonPath, 'utf8'))
        assert.deepEqual(parsed.unreferenced_files, ['compiler_orphan.zx'])
        assert.equal(parsed.unreferenced_exports.length, 1)
        assert.equal(parsed.unreferenced_exports[0].name, 'DeadSharedType')

        rmSync(outJsonPath, { force: true })
    } finally {
        fixture.cleanup()
    }
})

test('semantic lint / DX-142 --report-unreferenced reports unreferenced export function and passes when called', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: dx142-unref\nversion: 1.0.0\nentry: main.rx\n',
        'lib.zx': `export function usedFn(x: u64): u64 {
    return x + 1
}

export function deadFn(x: u64): u64 {
    return x + 2
}
`,
        'caller.zx': `import { usedFn } from "./lib"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return usedFn(in) + 10
}
`,
        'main.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="caller" in={$in} />

    <Return value={$ctx.caller} />
</Module>
`
    })

    try {
        const warnRes = fixture.run(['lint', 'pkg.yaml', '--semantic', '--report-unreferenced'])
        assert.equal(warnRes.status, 0, warnRes.stderr)
        assert.match(warnRes.stderr, /lib\.zx:.*warning\[unreferenced-export\]: exported function 'deadFn'/)
        assert.doesNotMatch(warnRes.stderr, /'usedFn'/)
        assert.doesNotMatch(warnRes.stderr, /lib\.zx:1:1: warning\[unreferenced-file\]/)

        const failRes = fixture.run(['lint', 'pkg.yaml', '--semantic', '--report-unreferenced', '--fail-on-findings'])
        assert.equal(failRes.status, 1, failRes.stderr)
        assert.match(failRes.stderr, /warning\[unreferenced-export\]: exported function 'deadFn'/)

        writeFileSync(
            join(fixture.root, 'caller.zx'),
            `import { deadFn, usedFn } from "./lib"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return usedFn(in) + deadFn(in)
}
`
        )

        const cleanRes = fixture.run(['lint', 'pkg.yaml', '--semantic', '--report-unreferenced', '--fail-on-findings'])
        assert.equal(cleanRes.status, 0, cleanRes.stderr)
        assert.equal(cleanRes.stderr, '')
    } finally {
        fixture.cleanup()
    }
})
