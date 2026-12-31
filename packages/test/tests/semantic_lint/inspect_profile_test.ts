import type { TestContext } from 'node:test'

import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readFileSync, statSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { test } from 'node:test'
import createFixture from './fixture.ts'

const executable = resolve(process.argv[2])
const calc = 'src/calc.zx'

const project = {
    'pkg.yaml': 'name: inspect-example\nversion: 1.0.0\n\nexports:\n  .: src/calc.zx\n',
    [calc]: `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in
}
`
}

const graph = {
    'src/exists.zx': `import fs from "std:fs"

export type Input = string

export type Output = bool

export default function (in: Input): Output {
    const [err, _] = try fs.stat(in)

    return err.is_null
}
`,
    'src/counter.state.zx': `import { createState } from "std:state"

export type Counter = { value: u64 }

export default createState<Counter>({ name: "counter", initialState: { value: 0 } })
`,
    'src/entry.rx': `<Module>
    <State from="./counter.state" as="counter" />

    <Call fn="./calc" in={$state.counter.value} />

    <Return value={$ctx.calc} />
</Module>
`
}

function setup(t: TestContext, files: Record<string, string> = {}) {
    const { root, cleanup } = createFixture({ ...project, ...files })
    t.after(cleanup)

    function run(argv: Array<string>, status = 0) {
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

    return { root, run }
}

test('map lists sorted modules, signatures, dependencies, effects and state boundaries', t => {
    const { run } = setup(t, graph)
    const args = ['map', 'src', '--sig', '--deps']
    const { stdout } = run(args)

    for (const path of [calc, ...Object.keys(graph)]) assert.ok(stdout.includes(path), stdout)
    assert.ok(stdout.includes('src/calc.zx [zx]  sig: u64 -> u64'))
    assert.ok(stdout.includes('src/counter.state.zx [state]'))
    assert.ok(stdout.includes('src/entry.rx [rx]'))
    assert.ok(stdout.includes('deps: ./calc, ./counter.state'))
    assert.ok(stdout.includes('states: ./counter.state'))
    assert.ok(stdout.includes('effects: std:fs'))

    const { count, modules } = JSON.parse(run([...args, '--json']).stdout)
    assert.equal(count, modules.length)
    assert.ok(count >= 3)

    const paths = modules.map((item: { path: string }) => item.path)
    assert.deepEqual(paths, [calc, ...Object.keys(graph)].sort())

    const [logic, state, entry, exists] = modules
    assert.equal(logic.kind, 'zx')
    assert.equal(logic.input, 'u64')
    assert.equal(logic.output, 'u64')
    assert.deepEqual(logic.effects, [])
    assert.equal(state.kind, 'state')
    assert.equal(entry.kind, 'rx')
    assert.deepEqual(entry.deps, ['./calc', './counter.state'])
    assert.deepEqual(entry.states, ['./counter.state'])
    assert.deepEqual(exists.effects, ['std:fs'])
})

test('show locates the first character of the called path using one-based coordinates', t => {
    const { run } = setup(t, graph)
    const args = ['show', calc, '--callers', '--root', '.']
    const { stdout } = run(args)

    assert.ok(stdout.includes(calc))
    assert.match(stdout, /src\/entry\.rx:4:15\b/)

    const report = JSON.parse(run([...args, '--json']).stdout)
    assert.equal(report.module.path, calc)
    assert.equal(report.module.kind, 'zx')
    assert.equal(report.callers.length, 1)

    const [{ file, line, column }] = report.callers
    assert.deepEqual({ file, line, column }, { file: 'src/entry.rx', line: 4, column: 15 })
})

function assertProfile(stderr: string, command: string) {
    const report = JSON.parse(stderr)
    assert.equal(report.command, command)

    for (const key of ['total_ms', 'rss_kb']) {
        assert.ok(Number.isFinite(report[key]) && report[key] >= 0, key)
    }

    assert.ok(Array.isArray(report.phases) && report.phases.length > 0)
}

test('check writes text and JSON self-profiles to stderr', t => {
    const { run } = setup(t)

    assert.match(run(['check', calc, '--self-profile']).stderr, /\[self-profile\]/)
    assertProfile(run(['check', calc, '--self-profile-json']).stderr, 'check')
})

test('build emits the executable and writes its self-profile to stderr', t => {
    const { root, run } = setup(t, {
        'main.rx': `<Module>
    <Call fn="./src/calc" in={$in} />

    <Return value={$ctx.calc} />
</Module>
`
    })

    const { stderr } = run(['build', 'main.rx', '--out', 'out_bin', '--self-profile-json'])
    assert.ok(statSync(join(root, 'out_bin')).isFile())
    assertProfile(stderr, 'build')
})

test('static profile saves the reported metrics and accepts an unchanged baseline', t => {
    const { root, run } = setup(t)
    const args = ['profile', '--static', calc]
    const report = JSON.parse(run([...args, '--json', '--out-json', 'baseline.json']).stdout)
    const baseline = JSON.parse(readFileSync(join(root, 'baseline.json'), 'utf8'))

    assert.deepEqual(baseline.metrics, report.metrics)

    for (const key of ['from_slice_zero', 'duplicates', 'loop_heap_allocs', 'bounds_checks']) {
        const value = report.metrics[key]
        assert.ok(Number.isInteger(value) && value >= 0, key)
    }

    const compare = [...args, '--compare', 'baseline.json']
    const { stdout } = run(compare)
    assert.match(stdout, /regressed: false/)

    const { comparison } = JSON.parse(run([...compare, '--json']).stdout)
    assert.equal(comparison.regressed, false)
    assert.deepEqual(comparison.baseline, report.metrics)
})

test('static profile reports a regression when the baseline allows fewer bounds checks', t => {
    const { root, run } = setup(t, {
        'src/lookup.zx': `export type Input = {
    items: u64[]
    index: u64
}

export type Output = u64

export default function (in: Input): Output {
    return in.items[in.index]
}
`
    })

    const args = ['profile', '--static', 'src/lookup.zx', '--json']
    const baseline = JSON.parse(run(args).stdout)
    assert.ok(baseline.metrics.bounds_checks > 0)

    baseline.metrics.bounds_checks = 0
    writeFileSync(join(root, 'tight.json'), JSON.stringify(baseline))

    const { stdout } = run([...args, '--compare', 'tight.json'], 1)
    assert.equal(JSON.parse(stdout).comparison.regressed, true)
})
