#!/usr/bin/env node
/**
 * Batch compiler + test case emitter for packages/test/build/runtime.zig.
 *
 * Replaces hundreds of individual `zxc` and `node emit_*_tests.ts` Zig build
 * steps with a single cached output-directory step per subsystem group:
 *   - Emits `<out-dir>/<id>/cases.zig` in-process (zero extra Node spawns)
 *   - Invokes `zxc <zx> --out <out-dir>/<id>/program.zig` with bounded
 *     parallelism and `ZXC_RESIDENT_GENERATOR=0`
 *
 * Usage:
 *   node batch_compile_suites.mjs --zxc <zxc-bin> --out-dir <dir> --manifest <manifest.json>
 */

import { spawn } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { availableParallelism } from 'node:os'
import { resolve } from 'node:path'
import { readRows } from '../src/shared/json.ts'
import literal from '../src/shared/zig_literal.ts'
import { quote } from '../src/zig_string.ts'

const args = process.argv.slice(2)
let zxcBin = null
let outDir = null
let manifestPath = null

for (let i = 0; i < args.length; i += 1) {
    const arg = args[i]
    if (arg === '--zxc') {
        zxcBin = args[++i]
    } else if (arg === '--out-dir') {
        outDir = args[++i]
    } else if (arg === '--manifest') {
        manifestPath = args[++i]
    } else {
        throw new Error(`unknown argument: ${arg}`)
    }
}

if (!zxcBin || !outDir || !manifestPath) {
    throw new Error('usage: batch_compile_suites.mjs --zxc <bin> --out-dir <dir> --manifest <json>')
}

const packageDir = resolve(import.meta.dirname, '..')
const entries = JSON.parse(readFileSync(manifestPath, 'utf8'))
if (!Array.isArray(entries)) {
    throw new Error(`manifest must be an array: ${manifestPath}`)
}

const CONTROL_ERRORS = new Set([
    'IndexOutOfBounds',
    'InvalidPadding',
    'InvalidCharacter',
    'InvalidHex',
    'InvalidUtf8',
    'InvalidWorkingDirectory',
    'MissingDriveDirectory',
    'InvalidTagLength',
    'OutputTooLong',
    'InvalidIterations',
    'InvalidKeyLength',
    'InvalidNonceLength',
    'AuthenticationFailed',
    'LengthMismatch',
    'OutputTooLarge',
    'InvalidBlockType',
    'WrongStoredBlockNlen',
    'EndOfStream',
    'TruncatedInput',
    'InvalidHeader',
    'InvalidChecksum',
    'InvalidLength',
    'InvalidHeaderChecksum',
    'UnsupportedDictionary',
    'TrailingData',
    'InvalidUrl',
    'InvalidHost',
    'InvalidFilePath',
    'InvalidFileUrl',
    'InvalidFileUrlHost',
    'InvalidFileUrlPath'
])

const FLOATING_COMPARISON_FIELDS = ['less', 'less_equal', 'greater', 'greater_equal', 'equal', 'not_equal'].sort()

function emitControlCases(jsonlPath, outputPath) {
    const declarations = ['const check = @import("support").check;\n']
    const seen = new Set()

    for (const row of readRows(jsonlPath)) {
        if (seen.has(row.id)) throw new Error(`duplicate case ID: ${row.id}`)
        seen.add(row.id)

        let expected
        if ('error' in row.expected) {
            if (
                typeof row.expected.error !== 'string' ||
                !CONTROL_ERRORS.has(row.expected.error) ||
                Object.keys(row.expected).length !== 1
            ) {
                throw new Error(`unexpected error contract: ${row.id}`)
            }
            expected = `.{ .failure = error.${row.expected.error} }`
        } else {
            expected = `.{ .value = ${literal(row.expected.value)} }`
        }

        declarations.push(
            `test ${quote(row.id)} {\n    try check(@import("program"), ${literal(row.input)}, ${expected});\n}\n`
        )
    }

    if (!seen.size) throw new Error(`empty case catalog: ${jsonlPath}`)
    writeFileSync(outputPath, declarations.join('\n'))
}

function emitFloatingCases(jsonlPath, outputPath) {
    const declarations = ['const check = @import("support").check;\n']
    const seen = new Set()

    for (const row of readRows(jsonlPath)) {
        if (seen.has(row.id)) throw new Error(`duplicate case ID: ${row.id}`)
        seen.add(row.id)

        const value = row.expected
        let expected
        if (typeof value === 'object') {
            if (
                Object.keys(value).sort().join(',') !== FLOATING_COMPARISON_FIELDS.join(',') ||
                !Object.values(value).every(item => typeof item === 'boolean')
            ) {
                throw new Error(`invalid comparison expectation: ${row.id}`)
            }
            expected =
                '&.{' +
                Object.entries(value)
                    .map(([name, item]) => `.${name} = ${item}`)
                    .join(', ') +
                '}'
        } else {
            expected = value === 'nan' ? 'null' : '0x' + value
        }

        if ('input' in row === ('left' in row || 'right' in row)) {
            throw new Error(`invalid floating operand shape: ${row.id}`)
        }
        if (!('input' in row) && (!row.left || !row.right)) {
            throw new Error(`missing binary operand: ${row.id}`)
        }
        if ('third' in row && ('input' in row || !row.third)) {
            throw new Error(`invalid third operand: ${row.id}`)
        }

        const operands =
            'input' in row
                ? `0x${row.input}`
                : `0x${row.left}, 0x${row.right}` + ('third' in row ? `, 0x${row.third}` : '')

        declarations.push(`test ${quote(row.id)} {\n    try check(@import("program"), ${operands}, ${expected});\n}\n`)
    }

    if (!seen.size) throw new Error(`empty case catalog: ${jsonlPath}`)
    writeFileSync(outputPath, declarations.join('\n'))
}

function runZxc(zxPath, outPath) {
    return new Promise((resolvePromise, rejectPromise) => {
        const child = spawn(zxcBin, [zxPath, '--out', outPath], {
            cwd: packageDir,
            env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' },
            stdio: ['ignore', 'pipe', 'pipe']
        })

        let stderr = ''
        let stdout = ''
        child.stdout.on('data', chunk => {
            stdout += chunk
        })
        child.stderr.on('data', chunk => {
            stderr += chunk
        })
        child.on('error', rejectPromise)
        child.on('close', code => {
            if (code === 0) {
                resolvePromise()
            } else {
                rejectPromise(new Error(`zxc failed (${code}) for ${zxPath}:\n${stderr || stdout}`))
            }
        })
    })
}

mkdirSync(outDir, { recursive: true })

// Step 1: Emit all cases.zig files in-process (fast synchronous I/O)
for (const entry of entries) {
    const suiteDir = resolve(outDir, String(entry.id))
    mkdirSync(suiteDir, { recursive: true })
    const jsonlPath = resolve(packageDir, entry.jsonl)
    const casesPath = resolve(suiteDir, 'cases.zig')
    if (entry.emitter === 'floating') {
        emitFloatingCases(jsonlPath, casesPath)
    } else if (entry.emitter === 'control') {
        emitControlCases(jsonlPath, casesPath)
    } else {
        throw new Error(`unknown emitter "${entry.emitter}" for ${entry.id}`)
    }
}

// Step 2: Compile all .zx files via zxc with bounded concurrency
const concurrency = Math.min(8, Math.max(2, availableParallelism()))
let nextIndex = 0
let firstError = null

async function worker() {
    while (!firstError) {
        const index = nextIndex++
        if (index >= entries.length) return
        const entry = entries[index]
        const zxPath = resolve(packageDir, entry.zx)
        const programPath = resolve(outDir, String(entry.id), 'program.zig')
        try {
            await runZxc(zxPath, programPath)
        } catch (error) {
            if (!firstError) firstError = error
            return
        }
    }
}

await Promise.all(Array.from({ length: Math.min(concurrency, Math.max(1, entries.length)) }, () => worker()))

if (firstError) {
    console.error(firstError)
    process.exit(1)
}
