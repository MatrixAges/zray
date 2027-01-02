import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { resolve } from 'node:path'
import { test } from 'node:test'
import createFixture from './fixture.ts'

const executable = resolve(process.argv[2])

function identityFn(body = 'return in'): string {
    return `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    ${body}
}
`
}

function rxWithRefs(type_from: string, call_attr: 'fn' | 'module', call_target: string, ctx_name: string): string {
    return `<Module>
    <Type from="${type_from}" as="Model" />

    <Args in={Model.Input} out={Model.Output} />

    <Call ${call_attr}="${call_target}" in={$in} />

    <Return value={$ctx.${ctx_name}} />
</Module>
`
}

test('barrel lint / prefer-barrel-import for relative and @/ groups plus same-file dedup', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: barrel-prefer\nversion: 1.0.0\n\nexports:\n  .: src/main.zx\n',
        'src/main.zx': `import dupA from "@/bag/alpha"
import dupB from "@/bag/beta"
import single from "@/single/one"

import first from "./sub/first"
import second from "./sub/second"

import type { AliasType } from "@/single/one"

export type Input = AliasType

export type Output = u64

export default function (in: Input): Output {
    return first(second(dupA(dupB(single(in)))))
}
`,
        'src/sub/first.zx': identityFn(),
        'src/sub/second.zx': identityFn(),
        'src/bag/alpha.zx': identityFn(),
        'src/bag/beta.zx': identityFn(),
        'src/single/one.zx': `export type AliasType = u64

${identityFn()}`
    })

    try {
        const res = fixture.run(['lint', 'src/main.zx'])
        assert.equal(res.status, 1, res.stderr)
        const lines = res.stderr.trim().split('\n').filter(Boolean)
        assert.equal(lines.length, 2, res.stderr)
        assert.ok(
            lines.every(line => line.includes('error[barrel]: src/main.zx:') && line.includes('prefer-barrel-import')),
            res.stderr
        )
        assert.ok(
            lines.some(line => line.includes('src/main.zx:2:')),
            res.stderr
        )
        assert.ok(
            lines.some(line => line.includes('src/main.zx:6:')),
            res.stderr
        )

        const batch_res = fixture.run(['lint', 'src'])
        assert.equal(batch_res.status, 1, batch_res.stderr)
        assert.match(batch_res.stderr, /error\[barrel\]: src\/main\.zx:/)

        const fmt_res = spawnSync(executable, ['format', 'src/main.zx'], {
            cwd: fixture.root,
            encoding: 'utf8',
            timeout: 60_000,
            env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' }
        })
        assert.equal(fmt_res.status, 0, fmt_res.stderr)
        assert.equal(fmt_res.stderr, '')
        assert.ok(fmt_res.stdout.includes('import dupA'))
    } finally {
        fixture.cleanup()
    }
})

test('barrel lint / src layout @/ exemptions for ancestor, same-dir, and subdirectory barrels', () => {
    const fixture = createFixture({
        'src/model.zx': identityFn(),
        'src/nested/leaf/main.zx': `import rootAnc from "@/model"

import parentOne from "../one"
import parentTwo from "../two"
import subOne from "./groups/one"
import subTwo from "./groups/two"
import localA from "./local_a"
import localB from "./local_b"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return rootAnc(in) + 1
}
`,
        'src/nested/leaf/local_a.zx': identityFn(),
        'src/nested/leaf/local_b.zx': identityFn(),
        'src/nested/one.zx': identityFn(),
        'src/nested/two.zx': identityFn(),
        'src/nested/leaf/groups/index.zx': `export { default as zero } from "./zero"
export { default as two } from "./other"
`,
        'src/nested/leaf/groups/zero.zx': identityFn(),
        'src/nested/leaf/groups/other.zx': identityFn(),
        'src/nested/leaf/groups/one/index.zx': `export { default as a } from "./a"
export { default as b } from "./b"
`,
        'src/nested/leaf/groups/one/a.zx': identityFn(),
        'src/nested/leaf/groups/one/b.zx': identityFn(),
        'src/nested/leaf/groups/two/index.zx': `export { default as a } from "./a"
export { default as b } from "./b"
`,
        'src/nested/leaf/groups/two/a.zx': identityFn(),
        'src/nested/leaf/groups/two/b.zx': identityFn(),
        'src/nested/leaf/main_anc.zx': `import nestedOne from "@/nested/one"
import nestedTwo from "@/nested/two"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return nestedOne(in) + nestedTwo(in)
}
`,
        'src/nested/list.zx': identityFn(),
        'src/nested/list/item.zx': `import listFn from "../list"

${identityFn('return listFn(in) + 1')}`
    })

    try {
        for (const file of ['src/nested/leaf/main.zx', 'src/nested/leaf/main_anc.zx', 'src/nested/list/item.zx']) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 0, `${file}: ${res.stderr}`)
            assert.equal(res.stderr, '', `${file}: expected 0 warnings`)
        }
    } finally {
        fixture.cleanup()
    }
})

test('barrel lint / no-barrel-bypass fires on single and multi imports when directory has index.zx', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: barrel-bypass\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
        'util/index.zx': `export { default as one } from "./one"
export { default as two } from "./two"
`,
        'util/one.zx': identityFn(),
        'util/two.zx': identityFn(),
        'single_bypass.zx': `import one from "./util/one"

${identityFn('return one(in)')}`,
        'multi_bypass.zx': `import one from "./util/one"
import two from "./util/two"

${identityFn('return one(in) + two(in)')}`,
        'via_barrel.zx': `import { one, two } from "./util"

${identityFn('return one(in) + two(in)')}`,
        'util/sibling.zx': `import one from "./one"
import two from "./two"

${identityFn('return one(in) + two(in)')}`
    })

    try {
        const single = fixture.run(['lint', 'single_bypass.zx'])
        assert.equal(single.status, 1, single.stderr)
        assert.match(single.stderr, /error\[barrel\]: single_bypass\.zx:1:17: no-barrel-bypass/)

        const multi = fixture.run(['lint', 'multi_bypass.zx'])
        assert.equal(multi.status, 1, multi.stderr)
        const lines = multi.stderr.trim().split('\n').filter(Boolean)
        assert.equal(lines.length, 2, multi.stderr)
        assert.ok(
            lines.every(line => line.includes('error[barrel]:') && line.includes('no-barrel-bypass')),
            multi.stderr
        )
        assert.ok(!multi.stderr.includes('prefer-barrel-import'), multi.stderr)

        const ok_barrel = fixture.run(['lint', 'via_barrel.zx'])
        assert.equal(ok_barrel.status, 0, ok_barrel.stderr)
        assert.equal(ok_barrel.stderr, '')

        const ok_sibling = fixture.run(['lint', 'util/sibling.zx'])
        assert.equal(ok_sibling.status, 0, ok_sibling.stderr)
        assert.equal(ok_sibling.stderr, '')
    } finally {
        fixture.cleanup()
    }
})

test('barrel lint / index.zx validation, explicit-index, self-import, .d.zx exemption, and .rx checks', () => {
    const fixture = createFixture({
        'pkg.yaml': 'name: barrel-rules\nversion: 1.0.0\n\nexports:\n  .: main.zx\n',
        'native.d.zx': `export declare function ping(in: u64): u64 concurrent
`,
        'good/a.zx': identityFn(),
        'good/b.zx': identityFn(),
        'good/index.zx': `export { default as a } from "./a"
export { default as b } from "./b"
`,
        'bad_min/index.zx': `export { default as a } from "../good/a"
`,
        'single_local/index.zx': `export { default as a } from "./a"

export type { Input as InA } from "./a"
`,
        'single_local/a.zx': identityFn(),
        'sub/main.zx': `import explicitIdx from "../good/index"
import selfDir from "../sub"

${identityFn('return explicitIdx(selfDir(in))')}`,
        'rx/model.zx': 'export type Input = u64\n\nexport type Output = u64\n',
        'rx/self_dot.rx': rxWithRefs('model', 'fn', 'index.run', 'run'),
        'rx/self_bare.rx': rxWithRefs('index', 'fn', 'run', 'run'),
        'rx/self_rel.rx': rxWithRefs('./index', 'fn', 'run', 'run'),
        'rx/explicit_type.rx': rxWithRefs('../good/index', 'fn', 'run', 'run'),
        'rx/explicit_mod.rx': rxWithRefs('model', 'module', '../good/index', 'index'),
        'rx/explicit_fn.rx': rxWithRefs('model', 'fn', 'sub/index.run', 'run'),
        'rx/clean.rx': `<Module>
    <Type from="../good/bytes/index/model" as="Model" />

    <Args in={Model.Input} out={Model.Output} />

    <Call fn="index_tokens" in={$in} />

    <Call fn="finalize" />

    <Return value={$ctx.finalize} />
</Module>
`,
        'bytes/index/a.zx': identityFn(),
        'bytes/index/b.zx': identityFn(),
        'bytes/index/index.zx': `export { default as a } from "./a"
export { default as b } from "./b"
`,
        'consumer_ok.zx': `import { a, b } from "./bytes/index"

${identityFn('return a(in) + b(in)')}`,
        'consumer_bad.zx': `import { a, b } from "./bytes/index/index"

${identityFn('return a(in) + b(in)')}`
    })

    try {
        const good_index = fixture.run(['lint', 'good/index.zx'])
        assert.equal(good_index.status, 0, good_index.stderr)
        assert.equal(good_index.stderr, '')

        const bad_min = fixture.run(['lint', 'bad_min/index.zx'])
        assert.equal(bad_min.status, 1, bad_min.stderr)
        assert.match(bad_min.stderr, /error\[barrel\]:.*barrel-local-exports-only/)
        assert.match(bad_min.stderr, /error\[barrel\]:.*barrel-min-sources/)

        const single_local = fixture.run(['lint', 'single_local/index.zx'])
        assert.equal(single_local.status, 1, single_local.stderr)
        assert.match(single_local.stderr, /error\[barrel\]:.*barrel-min-sources/)

        const sub_main = fixture.run(['lint', 'sub/main.zx'])
        assert.equal(sub_main.status, 1, sub_main.stderr)
        assert.match(sub_main.stderr, /error\[barrel\]: sub\/main\.zx:1:25: barrel-explicit-index/)
        assert.match(sub_main.stderr, /error\[barrel\]: sub\/main\.zx:2:21: barrel-self-import/)

        const decl = fixture.run(['lint', 'native.d.zx'])
        assert.equal(decl.status, 0, decl.stderr)
        assert.equal(decl.stderr, '')

        for (const file of ['rx/self_dot.rx', 'rx/self_bare.rx', 'rx/self_rel.rx']) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, /error\[barrel\]:.*barrel-self-import/, `${file}: ${res.stderr}`)
        }

        for (const file of ['rx/explicit_type.rx', 'rx/explicit_mod.rx', 'rx/explicit_fn.rx']) {
            const res = fixture.run(['lint', file])
            assert.equal(res.status, 1, `${file}: ${res.stderr}`)
            assert.match(res.stderr, /error\[barrel\]:.*barrel-explicit-index/, `${file}: ${res.stderr}`)
        }

        const rx_clean = fixture.run(['lint', 'rx/clean.rx'])
        assert.equal(rx_clean.status, 0, rx_clean.stderr)
        assert.equal(rx_clean.stderr, '')

        const dir_ok = fixture.run(['lint', 'consumer_ok.zx'])
        assert.equal(dir_ok.status, 0, dir_ok.stderr)
        assert.equal(dir_ok.stderr, '')

        const dir_bad = fixture.run(['lint', 'consumer_bad.zx'])
        assert.equal(dir_bad.status, 1, dir_bad.stderr)
        assert.match(dir_bad.stderr, /error\[barrel\]: consumer_bad\.zx:1:22: barrel-explicit-index/)
    } finally {
        fixture.cleanup()
    }
})

test('barrel lint / cross-package workspace sub-barrel alongside sibling file is exempt', () => {
    const fixture = createFixture({
        'packages/core/src/column_view/bool.zx': identityFn(),
        'packages/core/src/column_view/list/index.zx': `export { default as first } from "./first"
export { default as second } from "./second"
`,
        'packages/core/src/column_view/list/first.zx': identityFn(),
        'packages/core/src/column_view/list/second.zx': identityFn(),
        'packages/app/src/consumer.zx': `import readBool from "../../core/column_view/bool"
import { first } from "../../core/column_view/list"

${identityFn('return first(in) + readBool(in)')}`
    })

    try {
        const res = fixture.run(['lint', 'packages/app/src/consumer.zx'])
        assert.equal(res.status, 0, res.stderr)
        assert.equal(res.stderr, '', res.stderr)
    } finally {
        fixture.cleanup()
    }
})

test('barrel lint / ./index subdirectory barrel is exempt while current-dir ./index fires barrel-self-import', () => {
    const fixture = createFixture({
        'types/find.zx': `import { a, b } from "./index"

${identityFn('return a(in) + b(in)')}`,
        'types/index/index.zx': `export { default as a } from "./a"
export { default as b } from "./b"
`,
        'types/index/a.zx': identityFn(),
        'types/index/b.zx': identityFn(),
        'self_only/child.zx': `import { a } from "./index"

${identityFn('return a(in)')}`,
        'self_only/index.zx': `export { default as a } from "./a"
export { default as b } from "./b"
`,
        'self_only/a.zx': identityFn(),
        'self_only/b.zx': identityFn()
    })

    try {
        const sub_ok = fixture.run(['lint', 'types/find.zx'])
        assert.equal(sub_ok.status, 0, sub_ok.stderr)
        assert.equal(sub_ok.stderr, '', sub_ok.stderr)

        const self_bad = fixture.run(['lint', 'self_only/child.zx'])
        assert.equal(self_bad.status, 1, self_bad.stderr)
        assert.match(self_bad.stderr, /error\[barrel\]: self_only\/child\.zx:1:19: barrel-self-import/)
    } finally {
        fixture.cleanup()
    }
})

test('barrel lint / --semantic and --workspace enforce barrel rules across entry and reachable submodules', () => {
    const clean_files = {
        'pkg.yaml': `name: barrel-sem
version: 1.0.0
private: true

workspace:
    packages: [packages/*]
`,
        'packages/util/pkg.yaml': 'name: util\nversion: 1.0.0\n\nexports:\n  .: src/main.zx\n',
        'packages/util/src/main.zx': `import { a, b } from "./bag"

${identityFn('return a(in) + b(in)')}`,
        'packages/util/src/bag/index.zx': `export { default as a } from "./a"
export { default as b } from "./b"
`,
        'packages/util/src/bag/a.zx': identityFn(),
        'packages/util/src/bag/b.zx': identityFn(),
        'packages/app/pkg.yaml': `name: app
version: 1.0.0

exports:
  .: src/main.zx

dependencies:
    util: workspace:*
`,
        'packages/app/src/main.zx': `import callUtil from "util"

import step from "./flow/step"

${identityFn('return callUtil(step(in))')}`,
        'packages/app/src/flow/step.zx': `import { x, y } from "./ops"

${identityFn('return x(in) + y(in)')}`,
        'packages/app/src/flow/ops/index.zx': `export { default as x } from "./x"
export { default as y } from "./y"
`,
        'packages/app/src/flow/ops/x.zx': identityFn(),
        'packages/app/src/flow/ops/y.zx': identityFn()
    }

    const ok_sem = createFixture(clean_files)

    try {
        const res = ok_sem.run(['lint', 'packages/app/src/main.zx', '--semantic'])
        assert.equal(res.status, 0, res.stderr)
        assert.equal(res.stderr, '')

        const ws = ok_sem.run(['lint', 'pkg.yaml', '--workspace'])
        assert.equal(ws.status, 0, ws.stderr)
        assert.equal(ws.stderr, '')
    } finally {
        ok_sem.cleanup()
    }

    const bad_entry = createFixture({
        ...clean_files,
        'packages/app/src/main.zx': `import callUtil from "util"

import x from "./flow/ops/x"

${identityFn('return callUtil(x(in))')}`
    })

    try {
        const res = bad_entry.run(['lint', 'packages/app/src/main.zx', '--semantic'])
        assert.equal(res.status, 1, res.stderr)
        assert.match(res.stderr, /error\[barrel\]: .*packages\/app\/src\/main\.zx:.*no-barrel-bypass/)
    } finally {
        bad_entry.cleanup()
    }

    const bad_sub = createFixture({
        ...clean_files,
        'packages/app/src/flow/step.zx': `import x from "./ops/x"
import y from "./ops/y"

${identityFn('return x(y(in))')}`
    })

    try {
        const sem = bad_sub.run(['lint', 'packages/app/src/main.zx', '--semantic'])
        assert.equal(sem.status, 1, sem.stderr)
        assert.match(sem.stderr, /error\[barrel\]: .*packages\/app\/src\/flow\/step\.zx:.*no-barrel-bypass/)

        const ws = bad_sub.run(['lint', 'pkg.yaml', '--workspace'])
        assert.equal(ws.status, 1, ws.stderr)
        assert.match(ws.stderr, /error\[barrel\]:.*step\.zx:.*no-barrel-bypass/)
    } finally {
        bad_sub.cleanup()
    }
})

test('barrel lint / RX Call module targeting .rx alongside sub barrel passes even with dual stem while bypassed .zx fn still fails', () => {
    const fixture = createFixture({
        'pkg.yaml': `name: rx-barrel-exemption
version: 1.0.0

exports:
    .: main.rx
`,
        'sub/index.zx': `export { default as helper } from "./helper"
export { default as other } from "./other"
`,
        'sub/helper.zx': identityFn(),
        'sub/other.zx': identityFn(),
        'sub/flow.zx': identityFn(),
        'sub/flow.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="./helper" in={$in} />

    <Return value={$ctx.helper} />
</Module>
`,
        'main.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call module="./sub/flow" in={$in} />

    <Call fn="./sub.helper" />

    <Return value={$ctx.helper} />
</Module>
`,
        'bypass.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call module="./sub/flow" in={$in} />

    <Call fn="./sub/helper" />

    <Return value={$ctx.helper} />
</Module>
`
    })

    try {
        const ok = fixture.run(['lint', 'main.rx'])
        assert.equal(ok.status, 0, ok.stderr)
        assert.equal(ok.stderr, '')

        const bad = fixture.run(['lint', 'bypass.rx'])
        assert.equal(bad.status, 1, bad.stderr)
        assert.match(bad.stderr, /error\[barrel\]:.*bypass\.rx:.*no-barrel-bypass/)
    } finally {
        fixture.cleanup()
    }
})
