import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, relative, resolve } from 'node:path'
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
const FICTITIOUS_IMPORT_PATTERN =
    /\b(?:import|export)\b[^;\n]*\bfrom\s+["'](?:\.\.?\/|\.\.[1-9]\d*\/|\^[a-zA-Z0-9_-]+\/|@[a-zA-Z0-9_-]*\/|~[a-z0-9_-]+\/|pkg:|lib:)/
const WEBSITE = 'packages/website/content/docs'
const LOCALES = ['en', 'zh', 'ja', 'ko']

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
    files.push(...collectMarkdownFiles(join(root, WEBSITE)))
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
    if (block.kind === 'rx') return /<Module\b/.test(block.code)
    if (FICTITIOUS_IMPORT_PATTERN.test(block.code)) return false
    if (block.negative && block.code.includes('...')) return false
    return ZX_TOP_LEVEL_EXPORT_PATTERN.test(block.code)
}

const identityZx = `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in
}
`

const identityRx = `<Module>
    <Args in={u64} out={u64} />

    <Return value={$in} />
</Module>
`

// A projected field, composed argument or provider needs a schema the snippet doesn't supply.
function prepareDependencies(code: string, dir: string): boolean {
    const references = code.matchAll(/<(Call|Module|Import|Type|State|Provider)\b([^>]*)>/g)
    const files = new Map<string, string>()

    for (const [, tag, attributes] of references) {
        if (tag === 'Provider') return false
        const target = attributes.match(/\b(fn|module|from)\s*=\s*["']([^"']+)["']/)
        if (!target) continue

        const [, attr, name] = target
        const local = tag === 'State' ? name.replace(/\.state$/, '') : name
        if (!/^(?:\.\/)?(?:\w+\/)*\w+$/.test(local)) return false

        if (tag === 'State') {
            files.set(
                join(dir, local + '.state.zx'),
                `import { createState } from "std:state"

export default createState({
    name: "slice_${files.size}",
    initialState: { value: 0 }
})
`
            )
            continue
        }

        const zx = attr === 'fn' || tag === 'Type'
        const path = join(dir, local + (zx ? '.zx' : '.rx'))
        if (path === join(dir, 'example.rx')) return false
        files.set(path, zx ? identityZx : identityRx)
    }

    const body = code.replace(/<Args\b[^>]*>/g, '')
    if (files.size && /\$state\.|\$in\.|\$ctx\.\w+\.|\bin=\{(?!\$(?:in|ctx\.\w+)\})/.test(body)) {
        return false
    }

    for (const [file, source] of files) {
        mkdirSync(dirname(file), { recursive: true })
        writeFileSync(file, source)
    }

    return true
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
    let lintOnly = 0
    const website = new Map(LOCALES.map(locale => [locale, 0]))
    const failures: Failure[] = []

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-doc-examples-'))
    try {
        for (const block of allBlocks) {
            if (!isStandaloneBlock(block)) {
                skipped++
                continue
            }

            const nestedDir = mkdtempSync(join(tempRoot, 'block-'))
            const state = block.kind === 'zx' && /\bcreateState(?:<[^>]+>)?\s*\(/.test(block.code)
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

            if (block.file.startsWith(WEBSITE + '/')) {
                const locale = block.file.slice(WEBSITE.length + 1).split('/')[0]
                website.set(locale, (website.get(locale) ?? 0) + 1)
            }

            const canCheck = block.kind !== 'rx' || prepareDependencies(block.code, nestedDir)
            if (!canCheck) lintOnly++

            const hasMatch = block.kind === 'zx' && /\bmatch\b/.test(block.code)
            const normative = block.file.startsWith('rules/') || block.file === 'docs/zx_design_doc.md'
            const checkFormat = block.kind === 'rx' || (!block.negative && (normative || hasMatch))
            const format = checkFormat ? runZxc(['format', '--check', fileName], nestedDir) : undefined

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

            const check = canCheck ? runZxc(['check', entry], nestedDir) : undefined
            const lint = runZxc(['lint', '--no-comments', fileName], nestedDir)

            if (block.negative) {
                if ((check ?? format)?.ok && lint.ok) report('expected-error', 'No diagnostic for negative example')
                else rejected++
                continue
            }

            if (block.kind === 'zx') zxCount++
            else rxCount++

            if (hasMatch) {
                matchCount++

                const semantic = runZxc(['lint', '--semantic', fileName], nestedDir)
                if (!semantic.ok) report('lint', semantic.output)
            }

            if (format && !format.ok) report('format', format.output)
            if (check && !check.ok) report('check', check.output)
            if (!lint.ok) report('lint', lint.output)
        }
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }

    const checked = zxCount + rxCount
    console.log(
        `doc_examples_drift: checked=${checked} zx=${zxCount} rx=${rxCount} skipped=${skipped} lint_format_only=${lintOnly} lint_checked=${checked + rejected} rejected=${rejected}`
    )

    console.log('website:', Object.fromEntries(website))
    for (const locale of LOCALES) assert.ok(website.get(locale), 'missing website examples for ' + locale)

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

test('module path prefixes and ~scope/pkg examples validate against zxc', () => {
    assert.ok(zxcBin, 'usage: doc_examples_drift_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-prefix-examples-'))
    try {
        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            `name: "~acme/demo"
version: "0.1.0"
private: true

prefixes:
  "@math": "domain/math"
`,
            'utf8'
        )

        mkdirSync(join(tempRoot, 'domain/math/ops/nested'), { recursive: true })
        mkdirSync(join(tempRoot, 'features/order/deep'), { recursive: true })
        mkdirSync(join(tempRoot, 'dup/inner/dup'), { recursive: true })

        writeFileSync(
            join(tempRoot, 'domain/math/ops/double.zx'),
            `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in * 2
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'domain/math/ops/nested/quad.zx'),
            `import double from "^domain/math/ops/double"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return double(in) + double(in)
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'features/order/deep/prefix.zx'),
            `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in + 1
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'features/order/deep/leaf.zx'),
            `import prefix ops from "@math/ops"

import doubleFromPkg from "@math/ops/double"
import quad from "@ops/nested/quad"

import doubleFromClimb from "..3/domain/math/ops/double"
import prefix from "./prefix"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return doubleFromPkg(in) + quad(in) + doubleFromClimb(in) + prefix(in)
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'features/order/deep/flow.rx'),
            `<Module>
    <Prefix as="ops" from="@math/ops" />

    <Args in={u64} out={u64} />

    <Call fn="@ops/double" in={$in} />

    <Return value={$ctx.double} />
</Module>
`,
            'utf8'
        )

        const pkgLint = runZxc(['lint', '--no-comments', 'pkg.yaml'], tempRoot)
        assert.equal(pkgLint.ok, true, `pkg.yaml lint failed:\n${pkgLint.output}`)

        const validFiles: Array<string> = [
            'domain/math/ops/double.zx',
            'domain/math/ops/nested/quad.zx',
            'features/order/deep/prefix.zx',
            'features/order/deep/leaf.zx',
            'features/order/deep/flow.rx'
        ]

        for (const relPath of validFiles) {
            const fmt = runZxc(['format', '--check', relPath], tempRoot)
            assert.equal(fmt.ok, true, `format --check failed for ${relPath}:\n${fmt.output}`)

            const chk = runZxc(['check', relPath, '--project', 'pkg.yaml'], tempRoot)
            assert.equal(chk.ok, true, `check failed for ${relPath}:\n${chk.output}`)

            const lnt = runZxc(['lint', '--no-comments', relPath], tempRoot)
            assert.equal(lnt.ok, true, `lint failed for ${relPath}:\n${lnt.output}`)
        }

        writeFileSync(
            join(tempRoot, 'dup/helper.zx'),
            `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in + 1
}
`,
            'utf8'
        )

        const negativeCases: Array<{ relPath: string; source: string; expected: string }> = [
            {
                relPath: 'features/order/deep/neg_deep_relative.zx',
                source: `import double from "../../../domain/math/ops/double"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return double(in) + 1
}
`,
                expected: 'deep-relative-import'
            },
            {
                relPath: 'features/order/deep/neg_unused_prefix.zx',
                source: `import prefix ops from "@math/ops"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in
}
`,
                expected: 'unused-prefix'
            },
            {
                relPath: 'features/order/deep/neg_shadow_prefix.zx',
                source: `import prefix math from "./"

import inc from "@math/prefix"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return inc(in) + 1
}
`,
                expected: 'prefix-shadow-conflict'
            },
            {
                relPath: 'dup/inner/dup/leaf.zx',
                source: `import helper from "^dup/helper"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return helper(in) + 1
}
`,
                expected: 'ambiguous-ancestor-prefix'
            }
        ]

        for (const negativeCase of negativeCases) {
            writeFileSync(join(tempRoot, negativeCase.relPath), negativeCase.source, 'utf8')
            const lnt = runZxc(['lint', '--no-comments', negativeCase.relPath], tempRoot)
            assert.equal(lnt.ok, false, `expected lint failure for ${negativeCase.relPath}`)
            assert.ok(
                lnt.output.includes(negativeCase.expected),
                `expected "${negativeCase.expected}" for ${negativeCase.relPath}, got:\n${lnt.output}`
            )
        }
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})

test('mutable value semantics (mut) documentation examples validate against zxc', () => {
    assert.ok(zxcBin, 'usage: doc_examples_drift_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const temp_root = mkdtempSync(join(tmpdir(), 'zxc-mut-examples-'))
    try {
        const valid_zx = `export type Input = { keys: u64[], delta: u64 }

export type Output = { first: u64, bucket_len: u64 }

export default function (in: Input): Output {
    const xs: u64[] = [10, 20]

    mut view = xs

    view[0] = 7

    bumpHead(mut xs, in.delta)

    const m: Map<u64, u64[]> = Map.empty()

    const updated = loop({ i: 0, m }, {
        while: s => s.i < in.keys.length,
        next: s => {
            const k = in.keys[s.i]

            mut bucket = s.m.get(k) ?? []

            bucket = bucket.push(s.i).value
            s.i += 1
        },
        return: s => s.m
    })

    const first_bucket = updated.get(in.delta).or_empty

    return {
        first: xs[0],
        bucket_len: first_bucket.length
    }
}

function bumpHead(mut items: u64[], delta: u64): void {
    items[0] += delta

    bumpTail(items, delta)
}

function bumpTail(mut items: u64[], delta: u64): void {
    items[items.length - 1] += delta
}
`
        writeFileSync(join(temp_root, 'valid_mut.zx'), valid_zx, 'utf8')

        const fmt = runZxc(['format', '--check', 'valid_mut.zx'], temp_root)
        assert.equal(fmt.ok, true, `format --check failed:\n${fmt.output}`)

        const chk = runZxc(['check', 'valid_mut.zx'], temp_root)
        assert.equal(chk.ok, true, `check failed:\n${chk.output}`)

        const lnt = runZxc(['lint', '--no-comments', 'valid_mut.zx'], temp_root)
        assert.equal(lnt.ok, true, `lint failed:\n${lnt.output}`)

        const zx_negative_cases: Array<{ rel_path: string; source: string; expected: Array<string> }> = [
            {
                rel_path: 'neg_e1.zx',
                source: `export type Input = u64[]

export type Output = u64

export default function (in: Input): Output {
    bump(mut in)

    return in[0]
}

function bump(mut xs: u64[]): void {
    xs[0] += 1
}
`,
                expected: ['cannot pass read-only input', "'mut'"]
            },
            {
                rel_path: 'neg_e2.zx',
                source: `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const xs: u64[] = [in, 2]

    bump(xs)

    return xs[0]
}

function bump(mut xs: u64[]): void {
    xs[0] += 1
}
`,
                expected: ["declared 'mut'", "explicit 'mut'"]
            },
            {
                rel_path: 'neg_e3.zx',
                source: `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const xs: u64[] = [in, 2]

    return step(mut xs, xs.length)
}

function step(mut xs: u64[], len: u64): u64 {
    xs[0] += len

    return xs[0]
}
`,
                expected: ['overlapping access', '8:17']
            }
        ]

        for (const item of zx_negative_cases) {
            writeFileSync(join(temp_root, item.rel_path), item.source, 'utf8')
            const res = runZxc(['check', item.rel_path], temp_root)
            assert.equal(res.ok, false, `expected check failure for ${item.rel_path}`)
            for (const token of item.expected) {
                assert.ok(res.output.includes(token), `expected "${token}" for ${item.rel_path}, got:\n${res.output}`)
            }
        }

        const rx_dir = join(temp_root, 'rx_e5')
        mkdirSync(rx_dir, { recursive: true })
        writeFileSync(
            join(rx_dir, 'pkg.yaml'),
            `name: "mut_e5_demo"
version: "0.1.0"
private: true
entry: "neg_e5.rx"
`,
            'utf8'
        )
        writeFileSync(
            join(rx_dir, 'helper.zx'),
            `export type Input = u64[]

export type Output = void

export default function (mut in: Input): Output {
    in[0] += 1
}
`,
            'utf8'
        )
        writeFileSync(
            join(rx_dir, 'neg_e5.rx'),
            `<Module>
    <Args in={u64[]} out={void} />

    <Call fn="./helper" in={$in} />
</Module>
`,
            'utf8'
        )

        const e5_res = runZxc(['check', 'neg_e5.rx', '--project', 'pkg.yaml'], rx_dir)
        assert.equal(e5_res.ok, false, 'expected check failure for E5 RX mut helper call')
        assert.ok(
            e5_res.output.includes("with 'mut' parameters"),
            `expected E5 diagnostic for neg_e5.rx, got:\n${e5_res.output}`
        )
    } finally {
        rmSync(temp_root, { recursive: true, force: true })
    }
})

test('container Provider wrapping layers and ZX Context examples validate against zxc', () => {
    assert.ok(zxcBin, 'usage: doc_examples_drift_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const temp_root = mkdtempSync(join(tmpdir(), 'zxc-provider-wrapping-'))
    try {
        writeFileSync(
            join(temp_root, 'pkg.yaml'),
            `name: "provider_wrapping_demo"
version: "0.1.0"
private: true
entry: "main.rx"
`,
            'utf8'
        )

        const positive_files: Array<{ rel_path: string; kind: BlockKind; source: string }> = [
            {
                rel_path: 'log_connected.zx',
                kind: 'zx',
                source: `import log from "std:log"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    log.error("connected")
}
`
            },
            {
                rel_path: 'log_event.zx',
                kind: 'zx',
                source: `import log from "std:log"

export type Input = string

export type Output = void

export default function (in: Input): Output {
    log.error(in)
}
`
            },
            {
                rel_path: 'tag_error.zx',
                kind: 'zx',
                source: `import log from "std:log"

export type Input = string

export type Context = { name: string }

export type Output = void

export default function (in: Input, { name }: Context): Output {
    log.error(\`[\${name}] \${in}\`)
}
`
            },
            {
                rel_path: 'nested_tag.zx',
                kind: 'zx',
                source: `import log from "std:log"

export type Input = string

export type Context = { outer: string, meta: { inner: string } }

export type Output = void

export default function (in: Input, { outer, meta: { inner } }: Context): Output {
    log.error(\`[\${outer}/\${inner}] \${in}\`)
}
`
            },
            {
                rel_path: 'silent_error.zx',
                kind: 'zx',
                source: `export type Input = string

export type Output = void

export default function (in: Input): Output {
}
`
            },
            {
                rel_path: 'offset_clock.zx',
                kind: 'zx',
                source: `import clock from "std:time"

export type Input = void

export type Context = { offset_ns: u64 }

export type Output = u64

export default function (in: Input, { offset_ns }: Context): Output {
    return clock.monotonicNs() + offset_ns
}
`
            },
            {
                rel_path: 'main.rx',
                kind: 'rx',
                source: `<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./tag_error" args={{ name: "api" }}>
        <Provider capability="logger.error" with="./tag_error" args={{ name: "db" }}>
            <Call fn="./log_connected" in={$in} />
        </Provider>

        <Call fn="./log_connected" in={$in} />
    </Provider>

    <Call fn="./log_connected" in={$in} />
</Module>
`
            },
            {
                rel_path: 'override_demo.rx',
                kind: 'rx',
                source: `<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./tag_error" args={{ name: "api" }}>
        <Call fn="./log_connected" in={$in} />

        <Provider capability="logger.error" with="./silent_error">
            <Call fn="./log_connected" in={$in} />
        </Provider>

        <Call fn="./log_connected" in={$in} />
    </Provider>
</Module>
`
            },
            {
                rel_path: 'sandbox_wrap.rx',
                kind: 'rx',
                source: `<Module>
    <Type from="std:test/log" as="TestLog" />

    <Args
        in={{ tenant: string, region: string, message: string }}
        out={TestLog.LogEntry[]}
    />

    <Provider capability="logger" with="std:test/log">
        <Provider capability="logger.error" with="./tag_error" args={{ name: "api" }}>
            <Provider
                capability="logger.error"
                with="./nested_tag"
                args={{ outer: $in.tenant, meta: { inner: $in.region } }}
            >
                <Call fn="./log_event" in={$in.message} />
            </Provider>
        </Provider>

        <Call fn="./log_event" in="done" />

        <Call fn="std:test/log.entries" />
    </Provider>

    <Return value={$ctx.entries} />
</Module>
`
            },
            {
                rel_path: 'self_closing.rx',
                kind: 'rx',
                source: `<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./tag_error" args={{ name: "compat" }} />

    <Call fn="./log_connected" in={$in} />
</Module>
`
            }
        ]

        for (const item of positive_files) {
            writeFileSync(join(temp_root, item.rel_path), item.source, 'utf8')
        }

        const pkg_lint = runZxc(['lint', '--no-comments', 'pkg.yaml'], temp_root)
        assert.equal(pkg_lint.ok, true, `pkg.yaml lint failed:\n${pkg_lint.output}`)

        for (const item of positive_files) {
            const fmt = runZxc(['format', '--check', item.rel_path], temp_root)
            assert.equal(fmt.ok, true, `format --check failed for ${item.rel_path}:\n${fmt.output}`)

            const check_args =
                item.kind === 'rx' ? ['check', item.rel_path, '--project', 'pkg.yaml'] : ['check', item.rel_path]
            const chk = runZxc(check_args, temp_root)
            assert.equal(chk.ok, true, `check failed for ${item.rel_path}:\n${chk.output}`)

            const lnt = runZxc(['lint', '--no-comments', item.rel_path], temp_root)
            assert.equal(lnt.ok, true, `lint failed for ${item.rel_path}:\n${lnt.output}`)
        }

        const negative_cases: Array<{
            name: string
            files: Array<{ rel_path: string; source: string }>
            entry: string
            expected: Array<string>
        }> = [
            {
                name: 'non-object Context',
                files: [
                    {
                        rel_path: 'neg_non_object_ctx.zx',
                        source: `export type Input = string

export type Context = string

export type Output = void

export default function (in: Input, ctx: Context): Output {
}
`
                    },
                    {
                        rel_path: 'neg_non_object_ctx.rx',
                        source: `<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./neg_non_object_ctx" args={{ name: "api" }}>
        <Call fn="./log_connected" in={$in} />
    </Provider>
</Module>
`
                    }
                ],
                entry: 'neg_non_object_ctx.rx',
                expected: ['Context must be an object type']
            },
            {
                name: 'mut on Context parameter',
                files: [
                    {
                        rel_path: 'neg_mut_ctx.zx',
                        source: `export type Input = string

export type Context = { name: string }

export type Output = void

export default function (in: Input, mut ctx: Context): Output {
}
`
                    },
                    {
                        rel_path: 'neg_mut_ctx.rx',
                        source: `<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./neg_mut_ctx" args={{ name: "api" }}>
        <Call fn="./log_connected" in={$in} />
    </Provider>
</Module>
`
                    }
                ],
                entry: 'neg_mut_ctx.rx',
                expected: ['Context parameter is read-only']
            },
            {
                name: 'Seq generator with Context',
                files: [
                    {
                        rel_path: 'neg_seq_ctx.zx',
                        source: `export type Input = u64

export type Context = { name: string }

export type Output = Seq<u64>

export default function (in: Input, ctx: Context): Output {
    yield in
}
`
                    },
                    {
                        rel_path: 'neg_seq_ctx.rx',
                        source: `<Module>
    <Args in={u64} out={Seq<u64>} />

    <Call fn="./neg_seq_ctx" in={$in} />

    <Return value={$ctx.neg_seq_ctx} />
</Module>
`
                    }
                ],
                entry: 'neg_seq_ctx.rx',
                expected: ['cannot declare a Context parameter']
            },
            {
                name: 'Cursor generator with Context',
                files: [
                    {
                        rel_path: 'neg_cursor_ctx.zx',
                        source: `export type Input = u64

export type Context = { name: string }

export type Output = Cursor<u64>

export default function (in: Input, ctx: Context): Output {
    yield in
}
`
                    },
                    {
                        rel_path: 'neg_cursor_ctx.rx',
                        source: `<Module>
    <Args in={u64} out={Cursor<u64>} />

    <Call fn="./neg_cursor_ctx" in={$in} />

    <Return value={$ctx.neg_cursor_ctx} />
</Module>
`
                    }
                ],
                entry: 'neg_cursor_ctx.rx',
                expected: ['Cursor functions cannot declare a Context parameter']
            },
            {
                name: 'mixing args with context/value',
                files: [
                    {
                        rel_path: 'neg_mix_context_args.rx',
                        source: `<Module>
    <Args in={void} out={void} />

    <Provider context="theme" value={1} args={{ name: "api" }}>
        <Call fn="./log_connected" in={$in} />
    </Provider>
</Module>
`
                    }
                ],
                entry: 'neg_mix_context_args.rx',
                expected: ["Provider 'args' can only be used with capability and with attributes"]
            },
            {
                name: 'mixing args with state',
                files: [
                    {
                        rel_path: 'neg_mix_state_args.rx',
                        source: `<Module>
    <Args in={void} out={void} />

    <Provider state="counter" args={{ name: "api" }}>
        <Call fn="./log_connected" in={$in} />
    </Provider>
</Module>
`
                    }
                ],
                entry: 'neg_mix_state_args.rx',
                expected: ["Provider 'args' can only be used with capability and with attributes"]
            },
            {
                name: 'missing args when target declares Context',
                files: [
                    {
                        rel_path: 'neg_missing_args.rx',
                        source: `<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./tag_error">
        <Call fn="./log_connected" in={$in} />
    </Provider>
</Module>
`
                    }
                ],
                entry: 'neg_missing_args.rx',
                expected: ["requires 'args' matching Context"]
            },
            {
                name: 'extra args when target does not declare Context',
                files: [
                    {
                        rel_path: 'neg_extra_args.rx',
                        source: `<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./silent_error" args={{ name: "api" }}>
        <Call fn="./log_connected" in={$in} />
    </Provider>
</Module>
`
                    }
                ],
                entry: 'neg_extra_args.rx',
                expected: ['does not declare a Context parameter']
            },
            {
                name: 'type mismatch in args',
                files: [
                    {
                        rel_path: 'neg_args_type_mismatch.rx',
                        source: `<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./tag_error" args={{ name: 42 }}>
        <Call fn="./log_connected" in={$in} />
    </Provider>
</Module>
`
                    }
                ],
                entry: 'neg_args_type_mismatch.rx',
                expected: ['type_mismatch:']
            },
            {
                name: 'unknown method in capability',
                files: [
                    {
                        rel_path: 'neg_unknown_method.rx',
                        source: `<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.nonexistent" with="./silent_error">
        <Call fn="./log_connected" in={$in} />
    </Provider>
</Module>
`
                    }
                ],
                entry: 'neg_unknown_method.rx',
                expected: ["unknown method 'nonexistent' for capability 'logger'"]
            },
            {
                name: 'direct RX Call to Context-bearing zx function',
                files: [
                    {
                        rel_path: 'neg_direct_call_ctx.rx',
                        source: `<Module>
    <Args in={string} out={void} />

    <Call fn="./tag_error" in={$in} />
</Module>
`
                    }
                ],
                entry: 'neg_direct_call_ctx.rx',
                expected: ['requires Context injected by <Provider', 'cannot be called directly']
            },
            {
                name: 'legacy $store second parameter syntax rejected',
                files: [
                    {
                        rel_path: 'neg_legacy_store.zx',
                        source: `export type Input = u64

export type Output = u64

export default function (in: Input, { $store }): Output {
    return in
}
`
                    },
                    {
                        rel_path: 'neg_legacy_store.rx',
                        source: `<Module>
    <Args in={u64} out={u64} />

    <Call fn="./neg_legacy_store" in={$in} />

    <Return value={$ctx.neg_legacy_store} />
</Module>
`
                    }
                ],
                entry: 'neg_legacy_store.rx',
                expected: ['syntax:']
            }
        ]

        for (const item of negative_cases) {
            for (const file of item.files) {
                writeFileSync(join(temp_root, file.rel_path), file.source, 'utf8')
            }
            const res = runZxc(['check', item.entry, '--project', 'pkg.yaml'], temp_root)
            assert.equal(res.ok, false, `expected check failure for ${item.name}`)
            for (const token of item.expected) {
                assert.ok(res.output.includes(token), `expected "${token}" for ${item.name}, got:\n${res.output}`)
            }
        }
    } finally {
        rmSync(temp_root, { recursive: true, force: true })
    }
})

test('std:json typed decode/encode documentation contracts', () => {
    assert.ok(zxcBin, 'usage: doc_examples_drift_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const temp_root = mkdtempSync(join(tmpdir(), 'zxc-json-docs-'))
    try {
        const positive_zx = `import json from "std:json"
import { JsonValue } from "std:json"

export enum Role {
    Admin,
    Member
}

export enum Payload {
    Empty,
    Note(string)
}

export type User = {
    name: string,
    role: Role,
    tags: string[],
    nickname?: string,
    pair: [u64, string],
    scores: Map<string, u64>,
    payload: Payload,
    extra: JsonValue
}

export type Input = { raw: string, mode: u8 }

export type Output = { compact: string, pretty: string, ok: bool }

export default function (in: Input): Output {
    if (in.mode.is_zero) {
        const user: User = json.decode(in.raw)

        return {
            compact: json.encode(user),
            pretty: json.encodePretty({ value: user, indent: 2 }),
            ok: true
        }
    }

    if (in.mode == 1) {
        const [err, user]: [_, User] = try json.decode(in.raw.bytes)

        if (err.is_not_null) {
            return { compact: "", pretty: "", ok: false }
        }

        return {
            compact: json.encode(user),
            pretty: json.encodePretty({ value: user }),
            ok: true
        }
    }

    const maybe: User? = json.tryDecode(in.raw)

    if (maybe.is_null) {
        return { compact: "", pretty: "", ok: false }
    }

    return {
        compact: json.encode(maybe),
        pretty: json.encodePretty({ value: maybe, indent: 4 }),
        ok: true
    }
}
`
        writeFileSync(join(temp_root, 'valid_json.zx'), positive_zx, 'utf8')

        const fmt = runZxc(['format', '--check', 'valid_json.zx'], temp_root)
        assert.equal(fmt.ok, true, `format --check failed:\n${fmt.output}`)

        const chk = runZxc(['check', 'valid_json.zx'], temp_root)
        assert.equal(chk.ok, true, `check failed:\n${chk.output}`)

        const lnt = runZxc(['lint', '--no-comments', 'valid_json.zx'], temp_root)
        assert.equal(lnt.ok, true, `lint failed:\n${lnt.output}`)

        const negative_cases: Array<{ rel_path: string; source: string; expected: string }> = [
            {
                rel_path: 'neg_missing_type.zx',
                source: `import json from "std:json"

export type Input = string

export type Output = u64

export default function (in: Input): Output {
    const x = json.decode(in)

    return 0
}
`,
                expected: 'json.decode requires a target type annotation'
            },
            {
                rel_path: 'neg_unsupported_set.zx',
                source: `import json from "std:json"

export type Input = string

export type Output = u64

export default function (in: Input): Output {
    const x: Set<string> = json.decode(in)

    return x.length
}
`,
                expected: 'Set is not supported'
            }
        ]

        for (const item of negative_cases) {
            writeFileSync(join(temp_root, item.rel_path), item.source, 'utf8')
            const res = runZxc(['check', item.rel_path], temp_root)
            assert.equal(res.ok, false, `expected check failure for ${item.rel_path}`)
            assert.ok(
                res.output.includes(item.expected),
                `expected "${item.expected}" for ${item.rel_path}, got:\n${res.output}`
            )
        }

        for (const locale of LOCALES) {
            const ref_path = join(repoRoot, WEBSITE, locale, 'zx_reference.md')
            assert.ok(existsSync(ref_path), `missing website zx_reference.md for ${locale}`)
            const content = readFileSync(ref_path, 'utf8')
            for (const token of ['json.decode(', 'json.tryDecode(', 'json.encode(', 'json.encodePretty(']) {
                assert.ok(content.includes(token), `missing ${token} in ${locale}/zx_reference.md`)
            }
        }
    } finally {
        rmSync(temp_root, { recursive: true, force: true })
    }
})

test('columnar Map/Set .values/.keys views and filter-count fusion examples validate against zxc', () => {
    assert.ok(zxcBin, 'usage: doc_examples_drift_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const temp_root = mkdtempSync(join(tmpdir(), 'zxc-columnar-views-'))
    try {
        const gh_online_zx = `export type Event = { user: string, ts: u64 }

export type Input = { events: Event[], now: u64 }

export type Output = {
    online: u64,
    total_users: u64,
    key_count: u64,
    tag_count: u64
}

export default function (in: Input): Output {
    const empty_seen: Map<string, u64> = Map.empty()

    const last_seen = loop({ i: 0, seen: empty_seen }, {
        while: s => s.i < in.events.length,
        next: s => {
            const ev = in.events[s.i]

            s.seen = s.seen.set(ev.user, ev.ts).value
            s.i += 1
        },
        return: s => s.seen
    })

    const empty_tags: Set<string> = Set.empty()
    const tags = empty_tags.add("active").value
    const cutoff = in.now -| 300
    const online = last_seen.values.filter(at => at >= cutoff).value.length

    return {
        online,
        total_users: last_seen.size,
        key_count: last_seen.keys.length,
        tag_count: tags.values.length
    }
}
`
        writeFileSync(join(temp_root, 'gh_online.zx'), gh_online_zx, 'utf8')

        for (const args of [
            ['format', '--check', 'gh_online.zx'],
            ['check', 'gh_online.zx'],
            ['lint', '--no-comments', 'gh_online.zx']
        ]) {
            const res = runZxc(args, temp_root)
            assert.equal(res.ok, true, `${args.join(' ')} failed:\n${res.output}`)
        }

        const rx_dir = join(temp_root, 'rx_views')
        mkdirSync(rx_dir, { recursive: true })
        writeFileSync(
            join(rx_dir, 'pkg.yaml'),
            `name: "columnar_views_demo"
version: "0.1.0"
private: true
entry: "view_flow.rx"
`,
            'utf8'
        )
        const view_flow_rx = `<Module>
    <Args
        in={{ scores: Map<string, u64>, tags: Set<string> }}
        out={{
            vals: u64[],
            keys: string[],
            tag_list: string[],
            count: u64
        }}
    />

    <Return
        value={{
            vals: $in.scores.values,
            keys: $in.scores.keys,
            tag_list: $in.tags.values,
            count: $in.scores.size
        }}
    />
</Module>
`
        writeFileSync(join(rx_dir, 'view_flow.rx'), view_flow_rx, 'utf8')

        for (const args of [
            ['format', '--check', 'view_flow.rx'],
            ['check', 'view_flow.rx', '--project', 'pkg.yaml'],
            ['lint', '--no-comments', 'view_flow.rx']
        ]) {
            const res = runZxc(args, rx_dir)
            assert.equal(res.ok, true, `${args.join(' ')} failed:\n${res.output}`)
        }

        const negative_cases: Array<{ rel_path: string; source: string; expected: string }> = [
            {
                rel_path: 'neg_mut_view.zx',
                source: `export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const m: Map<string, u64> = #{ "a": 1 }

    mut vs = m.values

    return vs.length
}
`,
                expected: 'mutable place expression'
            },
            {
                rel_path: 'neg_live_view_e3.zx',
                source: `export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const m0: Map<string, u64> = Map.empty()
    const m = m0.set("a", 1).value

    return loop({ i: 0, m }, {
        while: s => s.i < 1,
        next: s => {
            s.i += bump(mut s.m)
        },
        return: s => s.i
    })
}

function bump(mut m: Map<string, u64>): u64 {
    const vs = m.values

    mut slot = m.get("a") ?? 0

    slot += vs.length

    return slot
}
`,
                expected: 'borrowed'
            }
        ]

        for (const item of negative_cases) {
            writeFileSync(join(temp_root, item.rel_path), item.source, 'utf8')
            const res = runZxc(['check', item.rel_path], temp_root)
            assert.equal(res.ok, false, `expected check failure for ${item.rel_path}`)
            assert.ok(
                res.output.includes(item.expected),
                `expected "${item.expected}" for ${item.rel_path}, got:\n${res.output}`
            )
        }
    } finally {
        rmSync(temp_root, { recursive: true, force: true })
    }
})

test('lightweight generics (LG-1..4), named multi-arg exports, and barrel Seq re-export validate against zxc', () => {
    assert.ok(zxcBin, 'usage: doc_examples_drift_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const temp_root = mkdtempSync(join(tmpdir(), 'zxc-generics-docs-'))
    try {
        writeFileSync(
            join(temp_root, 'pkg.yaml'),
            `name: "generics_docs_demo"
version: "0.1.0"
private: true
entry: "main.rx"
`,
            'utf8'
        )

        writeFileSync(
            join(temp_root, 'main.rx'),
            `<Module>
    <Args in={u64} out={u64} />

    <Call fn="./main" in={$in} />

    <Return value={$ctx.main} />
</Module>
`,
            'utf8'
        )

        mkdirSync(join(temp_root, 'box'), { recursive: true })

        const positive_files: Array<{ rel_path: string; source: string }> = [
            {
                rel_path: 'box/model.zx',
                source: `export type Box<T> = { value: T }

export enum LookupResult<V> {
    Hit(V),
    Miss
}
`
            },
            {
                rel_path: 'box/empty.zx',
                source: `import type { Box } from "./model"

export default function empty<T>(): Box<T?> {
    return { value: null }
}
`
            },
            {
                rel_path: 'box/make_pair.zx',
                source: `export default function makePair<A, B>(a: A, b: B): [A, B] {
    return [a, b]
}
`
            },
            {
                rel_path: 'box/iter_box.zx',
                source: `import type { Box } from "./model"

export default function iterBox<T>(box: Box<T?>): Seq<T> {
    if (box.value.is_not_null) {
        yield box.value
    }
}
`
            },
            {
                rel_path: 'box/index.zx',
                source: `export { default as empty } from "./empty"
export { default as iterBox } from "./iter_box"
export { default as makePair } from "./make_pair"

export type { Box, LookupResult } from "./model"
`
            },
            {
                rel_path: 'main.zx',
                source: `import { empty, iterBox, makePair } from "./box"

import type { Box } from "./box"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const empty_box: Box<u64?> = empty()
    const pair = makePair(in, "tag")
    const filled: Box<u64?> = { value: pair.value }
    const total = iterBox(filled).reduce((acc, v) => acc + v, 0)

    if (empty_box.value.is_null) {
        return total
    }

    return 0
}
`
            }
        ]

        for (const item of positive_files) {
            writeFileSync(join(temp_root, item.rel_path), item.source, 'utf8')
        }

        for (const item of positive_files) {
            const fmt = runZxc(['format', '--check', item.rel_path], temp_root)
            assert.equal(fmt.ok, true, `format --check failed for ${item.rel_path}:\n${fmt.output}`)

            const lnt = runZxc(['lint', '--no-comments', item.rel_path], temp_root)
            assert.equal(lnt.ok, true, `lint failed for ${item.rel_path}:\n${lnt.output}`)
        }

        const chk = runZxc(['check', 'main.zx', '--project', 'pkg.yaml'], temp_root)
        assert.equal(chk.ok, true, `check failed for main.zx:\n${chk.output}`)
        const rx_chk = runZxc(['check', 'main.rx', '--project', 'pkg.yaml'], temp_root)
        assert.equal(rx_chk.ok, true, `check failed for main.rx:\n${rx_chk.output}`)

        const lint_negative_cases: Array<{ rel_path: string; source: string; expected: string }> = [
            {
                rel_path: 'neg_call_site_args.zx',
                source: `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return wrap<u64>(in)
}

function wrap<T>(x: T): T {
    return x
}
`,
                expected: 'call-site-type-args'
            },
            {
                rel_path: 'neg_unused_param.zx',
                source: `export type Unused<T> = { value: u64 }

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const item: Unused<u64> = { value: in }

    return item.value
}
`,
                expected: 'unused-type-param'
            }
        ]

        for (const item of lint_negative_cases) {
            writeFileSync(join(temp_root, item.rel_path), item.source, 'utf8')
            const lnt = runZxc(['lint', '--no-comments', item.rel_path], temp_root)
            assert.equal(lnt.ok, false, `expected lint failure for ${item.rel_path}`)
            assert.ok(
                lnt.output.includes(item.expected),
                `expected "${item.expected}" for ${item.rel_path}, got:\n${lnt.output}`
            )
        }

        const check_negative_cases: Array<{ rel_path: string; source: string; expected?: string }> = [
            {
                rel_path: 'neg_bare_t_op.zx',
                source: `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return bad(in)
}

function bad<T>(x: T): T {
    return x + 1
}
`
            },
            {
                rel_path: 'neg_uninferrable.zx',
                source: `import { empty } from "./box"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const b = empty()

    return in
}
`,
                expected: 'cannot infer type parameter'
            }
        ]

        for (const item of check_negative_cases) {
            writeFileSync(join(temp_root, item.rel_path), item.source, 'utf8')
            const res = runZxc(['check', item.rel_path, '--project', 'pkg.yaml'], temp_root)
            assert.equal(res.ok, false, `expected check failure for ${item.rel_path}`)
            if (item.expected) {
                assert.ok(
                    res.output.includes(item.expected),
                    `expected "${item.expected}" for ${item.rel_path}, got:\n${res.output}`
                )
            }
        }
    } finally {
        rmSync(temp_root, { recursive: true, force: true })
    }
})
