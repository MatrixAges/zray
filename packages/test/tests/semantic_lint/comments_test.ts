import assert from 'node:assert/strict'
import { test } from 'node:test'
import createFixture from './fixture.ts'

const identityZx = `export type Input = i64

export type Output = i64

export default function (in: Input): Output {
    return in
}
`

const rxPassthrough = `<Module>
    <Args in={i64} out={i64} />

    <Return value={$in} />
</Module>
`

test('lint comments / default allows comments when unconfigured', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: default-comments\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
        'main.zx': `// header comment\n${identityZx}`,
        'flow.rx': `<!-- rx comment -->\n${rxPassthrough}`
    })

    try {
        for (const file of ['main.zx', 'flow.rx']) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 0, res.stderr)
            assert.equal(res.stderr, '')
        }
    } finally {
        fixture.cleanup()
    }
})

for (const entry of [
    {
        name: 'zx line comment',
        file: 'main.zx',
        source: `// line comment\n${identityZx}`,
        location: 'main.zx:1:1:'
    },
    {
        name: 'zx block comment',
        file: 'main.zx',
        source: `/* block comment */\n${identityZx}`,
        location: 'main.zx:1:1:'
    },
    {
        name: 'zx trailing comment',
        file: 'main.zx',
        source: `export type Input = i64

export type Output = i64

export default function (in: Input): Output {
    return in // trailing
}
`,
        location: 'main.zx:6:15:'
    },
    {
        name: 'zx comment inside template interpolation',
        file: 'main.zx',
        source: `export type Input = string

export type Output = string

export default function (in: Input): Output {
    return \`prefix \${/* inline */ in}\`
}
`,
        location: 'main.zx:6:22:'
    },
    {
        name: 'rx html comment',
        file: 'flow.rx',
        source: `<!-- rx html comment -->\n${rxPassthrough}`,
        location: 'flow.rx:1:1:'
    },
    {
        name: 'rx comment inside expression attribute',
        file: 'flow.rx',
        source: `<Module>
    <Args in={i64} out={i64} />

    <Return value={/* inline */ $in} />
</Module>
`,
        location: 'flow.rx:4:20:'
    }
]) {
    test(`lint comments / --no-comments rejects ${entry.name}`, () => {
        const fixture = createFixture({
            [entry.file]: entry.source
        })

        try {
            const res = fixture.run(['lint', entry.file, '--no-comments'])
            assert.equal(res.status, 1, res.stderr)
            assert.ok(res.stderr.includes(entry.location), res.stderr)
            assert.match(res.stderr, /style: comments are disallowed/)
        } finally {
            fixture.cleanup()
        }
    })
}

test('lint comments / --no-comments ignores comment tokens inside strings, bytes, chars, templates, and rx strings', () => {
    const cleanZx = `import bytes from "std:bytes"

export type Input = string

export type Output = bool

export default function (in: Input): Output {
    const slash: u8 = '/'
    const url = "https://example.com"
    const block = "/* not a comment */"
    const raw: u8[] = "// also bytes"
    const tmpl = \`prefix // \${in} /* end */\`
    const nested = \`outer \${\`// inner\`} done\`

    return (
        - in == url
        - and block.is_not_empty
        - and bytes.isNotEmpty(raw)
        - and tmpl.is_not_empty
        - and nested.is_not_empty
        - and slash == '/'
    )
}
`

    const cleanRx = `<Module>
    <Args in={string} out={string} />

    <Call
        fn="helper"
        in={{
            text: "<!-- not comment -->",
            url: "https://example.com",
            tmpl: \`// \${$in}\`
        }}
    />

    <Call fn="finish" />

    <Return value={$ctx.finish} />
</Module>
`

    const fixture = createFixture({
        'clean.zx': cleanZx,
        'clean.rx': cleanRx
    })

    try {
        for (const file of ['clean.zx', 'clean.rx']) {
            const res = fixture.run(['lint', file, '--no-comments'])
            assert.equal(res.status, 0, res.stderr)
            assert.equal(res.stderr, '')
        }
    } finally {
        fixture.cleanup()
    }
})

test('lint comments / pkg.yaml lint.no_comments enforces across single, batch, semantic, and CLI overrides', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: configured-lint\nversion: 1.0.0\n\nexports:\n  .: main.zx\n\nlint:\n    no_comments: true\n',
        'main.zx': `import helper from "./src/sub/helper"\n\n${identityZx.replace('return in', 'return helper(in) + 1')}`,
        'src/sub/helper.zx': `// nested comment\n${identityZx}`
    })

    try {
        const single = fixture.run(['lint', 'src/sub/helper.zx'])
        assert.equal(single.status, 1, single.stderr)
        assert.match(single.stderr, /style: comments are disallowed/)

        const batch = fixture.run(['lint', 'src'])
        assert.equal(batch.status, 1, batch.stderr)
        assert.match(batch.stderr, /style: comments are disallowed/)

        const semantic = fixture.run(['lint', 'main.zx', '--semantic'])
        assert.equal(semantic.status, 1, semantic.stderr)
        assert.match(semantic.stderr, /style: comments are disallowed/)

        const allowSingle = fixture.run(['lint', 'src/sub/helper.zx', '--allow-comments'])
        assert.equal(allowSingle.status, 0, allowSingle.stderr)

        const allowSemantic = fixture.run(['lint', 'main.zx', '--semantic', '--allow-comments'])
        assert.equal(allowSemantic.status, 0, allowSemantic.stderr)
    } finally {
        fixture.cleanup()
    }
})

test('lint comments / pkg.yaml lint.no_comments false overridden by --no-comments', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: allow-lint\nversion: 1.0.0\n\nexports:\n  .: main.zx\n\nlint:\n    no_comments: false\n',
        'main.zx': `// permitted by pkg.yaml\n${identityZx}`
    })

    try {
        const plain = fixture.run(['lint', 'main.zx'])
        assert.equal(plain.status, 0, plain.stderr)

        const forced = fixture.run(['lint', 'main.zx', '--no-comments'])
        assert.equal(forced.status, 1, forced.stderr)
        assert.match(forced.stderr, /style: comments are disallowed/)
    } finally {
        fixture.cleanup()
    }
})

test('lint comments / workspace inheritance and member override', () => {
    const fixture = createFixture({
        'pkg.yaml': `name: ws-root
version: 1.0.0

workspace:
    packages:
        - packages/*

lint:
    no_comments: true
`,
        'packages/strict/pkg.yaml': 'name: strict-pkg\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
        'packages/strict/main.zx': `// inherited from workspace\n${identityZx}`,
        'packages/relaxed/pkg.yaml':
            'name: relaxed-pkg\nversion: 1.0.0\n\nexports:\n  .: main.zx\n\nlint:\n    no_comments: false\n',
        'packages/relaxed/main.zx': `// member override allows comments\n${identityZx}`
    })

    try {
        const inheritedSingle = fixture.run(['lint', 'packages/strict/main.zx'])
        assert.equal(inheritedSingle.status, 1, inheritedSingle.stderr)
        assert.match(inheritedSingle.stderr, /style: comments are disallowed/)

        const relaxedSingle = fixture.run(['lint', 'packages/relaxed/main.zx'])
        assert.equal(relaxedSingle.status, 0, relaxedSingle.stderr)

        const workspaceFail = fixture.run(['lint', 'pkg.yaml', '--workspace'])
        assert.equal(workspaceFail.status, 1, workspaceFail.stderr)
        assert.match(workspaceFail.stderr, /style: comments are disallowed/)

        const workspaceOverride = fixture.run(['lint', 'pkg.yaml', '--workspace', '--allow-comments'])
        assert.equal(workspaceOverride.status, 0, workspaceOverride.stderr)
    } finally {
        fixture.cleanup()
    }
})

for (const argv of [
    ['lint', 'main.zx', '--no-comments', '--allow-comments'],
    ['lint', 'main.zx', '--no-comments', '--no-comments'],
    ['lint', 'main.zx', '--allow-comments', '--allow-comments'],
    ['format', 'main.zx', '--no-comments']
]) {
    test(`lint comments / invalid options / ${argv.join(' ')}`, () => {
        const fixture = createFixture({ 'main.zx': identityZx, 'pkg.yaml': 'name: options\nversion: 1.0.0\n' })

        try {
            const res = fixture.run(argv)
            assert.notEqual(res.status, 0)
            assert.match(res.stderr, /^error: .+\nusage: zxc (lint|format) \[options\]/)
        } finally {
            fixture.cleanup()
        }
    })
}

test('lint comments / .d.zx enforces --no-comments and --allow-comments', () => {
    const commentedDzx = `// native declaration comment
export declare function probe(in: u64): u64 concurrent
`
    const fixture = createFixture({
        'native.d.zx': commentedDzx
    })

    try {
        const rejected = fixture.run(['lint', 'native.d.zx', '--no-comments'])
        assert.equal(rejected.status, 1, rejected.stderr)
        assert.match(rejected.stderr, /native\.d\.zx:1:1:.*comments are disallowed/)

        const allowed = fixture.run(['lint', 'native.d.zx', '--allow-comments'])
        assert.equal(allowed.status, 0, allowed.stderr)
        assert.equal(allowed.stderr, '')
    } finally {
        fixture.cleanup()
    }
})
