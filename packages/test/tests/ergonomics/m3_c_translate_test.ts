import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { test } from 'node:test'

const zxcBin = resolve(process.argv[2] ?? 'packages/cli/zig-out/bin/zxc')

function runCommand(
    command: string,
    args: string[],
    cwd: string
): { status: number | null; signal: NodeJS.Signals | null; stdout: string; stderr: string } {
    const res = spawnSync(command, args, {
        cwd,
        env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' },
        encoding: 'utf8',
        timeout: 120_000
    })

    assert.ifError(res.error)
    return {
        status: res.status,
        signal: res.signal,
        stdout: res.stdout ?? '',
        stderr: res.stderr ?? ''
    }
}

test('M3 Plan B positive E2E: C header translate-c + zxc_c bridge + direct c: specifier compiles and executes', () => {
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-m3-c-pos-'))
    try {
        const nativeDir = join(tempRoot, 'native')
        mkdirSync(nativeDir, { recursive: true })

        writeFileSync(
            join(nativeDir, 'c_math.h'),
            [
                '#include <stdint.h>',
                '',
                'typedef struct {',
                '    int64_t a;',
                '    int64_t b;',
                '} ZxcPair;',
                '',
                'static inline int64_t zxc_pair_dot(ZxcPair p, int64_t scale) {',
                '    return (p.a + p.b) * scale;',
                '}',
                '',
                'static inline int64_t zxcPairSumDirect(int64_t a, int64_t b) {',
                '    return a + b;',
                '}',
                ''
            ].join('\n'),
            'utf8'
        )

        writeFileSync(
            join(nativeDir, 'c_math_bridge.zig'),
            [
                'const c_math = @import("c_math_c").c;',
                '',
                'pub fn pairDot(a: i64, b: i64, scale: i64) i64 {',
                '    const p: c_math.ZxcPair = .{ .a = a, .b = b };',
                '    return c_math.zxc_pair_dot(p, scale);',
                '}',
                ''
            ].join('\n'),
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'c_math_c.d.zx'),
            'export declare function zxcPairSumDirect(a: i64, b: i64): i64\n',
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'c_math_bridge.d.zx'),
            'export declare function pairDot(a: i64, b: i64, scale: i64): i64\n',
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            [
                'name: m3-c-translate-e2e',
                'version: 0.0.0',
                'include_paths: [native]',
                'native_modules:',
                '  - name: c_math_c',
                '    header: c_math.h',
                '  - name: c_math_bridge',
                '    path: native/c_math_bridge.zig',
                '    dependencies: [c_math_c]',
                'native_interfaces:',
                '  - specifier: c:math',
                '    path: c_math_c.d.zx',
                '    module: c_math_c',
                '    namespace: [c]',
                '  - specifier: zig:c_math_bridge',
                '    path: c_math_bridge.d.zx',
                '    module: c_math_bridge',
                ''
            ].join('\n'),
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'compute.zx'),
            [
                'import bridge from "zig:c_math_bridge"',
                'import cMath from "c:math"',
                '',
                'export type Input = {',
                '    a: i64,',
                '    b: i64,',
                '    scale: i64',
                '}',
                '',
                'export type Output = {',
                '    dot: i64,',
                '    direct_sum: i64',
                '}',
                '',
                'export default function (in: Input): Output {',
                '    return {',
                '        dot: bridge.pairDot(in.a, in.b, in.scale),',
                '        direct_sum: cMath.zxcPairSumDirect(in.a, in.b)',
                '    }',
                '}',
                ''
            ].join('\n'),
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.rx'),
            [
                '<Module>',
                '    <Call fn="compute" in={$in} />',
                '    <Return value={$ctx.compute} />',
                '</Module>',
                ''
            ].join('\n'),
            'utf8'
        )

        const binPath = join(tempRoot, process.platform === 'win32' ? 'app.exe' : 'app')
        const buildRes = runCommand(zxcBin, ['build', 'main.rx', '--out', binPath], tempRoot)
        assert.equal(buildRes.signal, null, buildRes.stderr)
        assert.equal(buildRes.status, 0, `zxc build failed:\n${buildRes.stderr}\n${buildRes.stdout}`)
        assert.ok(existsSync(binPath), 'built native binary should exist')

        const execRes = runCommand(binPath, [JSON.stringify({ a: 13, b: 29, scale: 3 })], tempRoot)
        assert.equal(execRes.signal, null, execRes.stderr)
        assert.equal(execRes.status, 0, `binary failed:\n${execRes.stderr}`)
        assert.deepEqual(JSON.parse(execRes.stdout), { dot: 126, direct_sum: 42 })
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})

test('M3 Plan B negative E2E: broken C header fails translation cleanly via ReportTranslation without crashing', () => {
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-m3-c-neg-'))
    try {
        const nativeDir = join(tempRoot, 'native')
        mkdirSync(nativeDir, { recursive: true })

        writeFileSync(join(nativeDir, 'broken.h'), '#error "broken c header for translate-c negative test"\n', 'utf8')

        writeFileSync(join(tempRoot, 'broken.d.zx'), 'export declare function failFn(x: i64): i64\n', 'utf8')

        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            [
                'name: m3-c-translate-neg',
                'version: 0.0.0',
                'include_paths: [native]',
                'native_modules:',
                '  - name: broken_c',
                '    header: broken.h',
                'native_interfaces:',
                '  - specifier: c:broken',
                '    path: broken.d.zx',
                '    module: broken_c',
                '    namespace: [c]',
                ''
            ].join('\n'),
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'use_broken.zx'),
            [
                'import broken from "c:broken"',
                '',
                'export type Input = i64',
                '',
                'export type Output = i64',
                '',
                'export default function (in: Input): Output {',
                '    return broken.failFn(in)',
                '}',
                ''
            ].join('\n'),
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.rx'),
            [
                '<Module>',
                '    <Call fn="use_broken" in={$in} />',
                '    <Return value={$ctx.use_broken} />',
                '</Module>',
                ''
            ].join('\n'),
            'utf8'
        )

        const binPath = join(tempRoot, process.platform === 'win32' ? 'app.exe' : 'app')
        const buildRes = runCommand(zxcBin, ['build', 'main.rx', '--out', binPath], tempRoot)
        assert.equal(buildRes.signal, null, `zxc should not crash with signal: ${buildRes.stderr}`)
        assert.notEqual(buildRes.status, 0, 'broken C header build must exit non-zero')
        assert.equal(existsSync(binPath), false, 'failed translation must not emit output binary')

        const combined = `${buildRes.stderr}\n${buildRes.stdout}`
        assert.match(combined, /broken c header for translate-c negative test|error:/i)
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})
