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
    precedingLines: string[]
}

interface Failure {
    file: string
    line: number
    tag: string
    phase: 'check' | 'lint' | 'syntax-rx' | 'syntax-state' | 'lint-cursor'
    diagnostic: string
}

const zxcBin = process.argv[2] ? resolve(process.argv[2]) : ''
const repoRoot = resolve(process.argv[3] ?? process.cwd())

const FENCE_OPEN_PATTERN = /^(`{3,})(zx|rx|ts|typescript|xml)(?:\s.*)?$/i
const NEGATIVE_OR_PSEUDO_PATTERN = /❌|错误|禁止|反例|非法|违规|不要|伪代码|片段|\b(?:illegal|invalid|wrong|bad)\b/i
const ELLIPSIS_PLACEHOLDER_PATTERN = /(?:^\s*\.\.\.\s*$|\/\/\s*\.\.\.|\/\*\s*\.\.\.\s*\*\/|\.\.\.\s*;)/m
const ZX_TOP_LEVEL_EXPORT_PATTERN = /^export\s+(?:default|type|enum|const|capability|extern)\b/m
const FICTITIOUS_IMPORT_PATTERN = /\b(?:import|export)\b[^;\n]*\bfrom\s+["'](?:\.\.?\/|pkg:|@app\/|@\/)/
const LINT_TARGET_REL_PATHS = new Set(['packages/skills/rx/语法与检查速查.md', 'packages/skills/rx/编码约定.md'])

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
    const files = collectMarkdownFiles(join(root, 'packages/skills'))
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
        const precedingLines: string[] = []
        for (let p = i - 1; p >= 0 && precedingLines.length < 2; p--) {
            const trimmed = lines[p].trim()
            if (trimmed.length > 0) precedingLines.unshift(trimmed)
        }

        const startLine = i + 2
        const codeLines: string[] = []
        i++
        const closePattern = new RegExp(`^\`{${fence.length},}\\s*$`)
        while (i < lines.length && !closePattern.test(lines[i])) {
            codeLines.push(lines[i])
            i++
        }
        if (i < lines.length) i++

        blocks.push({
            file: relPath,
            line: startLine,
            tag,
            kind,
            code: codeLines.join('\n') + '\n',
            precedingLines
        })
    }

    return blocks
}

function isStandaloneBlock(block: CodeBlock): boolean {
    if (block.precedingLines.some(line => NEGATIVE_OR_PSEUDO_PATTERN.test(line))) return false
    if (ELLIPSIS_PLACEHOLDER_PATTERN.test(block.code)) return false
    if (FICTITIOUS_IMPORT_PATTERN.test(block.code)) return false
    if (block.kind === 'zx') return ZX_TOP_LEVEL_EXPORT_PATTERN.test(block.code)
    return block.code.includes('<Module')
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
        const err = error as { stdout?: string | Buffer; stderr?: string | Buffer; message?: string }
        const stderr = err.stderr ? String(err.stderr) : ''
        const stdout = err.stdout ? String(err.stdout) : ''
        const combined = [stderr, stdout].filter(Boolean).join('\n').trim()
        return { ok: false, output: combined || err.message || 'unknown error' }
    }
}

test('official documentation standalone ZX/RX code examples pass zxc check and lint', () => {
    assert.ok(zxcBin, 'usage: doc_examples_drift_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const markdownFiles = getMarkdownTargets(repoRoot)
    const allBlocks = markdownFiles.flatMap(file => extractFencedBlocks(file, repoRoot))

    let checked = 0
    let zxCount = 0
    let rxCount = 0
    let skipped = 0
    let lintChecked = 0
    const failures: Failure[] = []

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-doc-examples-'))
    try {
        for (const block of allBlocks) {
            if (!isStandaloneBlock(block)) {
                skipped++
                continue
            }

            const nestedDir = mkdtempSync(join(tempRoot, 'block-'))
            const fileName = `example.${block.kind}`
            writeFileSync(join(nestedDir, fileName), block.code, 'utf8')

            checked++
            if (block.kind === 'zx') zxCount++
            else rxCount++

            const isCursorLib =
                block.kind === 'zx' && /export\s+default\s+function\s*\([^)]*\)\s*:\s*Cursor</.test(block.code)
            const isStateFile = block.kind === 'zx' && /\bcreateState\s*\(/.test(block.code)
            const effectiveFile = isStateFile ? 'example.state.zx' : fileName
            if (effectiveFile !== fileName) {
                writeFileSync(join(nestedDir, effectiveFile), block.code, 'utf8')
            }

            if (block.kind === 'rx') {
                const formatResult = runZxc(['format', effectiveFile], nestedDir)
                if (!formatResult.ok) {
                    failures.push({
                        file: block.file,
                        line: block.line,
                        tag: block.tag,
                        phase: 'syntax-rx',
                        diagnostic: firstFiveLines(formatResult.output)
                    })
                }
                continue
            }

            if (isStateFile) {
                const formatResult = runZxc(['format', effectiveFile], nestedDir)
                if (!formatResult.ok) {
                    failures.push({
                        file: block.file,
                        line: block.line,
                        tag: block.tag,
                        phase: 'syntax-state',
                        diagnostic: firstFiveLines(formatResult.output)
                    })
                }
                continue
            }

            if (isCursorLib) {
                lintChecked++
                const lintResult = runZxc(['lint', '--no-comments', effectiveFile], nestedDir)
                if (!lintResult.ok) {
                    failures.push({
                        file: block.file,
                        line: block.line,
                        tag: block.tag,
                        phase: 'lint-cursor',
                        diagnostic: firstFiveLines(lintResult.output)
                    })
                }
                continue
            }

            const checkResult = runZxc(['check', effectiveFile], nestedDir)
            if (!checkResult.ok) {
                failures.push({
                    file: block.file,
                    line: block.line,
                    tag: block.tag,
                    phase: 'check',
                    diagnostic: firstFiveLines(checkResult.output)
                })
            }

            if (block.kind === 'zx' && LINT_TARGET_REL_PATHS.has(block.file)) {
                lintChecked++
                const lintResult = runZxc(['lint', '--no-comments', effectiveFile], nestedDir)
                if (!lintResult.ok) {
                    failures.push({
                        file: block.file,
                        line: block.line,
                        tag: block.tag,
                        phase: 'lint',
                        diagnostic: firstFiveLines(lintResult.output)
                    })
                }
            }
        }
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }

    console.log(
        `doc_examples_drift: checked=${checked} zx=${zxCount} rx=${rxCount} skipped=${skipped} lint_checked=${lintChecked}`
    )

    assert.ok(checked >= 15, `expected at least 15 standalone doc blocks, got ${checked}`)

    if (failures.length > 0) {
        const formatted = failures
            .map(
                failure => `${failure.file}:${failure.line} (${failure.tag}) [${failure.phase}]\n${failure.diagnostic}`
            )
            .join('\n\n')
        assert.fail(`${failures.length} doc example check/lint failure(s):\n\n${formatted}`)
    }
})
