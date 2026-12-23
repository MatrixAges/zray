import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative, resolve } from 'node:path'
import { test } from 'node:test'

type BlockKind = 'zx' | 'rx'

interface CodeBlock {
    file: string
    line: number
    tag: string
    kind: BlockKind
    code: string
    negative: boolean
}

interface Failure {
    file: string
    line: number
    tag: string
    phase: 'check' | 'lint' | 'format' | 'expected-error'
    diagnostic: string
}

const zxcBin = process.argv[2] ? resolve(process.argv[2]) : ''
const repoRoot = resolve(process.argv[3] ?? process.cwd())

const FENCE_OPEN_PATTERN = /^(`{3,})(zx|rx|ts|typescript|xml)(?:\s.*)?$/i
const NEGATIVE_PATTERN = /❌|反例|\b(?:invalid|negative)\b/i
const ELLIPSIS_PLACEHOLDER_PATTERN = /(?:^\s*\.\.\.\s*$|\/\/\s*\.\.\.|\/\*\s*\.\.\.\s*\*\/|\.\.\.\s*;)/m
const ZX_TOP_LEVEL_EXPORT_PATTERN = /^export\s+(?:default|type|enum|const|capability|extern)\b/m
const FICTITIOUS_IMPORT_PATTERN = /\b(?:import|export)\b[^;\n]*\bfrom\s+["'](?:\.\.?\/|pkg:|@app\/|@\/)/
const RX_DEPENDENCY_PATTERN = /<(?:Call|Module|Type|State|Provider)\b[^>]*\b(?:fn|module|from)\s*=/

function collectMarkdownFiles(dir: string): string[] {
    if (!existsSync(dir)) return []
    const results: string[] = []
    const entries = readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))
    for (const entry of entries) {
        const full = join(dir, entry.name)
        if (entry.isDirectory()) {
            results.push(...collectMarkdownFiles(full))
        } else if (entry.isFile() && entry.name.endsWith('.md')) {
            results.push(full)
        }
    }
    return results
}

function getMarkdownTargets(root: string): string[] {
    const files = collectMarkdownFiles(join(root, 'rules'))
    for (const rel of ['docs/zx_design_doc.md', 'docs/rx_design_doc.md']) {
        const full = join(root, rel)
        if (existsSync(full)) files.push(full)
    }
    return files
}

function extractFencedBlocks(filePath: string, root: string): CodeBlock[] {
    const relPath = relative(root, filePath).split('\\').join('/')
    const lines = readFileSync(filePath, 'utf8').split(/\r?\n/)
    const blocks: CodeBlock[] = []

    let i = 0
    while (i < lines.length) {
        const openMatch = lines[i].match(FENCE_OPEN_PATTERN)
        if (!openMatch) {
            i++
            continue
        }

        const fence = openMatch[1]
        const tag = openMatch[2].toLowerCase()
        const kind: BlockKind = tag === 'rx' || tag === 'xml' ? 'rx' : 'zx'
        let previous = i - 1
        while (previous >= 0 && !lines[previous].trim()) previous--
        const caption = lines[previous] ?? ''
        const label = lines[i].slice(fence.length + tag.length).trim() || caption

        const startLine = i + 2
        const codeLines: string[] = []
        i++
        const closePattern = new RegExp(`^\`{${fence.length},}\\s*$`)
        while (i < lines.length && !closePattern.test(lines[i])) {
            codeLines.push(lines[i])
            i++
        }
        if (i < lines.length) i++

        if (/伪代码|片段|\bpseudocode\b/i.test(label)) continue

        blocks.push({
            file: relPath,
            line: startLine,
            tag,
            kind,
            code: codeLines.join('\n') + '\n',
            negative: NEGATIVE_PATTERN.test(label)
        })
    }

    return blocks
}

function isStandaloneBlock(block: CodeBlock): boolean {
    if (ELLIPSIS_PLACEHOLDER_PATTERN.test(block.code)) return false
    if (FICTITIOUS_IMPORT_PATTERN.test(block.code)) return false
    if (block.negative && block.code.includes('...')) return false
    if (block.kind === 'zx') return ZX_TOP_LEVEL_EXPORT_PATTERN.test(block.code)
    return /<Module\b/.test(block.code)
}

function firstFiveLines(output: string): string {
    return output
        .split(/\r?\n/)
        .map(line => line.trimEnd())
        .filter(line => line.length > 0)
        .slice(0, 5)
        .join('\n')
}

function runZxc(args: string[], cwd: string): { ok: boolean; output: string } {
    try {
        const stdout = execFileSync(zxcBin, args, {
            cwd,
            env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' },
            encoding: 'utf8',
            stdio: ['ignore', 'pipe', 'pipe']
        })
        return { ok: true, output: stdout }
    } catch (error) {
        const err = error as { status?: number; stdout?: string | Buffer; stderr?: string | Buffer }
        if (err.status !== 1) throw error

        const stderr = err.stderr ? String(err.stderr) : ''
        const stdout = err.stdout ? String(err.stdout) : ''
        const combined = [stderr, stdout].filter(Boolean).join('\n').trim()
        if (!combined) throw error

        return { ok: false, output: combined }
    }
}

test('standalone ZX/RX documentation examples match their expected check and lint results', () => {
    assert.ok(zxcBin, 'usage: doc_examples_drift_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const markdownFiles = getMarkdownTargets(repoRoot)
    const allBlocks = markdownFiles.flatMap(file => extractFencedBlocks(file, repoRoot))

    let zxCount = 0
    let rxCount = 0
    let matchCount = 0
    let rejected = 0
    let skipped = 0
    let syntaxOnly = 0
    const failures: Failure[] = []

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-doc-examples-'))
    try {
        for (const block of allBlocks) {
            if (!isStandaloneBlock(block)) {
                skipped++
                continue
            }

            const nestedDir = mkdtempSync(join(tempRoot, 'block-'))
            const state = block.kind === 'zx' && /\bcreateState\s*\(/.test(block.code)
            const fileName = state ? 'example.state.zx' : `example.${block.kind}`
            writeFileSync(join(nestedDir, fileName), block.code, 'utf8')

            const report = (phase: Failure['phase'], output: string) => {
                failures.push({
                    file: block.file,
                    line: block.line,
                    tag: block.tag,
                    phase,
                    diagnostic: firstFiveLines(output)
                })
            }

            if (block.kind === 'rx' && RX_DEPENDENCY_PATTERN.test(block.code)) {
                const format = runZxc(['format', fileName], nestedDir)
                if (!format.ok) report('format', format.output)
                syntaxOnly++
                continue
            }

            // State and Cursor exports need a caller because neither is an application entry.
            let entry = fileName
            if (state) {
                entry = 'main.rx'
                writeFileSync(
                    join(nestedDir, entry),
                    '<Module><State from="./example.state" as="data" /><Return value={true} /></Module>'
                )
            } else if (/export default function[^)]*\)\s*:\s*Cursor</.test(block.code)) {
                entry = 'main.zx'
                writeFileSync(
                    join(nestedDir, entry),
                    `import produce from "./example"

import type { Input } from "./example"

export type Output = void

export default function (in: Input): Output {
    const cursor = produce(in)
}
`
                )
            }

            const check = runZxc(['check', entry], nestedDir)
            const lint = runZxc(['lint', '--no-comments', fileName], nestedDir)

            if (block.negative) {
                if (check.ok && lint.ok) report('expected-error', 'Both check and lint accepted this example')
                else rejected++
                continue
            }

            if (block.kind === 'zx') zxCount++
            else rxCount++

            if (block.kind === 'zx' && /\bmatch\b/.test(block.code)) {
                matchCount++

                const semantic = runZxc(['lint', '--semantic', fileName], nestedDir)
                if (!semantic.ok) report('lint', semantic.output)

                const format = runZxc(['format', '--check', fileName], nestedDir)
                if (!format.ok) report('format', format.output)
            }

            if (!check.ok) report('check', check.output)
            if (!lint.ok) report('lint', lint.output)
        }
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }

    const checked = zxCount + rxCount
    console.log(
        `doc_examples_drift: checked=${checked} zx=${zxCount} rx=${rxCount} skipped=${skipped} syntax_only=${syntaxOnly} lint_checked=${checked + rejected} rejected=${rejected}`
    )

    if (failures.length > 0) {
        const formatted = failures
            .map(
                failure => `${failure.file}:${failure.line} (${failure.tag}) [${failure.phase}]\n${failure.diagnostic}`
            )
            .join('\n\n')
        assert.fail(`${failures.length} doc example check/lint failure(s):\n\n${formatted}`)
    }

    assert.ok(zxCount >= 22, `expected at least 22 standalone ZX examples, got ${zxCount}`)
    assert.ok(matchCount > 0, 'missing standalone ZX match examples')
    assert.ok(rxCount > 0, 'missing standalone RX examples')
    assert.ok(rejected >= 2, 'missing standalone negative examples')
})
