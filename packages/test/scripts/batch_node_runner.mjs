#!/usr/bin/env node
/**
 * Single-process Node batch runner for packages/test.
 *
 * Modes:
 *   1. Catalog integrity checks (--check):
 *      node batch_node_runner.mjs --check --stamp <out.ok> [--manifest <scripts.json>] <script1.ts> [...]
 *      Imports all deterministic `src/generate_*.ts --check` / `audit_matrix.ts` scripts
 *      in one Node process and writes an `.ok` stamp for Zig build caching.
 *
 *   2. Fast in-process syntax check (--syntax-check):
 *      node batch_node_runner.mjs --syntax-check [--stamp <out.ok>] <file1> [...]
 *      Compiles scripts in-process via `node:vm` (`vm.compileFunction`) without spawning
 *      per-file `node --check` child processes.
 *
 *   3. Multi-suite JS/WASM/N-API/package test runner (--suites):
 *      node [--expose-gc] batch_node_runner.mjs --suites [--stamp <out.ok>] [--concurrency <N>]
 *          [--manifest <suites.json>]
 *          [--shared-arg <val> ...]
 *          [--suite <script.ts> [--arg <val> ...] ...]
 *      Executes each suite in a `node:worker_threads` Worker inside a single Node process
 *      (preserving `process.argv`, `execArgv` such as `--expose-gc`, exit codes, and stderr),
 *      writing `<out.ok>` on success.
 */

import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { availableParallelism } from 'node:os'
import { dirname, extname, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import vm from 'node:vm'
import { Worker } from 'node:worker_threads'

const args = process.argv.slice(2)

let mode = 'check'
let stampPath = null
let manifestPath = null
let concurrency = null
const scripts = []
const sharedArgs = []
const suites = []
let currentSuite = null

for (let i = 0; i < args.length; i += 1) {
    const arg = args[i]
    if (arg === '--check') {
        mode = 'check'
    } else if (arg === '--syntax-check') {
        mode = 'syntax-check'
    } else if (arg === '--suites') {
        mode = 'suites'
    } else if (arg === '--stamp') {
        stampPath = args[++i]
        if (!stampPath) throw new Error('--stamp requires a file path')
    } else if (arg === '--manifest') {
        manifestPath = args[++i]
        if (!manifestPath) throw new Error('--manifest requires a file path')
    } else if (arg === '--concurrency') {
        concurrency = Number.parseInt(args[++i], 10)
        if (!Number.isFinite(concurrency) || concurrency < 1) {
            throw new Error('--concurrency requires a positive integer')
        }
    } else if (arg === '--shared-arg') {
        const value = args[++i]
        if (value === undefined) throw new Error('--shared-arg requires a value')
        sharedArgs.push(value)
    } else if (arg === '--suite') {
        const script = args[++i]
        if (!script) throw new Error('--suite requires a script path')
        currentSuite = { script, args: [] }
        suites.push(currentSuite)
    } else if (arg === '--arg') {
        const value = args[++i]
        if (value === undefined) throw new Error('--arg requires a value')
        if (!currentSuite) throw new Error('--arg must follow --suite')
        currentSuite.args.push(value)
    } else if (arg === '--') {
        scripts.push(...args.slice(i + 1))
        break
    } else {
        scripts.push(arg)
    }
}

const packageDir = resolve(import.meta.dirname, '..')

function writeStamp(label) {
    if (!stampPath) return
    mkdirSync(dirname(stampPath), { recursive: true })
    writeFileSync(stampPath, `${label}\n`)
}

async function runCheckMode() {
    if (manifestPath) {
        const list = JSON.parse(readFileSync(manifestPath, 'utf8'))
        if (!Array.isArray(list)) throw new Error(`manifest must be a JSON array: ${manifestPath}`)
        for (const item of list) scripts.push(item)
    }
    if (scripts.length === 0) throw new Error('batch_node_runner --check: no scripts specified')
    if (!process.argv.includes('--check')) process.argv.push('--check')

    const seen = new Set()
    let executed = 0

    for (const script of scripts) {
        const absPath = resolve(packageDir, script)
        if (seen.has(absPath)) continue
        seen.add(absPath)

        try {
            await import(pathToFileURL(absPath).href)
            executed += 1
        } catch (error) {
            console.error(`batch_node_runner: FAILED ${script}`)
            console.error(error)
            process.exit(1)
        }

        if (process.exitCode && process.exitCode !== 0) {
            console.error(`batch_node_runner: FAILED ${script} (exitCode=${process.exitCode})`)
            process.exit(process.exitCode)
        }
    }

    writeStamp(`ok ${executed}`)
}

function runSyntaxCheckMode() {
    if (manifestPath) {
        const list = JSON.parse(readFileSync(manifestPath, 'utf8'))
        if (!Array.isArray(list)) throw new Error(`manifest must be a JSON array: ${manifestPath}`)
        for (const item of list) scripts.push(item)
    }
    if (scripts.length === 0) throw new Error('batch_node_runner --syntax-check: no files specified')

    let checked = 0
    for (const script of scripts) {
        const absPath = resolve(packageDir, script)
        let source = readFileSync(absPath, 'utf8')
        if (source.startsWith('#!')) {
            source = source.slice(source.indexOf('\n') + 1)
        }
        const ext = extname(absPath)
        if (ext === '.ts' || ext === '.mts' || ext === '.cts') {
            source = stripTypeScriptTypes(source, { mode: 'strip' })
        }
        // Strip top-level ESM import/export syntax and wrap in an async arrow so
        // CJS scripts and ESM modules (including top-level await and import.meta)
        // can be syntax-checked in-process via vm.compileFunction.
        const body = source
            .replace(/^\s*import\s+[\s\S]*?from\s+['"][^'"]+['"]\s*;?/gm, '')
            .replace(/^\s*import\s+['"][^'"]+['"]\s*;?/gm, '')
            .replace(/^\s*export\s+default\s+/gm, '')
            .replace(/^\s*export\s+(?=(?:async\s+)?(?:function|class|const|let|var)\b)/gm, '')
            .replace(/^\s*export\s*\{[^}]*\}(?:\s*from\s*['"][^'"]+['"])?\s*;?/gm, '')
            .replace(/\bimport\.meta\b/g, '__import_meta')

        try {
            vm.compileFunction(`return async () => {\n${body}\n};`, ['__import_meta'], {
                filename: absPath
            })
            checked += 1
        } catch (error) {
            console.error(`batch_node_runner --syntax-check: FAILED ${script}`)
            console.error(error)
            process.exit(1)
        }
    }

    writeStamp(`syntax-ok ${checked}`)
}

function runSuiteWorker(suite) {
    return new Promise((resolvePromise, rejectPromise) => {
        const absPath = resolve(packageDir, suite.script)
        const workerArgs = [...suite.args, ...sharedArgs]
        const worker = new Worker(absPath, {
            argv: workerArgs,
            stderr: true,
            stdout: true
        })

        let stderr = ''
        let stdout = ''
        if (worker.stdout) {
            worker.stdout.on('data', chunk => {
                stdout += chunk
            })
        }
        if (worker.stderr) {
            worker.stderr.on('data', chunk => {
                stderr += chunk
            })
        }

        worker.on('error', error => {
            rejectPromise(new Error(`suite ${suite.script} threw:\n${error?.stack || error}\n${stderr}${stdout}`))
        })
        worker.on('exit', code => {
            if (code === 0) {
                resolvePromise()
            } else {
                rejectPromise(new Error(`suite ${suite.script} exited with code ${code}:\n${stderr || stdout}`))
            }
        })
    })
}

async function runSuitesMode() {
    if (manifestPath) {
        const list = JSON.parse(readFileSync(manifestPath, 'utf8'))
        if (!Array.isArray(list)) throw new Error(`manifest must be a JSON array: ${manifestPath}`)
        for (const item of list) {
            if (typeof item === 'string') {
                suites.push({ script: item, args: [] })
            } else if (item && typeof item.script === 'string') {
                suites.push({ script: item.script, args: Array.isArray(item.args) ? item.args : [] })
            } else {
                throw new Error(`invalid suite manifest entry: ${JSON.stringify(item)}`)
            }
        }
    }

    if (suites.length === 0) throw new Error('batch_node_runner --suites: no suites specified')

    const maxWorkers = concurrency ?? Math.min(4, Math.max(1, availableParallelism()))
    let nextIndex = 0
    let firstError = null

    async function poolWorker() {
        while (!firstError) {
            const idx = nextIndex++
            if (idx >= suites.length) return
            try {
                await runSuiteWorker(suites[idx])
            } catch (error) {
                if (!firstError) firstError = error
                return
            }
        }
    }

    await Promise.all(Array.from({ length: Math.min(maxWorkers, suites.length) }, () => poolWorker()))

    if (firstError) {
        console.error(firstError)
        process.exit(1)
    }

    writeStamp(`suites-ok ${suites.length}`)
}

if (mode === 'check') {
    await runCheckMode()
} else if (mode === 'syntax-check') {
    runSyntaxCheckMode()
} else if (mode === 'suites') {
    await runSuitesMode()
} else {
    throw new Error(`unknown mode: ${mode}`)
}
