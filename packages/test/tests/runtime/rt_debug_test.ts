import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const probe = resolve(process.argv[2])
const compiler = resolve(process.argv[3])
const flags = ['ZXC_RT_SCRUB', 'ZXC_RT_NOCACHE', 'ZXC_RT_GUARD'] as const
const env: NodeJS.ProcessEnv = { ...process.env, ZXC_RESIDENT_GENERATOR: '0' }

for (const flag of flags) delete env[flag]

function run(flag: (typeof flags)[number], mode: string, value = '1') {
    const result = spawnSync(probe, [], {
        env: { ...env, [flag]: value, PROBE_MODE: mode },
        encoding: 'utf8',
        timeout: 10_000
    })

    assert.ifError(result.error)
    return result
}

function expectSuccess(result: ReturnType<typeof run>) {
    assert.equal(result.status, 0, result.stderr || String(result.signal))
}

expectSuccess(run('ZXC_RT_SCRUB', 'reuse'))
expectSuccess(run('ZXC_RT_SCRUB', 'reuse', 'true'))
expectSuccess(run('ZXC_RT_SCRUB', 'reuse', '0'))
expectSuccess(run('ZXC_RT_SCRUB', 'corrupt', '0'))

const corrupt = run('ZXC_RT_SCRUB', 'corrupt')

assert.notEqual(corrupt.status, 0)
assert.match(corrupt.stderr, /ZXC_RT_SCRUB/)

const corruptTrue = run('ZXC_RT_SCRUB', 'corrupt', 'true')

assert.notEqual(corruptTrue.status, 0)
assert.match(corruptTrue.stderr, /ZXC_RT_SCRUB/)

expectSuccess(run('ZXC_RT_NOCACHE', 'nocache'))
expectSuccess(run('ZXC_RT_GUARD', 'guard'))

if (process.platform !== 'win32') {
    const overflow = run('ZXC_RT_GUARD', 'overflow')

    assert.ok(overflow.signal === 'SIGSEGV' || overflow.signal === 'SIGBUS', overflow.stderr || String(overflow.status))
}

const cwd = mkdtempSync(join(tmpdir(), 'zxc-rt-debug-'))

try {
    writeFileSync(
        join(cwd, 'main.zx'),
        `import json from "std:json"

export type Input = string

export type Output = string

export default function (in: Input): Output {
    const value = json.parse(in)

    return json.stringify(value)
}
`
    )
    writeFileSync(
        join(cwd, 'main_entry.rx'),
        `<Module>
    <Call fn="main" in={$in} />

    <Return value={$ctx.main} />
</Module>
`
    )

    for (const mode of ['fast', 'small']) {
        const output = join(cwd, process.platform === 'win32' ? mode + '.exe' : mode)
        const build = spawnSync(compiler, ['build', 'main_entry.rx', '--out', output, '--optimize', mode], {
            cwd,
            env,
            encoding: 'utf8',
            timeout: 180_000
        })

        assert.ifError(build.error)
        assert.equal(build.status, 0, build.stderr || build.stdout)

        const binary = readFileSync(output)

        assert.ok(binary.length > 0)
        for (const flag of flags) assert.ok(!binary.includes(flag), `${mode} contains ${flag}`)
    }

    writeFileSync(
        join(cwd, 'counter.state.zx'),
        `import { createState } from "std:state"

export type Ledger = {
    items: u64[],
    revision: u64
}

const initial: Ledger = { items: [1, 2], revision: 0 }

export default createState({
    name: "ledger",
    initialState: initial
})
`
    )
    writeFileSync(
        join(cwd, 'step.zx'),
        `import { useState } from "std:state"

import ledger from "./counter.state"

export type Step = {
    count: u64,
    total: u64,
    revision: u64
}

export type Input = Step

export type Output = Step

export default function (in: Input): Output {
    const [snap, set_ledger] = useState(ledger)

    const items = loop({ i: 0, values: [] }, {
        while: s => s.i < 8,
        next: s => {
            s.values = s.values.push(in.count + s.i).value
            s.i += 1
        },
        return: s => s.values
    })

    set_ledger(draft => {
        draft.items = draft.items.push(in.count).value
        draft.revision += 1
    })

    const sum = loop({ i: 0, acc: 0 }, {
        while: s => s.i < items.length,
        next: s => {
            s.acc += items[s.i]
            s.i += 1
        },
        return: s => s.acc
    })

    return {
        count: in.count + 1,
        total: snap.items.length + sum,
        revision: snap.revision + 1
    }
}
`
    )
    writeFileSync(
        join(cwd, 'state_entry.rx'),
        `<Module>
    <Type from="step" as="Step" />

    <Args in={u64} out={Step.Output} />

    <State from="counter" as="ledger" />

    <Loop on={$in.count < 4}>
        <Call fn="step" in={{ count: 0, total: $in, revision: 0 }} />
    </Loop>

    <Return value={$ctx.step} />
</Module>
`
    )

    const emitted = join(cwd, 'state_entry.zig')
    const compile = spawnSync(compiler, ['state_entry.rx', '--out', emitted], {
        cwd,
        env,
        encoding: 'utf8',
        timeout: 180_000
    })

    assert.ifError(compile.error)
    assert.equal(compile.status, 0, compile.stderr || compile.stdout)

    const abi = readFileSync(`${emitted}.abi.zig`, 'utf8')
    const rtFn = abi.slice(abi.indexOf('fn rtDebugFlags()'))

    assert.match(rtFn, /cached\s*&\s*127/)
    assert.doesNotMatch(rtFn, /cached\s*&\s*7\b/)
    assert.match(rtFn, /return mask;/)

    const stateBin = join(cwd, process.platform === 'win32' ? 'state_app.exe' : 'state_app')
    const stateBuild = spawnSync(compiler, ['build', 'state_entry.rx', '--out', stateBin, '--optimize', 'debug'], {
        cwd,
        env,
        encoding: 'utf8',
        timeout: 180_000
    })

    assert.ifError(stateBuild.error)
    assert.equal(stateBuild.status, 0, stateBuild.stderr || stateBuild.stdout)

    for (const value of ['true', '1', '0'] as const) {
        const res = spawnSync(stateBin, ['0'], {
            cwd,
            env: { ...env, ZXC_RT_SCRUB: value },
            encoding: 'utf8',
            timeout: 10_000
        })

        assert.ifError(res.error)
        assert.equal(res.status, 0, res.stderr || String(res.signal))
        assert.deepEqual(JSON.parse(res.stdout), { count: 4, total: 57, revision: 4 })
    }

    const combined = spawnSync(stateBin, ['0'], {
        cwd,
        env: { ...env, ZXC_RT_SCRUB: 'true', ZXC_RT_NOCACHE: '1' },
        encoding: 'utf8',
        timeout: 10_000
    })

    assert.ifError(combined.error)
    assert.equal(combined.status, 0, combined.stderr || String(combined.signal))
    assert.deepEqual(JSON.parse(combined.stdout), { count: 4, total: 57, revision: 4 })
} finally {
    rmSync(cwd, { recursive: true, force: true })
}
