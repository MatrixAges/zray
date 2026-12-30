import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative, resolve } from 'node:path'
import { test } from 'node:test'

const zxcBin = process.argv[2] ? resolve(process.argv[2]) : ''
const repoRoot = resolve(process.argv[3] ?? process.cwd())

function runCmd(cmd: string, args: string[], cwd: string): { ok: boolean; stdout: string; stderr: string } {
    try {
        const stdout = execFileSync(cmd, args, {
            cwd,
            env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' },
            encoding: 'utf8',
            stdio: ['ignore', 'pipe', 'pipe']
        })
        return { ok: true, stdout, stderr: '' }
    } catch (error) {
        const err = error as { stdout?: string | Buffer; stderr?: string | Buffer }
        const stdout = typeof err.stdout === 'string' ? err.stdout : (err.stdout?.toString('utf8') ?? '')
        const stderr = typeof err.stderr === 'string' ? err.stderr : (err.stderr?.toString('utf8') ?? '')
        return { ok: false, stdout, stderr }
    }
}

function collectFiles(dir: string): string[] {
    const results: string[] = []
    const entries = readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))
    for (const entry of entries) {
        const full = join(dir, entry.name)
        if (entry.isDirectory()) {
            results.push(...collectFiles(full))
        } else if (entry.isFile()) {
            results.push(full)
        }
    }
    return results
}

test('packages/kit stays 100% pure ZX and passes format --check + lint --no-comments', () => {
    assert.ok(zxcBin, 'usage: pilot_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const kitRoot = join(repoRoot, 'packages', 'kit')
    const pkgYaml = join(kitRoot, 'pkg.yaml')
    const kitSrc = join(kitRoot, 'src')

    assert.ok(existsSync(pkgYaml), `missing ${pkgYaml}`)
    assert.ok(existsSync(kitSrc), `missing ${kitSrc}`)

    const allFiles = collectFiles(kitRoot)
    const forbidden = allFiles.filter(file => file.endsWith('.zig') || file.endsWith('.d.zx'))
    assert.deepEqual(forbidden, [], `forbidden native files in packages/kit: ${forbidden.join(', ')}`)

    const zxFiles = collectFiles(kitSrc).filter(file => file.endsWith('.zx'))
    assert.ok(zxFiles.length > 0, 'expected .zx files under packages/kit/src')

    const targets = [pkgYaml, ...zxFiles].map(file => relative(repoRoot, file))
    const fmt = runCmd(zxcBin, ['format', '--check', ...targets], repoRoot)
    assert.equal(fmt.ok, true, `zxc format --check failed:\n${fmt.stdout}\n${fmt.stderr}`)

    const lint = runCmd(zxcBin, ['lint', '--no-comments', ...targets], repoRoot)
    assert.equal(lint.ok, true, `zxc lint --no-comments failed:\n${lint.stdout}\n${lint.stderr}`)
})

test('packages/kit pilot modules work end-to-end for u64 scalars and Order structs', () => {
    assert.ok(zxcBin, 'usage: pilot_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-kit-pilot-'))
    try {
        mkdirSync(join(tempRoot, 'pkgs'), { recursive: true })
        cpSync(join(repoRoot, 'packages', 'kit'), join(tempRoot, 'pkgs', 'kit'), { recursive: true })

        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            `name: kit_pilot_consumer
version: 0.1.0
entry: main.rx

workspace:
    packages: ["pkgs/*"]

dependencies:
    kit: "workspace:*"
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.rx'),
            `<Module>
    <Args in={void} out={void} />

    <Call fn="./main" in={$in} />
</Module>
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.zx'),
            `import json from "std:json"
import process from "std:process"
import {
    clear,
    empty as emptyDeque,
    get as dequeGet,
    iter as dequeIter,
    peekBack,
    peekFront,
    popBack as dequePopBack,
    popFront as dequePopFront,
    pushBack as dequePushBack,
    pushFront as dequePushFront,
    withCapacity as dequeWithCap
} from "kit/deque"
import {
    emptyMax,
    emptyMin,
    peek as heapPeek,
    pop as heapPop,
    push as heapPush,
    remove as heapRemove,
    updatePriority
} from "kit/heap"
import {
    empty as emptyList,
    get as listGet,
    insertAfter,
    iterBackward,
    iterForward,
    moveToBack,
    moveToFront,
    popBack as listPopBack,
    popFront as listPopFront,
    pushBack as listPushBack,
    pushFront as listPushFront,
    remove as listRemove,
    withCapacity as listWithCap
} from "kit/linked_list"
import {
    create as createLru,
    deleteKey,
    get as lruGet,
    iterMru,
    peek as lruPeek,
    put as lruPut
} from "kit/lru"

import type { Deque } from "kit/deque"
import type { MaxHeap, MinHeap } from "kit/heap"
import type { LinkedList } from "kit/linked_list"
import type { LruCache } from "kit/lru"

export type Order = { id: u64, tag: string, amount: u64 }

export type LinkedListReport = {
    fwd: u64[],
    bwd: u64[],
    got_s2: u64,
    rem: u64,
    reused_ok: bool,
    pf: u64,
    pb: u64,
    rem_count: u32,
    got_popped_null: bool,
    ord_ids: u64[],
    ord_removed_tag: string,
    ord_bwd_tags: string[]
}

export type DequeReport = {
    cap_after_grow: u64,
    items: u64[],
    peek_front: u64,
    peek_back: u64,
    mid: u64,
    pf: u64,
    pb: u64,
    count_after_pops: u64,
    count_after_clear: u64,
    peek_empty_null: bool,
    ord_tags: string[],
    ord_mid_id: u64
}

export type LruReport = {
    put_results: bool[],
    peek_one: u64,
    get_two: u64,
    mru_keys: u64[],
    mru_vals: u64[],
    deleted_val: u64,
    count_after_del: u32,
    count_evictions: u64,
    byte_tags: string[],
    bytes_left: u64,
    byte_evictions: u64
}

export type HeapReport = {
    peek_min: u64,
    removed_val: u64,
    min_vals: u64[],
    min_slots: u32[],
    max_tags: string[]
}

export type PilotReport = {
    linked_list: LinkedListReport,
    deque: DequeReport,
    lru: LruReport,
    heap: HeapReport
}

export type Input = void

export type Output = void

export default function (in: Input): Output {
    const report: PilotReport = {
        linked_list: testLinkedList(),
        deque: testDeque(),
        lru: testLru(),
        heap: testHeaps()
    }

    process.writeStdoutText(\`\${json.encode(report)}\\n\`)
}

function testLinkedList(): LinkedListReport {
    const ll: LinkedList<u64> = emptyList()
    const s0 = listPushBack(mut ll, 10)
    const s1 = listPushFront(mut ll, 20)
    const s2_opt = insertAfter(mut ll, s1, 30)
    const s2 = s2_opt.or_zero

    const moved_f = moveToFront(mut ll, s0)
    const moved_b = moveToBack(mut ll, s1)

    const fwd = iterForward(ll).collect()
    const bwd = iterBackward(ll).collect()
    const got_s2 = listGet(ll, s2).or_zero
    const rem = listRemove(mut ll, s2).or_zero
    const s_reused = listPushBack(mut ll, 40)
    const pf = listPopFront(mut ll).or_zero
    const pb = listPopBack(mut ll).or_zero
    const got_popped = listGet(ll, s0)

    const ord_ll: LinkedList<Order> = listWithCap(4)
    const os0 = listPushBack(mut ord_ll, { id: 1, tag: "a", amount: 100 })
    const os1 = listPushBack(mut ord_ll, { id: 2, tag: "b", amount: 200 })
    const os2 = listPushFront(mut ord_ll, { id: 3, tag: "c", amount: 300 })

    const moved_ob = moveToBack(mut ord_ll, os2)

    const ord_ids = iterForward(ord_ll).map(o => o.id).collect()
    const ord_removed = listRemove(mut ord_ll, os1)
    const ord_bwd_tags = iterBackward(ord_ll).map(o => o.tag).collect()
    const unused_check = (
        - os0 == s0
        - and moved_f
        - and moved_b
        - and moved_ob
    )

    return {
        fwd,
        bwd,
        got_s2,
        rem,
        reused_ok: s_reused == s2 && unused_check,
        pf,
        pb,
        rem_count: ll.count,
        got_popped_null: got_popped.is_null,
        ord_ids,
        ord_removed_tag: ord_removed.is_not_null ? ord_removed.tag : "",
        ord_bwd_tags
    }
}

function testDeque(): DequeReport {
    const dq0: Deque<u64> = emptyDeque()

    const dq = loop({ i: 0, dq: dq0 }, {
        while: s => s.i < 12,
        next: s => {
            if (s.i.is_even) {
                dequePushFront(mut s.dq, 100 + s.i)
            } else {
                dequePushBack(mut s.dq, s.i)
            }

            s.i += 1
        },
        return: s => s.dq
    })

    const cap_after_grow = dq.items.length
    const items = dequeIter(dq).collect()
    const peek_front = peekFront(dq).or_zero
    const peek_back = peekBack(dq).or_zero
    const mid = dequeGet(dq, 5).or_zero
    const pf = dequePopFront(mut dq).or_zero
    const pb = dequePopBack(mut dq).or_zero
    const count_after_pops = dq.count

    clear(mut dq)

    const count_after_clear = dq.count
    const peek_empty_null = peekFront(dq).is_null

    const odq: Deque<Order> = dequeWithCap(4)

    dequePushBack(mut odq, { id: 10, tag: "x", amount: 5 })
    dequePushFront(mut odq, { id: 20, tag: "y", amount: 15 })
    dequePushBack(mut odq, { id: 30, tag: "z", amount: 25 })

    const ord_tags = dequeIter(odq).map(o => o.tag).collect()
    const ord_mid = dequeGet(odq, 1)

    return {
        cap_after_grow,
        items,
        peek_front,
        peek_back,
        mid,
        pf,
        pb,
        count_after_pops,
        count_after_clear,
        peek_empty_null,
        ord_tags,
        ord_mid_id: ord_mid.is_not_null ? ord_mid.id : 0
    }
}

function testLru(): LruReport {
    const c1: LruCache<u64, u64> = createLru(2, 0)
    const r1 = lruPut(mut c1, 1, 100, 10)
    const r2 = lruPut(mut c1, 2, 200, 10)
    const peek_one = lruPeek(c1, 1).or_zero
    const r3 = lruPut(mut c1, 3, 300, 10)
    const get_two = lruGet(mut c1, 2).or_zero
    const r4 = lruPut(mut c1, 2, 250, 10)
    const r5 = lruPut(mut c1, 4, 400, 10)
    const mru_keys = iterMru(c1).map(pair => pair.value).collect()
    const mru_vals = iterMru(c1).map(pair => pair.part).collect()
    const deleted_val = deleteKey(mut c1, 4).or_zero

    const c2: LruCache<string, Order> = createLru(10, 25)

    const c2_p1 = lruPut(mut c2, "k1", { id: 1, tag: "one", amount: 10 }, 10)
    const c2_p2 = lruPut(mut c2, "k2", { id: 2, tag: "two", amount: 20 }, 12)
    const c2_g1 = lruGet(mut c2, "k1")
    const c2_p3 = lruPut(mut c2, "k3", { id: 3, tag: "three", amount: 30 }, 10)
    const c2_ok = (
        - !c2_p1
        - and !c2_p2
        - and c2_g1.is_not_null
        - and !c2_p3
    )

    const byte_tags = iterMru(c2).map(pair => pair.part.tag).collect()

    return {
        put_results: [r1, r2, r3, r4, r5],
        peek_one,
        get_two,
        mru_keys,
        mru_vals,
        deleted_val,
        count_after_del: c2_ok ? c1.count : 999,
        count_evictions: c1.evictions,
        byte_tags,
        bytes_left: c2.bytes,
        byte_evictions: c2.evictions
    }
}

function testHeaps(): HeapReport {
    const mh: MinHeap<u64> = emptyMin()
    const s0 = heapPush(mut mh, 5.0, 500)
    const s1 = heapPush(mut mh, 2.0, 200)
    const s2 = heapPush(mut mh, 2.0, 201)
    const s3 = heapPush(mut mh, 8.0, 800)
    const s4 = heapPush(mut mh, 1.0, 100)
    const peek_item = heapPeek(mh)
    const peek_min = peek_item.is_not_null ? peek_item.value : 0

    const up_min = updatePriority(mut mh, s3, 0.5)

    const removed = heapRemove(mut mh, s4)
    const removed_val = removed.is_not_null ? removed.value : 0
    const keep_check = (
        - up_min
        - and s0.is_zero
        - and s1 == 1
        - and s2 == 2
    )

    const drained_min = loop({ heap: mh, vals: [], slots: [] }, {
        while: s => s.heap.entries.is_not_empty,
        next: s => {
            const item = heapPop(mut s.heap)

            if (item.is_not_null) {
                s.vals = s.vals.push(item.value).value
                s.slots = s.slots.push(item.slot).value
            }
        },
        return: s => ({ vals: s.vals, slots: s.slots })
    })

    const xh: MaxHeap<Order> = emptyMax()
    const xs0 = heapPush(mut xh, 10.0, { id: 1, tag: "lo", amount: 10 })
    const xs1 = heapPush(mut xh, 30.0, { id: 2, tag: "hi_a", amount: 30 })
    const xs2 = heapPush(mut xh, 30.0, { id: 3, tag: "hi_b", amount: 30 })

    const up_max = updatePriority(mut xh, xs0, 50.0)

    const max_check = (
        - keep_check
        - and up_max
        - and xs0.is_zero
        - and xs1 == 1
        - and xs2 == 2
    )

    const max_tags = loop({ heap: xh, tags: [] }, {
        while: s => s.heap.entries.is_not_empty,
        next: s => {
            const item = heapPop(mut s.heap)

            if (item.is_not_null) {
                s.tags = s.tags.push(item.value.tag).value
            }
        },
        return: s => s.tags
    })

    return {
        peek_min: max_check ? peek_min : 0,
        removed_val,
        min_vals: drained_min.vals,
        min_slots: drained_min.slots,
        max_tags
    }
}
`,
            'utf8'
        )

        const fmtMain = runCmd(zxcBin, ['format', '--write', 'main.zx'], tempRoot)
        assert.equal(fmtMain.ok, true, `zxc format failed:\n${fmtMain.stdout}\n${fmtMain.stderr}`)

        const chk = runCmd(zxcBin, ['check', 'main.rx', '--project', 'pkg.yaml'], tempRoot)
        assert.equal(chk.ok, true, `zxc check failed:\n${chk.stdout}\n${chk.stderr}`)

        const appBin = join(tempRoot, 'pilot_app')
        const bld = runCmd(
            zxcBin,
            ['build', 'main.rx', '--project', 'pkg.yaml', '--mode', 'app', '--out', appBin],
            tempRoot
        )
        assert.equal(bld.ok, true, `zxc build failed:\n${bld.stdout}\n${bld.stderr}`)

        const run = runCmd(appBin, [], tempRoot)
        assert.equal(run.ok, true, `pilot_app failed:\n${run.stdout}\n${run.stderr}`)

        const firstLine = run.stdout.trim().split(/\r?\n/)[0]
        const actual = JSON.parse(firstLine)
        assert.deepEqual(actual, {
            linked_list: {
                fwd: [10, 30, 20],
                bwd: [20, 30, 10],
                got_s2: 30,
                rem: 30,
                reused_ok: true,
                pf: 10,
                pb: 40,
                rem_count: 1,
                got_popped_null: true,
                ord_ids: [1, 2, 3],
                ord_removed_tag: 'b',
                ord_bwd_tags: ['c', 'a']
            },
            deque: {
                cap_after_grow: 16,
                items: [110, 108, 106, 104, 102, 100, 1, 3, 5, 7, 9, 11],
                peek_front: 110,
                peek_back: 11,
                mid: 100,
                pf: 110,
                pb: 11,
                count_after_pops: 10,
                count_after_clear: 0,
                peek_empty_null: true,
                ord_tags: ['y', 'x', 'z'],
                ord_mid_id: 10
            },
            lru: {
                put_results: [false, false, false, true, false],
                peek_one: 100,
                get_two: 200,
                mru_keys: [4, 2],
                mru_vals: [400, 250],
                deleted_val: 400,
                count_after_del: 1,
                count_evictions: 2,
                byte_tags: ['three', 'one'],
                bytes_left: 20,
                byte_evictions: 1
            },
            heap: {
                peek_min: 100,
                removed_val: 100,
                min_vals: [800, 200, 201, 500],
                min_slots: [3, 1, 2, 0],
                max_tags: ['lo', 'hi_a', 'hi_b']
            }
        })
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})
