import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { test } from 'node:test'

const zxcBin = resolve(process.argv[2] ?? 'packages/cli/zig-out/bin/zxc')

function makeEnv(cacheDir: string, extra: Record<string, string> = {}): NodeJS.ProcessEnv {
    const env: NodeJS.ProcessEnv = { ...process.env }
    delete env.ZXC_BACKEND_DIFF_ALT
    return {
        ...env,
        ZXC_RESIDENT_GENERATOR: '0',
        ZXC_CACHE_DIR: cacheDir,
        ...extra
    }
}

function writeFiles(root: string, files: Record<string, string>): void {
    for (const [rel, content] of Object.entries(files)) {
        const target = join(root, rel)
        mkdirSync(dirname(target), { recursive: true })
        writeFileSync(target, content, 'utf8')
    }
}

function runCommand(command: string, argv: string[], cwd: string, env: NodeJS.ProcessEnv) {
    const res = spawnSync(command, argv, {
        cwd,
        env,
        encoding: 'utf8',
        timeout: 180_000
    })

    assert.ifError(res.error)
    assert.equal(res.signal, null, res.stderr ?? '')

    return {
        status: res.status,
        stdout: res.stdout ?? '',
        stderr: res.stderr ?? ''
    }
}

function assertNoDiffArtifacts(outDir: string): void {
    const leftovers = readdirSync(outDir).filter(name => name.includes('.zxc-diff-alt'))
    assert.deepEqual(leftovers, [], `unexpected leftover diff artifacts in ${outDir}: ${leftovers.join(', ')}`)
}

test('ZXC_BACKEND_DIFF=1 with ZXC_BACKEND_DIFF_RUN=1 builds minimal .rx app and leaves no .zxc-diff-alt', () => {
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const work = mkdtempSync(join(tmpdir(), 'zxc-backend-diff-min-'))
    try {
        const outDir = join(work, 'out')
        const cacheDir = join(work, 'cache')
        mkdirSync(outDir, { recursive: true })

        writeFiles(work, {
            'compute.zx': `export type Input = void

export type Output = { sum: u64, masked: u64 }

export default function (in: Input): Output {
    const xs: u64[] = [10, 20, 12]

    const sum = loop({ i: 0, total: 0 }, {
        while: s => s.i < xs.length,
        next: s => {
            s.total += xs[s.i]
            s.i += 1
        },
        return: s => s.total
    })

    const lut: u64[] = Array.filled(16, 5)
    const masked = lut[sum & 15]

    return { sum, masked }
}
`,
            'main.rx': `<Module>
    <Call fn="./compute" in={$in} />

    <Return value={$ctx.compute} />
</Module>
`
        })

        const outBin = join(outDir, process.platform === 'win32' ? 'app.exe' : 'app')
        const diffEnv = makeEnv(cacheDir, {
            ZXC_BACKEND_DIFF: '1',
            ZXC_BACKEND_DIFF_RUN: '1'
        })

        const buildRes = runCommand(zxcBin, ['build', 'main.rx', '--mode', 'app', '--out', outBin], work, diffEnv)
        assert.equal(buildRes.status, 0, `zxc build failed:\n${buildRes.stderr}\n${buildRes.stdout}`)
        assert.ok(existsSync(outBin), 'built app binary should exist')
        assertNoDiffArtifacts(outDir)

        const execRes = runCommand(outBin, [], work, makeEnv(cacheDir))
        assert.equal(execRes.status, 0, `app failed:\n${execRes.stderr}`)
        assert.deepEqual(JSON.parse(execRes.stdout), { sum: 42, masked: 5 })
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})

test('ZXC_BACKEND_DIFF=1 with ZXC_BACKEND_DIFF_RUN=1 verifies intentional runtime stdout output and cleans up', () => {
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const work = mkdtempSync(join(tmpdir(), 'zxc-backend-diff-rt-'))
    try {
        const outDir = join(work, 'out')
        const cacheDir = join(work, 'cache')
        mkdirSync(outDir, { recursive: true })

        writeFiles(work, {
            'runtime_probe.zx': `import process from "std:process"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const xs: u64[] = [10, 20, 12]

    const total = loop({ i: 0, sum: 0 }, {
        while: s => s.i < xs.length,
        next: s => {
            s.sum += xs[s.i]
            s.i += 1
        },
        return: s => s.sum
    })

    process.writeStdoutText(\`diff-ok:\${total}\\n\`)

    return total
}
`,
            'main.rx': `<Module>
    <Call fn="./runtime_probe" in={$in} />

    <Return value={$ctx.runtime_probe} />
</Module>
`
        })

        const outBin = join(outDir, process.platform === 'win32' ? 'runtime_app.exe' : 'runtime_app')
        const diffEnv = makeEnv(cacheDir, {
            ZXC_BACKEND_DIFF: '1',
            ZXC_BACKEND_DIFF_RUN: '1'
        })

        const buildRes = runCommand(zxcBin, ['build', 'main.rx', '--mode', 'app', '--out', outBin], work, diffEnv)
        assert.equal(buildRes.status, 0, `zxc build failed:\n${buildRes.stderr}\n${buildRes.stdout}`)
        assert.ok(existsSync(outBin), 'built runtime app binary should exist')
        assertNoDiffArtifacts(outDir)

        const execRes = runCommand(outBin, [], work, makeEnv(cacheDir))
        assert.equal(execRes.status, 0, `runtime app failed:\n${execRes.stderr}`)
        assert.ok(execRes.stdout.includes('diff-ok:42'), `unexpected stdout: ${execRes.stdout}`)
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})
