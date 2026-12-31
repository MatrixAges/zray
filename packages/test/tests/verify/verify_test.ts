import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { test } from 'node:test'

type SuiteOutput = {
    ok: boolean
    reach_ok: boolean
    missing_tags: Array<string>
    mutations_caught: number
    mutations_total: number
    replay_token: string
    failure_detail: string
}

const [zxcBin, verifySrcDir, standardTestsDir, workDir] = process.argv.slice(2).map(path => resolve(path))
const modules = ['bytes_scan', 'json', 'csv', 'compress', 'regex']
const built = new Set<string>()

mkdirSync(join(workDir, 'bin'), { recursive: true })
writeFileSync(join(workDir, 'pkg.yaml'), 'name: zray-verify-runner\nversion: 0.1.0\nprivate: true\n')
cpSync(verifySrcDir, join(workDir, 'src/verify'), { recursive: true })

for (const mod of modules) {
    cpSync(join(standardTestsDir, mod, 'diff'), join(workDir, 'tests/standard', mod, 'diff'), {
        recursive: true
    })
}

function buildAndRun(entryRelPath: string, name: string, extraArgs: Array<string> = []): SuiteOutput {
    const binPath = join(workDir, 'bin', name)
    const options = {
        cwd: workDir,
        env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' },
        encoding: 'utf8' as const,
        timeout: 120_000
    }

    if (!built.has(name)) {
        const args = ['build', '--mode', 'app', '--optimize', 'fast', '--out', binPath, entryRelPath]
        const build = spawnSync(zxcBin, args, options)

        assert.ifError(build.error)
        assert.equal(build.status, 0, build.stderr + build.stdout)
        built.add(name)
    }

    const run = spawnSync(binPath, extraArgs, options)

    assert.ifError(run.error)
    assert.equal(run.status, 0, run.stderr + run.stdout)
    assert.equal(run.stderr, '')

    return JSON.parse(run.stdout)
}

const tape_entry = 'src/verify/suites/tape_suite.rx'
let tape_result: SuiteOutput | undefined

function tapeSuite() {
    tape_result ??= buildAndRun(tape_entry, 'tape_suite')

    return tape_result
}

test('tape, ShortLex shrinker and bt1_ replay token', () => {
    const suite = tapeSuite()

    assert.equal(suite.ok, true, suite.failure_detail)
    assert.equal(suite.reach_ok, true)
    assert.deepEqual(suite.missing_tags, [])
    assert.equal(suite.mutations_caught, suite.mutations_total)
    assert.ok(suite.mutations_total >= 1)
    assert.ok(suite.replay_token.startsWith('bt1_'))
})

test('CLI --replay bt1_... replays exact minimal counterexample', () => {
    const savedReplayToken = tapeSuite().replay_token
    const replay = buildAndRun(tape_entry, 'tape_suite', ['--replay', savedReplayToken])

    assert.equal(replay.ok, true, replay.failure_detail)
    assert.equal(replay.replay_token, savedReplayToken)
    assert.ok(replay.failure_detail.includes('replayed'))
})

test('FSM Explore models (multi-slice State tx & Gateway framing) with ReachTracker and breaks', () => {
    const suite = buildAndRun('src/verify/suites/fsm_suite.rx', 'fsm_suite')

    assert.equal(suite.ok, true, suite.failure_detail)
    assert.equal(suite.reach_ok, true)
    assert.equal(suite.mutations_caught, suite.mutations_total)
    assert.ok(suite.mutations_total >= 2)
})

for (const mod of modules) {
    test(`diff_${mod}: SIMD std:${mod} vs scalar reference`, () => {
        const entry = `tests/standard/${mod}/diff/main.rx`
        const name = `diff_${mod}`
        const suite = buildAndRun(entry, name)

        assert.equal(suite.ok, true, suite.failure_detail)
        assert.equal(suite.reach_ok, true)
        assert.ok(suite.mutations_caught >= 1)
        assert.ok(suite.replay_token.startsWith('bt1_'))

        if (mod === 'bytes_scan') {
            const replay = buildAndRun(entry, name, ['--replay', suite.replay_token])

            assert.equal(replay.ok, true, replay.failure_detail)
            assert.equal(replay.replay_token, suite.replay_token)
        }
    })
}
