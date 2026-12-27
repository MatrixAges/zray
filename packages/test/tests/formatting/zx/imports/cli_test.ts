import assert from 'node:assert/strict'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { test } from 'node:test'
import cases, { containers } from './cli_cases.ts'
import createFixture from './cli_fixture.ts'

for (const entry of [...cases, ...containers]) {
    const imports = cases.includes(entry)
    const group = imports ? 'import order' : 'container layout'

    for (const newline of ['\n', '\r\n']) {
        test(`ZX ${group} / ${entry.name} / ${newline === '\n' ? 'LF' : 'CRLF'}`, () => {
            const fixture = createFixture()

            try {
                const source = entry.source.replaceAll('\n', newline)
                const expected = entry.expected.replaceAll('\n', newline)
                const relPath = 'file' in entry && typeof entry.file === 'string' ? entry.file : 'imports.zx'
                const path = join(fixture.root, relPath)

                mkdirSync(dirname(path), { recursive: true })
                writeFileSync(path, source)
                writeFileSync(
                    join(fixture.root, 'pkg.yaml'),
                    'manifest' in entry && typeof entry.manifest === 'string'
                        ? entry.manifest
                        : 'malformed: [ project\n'
                )
                if (source.includes('zig:zeta')) {
                    writeFileSync(
                        join(fixture.root, 'zeta.d.zx'),
                        'export type ZigType = u64\n\nexport declare function zigFn(in: u64): u64\n'
                    )
                }

                if (imports) {
                    const original_lint = fixture.run(['lint', relPath])

                    assert.equal(original_lint.status, source === expected ? 0 : 1, original_lint.stderr)
                    assert.equal(original_lint.stdout, '')

                    if (source !== expected)
                        assert.match(
                            original_lint.stderr,
                            new RegExp(
                                `^${relPath.replaceAll('.', '\\.')}:\\d+:\\d+: spacing: import order or grouping does not match built-in rules; run zxc format\\n(?:error\\[deep-relative-import\\]: [^\\n]+\\n)*$`
                            )
                        )
                    else assert.equal(original_lint.stderr, '')
                }

                const formatted = fixture.run(['format', relPath])

                assert.equal(formatted.status, 0, formatted.stderr)
                assert.equal(formatted.stderr, '')
                assert.equal(formatted.stdout, expected)
                assert.equal(readFileSync(path, 'utf8'), source)

                const checked = fixture.run(['format', relPath, '--check'])

                assert.equal(checked.status, source === expected ? 0 : 1, checked.stderr)
                assert.equal(checked.stdout, '')

                if (source !== expected)
                    assert.match(checked.stderr, /import order, blank lines or indentation require formatting/)
                else assert.equal(checked.stderr, '')

                assert.equal(readFileSync(path, 'utf8'), source)

                const written = fixture.run(['format', relPath, '--write'])

                assert.equal(written.status, 0, written.stderr)
                assert.equal(written.stdout, '')
                assert.equal(readFileSync(path, 'utf8'), expected)

                const repeated = fixture.run(['format', relPath])

                assert.equal(repeated.status, 0, repeated.stderr)
                assert.equal(repeated.stdout, expected)
                assert.equal(readFileSync(path, 'utf8'), expected)

                for (const argv of [
                    ['lint', relPath],
                    ['format', relPath, '--check']
                ]) {
                    const clean = fixture.run(argv)

                    assert.equal(clean.status, 0, clean.stderr)
                    assert.equal(clean.stdout, '')
                    assert.equal(clean.stderr, '')
                    assert.equal(readFileSync(path, 'utf8'), expected)
                }
            } finally {
                fixture.cleanup()
            }
        })
    }
}

test('legacy zxc fmt subcommand is rejected', () => {
    const fixture = createFixture()

    try {
        const path = join(fixture.root, 'main.zx')
        writeFileSync(path, 'export default function (in: u64): u64 {\n    return in\n}\n')
        const legacy = fixture.run(['fmt', 'main.zx'])
        assert.notEqual(legacy.status, 0)
    } finally {
        fixture.cleanup()
    }
})
