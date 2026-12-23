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

function run(flag: (typeof flags)[number], mode: string) {
    const result = spawnSync(probe, [], {
        env: { ...env, [flag]: '1', PROBE_MODE: mode },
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

const corrupt = run('ZXC_RT_SCRUB', 'corrupt')

assert.notEqual(corrupt.status, 0)
assert.match(corrupt.stderr, /ZXC_RT_SCRUB/)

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
} finally {
    rmSync(cwd, { recursive: true, force: true })
}
