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
    assert.ok(zxcBin, 'usage: containers_test.ts <zxcBin> [repoRoot]')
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

test('packages/kit KIT-2 modules work end-to-end for scalars and Order structs', () => {
    assert.ok(zxcBin, 'usage: containers_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-kit-containers-'))
    try {
        mkdirSync(join(tempRoot, 'pkgs'), { recursive: true })
        cpSync(join(repoRoot, 'packages', 'kit'), join(tempRoot, 'pkgs', 'kit'), { recursive: true })

        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            `name: kit_containers_consumer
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
            join(tempRoot, 'model.zx'),
            `export type Order = { id: u64, tag: string, amount: u64 }

export type CircularBufferReport = {
    no_evict: bool,
    evicted: u64[],
    oldest: u64,
    newest: u64,
    mid: u64,
    oob_null: bool,
    items: u64[],
    pf: u64,
    count_after_pop: u64,
    count_after_clear: u64,
    pop_empty_null: bool,
    ord_evicted_tag: string,
    ord_tags: string[]
}

export type LinkedHashMapReport = {
    inserts_null: bool,
    updated_old: u64,
    has20: bool,
    get20: u64,
    del20: u64,
    old_pair: u64[],
    new_pair: u64[],
    rem_keys: u64[],
    rem_vals: u64[],
    count: u32,
    ord_tags: string[],
    ord_old_key: string,
    ord_new_tag: string
}

export type TopKReport = {
    offers: bool[],
    min_score: u64,
    min_val: u64,
    scores: u64[],
    vals: u64[],
    ord_tags: string[]
}

export type MultiMapReport = {
    c1: u32,
    has2: bool,
    has9: bool,
    vals1: u64[],
    removed: u32,
    c1_after: u32,
    vals3: u64[],
    total: u64,
    ord_a_tags: string[],
    ord_rem: u32
}

export type MultiSetReport = {
    a_counts: u64[],
    b_counts: u64[],
    union_vals: u64[],
    inter_vals: u64[],
    diff_vals: u64[],
    totals: u64[],
    str_apple: u64,
    str_total: u64
}

export type BiMapReport = {
    old_r_null: bool,
    old_l_null: bool,
    l1: u64,
    r300: u64,
    r200: u64,
    del_l: u64,
    del_r: u64,
    sizes: u64[],
    str_evicted_null: bool,
    str_r1: string,
    str_size: u64
}

export type DisjointSetReport = {
    unites: bool[],
    conn02: bool,
    conn03: bool,
    sizes: u32[],
    same_root: bool,
    groups: u32[][]
}

export type SparseSetReport = {
    adds: bool[],
    has7: bool,
    q1: u32,
    rem7: bool,
    has7_after: bool,
    q2: u32,
    q3_null: bool,
    items: u32[],
    count_after_clear: u32,
    has3_after_clear: bool,
    after_clear_items: u32[],
    q_after_clear: u32
}

export type SparseMapReport = {
    sets: bool[],
    has5: bool,
    get5: u64,
    rem5: u64,
    has5_after: bool,
    keys: u32[],
    vals: u64[],
    count_after_clear: u32,
    get2_null: bool,
    ord_tags: string[]
}

export type BitVectorReport = {
    bits: bool[],
    rank1s: u64[],
    rank0s: u64[],
    sels: u64[],
    sel_oob_null: bool
}

export type BloomFilterReport = {
    u64_fn: u64,
    bytes_fn: u64,
    cleared_u64_hit: bool,
    cleared_bytes_hit: bool
}

export type ContainersReport = {
    circular_buffer: CircularBufferReport,
    linked_hash_map: LinkedHashMapReport,
    top_k: TopKReport,
    multi_map: MultiMapReport,
    multi_set: MultiSetReport,
    bi_map: BiMapReport,
    disjoint_set: DisjointSetReport,
    sparse_set: SparseSetReport,
    sparse_map: SparseMapReport,
    bit_vector: BitVectorReport,
    bloom_filter: BloomFilterReport
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'domain1.zx'),
            `import {
    deleteByLeft,
    deleteByRight,
    empty as bmEmpty,
    getByLeft,
    getByRight,
    set as bmSet
} from "kit/bi_map"
import {
    clear as cbClear,
    create as cbCreate,
    get as cbGet,
    iter as cbIter,
    peekNewest,
    peekOldest,
    popFront as cbPopFront,
    push as cbPush
} from "kit/circular_buffer"
import {
    deleteKey as lhmDelete,
    empty as lhmEmpty,
    get as lhmGet,
    has as lhmHas,
    iterEntries as lhmIter,
    popNewest,
    popOldest,
    set as lhmSet
} from "kit/linked_hash_map"
import {
    add as mmAdd,
    countOf as mmCount,
    empty as mmEmpty,
    has as mmHas,
    iterValues as mmIter,
    removeAll as mmRemoveAll
} from "kit/multi_map"
import {
    addCount,
    countOf as msCount,
    diffWith,
    empty as msEmpty,
    intersectWith,
    removeCount,
    unionWith
} from "kit/multi_set"
import { create as tkCreate, offer, peekMin, toSortedDesc } from "kit/top_k"

import type { BiMap } from "kit/bi_map"
import type { CircularBuffer } from "kit/circular_buffer"
import type { LinkedHashMap } from "kit/linked_hash_map"
import type { MultiMap } from "kit/multi_map"
import type { MultiSet } from "kit/multi_set"
import type { TopK } from "kit/top_k"

import type {
    BiMapReport,
    CircularBufferReport,
    LinkedHashMapReport,
    MultiMapReport,
    MultiSetReport,
    Order,
    TopKReport
} from "./model"

export type Domain1Report = {
    circular_buffer: CircularBufferReport,
    linked_hash_map: LinkedHashMapReport,
    top_k: TopKReport,
    multi_map: MultiMapReport,
    multi_set: MultiSetReport,
    bi_map: BiMapReport
}

export type Input = void

export type Output = Domain1Report

export default function checkDomain1(): Output {
    return {
        circular_buffer: testCircularBuffer(),
        linked_hash_map: testLinkedHashMap(),
        top_k: testTopK(),
        multi_map: testMultiMap(),
        multi_set: testMultiSet(),
        bi_map: testBiMap()
    }
}

function pairToList(item: [u64, u64]?): u64[] {
    if (item.is_not_null) {
        return [item.value, item.part]
    }

    return []
}

function testCircularBuffer(): CircularBufferReport {
    const buf: CircularBuffer<u64> = cbCreate(3)
    const e1 = cbPush(mut buf, 10)
    const e2 = cbPush(mut buf, 20)
    const e3 = cbPush(mut buf, 30)
    const e4 = cbPush(mut buf, 40)
    const e5 = cbPush(mut buf, 50)
    const no_evict = (
        - e1.is_null
        - and e2.is_null
        - and e3.is_null
    )

    const oldest = peekOldest(buf).or_zero
    const newest = peekNewest(buf).or_zero
    const mid = cbGet(buf, 1).or_zero
    const oob_null = cbGet(buf, 3).is_null
    const items = cbIter(buf).collect()
    const pf = cbPopFront(mut buf).or_zero
    const count_after_pop = buf.count

    cbClear(mut buf)

    const count_after_clear = buf.count
    const pop_empty_null = cbPopFront(mut buf).is_null

    const obuf: CircularBuffer<Order> = cbCreate(2)
    const oe1 = cbPush(mut obuf, { id: 1, tag: "a", amount: 10 })
    const oe2 = cbPush(mut obuf, { id: 2, tag: "b", amount: 20 })
    const oe3 = cbPush(mut obuf, { id: 3, tag: "c", amount: 30 })
    const ord_ok = oe1.is_null && oe2.is_null
    const ord_evicted_tag = oe3.is_not_null ? oe3.tag : ""
    const ord_tags = cbIter(obuf).map(o => o.tag).collect()

    return {
        no_evict: no_evict && ord_ok,
        evicted: [e4.or_zero, e5.or_zero],
        oldest,
        newest,
        mid,
        oob_null,
        items,
        pf,
        count_after_pop,
        count_after_clear,
        pop_empty_null,
        ord_evicted_tag,
        ord_tags
    }
}

function testLinkedHashMap(): LinkedHashMapReport {
    const m: LinkedHashMap<u64, u64> = lhmEmpty()
    const s1 = lhmSet(mut m, 10, 100)
    const s2 = lhmSet(mut m, 20, 200)
    const s3 = lhmSet(mut m, 30, 300)
    const u2 = lhmSet(mut m, 20, 250)
    const s4 = lhmSet(mut m, 40, 400)
    const inserts_null = (
        - s1.is_null
        - and s2.is_null
        - and s3.is_null
        - and s4.is_null
    )

    const has20 = lhmHas(m, 20)
    const get20 = lhmGet(m, 20).or_zero
    const del20 = lhmDelete(mut m, 20).or_zero
    const old_item = popOldest(mut m)
    const new_item = popNewest(mut m)
    const old_pair: u64[] = pairToList(old_item)
    const new_pair: u64[] = pairToList(new_item)
    const rem_keys = lhmIter(m).map(p => p.value).collect()
    const rem_vals = lhmIter(m).map(p => p.part).collect()

    const om: LinkedHashMap<string, Order> = lhmEmpty()
    const os1 = lhmSet(mut om, "k1", { id: 1, tag: "a", amount: 10 })
    const os2 = lhmSet(mut om, "k2", { id: 2, tag: "b", amount: 20 })
    const os3 = lhmSet(mut om, "k3", { id: 3, tag: "c", amount: 30 })
    const ou1 = lhmSet(mut om, "k1", { id: 1, tag: "a2", amount: 15 })
    const ord_ok = (
        - os1.is_null
        - and os2.is_null
        - and os3.is_null
        - and ou1.is_not_null
    )

    const ord_tags = lhmIter(om).map(p => p.part.tag).collect()
    const o_old = popOldest(mut om)
    const o_new = popNewest(mut om)

    return {
        inserts_null: inserts_null && ord_ok,
        updated_old: u2.or_zero,
        has20,
        get20,
        del20,
        old_pair,
        new_pair,
        rem_keys,
        rem_vals,
        count: m.count,
        ord_tags,
        ord_old_key: o_old.is_not_null ? o_old.value : "",
        ord_new_tag: o_new.is_not_null ? o_new.part.tag : ""
    }
}

function testTopK(): TopKReport {
    const tk: TopK<u64> = tkCreate(3)
    const o1 = offer(mut tk, 10.0, 101)
    const o2 = offer(mut tk, 30.0, 301)
    const o3 = offer(mut tk, 30.0, 302)
    const o4 = offer(mut tk, 20.0, 201)
    const o5 = offer(mut tk, 20.0, 202)
    const o6 = offer(mut tk, 50.0, 501)
    const min_item = peekMin(tk)
    const sorted = toSortedDesc(tk)
    const scores = sorted.map(it => it.score.try_u64.or_zero).value
    const vals = sorted.map(it => it.value).value

    const otk: TopK<Order> = tkCreate(2)
    const oo1 = offer(mut otk, 5.0, { id: 1, tag: "lo", amount: 5 })
    const oo2 = offer(mut otk, 10.0, { id: 2, tag: "t1", amount: 10 })
    const oo3 = offer(mut otk, 10.0, { id: 3, tag: "t2", amount: 10 })
    const ord_tags = toSortedDesc(otk).map(it => it.value.tag).value
    const ord_ok = oo1 && oo2 && oo3

    return {
        offers: [o1, o2, o3, o4, o5, ord_ok && o6],
        min_score: min_item.is_not_null ? min_item.score.try_u64.or_zero : 0,
        min_val: min_item.is_not_null ? min_item.value : 0,
        scores,
        vals,
        ord_tags
    }
}

function testMultiMap(): MultiMapReport {
    const mm: MultiMap<u64, u64> = mmEmpty()

    mmAdd(mut mm, 1, 10)
    mmAdd(mut mm, 1, 20)
    mmAdd(mut mm, 2, 30)
    mmAdd(mut mm, 1, 40)

    const c1 = mmCount(mm, 1)
    const has2 = mmHas(mm, 2)
    const has9 = mmHas(mm, 9)
    const vals1 = mmIter(mm, 1).collect()
    const removed = mmRemoveAll(mut mm, 1)
    const c1_after = mmCount(mm, 1)

    mmAdd(mut mm, 3, 50)
    mmAdd(mut mm, 3, 60)

    const vals3 = mmIter(mm, 3).collect()

    const omm: MultiMap<string, Order> = mmEmpty()

    mmAdd(mut omm, "a", { id: 1, tag: "x", amount: 1 })
    mmAdd(mut omm, "a", { id: 2, tag: "y", amount: 2 })
    mmAdd(mut omm, "b", { id: 3, tag: "z", amount: 3 })

    const ord_a_tags = mmIter(omm, "a").map(o => o.tag).collect()
    const ord_rem = mmRemoveAll(mut omm, "a")

    return {
        c1,
        has2,
        has9,
        vals1,
        removed,
        c1_after,
        vals3,
        total: mm.total,
        ord_a_tags,
        ord_rem
    }
}

function testMultiSet(): MultiSetReport {
    const a: MultiSet<u64> = msEmpty()
    const b: MultiSet<u64> = msEmpty()
    const a1 = addCount(mut a, 1, 3)
    const a2 = addCount(mut a, 2, 5)
    const a3 = addCount(mut a, 3, 2)
    const a4 = removeCount(mut a, 2, 2)
    const a5 = removeCount(mut a, 3, 10)
    const b1 = addCount(mut b, 2, 4)
    const b2 = addCount(mut b, 4, 2)
    const u = unionWith(a, b)
    const inter = intersectWith(a, b)
    const diff = diffWith(a, b)

    const sa: MultiSet<string> = msEmpty()
    const sa1 = addCount(mut sa, "apple", 2)
    const sa2 = addCount(mut sa, "pear", 1)
    const sa3 = removeCount(mut sa, "apple", 1)
    const str_ok = sa1 == 2 && sa2 == 1 && sa3 == 1

    return {
        a_counts: [a1, a2, a3, a4, a5],
        b_counts: [b1, b2],
        union_vals: [msCount(u, 1), msCount(u, 2), msCount(u, 4)],
        inter_vals: [msCount(inter, 1), msCount(inter, 2), msCount(inter, 4)],
        diff_vals: [msCount(diff, 1), msCount(diff, 2), msCount(diff, 4)],
        totals: [u.total, inter.total, diff.total],
        str_apple: str_ok ? msCount(sa, "apple") : 999,
        str_total: sa.total
    }
}

function testBiMap(): BiMapReport {
    const bm: BiMap<u64, u64> = bmEmpty()

    bmSet(mut bm, 1, 100)
    bmSet(mut bm, 2, 200)
    bmSet(mut bm, 1, 300)
    bmSet(mut bm, 3, 200)

    const old_r_null = getByRight(bm, 100).is_null
    const old_l_null = getByLeft(bm, 2).is_null
    const l1 = getByLeft(bm, 1).or_zero
    const r300 = getByRight(bm, 300).or_zero
    const r200 = getByRight(bm, 200).or_zero
    const del_l = deleteByLeft(mut bm, 1).or_zero
    const del_r = deleteByRight(mut bm, 200).or_zero

    const sbm: BiMap<string, u64> = bmEmpty()

    bmSet(mut sbm, "alpha", 1)
    bmSet(mut sbm, "beta", 2)
    bmSet(mut sbm, "gamma", 1)

    return {
        old_r_null,
        old_l_null,
        l1,
        r300,
        r200,
        del_l,
        del_r,
        sizes: [bm.forward.size, bm.inverse.size],
        str_evicted_null: getByLeft(sbm, "alpha").is_null,
        str_r1: getByRight(sbm, 1).or_empty,
        str_size: sbm.forward.size
    }
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'domain3.zx'),
            `import {
    buildIndex,
    clearBit,
    create as bvCreate,
    getBit,
    rank0,
    rank1,
    select1,
    setBit
} from "kit/bit_vector"
import {
    addBytes,
    addU64,
    clear as bfClear,
    create as bfCreate,
    hasBytes,
    hasU64
} from "kit/bloom_filter"
import {
    componentSize,
    connected,
    create as dsCreate,
    find,
    groups,
    unite
} from "kit/disjoint_set"
import {
    clear as smClear,
    create as smCreate,
    get as smGet,
    has as smHas,
    iterEntries as smIter,
    remove as smRemove,
    set as smSet
} from "kit/sparse_map"
import {
    add as ssAdd,
    clear as ssClear,
    create as ssCreate,
    has as ssHas,
    iter as ssIter,
    popQueued,
    remove as ssRemove
} from "kit/sparse_set"

import type { SparseMap } from "kit/sparse_map"

import type {
    BitVectorReport,
    BloomFilterReport,
    DisjointSetReport,
    Order,
    SparseMapReport,
    SparseSetReport
} from "./model"

export type Domain3Report = {
    disjoint_set: DisjointSetReport,
    sparse_set: SparseSetReport,
    sparse_map: SparseMapReport,
    bit_vector: BitVectorReport,
    bloom_filter: BloomFilterReport
}

export type Input = void

export type Output = Domain3Report

export default function checkDomain3(): Output {
    return {
        disjoint_set: testDisjointSet(),
        sparse_set: testSparseSet(),
        sparse_map: testSparseMap(),
        bit_vector: testBitVector(),
        bloom_filter: testBloomFilter()
    }
}

function testDisjointSet(): DisjointSetReport {
    const ds = dsCreate(6)
    const u1 = unite(mut ds, 0, 1)
    const u2 = unite(mut ds, 1, 2)
    const u3 = unite(mut ds, 0, 2)
    const u4 = unite(mut ds, 3, 4)
    const conn02 = connected(mut ds, 0, 2)
    const conn03 = connected(mut ds, 0, 3)
    const sz0 = componentSize(mut ds, 0)
    const sz3 = componentSize(mut ds, 3)
    const sz5 = componentSize(mut ds, 5)
    const sizes = [sz0, sz3, sz5]
    const r0 = find(mut ds, 0)
    const r2 = find(mut ds, 2)
    const same_root = r0 == r2
    const grps = groups(mut ds)

    return {
        unites: [u1, u2, u3, u4],
        conn02,
        conn03,
        sizes,
        same_root,
        groups: grps
    }
}

function testSparseSet(): SparseSetReport {
    const ss = ssCreate(16)
    const a1 = ssAdd(mut ss, 3)
    const a2 = ssAdd(mut ss, 7)
    const a3 = ssAdd(mut ss, 11)
    const dup = ssAdd(mut ss, 7)
    const oob = ssAdd(mut ss, 16)
    const has7 = ssHas(ss, 7)
    const q1 = popQueued(mut ss).or_zero
    const rem7 = ssRemove(mut ss, 7)
    const has7_after = ssHas(ss, 7)
    const q2 = popQueued(mut ss).or_zero
    const q3_null = popQueued(mut ss).is_null
    const items = ssIter(ss).collect()

    ssClear(mut ss)

    const count_after_clear = ss.count
    const has3_after_clear = ssHas(ss, 3)
    const re_add = ssAdd(mut ss, 5)
    const after_clear_items = ssIter(ss).collect()
    const q_after_clear = popQueued(mut ss).or_zero

    return {
        adds: [a1, a2, a3, dup, oob],
        has7,
        q1,
        rem7,
        has7_after,
        q2,
        q3_null,
        items,
        count_after_clear,
        has3_after_clear: !re_add || has3_after_clear,
        after_clear_items,
        q_after_clear
    }
}

function testSparseMap(): SparseMapReport {
    const sm: SparseMap<u64> = smCreate(16)
    const s1 = smSet(mut sm, 2, 200)
    const s2 = smSet(mut sm, 5, 500)
    const s3 = smSet(mut sm, 9, 900)
    const s4 = smSet(mut sm, 5, 555)
    const oob = smSet(mut sm, 16, 1)
    const has5 = smHas(sm, 5)
    const get5 = smGet(sm, 5).or_zero
    const rem5 = smRemove(mut sm, 5).or_zero
    const has5_after = smHas(sm, 5)
    const keys = smIter(sm).map(p => p.value).collect()
    const vals = smIter(sm).map(p => p.part).collect()

    smClear(mut sm)

    const count_after_clear = sm.count
    const get2_null = smGet(sm, 2).is_null

    const osm: SparseMap<Order> = smCreate(8)
    const os1 = smSet(mut osm, 1, { id: 1, tag: "p", amount: 10 })
    const os2 = smSet(mut osm, 4, { id: 4, tag: "q", amount: 20 })
    const os3 = smSet(mut osm, 7, { id: 7, tag: "r", amount: 30 })
    const orem = smRemove(mut osm, 1)
    const ord_ok = (
        - !os1
        - and !os2
        - and !os3
        - and orem.is_not_null
    )

    const ord_tags = smIter(osm).map(p => p.part.tag).collect()

    return {
        sets: [s1, s2, s3, s4, oob],
        has5,
        get5,
        rem5,
        has5_after,
        keys,
        vals,
        count_after_clear,
        get2_null: get2_null && ord_ok,
        ord_tags
    }
}

function testBitVector(): BitVectorReport {
    const bv = bvCreate(600)

    setBit(mut bv, 0)
    setBit(mut bv, 5)
    setBit(mut bv, 63)
    setBit(mut bv, 64)
    setBit(mut bv, 511)
    setBit(mut bv, 512)
    setBit(mut bv, 599)
    clearBit(mut bv, 5)
    buildIndex(mut bv)

    const bits = [getBit(bv, 0), getBit(bv, 5), getBit(bv, 599)]
    const rank1s = [rank1(bv, 64), rank1(bv, 512), rank1(bv, 600)]
    const rank0s = [rank0(bv, 64), rank0(bv, 600)]
    const sels = [
        select1(bv, 0).or_zero,
        select1(bv, 2).or_zero,
        select1(bv, 4).or_zero,
        select1(bv, 5).or_zero
    ]

    const sel_oob_null = select1(bv, 6).is_null

    return { bits, rank1s, rank0s, sels, sel_oob_null }
}

function testBloomFilter(): BloomFilterReport {
    const bf = loop({ i: 0, filter: bfCreate(64, 7) }, {
        while: s => s.i < 128,
        next: s => {
            addU64(mut s.filter, (s.i * 17) + 3)
            s.i += 1
        },
        return: s => s.filter
    })

    const u64_fn = loop({ i: 0, misses: 0 }, {
        while: s => s.i < 128,
        next: s => {
            if (!hasU64(bf, (s.i * 17) + 3)) {
                s.misses += 1
            }

            s.i += 1
        },
        return: s => s.misses
    })

    addBytes(mut bf, "alpha")
    addBytes(mut bf, "beta")
    addBytes(mut bf, "gamma")
    addBytes(mut bf, "delta")

    const miss_a: u64 = !hasBytes(bf, "alpha") ? 1 : 0
    const miss_b: u64 = !hasBytes(bf, "beta") ? 1 : 0
    const miss_c: u64 = !hasBytes(bf, "gamma") ? 1 : 0
    const miss_d: u64 = !hasBytes(bf, "delta") ? 1 : 0
    const bytes_fn = miss_a + miss_b + miss_c + miss_d

    bfClear(mut bf)

    return {
        u64_fn,
        bytes_fn,
        cleared_u64_hit: hasU64(bf, 3),
        cleared_bytes_hit: hasBytes(bf, "alpha")
    }
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.zx'),
            `import json from "std:json"
import process from "std:process"

import checkDomain1 from "./domain1"
import checkDomain3 from "./domain3"

import type { ContainersReport } from "./model"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    const d1 = checkDomain1()
    const d3 = checkDomain3()

    const report: ContainersReport = {
        circular_buffer: d1.circular_buffer,
        linked_hash_map: d1.linked_hash_map,
        top_k: d1.top_k,
        multi_map: d1.multi_map,
        multi_set: d1.multi_set,
        bi_map: d1.bi_map,
        disjoint_set: d3.disjoint_set,
        sparse_set: d3.sparse_set,
        sparse_map: d3.sparse_map,
        bit_vector: d3.bit_vector,
        bloom_filter: d3.bloom_filter
    }

    process.writeStdoutText(\`\${json.encode(report)}\\n\`)
}
`,
            'utf8'
        )

        const fmtMain = runCmd(
            zxcBin,
            ['format', '--write', 'model.zx', 'domain1.zx', 'domain3.zx', 'main.zx'],
            tempRoot
        )
        assert.equal(fmtMain.ok, true, `zxc format failed:\n${fmtMain.stdout}\n${fmtMain.stderr}`)

        const chk = runCmd(zxcBin, ['check', 'main.rx', '--project', 'pkg.yaml'], tempRoot)
        assert.equal(chk.ok, true, `zxc check failed:\n${chk.stdout}\n${chk.stderr}`)

        const appBin = join(tempRoot, 'containers_app')
        const bld = runCmd(
            zxcBin,
            ['build', 'main.rx', '--project', 'pkg.yaml', '--mode', 'app', '--out', appBin],
            tempRoot
        )
        assert.equal(bld.ok, true, `zxc build failed:\n${bld.stdout}\n${bld.stderr}`)

        const run = runCmd(appBin, [], tempRoot)
        assert.equal(run.ok, true, `containers_app failed:\n${run.stdout}\n${run.stderr}`)

        const firstLine = run.stdout.trim().split(/\r?\n/)[0]
        const actual = JSON.parse(firstLine)
        assert.deepEqual(actual, {
            circular_buffer: {
                no_evict: true,
                evicted: [10, 20],
                oldest: 30,
                newest: 50,
                mid: 40,
                oob_null: true,
                items: [30, 40, 50],
                pf: 30,
                count_after_pop: 2,
                count_after_clear: 0,
                pop_empty_null: true,
                ord_evicted_tag: 'a',
                ord_tags: ['b', 'c']
            },
            linked_hash_map: {
                inserts_null: true,
                updated_old: 200,
                has20: true,
                get20: 250,
                del20: 250,
                old_pair: [10, 100],
                new_pair: [40, 400],
                rem_keys: [30],
                rem_vals: [300],
                count: 1,
                ord_tags: ['a2', 'b', 'c'],
                ord_old_key: 'k1',
                ord_new_tag: 'c'
            },
            top_k: {
                offers: [true, true, true, true, false, true],
                min_score: 30,
                min_val: 302,
                scores: [50, 30, 30],
                vals: [501, 301, 302],
                ord_tags: ['t1', 't2']
            },
            multi_map: {
                c1: 3,
                has2: true,
                has9: false,
                vals1: [10, 20, 40],
                removed: 3,
                c1_after: 0,
                vals3: [50, 60],
                total: 3,
                ord_a_tags: ['x', 'y'],
                ord_rem: 2
            },
            multi_set: {
                a_counts: [3, 5, 2, 3, 0],
                b_counts: [4, 2],
                union_vals: [3, 4, 2],
                inter_vals: [0, 3, 0],
                diff_vals: [3, 0, 0],
                totals: [9, 3, 3],
                str_apple: 1,
                str_total: 2
            },
            bi_map: {
                old_r_null: true,
                old_l_null: true,
                l1: 300,
                r300: 1,
                r200: 3,
                del_l: 300,
                del_r: 3,
                sizes: [0, 0],
                str_evicted_null: true,
                str_r1: 'gamma',
                str_size: 2
            },
            disjoint_set: {
                unites: [true, true, false, true],
                conn02: true,
                conn03: false,
                sizes: [3, 2, 1],
                same_root: true,
                groups: [[0, 1, 2], [3, 4], [5]]
            },
            sparse_set: {
                adds: [true, true, true, false, false],
                has7: true,
                q1: 3,
                rem7: true,
                has7_after: false,
                q2: 11,
                q3_null: true,
                items: [3, 11],
                count_after_clear: 0,
                has3_after_clear: false,
                after_clear_items: [5],
                q_after_clear: 5
            },
            sparse_map: {
                sets: [false, false, false, true, false],
                has5: true,
                get5: 555,
                rem5: 555,
                has5_after: false,
                keys: [2, 9],
                vals: [200, 900],
                count_after_clear: 0,
                get2_null: true,
                ord_tags: ['r', 'q']
            },
            bit_vector: {
                bits: [true, false, true],
                rank1s: [2, 4, 6],
                rank0s: [62, 594],
                sels: [0, 64, 512, 599],
                sel_oob_null: true
            },
            bloom_filter: {
                u64_fn: 0,
                bytes_fn: 0,
                cleared_u64_hit: false,
                cleared_bytes_hit: false
            }
        })
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})
