import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { join, resolve } from 'node:path'
import { test } from 'node:test'
import createFixture from './fixture.ts'

const executable = resolve(process.argv[2])

function identityFn(body = 'return in + 1'): string {
    return `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    ${body}
}
`
}

function runInspect(root: string, argv: Array<string>, status = 0) {
    const result = spawnSync(executable, argv, {
        cwd: root,
        encoding: 'utf8',
        timeout: 60_000,
        env: { ...process.env, ZXC_CACHE_DIR: join(root, 'cache'), ZXC_RESIDENT_GENERATOR: '0' }
    })

    assert.ifError(result.error)
    assert.equal(result.signal, null, result.stderr)
    assert.equal(result.status, status, `${argv.join(' ')}\n${result.stderr}\n${result.stdout}`)

    return result
}

test('mp2 lint / prefix-shadow-conflict and unused-prefix fail in ZX and RX', () => {
    const fixture = createFixture({
        'pkg.yaml': `name: prefix-checks
version: 1.0.0

prefixes:
    '@front': src/front

exports:
    .: src/main.zx
`,
        'src/main.zx': identityFn('return in'),
        'src/front/fn.zx': identityFn('return in'),
        'src/sub/fn.zx': identityFn('return in'),
        'src/shadow.zx': `import prefix front from "./sub"

import fn from "@front/fn"

${identityFn('return fn(in) + 1')}`,
        'src/shadow.rx': `<Module>
    <Prefix as="front" from="./sub" />

    <Args in={u64} out={u64} />

    <Call fn="@front/fn" in={$in} />

    <Return value={$ctx.fn} />
</Module>
`,
        'src/unused.zx': `import prefix unused from "./sub"

${identityFn('return in + 1')}`,
        'src/unused.rx': `<Module>
    <Prefix as="unused" from="./sub" />

    <Args in={u64} out={u64} />

    <Return value={$in} />
</Module>
`,
        'src/used.zx': `import prefix used from "./sub"

import fn from "@used/fn"

${identityFn('return fn(in) + 1')}`,
        'src/used.rx': `<Module>
    <Prefix as="used" from="./sub" />

    <Args in={u64} out={u64} />

    <Call fn="@used/fn" in={$in} />

    <Call fn="finish" />

    <Return value={$ctx.finish} />
</Module>
`
    })

    try {
        const shadow_zx = fixture.run(['lint', 'src/shadow.zx'])
        assert.equal(shadow_zx.status, 1, shadow_zx.stderr)
        assert.match(shadow_zx.stderr, /error\[.*\]:.*prefix-shadow-conflict/)

        const shadow_rx = fixture.run(['lint', 'src/shadow.rx'])
        assert.equal(shadow_rx.status, 1, shadow_rx.stderr)
        assert.match(shadow_rx.stderr, /error\[.*\]:.*prefix-shadow-conflict/)

        const unused_zx = fixture.run(['lint', 'src/unused.zx'])
        assert.equal(unused_zx.status, 1, unused_zx.stderr)
        assert.match(unused_zx.stderr, /error\[.*\]:.*unused-prefix/)

        const unused_rx = fixture.run(['lint', 'src/unused.rx'])
        assert.equal(unused_rx.status, 1, unused_rx.stderr)
        assert.match(unused_rx.stderr, /error\[.*\]:.*unused-prefix/)

        for (const clean of ['src/used.zx', 'src/used.rx']) {
            const res = fixture.run(['lint', clean])
            assert.equal(res.status, 0, `${clean}: ${res.stderr}`)
            assert.equal(res.stderr, '', clean)
        }
    } finally {
        fixture.cleanup()
    }
})

test('mp2 lint / ambiguous-ancestor-prefix and deep ../../../ error fail in ZX and RX while disambiguated anchor passes', () => {
    const fixture = createFixture({
        'pkg.yaml': `name: anc-and-deep
version: 1.0.0

exports:
    .: src/dup/mid/dup/clean_leaf.zx
`,
        'src/helper.zx': identityFn('return in'),
        'src/dup/helper.zx': identityFn('return in'),
        'src/dup/mid/dup/helper.zx': identityFn('return in'),
        'src/dup/mid/dup/ambig_leaf.zx': `import helper from "^dup/helper"

${identityFn('return helper(in) + 1')}`,
        'src/dup/mid/dup/ambig_flow.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="^dup/helper" in={$in} />

    <Return value={$ctx.helper} />
</Module>
`,
        'src/dup/mid/dup/clean_leaf.zx': `import helper from "^mid/dup/helper"

${identityFn('return helper(in) + 1')}`,
        'src/dup/mid/dup/clean_flow.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="^mid/dup/helper" in={$in} />

    <Call fn="finish" />

    <Return value={$ctx.finish} />
</Module>
`,
        'src/a/b/c/deep_zx.zx': `import helper from "../../../helper"

${identityFn('return helper(in) + 1')}`,
        'src/a/b/c/deep_rx.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="../../../helper" in={$in} />

    <Return value={$ctx.helper} />
</Module>
`
    })

    try {
        const ambig_zx = fixture.run(['lint', 'src/dup/mid/dup/ambig_leaf.zx'])
        assert.equal(ambig_zx.status, 1, ambig_zx.stderr)
        assert.match(ambig_zx.stderr, /error\[.*\]:.*ambiguous-ancestor-prefix/)

        const ambig_rx = fixture.run(['lint', 'src/dup/mid/dup/ambig_flow.rx'])
        assert.equal(ambig_rx.status, 1, ambig_rx.stderr)
        assert.match(ambig_rx.stderr, /error\[.*\]:.*ambiguous-ancestor-prefix/)

        for (const clean of ['src/dup/mid/dup/clean_leaf.zx', 'src/dup/mid/dup/clean_flow.rx']) {
            const res = fixture.run(['lint', clean])
            assert.equal(res.status, 0, `${clean}: ${res.stderr}`)
            assert.equal(res.stderr, '', clean)
        }

        for (const deep of ['src/a/b/c/deep_zx.zx', 'src/a/b/c/deep_rx.rx']) {
            const res = fixture.run(['lint', deep])
            assert.equal(res.status, 1, `${deep} should exit 1: ${res.stderr}`)
            assert.match(res.stderr, /error\[deep-relative-import\]:/, deep)
        }
    } finally {
        fixture.cleanup()
    }
})

test('mp2 lint / expanded-path barrel 6 rules work via @local/, @pkg/, ^dir/, and ..3/ in ZX and RX', () => {
    const fixture = createFixture({
        'pkg.yaml': `name: barrel-expanded
version: 1.0.0

prefixes:
    '@shared': src/shared

exports:
    .: src/main.zx
`,
        'src/main.zx': identityFn('return in'),
        'src/shared/bag/index.zx': `export { default as one } from "./one"
export { default as two } from "./two"
`,
        'src/shared/bag/one.zx': identityFn('return in'),
        'src/shared/bag/two.zx': identityFn('return in'),
        'src/shared/plain/alpha.zx': identityFn('return in'),
        'src/shared/plain/beta.zx': identityFn('return in'),
        'src/d1/d2/bag/index.zx': `export { default as one } from "./one"
export { default as two } from "./two"
`,
        'src/d1/d2/bag/one.zx': identityFn('return in'),
        'src/d1/d2/bag/two.zx': identityFn('return in'),
        'src/work/bypass_local.zx': `import prefix p from "../shared"

import one from "@p/bag/one"

${identityFn('return one(in) + 1')}`,
        'src/work/bypass_pkg.zx': `import one from "@shared/bag/one"

${identityFn('return one(in) + 1')}`,
        'src/shared/sub/bypass_anc.zx': `import one from "^shared/bag/one"

${identityFn('return one(in) + 1')}`,
        'src/a/b/c/bypass_up3.zx': `import one from "..3/shared/bag/one"

${identityFn('return one(in) + 1')}`,
        'src/work/bypass_rx.rx': `<Module>
    <Prefix as="p" from="../shared" />

    <Args in={u64} out={u64} />

    <Call fn="@p/bag/one" in={$in} />

    <Return value={$ctx.one} />
</Module>
`,
        'src/work/prefer_local.zx': `import prefix p from "../shared"

import alpha from "@p/plain/alpha"
import beta from "@p/plain/beta"

${identityFn('return alpha(beta(in))')}`,
        'src/work/prefer_pkg.zx': `import alpha from "@shared/plain/alpha"
import beta from "@shared/plain/beta"

${identityFn('return alpha(beta(in))')}`,
        'src/shared/sub/prefer_anc.zx': `import alpha from "^shared/plain/alpha"
import beta from "^shared/plain/beta"

${identityFn('return alpha(beta(in))')}`,
        'src/a/b/c/prefer_up3.zx': `import alpha from "..3/shared/plain/alpha"
import beta from "..3/shared/plain/beta"

${identityFn('return alpha(beta(in))')}`,
        'src/a/b/c/prefer_mixed.zx': `import alpha from "@shared/plain/alpha"

import beta from "..3/shared/plain/beta"

${identityFn('return alpha(beta(in))')}`,
        'src/work/explicit_local.zx': `import prefix p from "../shared"

import { one } from "@p/bag/index"

${identityFn('return one(in) + 1')}`,
        'src/work/explicit_pkg.zx': `import { one } from "@shared/bag/index"

${identityFn('return one(in) + 1')}`,
        'src/shared/sub/explicit_anc.zx': `import { one } from "^shared/bag/index"

${identityFn('return one(in) + 1')}`,
        'src/a/b/c/explicit_up3.zx': `import { one } from "..3/shared/bag/index"

${identityFn('return one(in) + 1')}`,
        'src/work/explicit_rx.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="@shared/bag/index.one" in={$in} />

    <Return value={$ctx.one} />
</Module>
`,
        'src/shared/bag/self_local.zx': `import prefix s from ".."

import { one } from "@s/bag"

${identityFn('return one(in) + 1')}`,
        'src/shared/bag/self_pkg.zx': `import { one } from "@shared/bag"

${identityFn('return one(in) + 1')}`,
        'src/shared/bag/self_anc.zx': `import { one } from "^shared/bag"

${identityFn('return one(in) + 1')}`,
        'src/d1/d2/bag/self_up3.zx': `import { one } from "..3/d1/d2/bag"

${identityFn('return one(in) + 1')}`,
        'src/bad_idx_pkg/index.zx': `export { default as one } from "@shared/bag/one"
export { default as two } from "@shared/bag/two"
`,
        'src/bad_idx_anc/index.zx': `export { default as one } from "^src/shared/bag/one"
export { default as two } from "^src/shared/bag/two"
`,
        'src/a/b/bad_idx_up3/index.zx': `export { default as one } from "..3/shared/bag/one"
export { default as two } from "..3/shared/bag/two"
`,
        'src/bad_idx_scoped/index.zx': `export { default as one } from "~scope/pkg/one"
export { default as two } from "~scope/pkg/two"
`,
        'src/work/ok_local.zx': `import prefix p from "../shared"

import { one, two } from "@p/bag"

${identityFn('return one(in) + two(in)')}`,
        'src/work/ok_pkg.zx': `import { one, two } from "@shared/bag"

${identityFn('return one(in) + two(in)')}`,
        'src/shared/sub/ok_anc.zx': `import { one, two } from "^shared/bag"

${identityFn('return one(in) + two(in)')}`,
        'src/a/b/c/ok_up3.zx': `import { one, two } from "..3/shared/bag"

${identityFn('return one(in) + two(in)')}`
    })

    try {
        for (const file of [
            'src/work/bypass_local.zx',
            'src/work/bypass_pkg.zx',
            'src/shared/sub/bypass_anc.zx',
            'src/a/b/c/bypass_up3.zx',
            'src/work/bypass_rx.rx'
        ]) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, /error\[barrel\]:.*no-barrel-bypass/, `${file}: ${res.stderr}`)
        }

        for (const file of [
            'src/work/prefer_local.zx',
            'src/work/prefer_pkg.zx',
            'src/shared/sub/prefer_anc.zx',
            'src/a/b/c/prefer_up3.zx',
            'src/a/b/c/prefer_mixed.zx'
        ]) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, /error\[barrel\]:.*prefer-barrel-import/, `${file}: ${res.stderr}`)
        }

        for (const file of [
            'src/work/explicit_local.zx',
            'src/work/explicit_pkg.zx',
            'src/shared/sub/explicit_anc.zx',
            'src/a/b/c/explicit_up3.zx',
            'src/work/explicit_rx.rx'
        ]) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, /error\[barrel\]:.*barrel-explicit-index/, `${file}: ${res.stderr}`)
        }

        for (const file of [
            'src/shared/bag/self_local.zx',
            'src/shared/bag/self_pkg.zx',
            'src/shared/bag/self_anc.zx',
            'src/d1/d2/bag/self_up3.zx'
        ]) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, /error\[barrel\]:.*barrel-self-import/, `${file}: ${res.stderr}`)
        }

        for (const file of [
            'src/bad_idx_pkg/index.zx',
            'src/bad_idx_anc/index.zx',
            'src/a/b/bad_idx_up3/index.zx',
            'src/bad_idx_scoped/index.zx'
        ]) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, /error\[barrel\]:.*barrel-local-exports-only/, `${file}: ${res.stderr}`)
        }

        for (const file of [
            'src/work/ok_local.zx',
            'src/work/ok_pkg.zx',
            'src/shared/sub/ok_anc.zx',
            'src/a/b/c/ok_up3.zx'
        ]) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 0, `${file}: ${res.stderr}`)
            assert.equal(res.stderr, '', file)
        }
    } finally {
        fixture.cleanup()
    }
})

test('mp2 inspect / map --deps omits prefix base targets and show --callers resolves @local/, @pkg/, ^dir/, ..2/, dot-member fn, and ~scope/pkg', () => {
    const fixture = createFixture({
        'pkg.yaml': `name: inspect-mp2-ws
version: 1.0.0
private: true

workspace:
    packages: [packages/*]
`,
        'packages/scope_pkg/pkg.yaml': `name: ~scope/pkg
version: 1.0.0

prefixes:
    '@shared': src/shared

exports:
    .: src/shared/ops/normalize.zx
    ./ops/normalize: src/shared/ops/normalize.zx
`,
        'packages/scope_pkg/src/shared/ops/index.zx': `export { default as normalize } from "./normalize"
export { default as extra } from "./extra"
`,
        'packages/scope_pkg/src/shared/ops/normalize.zx': identityFn('return in + 10'),
        'packages/scope_pkg/src/shared/ops/extra.zx': identityFn('return in + 20'),
        'packages/scope_pkg/src/callers/local_caller.zx': `import prefix p from "../shared/ops"

import normalize from "@p/normalize"

${identityFn('return normalize(in) + 1')}`,
        'packages/scope_pkg/src/callers/pkg_caller.zx': `import normalize from "@shared/ops/normalize"

${identityFn('return normalize(in) + 1')}`,
        'packages/scope_pkg/src/shared/sub/anc_caller.zx': `import normalize from "^shared/ops/normalize"

${identityFn('return normalize(in) + 1')}`,
        'packages/scope_pkg/src/a/b/up2_caller.zx': `import normalize from "..2/shared/ops/normalize"

${identityFn('return normalize(in) + 1')}`,
        'packages/scope_pkg/src/callers/rx_dot_caller.rx': `<Module>
    <Prefix as="p" from="../shared" />

    <Args in={u64} out={u64} />

    <Call fn="@p/ops.normalize" in={$in} />

    <Return value={$ctx.normalize} />
</Module>
`,
        'packages/app/pkg.yaml': `name: app
version: 1.0.0

exports:
    .: src/main.zx

dependencies:
    ~scope/pkg: workspace:*
`,
        'packages/app/src/main.zx': `import normalize from "~scope/pkg"

${identityFn('return normalize(in) + 1')}`
    })

    try {
        const map_res = runInspect(fixture.root, ['map', 'packages/scope_pkg/src/callers', '--deps', '--json'])
        const map_report = JSON.parse(map_res.stdout)
        const by_path = new Map<string, { deps: string[] }>(
            map_report.modules.map((m: { path: string; deps: string[] }) => [m.path, m])
        )

        const local_entry = by_path.get('packages/scope_pkg/src/callers/local_caller.zx')
        assert.ok(local_entry, map_res.stdout)
        assert.deepEqual(local_entry.deps, ['@p/normalize'])

        const rx_entry = by_path.get('packages/scope_pkg/src/callers/rx_dot_caller.rx')
        assert.ok(rx_entry, map_res.stdout)
        assert.deepEqual(rx_entry.deps, ['@p/ops.normalize'])

        const show_res = runInspect(fixture.root, [
            'show',
            'packages/scope_pkg/src/shared/ops/normalize.zx',
            '--callers',
            '--root',
            '.',
            '--json'
        ])
        const show_report = JSON.parse(show_res.stdout)
        const caller_files = new Set<string>(show_report.callers.map((c: { file: string }) => c.file))

        for (const expected_caller of [
            'packages/scope_pkg/src/callers/local_caller.zx',
            'packages/scope_pkg/src/callers/pkg_caller.zx',
            'packages/scope_pkg/src/shared/sub/anc_caller.zx',
            'packages/scope_pkg/src/a/b/up2_caller.zx',
            'packages/scope_pkg/src/callers/rx_dot_caller.rx',
            'packages/app/src/main.zx'
        ]) {
            assert.ok(
                caller_files.has(expected_caller),
                `expected caller ${expected_caller} in ${JSON.stringify([...caller_files])}`
            )
        }
    } finally {
        fixture.cleanup()
    }
})
