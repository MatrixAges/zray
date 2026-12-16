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

function writeSuite(entry, outputPath, types, rows, checkExpression) {
    const name = quote(entry.name)
    const source = `const std = @import("std");
const support = @import(${quote(entry.support)});
const check = support.check;
const program = @import(${quote(entry.program)});

${types}
const cases = [_]Case{
${rows.join('\n')}
};

test ${name} {
    for (cases) |c| {
        ${checkExpression} catch |err| {
            std.debug.print("FAILED {s} / {s}: {s}\\n", .{ ${name}, c.id, @errorName(err) });
            return err;
        };
    }
}
`
    writeFileSync(outputPath, source)
}

function parseTupleShape(zxPath) {
    const typeSection = readFileSync(zxPath, 'utf8').split(/export\s+default\s+function\b/)[0]
    const tupleInput = /export\s+type\s+(?:Value|Input)\s*=\s*\[[^\]]*,[^\]]*\](?!\s*\[\])/.test(typeSection)
    const tupleFields = new Set()
    const tupleListFields = new Set()

    for (const match of typeSection.matchAll(/\b(\w+)\??:\s*\[[^\]]*,[^\]]*\](\[\])?/g)) {
        if (match[2]) {
            tupleListFields.add(match[1])
        } else {
            tupleFields.add(match[1])
        }
    }

    return { tupleInput, tupleFields, tupleListFields }
}

function valueLiteral(value, shape, isTuple = false, isTupleList = false) {
    if (Array.isArray(value)) {
        if (isTuple) return '.{' + value.map(item => valueLiteral(item, shape)).join(', ') + '}'
        if (isTupleList) return '&.{' + value.map(item => valueLiteral(item, shape, true, false)).join(', ') + '}'
        return '&.{' + value.map(item => valueLiteral(item, shape)).join(', ') + '}'
    }
    if (value !== null && typeof value === 'object') {
        return (
            '.{' +
            Object.entries(value)
                .map(
                    ([key, item]) =>
                        `.${key} = ${valueLiteral(item, shape, shape.tupleFields.has(key), shape.tupleListFields.has(key))}`
                )
                .join(', ') +
            '}'
        )
    }

    return literal(value)
}

function emitControlCases(entry, jsonlPath, outputPath) {
    const rows = []
    const seen = new Set()
    const inputPrefix = entry.kind === 'floating_optional' ? '&' : ''
    const shape = parseTupleShape(resolve(packageDir, entry.zx))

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
            expected = `.{ .value = ${valueLiteral(row.expected.value, shape)} }`
        }

        const inputLiteral = inputPrefix + valueLiteral(row.input, shape, shape.tupleInput)

        rows.push(`    .{ .id = ${quote(row.id)}, .input = ${inputLiteral}, .expected = ${expected} },`)
    }

    if (!seen.size) throw new Error(`empty case catalog: ${jsonlPath}`)

    const input = entry.kind === 'floating_optional' ? '*const support.Input' : 'program.Input'
    const types = `const Expected = union(enum) { value: program.Output, failure: anyerror };
const Case = struct {
    id: []const u8,
    input: ${input},
    expected: Expected,
};`

    writeSuite(
        entry,
        outputPath,
        types,
        rows,
        `const result = switch (c.expected) {
            .value => |v| check(program, c.input, .{ .value = v }),
            .failure => |e| check(program, c.input, .{ .failure = e }),
        };
        result`
    )
}

function emitFloatingCases(entry, jsonlPath, outputPath) {
    const whitespace = entry.kind === 'state_update_whitespace'
    const unary = entry.kind === 'floating_unary'
    const ternary = entry.kind === 'floating_ternary' || whitespace
    const operands = unary ? ['input'] : ternary ? ['left', 'right', 'third'] : ['left', 'right']
    const expectedType = entry.kind === 'floating_comparison' ? 'program.Output' : whitespace ? 'u64' : '?u64'

    const rows = []
    const seen = new Set()

    for (const row of readRows(jsonlPath)) {
        if (seen.has(row.id)) throw new Error(`duplicate case ID: ${row.id}`)
        seen.add(row.id)

        const value = row.expected
        if (whitespace && value === 'nan') {
            throw new Error(`invalid NaN expectation for state_update_whitespace: ${row.id}`)
        }

        let expected
        if (typeof value === 'object') {
            if (
                Object.keys(value).sort().join(',') !== FLOATING_COMPARISON_FIELDS.join(',') ||
                !Object.values(value).every(item => typeof item === 'boolean')
            ) {
                throw new Error(`invalid comparison expectation: ${row.id}`)
            }
            expected =
                '.{' +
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

        if (unary !== 'input' in row || ternary !== 'third' in row) {
            throw new Error(`invalid operand shape for ${entry.kind}: ${row.id}`)
        }

        const fields = operands.map(key => `.${key} = 0x${row[key]}`).join(', ')
        rows.push(`    .{ .id = ${quote(row.id)}, ${fields}, .expected = ${expected} },`)
    }

    if (!seen.size) throw new Error(`empty case catalog: ${jsonlPath}`)

    const fields = operands.map(key => `${key}: u64`).join(', ')
    const types = `const Case = struct { id: []const u8, ${fields}, expected: ${expectedType} };`
    const args = operands.map(key => `c.${key}`).join(', ')

    writeSuite(entry, outputPath, types, rows, `check(program, ${args}, c.expected)`)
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
        emitFloatingCases(entry, jsonlPath, casesPath)
    } else if (entry.emitter === 'control') {
        emitControlCases(entry, jsonlPath, casesPath)
    } else {
        throw new Error(`unknown emitter "${entry.emitter}" for ${entry.id}`)
    }
}

const imports = entries.map(entry => `    _ = @import(${quote(`${entry.id}/cases.zig`)});`)
writeFileSync(resolve(outDir, 'group_root.zig'), `comptime {\n${imports.join('\n')}\n}\n`)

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
