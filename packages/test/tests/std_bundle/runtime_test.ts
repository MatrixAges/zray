import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { chmodSync, cpSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { test } from 'node:test'

const executable = resolve(process.argv[2])
const std_bundle_path = resolve(process.argv[3])
const bin_name = process.platform === 'win32' ? 'zxc.exe' : 'zxc'

function cleanEnv(extra: Record<string, string> = {}): NodeJS.ProcessEnv {
    const env: NodeJS.ProcessEnv = { ...process.env }
    delete env.ZXC_STD_BUNDLE
    return { ...env, ...extra }
}

function createStage() {
    const stage_root = mkdtempSync(join(tmpdir(), 'zxc-std-bundle-stage-'))
    const dist_zxc = join(stage_root, 'dist', 'bin', bin_name)
    const dist_bundle = join(stage_root, 'dist', 'share', 'zxc', 'std.zxcir')
    const no_bundle_zxc = join(stage_root, 'unbundled', 'bin', bin_name)

    mkdirSync(dirname(dist_zxc), { recursive: true })
    mkdirSync(dirname(dist_bundle), { recursive: true })
    mkdirSync(dirname(no_bundle_zxc), { recursive: true })

    cpSync(executable, dist_zxc)
    cpSync(executable, no_bundle_zxc)
    cpSync(std_bundle_path, dist_bundle)

    if (process.platform !== 'win32') {
        chmodSync(dist_zxc, 0o755)
        chmodSync(no_bundle_zxc, 0o755)
    }

    return {
        dist_zxc,
        no_bundle_zxc,
        cleanup() {
            rmSync(stage_root, { recursive: true, force: true })
        }
    }
}

function writeFiles(root: string, files: Record<string, string>): void {
    for (const [rel, content] of Object.entries(files)) {
        const target = join(root, rel)
        mkdirSync(dirname(target), { recursive: true })
        writeFileSync(target, content)
    }
}

function runCommand(args: {
    command: string
    argv: Array<string>
    cwd: string
    env?: NodeJS.ProcessEnv
    timeout?: number
}) {
    const { command, argv, cwd, env = cleanEnv(), timeout = 180_000 } = args
    const result = spawnSync(command, argv, { cwd, env, encoding: 'utf8', timeout })

    assert.ifError(result.error)
    assert.equal(result.signal, null, result.stderr)

    return result
}

function parseCacheStats(stderr: string) {
    const match = stderr.match(
        /zxc cache: analyzed=(\d+) reused=(\d+) loaded=(\d+) written=(\d+) discarded=(\d+) uncacheable=(\d+)/
    )

    assert.ok(match, stderr)

    return {
        analyzed: Number(match[1]),
        reused: Number(match[2]),
        loaded: Number(match[3]),
        written: Number(match[4]),
        discarded: Number(match[5]),
        uncacheable: Number(match[6])
    }
}

const stage = createStage()

test.after(() => {
    stage.cleanup()
})

test('std.zxcir and --no-std-bundle produce identical runtime results across bundled std modules', () => {
    const work = mkdtempSync(join(tmpdir(), 'zxc-std-bundle-parity-'))

    try {
        writeFiles(work, {
            'app.zx': `import bytes from "std:bytes"
import encoding from "std:encoding"
import json from "std:json"
import os from "std:os"
import path from "std:path"
import regex from "std:regex"
import url from "std:url"
import zlib from "std:zlib"

export type Input = string

export type Output = {
    roundtrip: string,
    bytes_ok: bool,
    regex_ok: bool,
    url_ok: bool,
    path_ok: bool,
    encoding_ok: bool,
    zlib_ok: bool,
    os_ok: bool
}

export default function (in: Input): Output {
    const parsed = json.parse(in)
    const roundtrip = json.stringify(parsed)
    const sep = ":".bytes
    const parts: u8[][] = ["alpha".bytes, "beta".bytes]
    const joined = bytes.join([sep, parts])
    const bytes_ok = bytes.equals(joined, "alpha:beta".bytes)

    const compiled = regex.compile({
        pattern: "alpha:[a-z]+".bytes,
        flags: { case_insensitive: false, multiline: false, dot_all: false }
    })

    const regex_ok = regex.isMatch({ regex: compiled, text: joined })
    const parsed_url = url.parse("https://example.test/v1/items?ok=1")
    const scheme_ok = parsed_url.scheme == "https"
    const host_ok = parsed_url.host.or_empty == "example.test"
    const query_ok = parsed_url.query.or_empty == "ok=1"
    const url_ok = scheme_ok && host_ok && query_ok
    const joined_path = path.join(["var", "log", "app.log"])
    const path_ok = path.basename(joined_path) == "app.log"
    const hex = encoding.encodeHex("zxc".bytes)
    const encoding_ok = bytes.equals(encoding.decodeHex(hex), "zxc".bytes)
    const gz = zlib.gzip("hello-zxc-bundle".bytes)
    const plain = zlib.gunzip({ data: gz, max_output_length: 1024 })
    const zlib_ok = bytes.equals(plain, "hello-zxc-bundle".bytes)
    const os_ok = os.platform().is_not_empty

    return {
        roundtrip,
        bytes_ok,
        regex_ok,
        url_ok,
        path_ok,
        encoding_ok,
        zlib_ok,
        os_ok
    }
}
`,
            'main.rx': `<Module>
    <Type from="./app" as="App" />

    <Args in={string} out={App.Output} />

    <Call fn="./app" in={$in} />

    <Return value={$ctx.app} />
</Module>
`
        })

        const bundled_exe = join(work, process.platform === 'win32' ? 'app_bundled.exe' : 'app_bundled')
        const unbundled_exe = join(work, process.platform === 'win32' ? 'app_unbundled.exe' : 'app_unbundled')

        const build_bundled = runCommand({
            command: stage.dist_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--out', bundled_exe],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache-bundled') })
        })
        assert.equal(build_bundled.status, 0, build_bundled.stderr)

        const build_unbundled = runCommand({
            command: stage.dist_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--no-std-bundle', '--out', unbundled_exe],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache-unbundled') })
        })
        assert.equal(build_unbundled.status, 0, build_unbundled.stderr)

        const input = JSON.stringify('{"id":42,"tag":"bundle"}')
        const run_bundled = runCommand({
            command: bundled_exe,
            argv: [input],
            cwd: work,
            timeout: 10_000
        })
        const run_unbundled = runCommand({
            command: unbundled_exe,
            argv: [input],
            cwd: work,
            timeout: 10_000
        })

        assert.equal(run_bundled.status, 0, run_bundled.stderr)
        assert.equal(run_unbundled.status, 0, run_unbundled.stderr)
        assert.equal(run_bundled.stdout, run_unbundled.stdout)
        assert.deepEqual(JSON.parse(run_bundled.stdout), {
            roundtrip: '{"id":42,"tag":"bundle"}',
            bytes_ok: true,
            regex_ok: true,
            url_ok: true,
            path_ok: true,
            encoding_ok: true,
            zlib_ok: true,
            os_ok: true
        })
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})

test('mixed bundled std modules and unbundled std:fs with std:test/fs Provider work identically', () => {
    const work = mkdtempSync(join(tmpdir(), 'zxc-std-bundle-mixed-'))

    try {
        writeFiles(work, {
            'mixed.zx': `import fs from "std:fs"
import { IoKind as FsIoKind } from "std:fs"
import { IoKind, classifyError } from "std:io_error"
import json from "std:json"

export type Input = void

export type Output = {
    loaded: string,
    parsed: string,
    kind_ok: bool,
    missing_ok: bool
}

export default function (in: Input): Output {
    fs.writeText({ path: "config.json", text: "{\\"name\\":\\"zxc\\"}" })

    const loaded = fs.readText({ path: "config.json", max_bytes: 256 })
    const parsed = json.stringify(json.parse(loaded))

    const [missing_err, _] = try fs.readText({ path: "missing.json", max_bytes: 64 })

    const kind = match {
        missing_err.is_not_null => classifyError(missing_err.name),
        _ => IoKind.Unexpected
    }

    return {
        loaded,
        parsed,
        kind_ok: kind == IoKind.NotFound && kind == FsIoKind.NotFound,
        missing_ok: missing_err.is_not_null
    }
}
`,
            'main.rx': `<Module>
    <Provider capability="fs" with="std:test/fs" />

    <Call fn="./mixed" in={$in} />

    <Return value={$ctx.mixed} />
</Module>
`
        })

        const bundled_exe = join(work, process.platform === 'win32' ? 'mixed_bundled.exe' : 'mixed_bundled')
        const unbundled_exe = join(work, process.platform === 'win32' ? 'mixed_unbundled.exe' : 'mixed_unbundled')

        const build_bundled = runCommand({
            command: stage.dist_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--out', bundled_exe],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache-bundled') })
        })
        assert.equal(build_bundled.status, 0, build_bundled.stderr)

        const build_unbundled = runCommand({
            command: stage.dist_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--no-std-bundle', '--out', unbundled_exe],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache-unbundled') })
        })
        assert.equal(build_unbundled.status, 0, build_unbundled.stderr)

        const run_bundled = runCommand({ command: bundled_exe, argv: [], cwd: work, timeout: 10_000 })
        const run_unbundled = runCommand({ command: unbundled_exe, argv: [], cwd: work, timeout: 10_000 })

        assert.equal(run_bundled.status, 0, run_bundled.stderr)
        assert.equal(run_unbundled.status, 0, run_unbundled.stderr)
        assert.equal(run_bundled.stdout, run_unbundled.stdout)
        assert.deepEqual(JSON.parse(run_bundled.stdout), {
            loaded: '{"name":"zxc"}',
            parsed: '{"name":"zxc"}',
            kind_ok: true,
            missing_ok: true
        })
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})

test('user code cannot import internal trustValidatedUtf8Slice from bundled std:encoding', () => {
    const work = mkdtempSync(join(tmpdir(), 'zxc-std-bundle-security-'))

    try {
        writeFiles(work, {
            'bad.zx': `import { trustValidatedUtf8Slice } from "std:encoding"

export type Input = u8[]

export type Output = string

export default function (in: Input): Output {
    return trustValidatedUtf8Slice(in)
}
`,
            'main.rx': `<Module>
    <Type from="./bad" as="Bad" />

    <Args in={Bad.Input} out={Bad.Output} />

    <Call fn="./bad" in={$in} />

    <Return value={$ctx.bad} />
</Module>
`
        })

        const checked = runCommand({
            command: stage.dist_zxc,
            argv: ['check', 'bad.zx'],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache-check') })
        })
        assert.notEqual(checked.status, 0, checked.stdout)

        const built = runCommand({
            command: stage.dist_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--out', join(work, 'bad_app')],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache-build') })
        })
        assert.notEqual(built.status, 0, built.stdout)
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})

test('semantic cache remains active and skips std frontend analysis when std.zxcir is used', () => {
    const work = mkdtempSync(join(tmpdir(), 'zxc-std-bundle-cache-'))

    try {
        writeFiles(work, {
            'main.zx': `import json from "std:json"

export type Input = string

export type Output = string

export default function (in: Input): Output {
    return json.stringify(json.parse(in))
}
`
        })

        const cache_bundled = join(work, 'cache-bundled')
        const cache_unbundled = join(work, 'cache-unbundled')

        const run1 = runCommand({
            command: stage.dist_zxc,
            argv: ['main.zx', '--out', join(work, 'main1.zig'), '--cache-stats'],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: cache_bundled })
        })
        assert.equal(run1.status, 0, run1.stderr)
        assert.doesNotMatch(run1.stderr, /compiled library inputs bypass semantic artifacts/)
        const stats1 = parseCacheStats(run1.stderr)
        assert.equal(stats1.analyzed, 1, run1.stderr)
        assert.equal(stats1.reused, 0, run1.stderr)

        const run2 = runCommand({
            command: stage.dist_zxc,
            argv: ['main.zx', '--out', join(work, 'main2.zig'), '--cache-stats'],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: cache_bundled })
        })
        assert.equal(run2.status, 0, run2.stderr)
        assert.doesNotMatch(run2.stderr, /compiled library inputs bypass semantic artifacts/)
        const stats2 = parseCacheStats(run2.stderr)
        assert.equal(stats2.reused, 1, run2.stderr)

        const run3 = runCommand({
            command: stage.dist_zxc,
            argv: ['main.zx', '--out', join(work, 'main3.zig'), '--no-std-bundle', '--cache-stats'],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: cache_unbundled })
        })
        assert.equal(run3.status, 0, run3.stderr)
        const stats3 = parseCacheStats(run3.stderr)
        assert.ok(stats3.analyzed > 20, run3.stderr)
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})

test('absent std.zxcir falls back cleanly and CLI --help exposes --no-std-bundle', () => {
    const work = mkdtempSync(join(tmpdir(), 'zxc-std-bundle-fallback-'))

    try {
        writeFiles(work, {
            'run.zx': `import json from "std:json"

export type Input = string

export type Output = string

export default function (in: Input): Output {
    return json.stringify(json.parse(in))
}
`,
            'main.rx': `<Module>
    <Type from="./run" as="Run" />

    <Args in={Run.Input} out={Run.Output} />

    <Call fn="./run" in={$in} />

    <Return value={$ctx.run} />
</Module>
`
        })

        const exe = join(work, process.platform === 'win32' ? 'fallback_app.exe' : 'fallback_app')
        const built = runCommand({
            command: stage.no_bundle_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--out', exe],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache') })
        })
        assert.equal(built.status, 0, built.stderr)

        const executed = runCommand({
            command: exe,
            argv: [JSON.stringify('{"ok":true}')],
            cwd: work,
            timeout: 10_000
        })
        assert.equal(executed.status, 0, executed.stderr)
        assert.equal(JSON.parse(executed.stdout), '{"ok":true}')

        const help_commands: Array<Array<string>> = [
            ['--help'],
            ['build', '--help'],
            ['check', '--help'],
            ['verify', '--help'],
            ['fpga', '--help'],
            ['lint', '--help'],
            ['check-rx', '--help'],
            ['profile', '--help']
        ]

        for (const argv of help_commands) {
            const help = runCommand({
                command: stage.dist_zxc,
                argv,
                cwd: work,
                timeout: 10_000
            })
            assert.equal(help.status, 0, `${argv.join(' ')}: ${help.stderr}`)
            assert.match(help.stdout, /--no-std-bundle/, argv.join(' '))
        }
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})

test('comments and string literals mentioning std: do not trigger bundle loading', () => {
    const work = mkdtempSync(join(tmpdir(), 'zxc-std-bundle-scan-'))

    try {
        const corrupt_bundle = join(work, 'corrupt.zxcir')
        writeFiles(work, {
            'corrupt.zxcir': 'NOT_A_VALID_ZXSB_BUNDLE',
            'app.zx': `// import bytes from "std:bytes"
/* export { parse } from "std:json" */

export type Input = string

export type Output = {
    a: string,
    b: string,
    ok: bool
}

export default function (in: Input): Output {
    const a = "import bytes from \\"std:bytes\\""
    const b = \`from "std:json" \${in}\`

    return {
        a,
        b,
        ok: a.is_not_empty && b.is_not_empty
    }
}
`,
            'main.rx': `<Module>
    <Type from="./app" as="App" />

    <Args in={App.Input} out={App.Output} />

    <Call fn="./app" in={$in} />

    <Return value={$ctx.app} />
</Module>
`
        })

        const env = cleanEnv({
            ZXC_STD_BUNDLE: corrupt_bundle,
            ZXC_CACHE_DIR: join(work, 'cache')
        })

        const checked = runCommand({
            command: stage.dist_zxc,
            argv: ['check', 'main.rx'],
            cwd: work,
            env
        })
        assert.equal(checked.status, 0, `${checked.stdout}\n${checked.stderr}`)

        const exe = join(work, process.platform === 'win32' ? 'scan_app.exe' : 'scan_app')
        const built = runCommand({
            command: stage.dist_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--out', exe],
            cwd: work,
            env
        })
        assert.equal(built.status, 0, `${built.stdout}\n${built.stderr}`)

        const executed = runCommand({
            command: exe,
            argv: [JSON.stringify('hi')],
            cwd: work,
            timeout: 10_000
        })
        assert.equal(executed.status, 0, executed.stderr)
        assert.deepEqual(JSON.parse(executed.stdout), {
            a: 'import bytes from "std:bytes"',
            b: 'from "std:json" hi',
            ok: true
        })
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})

test('corrupt ZXC_STD_BUNDLE fails cleanly when std:bytes is actually imported', () => {
    const work = mkdtempSync(join(tmpdir(), 'zxc-std-bundle-corrupt-'))

    try {
        const corrupt_bundle = join(work, 'corrupt.zxcir')
        writeFiles(work, {
            'corrupt.zxcir': 'NOT_A_VALID_ZXSB_BUNDLE',
            'use_std.zx': `import bytes from "std:bytes"

export type Input = void

export type Output = bool

export default function (in: Input): Output {
    return bytes.equals("a".bytes, "a".bytes)
}
`,
            'main.rx': `<Module>
    <Type from="./use_std" as="UseStd" />

    <Args in={UseStd.Input} out={UseStd.Output} />

    <Call fn="./use_std" in={$in} />

    <Return value={$ctx.use_std} />
</Module>
`
        })

        const env = cleanEnv({
            ZXC_STD_BUNDLE: corrupt_bundle,
            ZXC_CACHE_DIR: join(work, 'cache')
        })

        const checked = runCommand({
            command: stage.dist_zxc,
            argv: ['check', 'main.rx'],
            cwd: work,
            env
        })
        assert.notEqual(checked.status, 0, checked.stdout)

        const built = runCommand({
            command: stage.dist_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--out', join(work, 'bad_app')],
            cwd: work,
            env
        })
        assert.notEqual(built.status, 0, built.stdout)
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})

test('state.zx importing types from bundled std:rand works identically with std.zxcir and --no-std-bundle', () => {
    const work = mkdtempSync(join(tmpdir(), 'zxc-std-bundle-state-rand-'))

    try {
        writeFiles(work, {
            'pkg.yaml': `name: state_rand_parity
version: 1.0.0
entry: main.rx
`,
            'rng.state.zx': `import { createState } from "std:state"

import type { RoaringBitmap } from "std:bitset"
import type { ScalarState } from "std:rand"

export type RngState = { rng?: ScalarState, bitmap?: RoaringBitmap, count: u64 }

const initial: RngState = { rng: null, bitmap: null, count: 0 }

export default createState({ name: "rng", initialState: initial })
`,
            'step.zx': `import rand from "std:rand"
import { useState } from "std:state"

import rng from "./rng.state"

export type Input = void

export type Output = u64

export type AppResult = { value: u64, count: u64 }

export default function (in: Input): Output {
    const [snap, set_rng] = useState(rng)

    const base = snap.rng ?? rand.initScalar(42)
    const stepped = rand.nextScalar(base)

    set_rng(draft => {
        draft.rng = stepped.state
        draft.count += 1
    })

    return stepped.value & 0xffff_ffff
}
`,
            'snapshot.zx': `import type { AppResult } from "./step"

export type Input = AppResult

export type Output = AppResult

export default function (in: Input): Output {
    return in
}
`,
            'main.rx': `<Module>
    <Type from="step" as="Step" />

    <Args in={void} out={Step.AppResult} />

    <State from="./rng.state" as="rng" />

    <Call fn="./step" />
    <Call fn="./snapshot" in={{ value: $ctx.step, count: $state.rng.count }} />

    <Return value={$ctx.snapshot} />
</Module>
`
        })

        const checked = runCommand({
            command: stage.dist_zxc,
            argv: ['check', 'main.rx'],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache-check') })
        })
        assert.equal(checked.status, 0, `${checked.stdout}\n${checked.stderr}`)

        const bundled_exe = join(work, process.platform === 'win32' ? 'state_rand_bundled.exe' : 'state_rand_bundled')
        const unbundled_exe = join(
            work,
            process.platform === 'win32' ? 'state_rand_unbundled.exe' : 'state_rand_unbundled'
        )

        const build_bundled = runCommand({
            command: stage.dist_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--out', bundled_exe],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache-bundled') })
        })
        assert.equal(build_bundled.status, 0, build_bundled.stderr)

        const build_unbundled = runCommand({
            command: stage.dist_zxc,
            argv: ['build', 'main.rx', '--mode', 'app', '--no-std-bundle', '--out', unbundled_exe],
            cwd: work,
            env: cleanEnv({ ZXC_CACHE_DIR: join(work, 'cache-unbundled') })
        })
        assert.equal(build_unbundled.status, 0, build_unbundled.stderr)

        const run_bundled = runCommand({
            command: bundled_exe,
            argv: [],
            cwd: work,
            timeout: 10_000
        })
        const run_unbundled = runCommand({
            command: unbundled_exe,
            argv: [],
            cwd: work,
            timeout: 10_000
        })

        assert.equal(run_bundled.status, 0, run_bundled.stderr)
        assert.equal(run_unbundled.status, 0, run_unbundled.stderr)
        assert.equal(run_bundled.stdout, run_unbundled.stdout)

        const parsed = JSON.parse(run_bundled.stdout) as { value: number; count: number }

        assert.equal(parsed.count, 1)
        assert.ok(parsed.value > 0)
    } finally {
        rmSync(work, { recursive: true, force: true })
    }
})
