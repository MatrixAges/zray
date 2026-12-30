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
    assert.ok(zxcBin, 'usage: ordered_test.ts <zxcBin> [repoRoot]')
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

test('packages/kit KIT-3 ordered, range, and matrix modules work end-to-end', () => {
    assert.ok(zxcBin, 'usage: ordered_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-kit-ordered-'))
    try {
        mkdirSync(join(tempRoot, 'pkgs'), { recursive: true })
        cpSync(join(repoRoot, 'packages', 'kit'), join(tempRoot, 'pkgs', 'kit'), { recursive: true })

        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            `name: kit_ordered_consumer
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

export type OrderedMapReport = {
    empty_ok: bool,
    put_flags_ok: bool,
    split_size: u64,
    lookup_mismatches: u64,
    order_ok: bool,
    range_count: u64,
    after_delete_size: u64,
    delete_mismatches: u64,
    reuse_ok: bool,
    ord_tags: string[],
    ord_deleted_tag: string
}

export type OrderedSetReport = {
    empty_ok: bool,
    size_after_add: u64,
    rank_mismatches: u64,
    order_ok: bool,
    range_count: u64,
    size_after_delete: u64,
    union_size: u64,
    inter_size: u64,
    diff_size: u64
}

export type SkipListReport = {
    empty_ok: bool,
    put_flags_ok: bool,
    size_after_add: u64,
    rank_mismatches: u64,
    order_ok: bool,
    range_count: u64,
    size_after_delete: u64,
    ord_tags: string[],
    ord_deleted_tag: string
}

export type FenwickReport = {
    prefix_vals: i64[],
    range_vals: i64[],
    lb_vals: u64[],
    from_total: i64,
    f64_ok: bool
}

export type SegmentTreeReport = {
    mismatches_13: u64,
    mismatches_16: u64,
    empty_ok: bool
}

export type MatrixReport = {
    basic_ok: bool,
    transpose_ok: bool,
    mul_ok: bool,
    trace_ok: bool,
    det_pivot_ok: bool,
    det_singular_ok: bool,
    slice_col_ok: bool,
    int_ok: bool
}

export type OrderedReport = {
    ordered_map: OrderedMapReport,
    ordered_set: OrderedSetReport,
    skip_list: SkipListReport,
    fenwick_tree: FenwickReport,
    segment_tree: SegmentTreeReport,
    matrix: MatrixReport
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'ordered_trees.zx'),
            `import {
    deleteKey as omDelete,
    empty as omEmpty,
    get as omGet,
    iter as omIter,
    lowerBound as omLower,
    put as omPut,
    range as omRange,
    rankOf as omRank,
    selectByRank as omSelect,
    upperBound as omUpper
} from "kit/ordered_map"
import {
    add as osAdd,
    deleteKey as osDelete,
    diffWith,
    empty as osEmpty,
    has as osHas,
    intersectWith,
    iter as osIter,
    lowerBound as osLower,
    range as osRange,
    rankOf as osRank,
    selectByRank as osSelect,
    unionWith,
    upperBound as osUpper
} from "kit/ordered_set"
import {
    deleteKey as slDelete,
    empty as slEmpty,
    get as slGet,
    iter as slIter,
    lowerBound as slLower,
    put as slPut,
    range as slRange,
    rankOf as slRank,
    selectByRank as slSelect,
    upperBound as slUpper
} from "kit/skip_list"

import type { OrderedMap } from "kit/ordered_map"
import type { SkipList } from "kit/skip_list"

import type {
    Order,
    OrderedMapReport,
    OrderedSetReport,
    SkipListReport
} from "./model"

export type TreesReport = {
    ordered_map: OrderedMapReport,
    ordered_set: OrderedSetReport,
    skip_list: SkipListReport
}

export type Input = void

export type Output = TreesReport

export default function checkOrderedTrees(): Output {
    return {
        ordered_map: testOrderedMap(),
        ordered_set: testOrderedSet(),
        skip_list: testSkipList()
    }
}

function keyFor(i: u64, stride: u64, count: u64, offset: i64): i64 {
    const raw = (i * stride) % count

    return raw.try_i64.or_zero - offset
}

function testOrderedMap(): OrderedMapReport {
    const m0: OrderedMap<u64> = omEmpty()
    const empty_items = omIter(m0).collect()
    const empty_range = omRange(m0, -10, 10).collect()
    const empty_ok = (
        - omGet(m0, 0).is_null
        - and omLower(m0, 0).is_null
        - and omUpper(m0, 0).is_null
        - and omSelect(m0, 0).is_null
        - and omRank(m0, 0).is_zero
        - and empty_items.is_empty
        - and empty_range.is_empty
    )

    const inserted = omPut(mut m0, 10, 100)
    const updated = omPut(mut m0, 10, 200)
    const del_first = omDelete(mut m0, 10)
    const put_flags_ok = !inserted && updated && del_first.or_zero == 200

    const count: u64 = 640
    const m = loop({ i: 0, m: m0 }, {
        while: s => s.i < count,
        next: s => {
            const k = keyFor(s.i, 257, count, 320)
            const v = (k + 1000).try_u64.or_zero * 7

            const put_ok = omPut(mut s.m, k, v)
            s.i += 1
        },
        return: s => s.m
    })

    const items = omIter(m).collect()
    const order_ok = isPairsSorted(items) && items.length == count
    const lookup_mismatches = loop({ i: 0, bad: 0 }, {
        while: s => s.i < count,
        next: s => {
            const k = s.i.try_i64.or_zero - 320
            const want = (k + 1000).try_u64.or_zero * 7
            const got = omGet(m, k)
            const lb = omLower(m, k)
            const ub = omUpper(m, k)
            const sel = omSelect(m, s.i)
            const rk = omRank(m, k)

            if (got.is_null || got != want) {
                s.bad += 1
            }

            const lb_ok = lb.is_not_null && lb.value == k && lb.part == want

            if (!lb_ok) {
                s.bad += 1
            }

            if (s.i + 1 < count) {
                if (ub.is_null || ub.value != k + 1) {
                    s.bad += 1
                }
            } else if (ub.is_not_null) {
                s.bad += 1
            }

            const sel_ok = sel.is_not_null && sel.value == k && sel.part == want

            if (!sel_ok) {
                s.bad += 1
            }

            if (rk != s.i) {
                s.bad += 1
            }

            s.i += 1
        },
        return: s => s.bad
    })

    const range_items = omRange(m, -50, 49).collect()
    const range_count = range_items.length

    const del_count: u64 = 560
    const m_after = loop({ i: 0, m }, {
        while: s => s.i < del_count,
        next: s => {
            const k = s.i.try_i64.or_zero - 320

            const del_res = omDelete(mut s.m, k)
            s.i += 1
        },
        return: s => s.m
    })

    const rem_items = omIter(m_after).collect()
    const delete_mismatches = loop({ i: 0, bad: 0 }, {
        while: s => s.i < count,
        next: s => {
            const k = s.i.try_i64.or_zero - 320
            const g = omGet(m_after, k)

            if (s.i < del_count) {
                if (g.is_not_null) {
                    s.bad += 1
                }
            } else if (g.is_null) {
                s.bad += 1
            }

            s.i += 1
        },
        return: s => s.bad
    })

    const after_delete_size = m_after.size
    const rem_ok = isPairsSorted(rem_items) && rem_items.length == count - del_count

    const m_reused = loop({ i: 0, m: m_after }, {
        while: s => s.i < 200,
        next: s => {
            const k = s.i.try_i64.or_zero - 100

            const put_ok = omPut(mut s.m, k, s.i + 999)
            s.i += 1
        },
        return: s => s.m
    })

    const reuse_ok = (
        - rem_ok
        - and m_reused.size == 280
        - and omGet(m_reused, -100).or_zero == 999
        - and omGet(m_reused, 99).or_zero == 1198
    )

    const om: OrderedMap<Order> = omEmpty()

    const om_p1 = omPut(mut om, 20, { id: 2, tag: "b", amount: 20 })
    const om_p2 = omPut(mut om, -5, { id: 1, tag: "a", amount: 5 })
    const om_p3 = omPut(mut om, 50, { id: 3, tag: "c", amount: 50 })

    const ord_del = omDelete(mut om, 20)
    const ord_tags = omIter(om).map(p => p.part.tag).collect()

    return {
        empty_ok,
        put_flags_ok,
        split_size: count,
        lookup_mismatches,
        order_ok,
        range_count,
        after_delete_size,
        delete_mismatches,
        reuse_ok,
        ord_tags,
        ord_deleted_tag: ord_del.is_not_null ? ord_del.tag : ""
    }
}

function testOrderedSet(): OrderedSetReport {
    const s0 = osEmpty()
    const empty_items = osIter(s0).collect()
    const empty_ok = (
        - !osHas(s0, 0)
        - and osLower(s0, 0).is_null
        - and osUpper(s0, 0).is_null
        - and osSelect(s0, 0).is_null
        - and osRank(s0, 0).is_zero
        - and empty_items.is_empty
    )

    const count: u64 = 450
    const s = loop({ i: 0, s: s0 }, {
        while: st => st.i < count,
        next: st => {
            const k = keyFor(st.i, 193, count, 225)

            const add_ok = osAdd(mut st.s, k)
            st.i += 1
        },
        return: st => st.s
    })

    const size_after_add = s.size
    const items = osIter(s).collect()
    const order_ok = isKeysSorted(items) && items.length == count
    const rank_mismatches = loop({ i: 0, bad: 0 }, {
        while: st => st.i < count,
        next: st => {
            const k = st.i.try_i64.or_zero - 225
            const lb = osLower(s, k)
            const ub = osUpper(s, k)
            const sel = osSelect(s, st.i)
            const rk = osRank(s, k)

            const has_lb_ok = osHas(s, k) && lb.is_not_null && lb == k

            if (!has_lb_ok) {
                st.bad += 1
            }

            if (st.i + 1 < count) {
                if (ub.is_null || ub != k + 1) {
                    st.bad += 1
                }
            } else if (ub.is_not_null) {
                st.bad += 1
            }

            const sel_rk_ok = sel.is_not_null && sel == k && rk == st.i

            if (!sel_rk_ok) {
                st.bad += 1
            }

            st.i += 1
        },
        return: st => st.bad
    })

    const range_count = osRange(s, -25, 24).collect().length
    const s_after = loop({ i: 0, s }, {
        while: st => st.i < 350,
        next: st => {
            const del_ok = osDelete(mut st.s, st.i.try_i64.or_zero - 225)
            st.i += 1
        },
        return: st => st.s
    })

    const a = osEmpty()
    const b = osEmpty()

    const os_a1 = osAdd(mut a, -2)
    const os_a2 = osAdd(mut a, 1)
    const os_a3 = osAdd(mut a, 3)
    const os_a4 = osAdd(mut a, 5)
    const os_b1 = osAdd(mut b, 1)
    const os_b2 = osAdd(mut b, 3)
    const os_b3 = osAdd(mut b, 4)

    return {
        empty_ok,
        size_after_add,
        rank_mismatches,
        order_ok,
        range_count,
        size_after_delete: s_after.size,
        union_size: unionWith(a, b).size,
        inter_size: intersectWith(a, b).size,
        diff_size: diffWith(a, b).size
    }
}

function testSkipList(): SkipListReport {
    const sl0: SkipList<u64> = slEmpty()
    const empty_items = slIter(sl0).collect()
    const empty_ok = (
        - slGet(sl0, 0).is_null
        - and slLower(sl0, 0).is_null
        - and slUpper(sl0, 0).is_null
        - and slSelect(sl0, 0).is_null
        - and slRank(sl0, 0).is_zero
        - and empty_items.is_empty
    )

    const inserted = slPut(mut sl0, 7, 70)
    const updated = slPut(mut sl0, 7, 77)
    const deleted = slDelete(mut sl0, 7)
    const put_flags_ok = !inserted && updated && deleted.or_zero == 77

    const count: u64 = 450
    const sl = loop({ i: 0, sl: sl0 }, {
        while: s => s.i < count,
        next: s => {
            const k = keyFor(s.i, 193, count, 225)
            const v = (k + 1000).try_u64.or_zero * 3

            const put_ok = slPut(mut s.sl, k, v)
            s.i += 1
        },
        return: s => s.sl
    })

    const size_after_add = sl.size
    const items = slIter(sl).collect()
    const order_ok = isPairsSorted(items) && items.length == count
    const rank_mismatches = loop({ i: 0, bad: 0 }, {
        while: s => s.i < count,
        next: s => {
            const k = s.i.try_i64.or_zero - 225
            const want = (k + 1000).try_u64.or_zero * 3
            const got = slGet(sl, k)
            const lb = slLower(sl, k)
            const ub = slUpper(sl, k)
            const sel = slSelect(sl, s.i)
            const rk = slRank(sl, k)

            if (got.is_null || got != want) {
                s.bad += 1
            }

            const lb_ok = lb.is_not_null && lb.value == k && lb.part == want

            if (!lb_ok) {
                s.bad += 1
            }

            if (s.i + 1 < count) {
                if (ub.is_null || ub.value != k + 1) {
                    s.bad += 1
                }
            } else if (ub.is_not_null) {
                s.bad += 1
            }

            const sel_ok = sel.is_not_null && sel.value == k && sel.part == want

            if (!sel_ok) {
                s.bad += 1
            }

            if (rk != s.i) {
                s.bad += 1
            }

            s.i += 1
        },
        return: s => s.bad
    })

    const range_count = slRange(sl, -30, 29).collect().length
    const sl_after = loop({ i: 0, sl }, {
        while: s => s.i < 350,
        next: s => {
            const del_res = slDelete(mut s.sl, s.i.try_i64.or_zero - 225)
            s.i += 1
        },
        return: s => s.sl
    })

    const osl: SkipList<Order> = slEmpty()

    const sl_p1 = slPut(mut osl, 15, { id: 2, tag: "m", amount: 15 })
    const sl_p2 = slPut(mut osl, -3, { id: 1, tag: "l", amount: 3 })
    const sl_p3 = slPut(mut osl, 42, { id: 3, tag: "r", amount: 42 })

    const ord_del = slDelete(mut osl, 15)
    const ord_tags = slIter(osl).map(p => p.part.tag).collect()

    return {
        empty_ok,
        put_flags_ok,
        size_after_add,
        rank_mismatches,
        order_ok,
        range_count,
        size_after_delete: sl_after.size,
        ord_tags,
        ord_deleted_tag: ord_del.is_not_null ? ord_del.tag : ""
    }
}

function isPairsSorted(items: [i64, u64][]): bool {
    return loop({ i: 1, ok: true }, {
        while: s => s.i < items.length && s.ok,
        next: s => {
            if (items[s.i - 1].value >= items[s.i].value) {
                s.ok = false
            }

            s.i += 1
        },
        return: s => s.ok
    })
}

function isKeysSorted(items: i64[]): bool {
    return loop({ i: 1, ok: true }, {
        while: s => s.i < items.length && s.ok,
        next: s => {
            if (items[s.i - 1] >= items[s.i]) {
                s.ok = false
            }

            s.i += 1
        },
        return: s => s.ok
    })
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'range_matrix.zx'),
            `import {
    add as fwAdd,
    addF64,
    create as fwCreate,
    createF64,
    fromValues as fwFromValues,
    fromValuesF64,
    lowerBound as fwLowerBound,
    prefixSum,
    prefixSumF64,
    rangeSum as fwRangeSum,
    rangeSumF64,
    set as fwSet
} from "kit/fenwick_tree"
import {
    add as mAdd,
    colCopy,
    create as mCreate,
    createInt,
    determinant,
    fromData,
    get as mGet,
    getInt,
    identity,
    mul,
    mulInt,
    rowSlice,
    scale,
    set as mSet,
    setInt,
    sub,
    trace,
    transpose,
    transposeInt
} from "kit/matrix"
import {
    fromValues as stFromValues,
    pointSet,
    rangeAdd,
    rangeMax,
    rangeMin,
    rangeQuery,
    rangeSet,
    rangeSum as stRangeSum
} from "kit/segment_tree"

import type { FenwickReport, MatrixReport, SegmentTreeReport } from "./model"

export type RangeMatrixReport = {
    fenwick_tree: FenwickReport,
    segment_tree: SegmentTreeReport,
    matrix: MatrixReport
}

export type Input = void

export type Output = RangeMatrixReport

export default function checkRangeMatrix(): Output {
    return {
        fenwick_tree: testFenwick(),
        segment_tree: testSegmentTree(),
        matrix: testMatrix()
    }
}

function approxEq(a: f64, b: f64): bool {
    return (a - b).abs < 0.000001
}

function testFenwick(): FenwickReport {
    const ft = fwCreate(8)

    fwAdd(mut ft, 0, 5)
    fwAdd(mut ft, 1, 3)
    fwAdd(mut ft, 2, 7)
    fwAdd(mut ft, 3, 2)
    fwAdd(mut ft, 4, 6)
    fwSet(mut ft, 1, 4)

    const prefix_vals = [
        prefixSum(ft, 0),
        prefixSum(ft, 1),
        prefixSum(ft, 3),
        prefixSum(ft, 8)
    ]

    const range_vals = [
        fwRangeSum(ft, 1, 3),
        fwRangeSum(ft, 2, 4),
        fwRangeSum(ft, 5, 2),
        fwRangeSum(ft, 9, 10)
    ]

    const lb_vals = [
        fwLowerBound(ft, 0),
        fwLowerBound(ft, 5),
        fwLowerBound(ft, 6),
        fwLowerBound(ft, 16),
        fwLowerBound(ft, 100)
    ]

    const ft2 = fwFromValues([1, 2, 3, 4, 5])
    const from_total = prefixSum(ft2, 5)

    const ff = createF64(4)

    addF64(mut ff, 0, 1.5)
    addF64(mut ff, 2, 2.25)

    const ff2 = fromValuesF64([0.5, 1.5, 2.0])
    const f64_ok = (
        - approxEq(prefixSumF64(ff, 3), 3.75)
        - and approxEq(rangeSumF64(ff, 1, 2), 2.25)
        - and approxEq(prefixSumF64(ff2, 3), 4.0)
    )

    return {
        prefix_vals,
        range_vals,
        lb_vals,
        from_total,
        f64_ok
    }
}

function lcgNext(x: u64): u64 {
    return (x *% 6364136223846793005) +% 1442695040888963407
}

function diffSegmentTree(len: u64, seed0: u64): u64 {
    const vals0: i64[] = Array.withCapacity(len)
    const init: i64[] = loop({ i: 0, vals: vals0 }, {
        while: s => s.i < len,
        next: s => {
            const v: i64 = s.i.try_i64.or_zero - 6

            s.vals = s.vals.appendAssumeCapacity(v)
            s.i += 1
        },
        return: s => s.vals
    })

    const ref0 = copy(init)
    const st0 = stFromValues(init)

    return loop({
        step: 0,
        seed: seed0,
        bad: 0,
        ref: ref0,
        st: st0
    }, {
        while: s => s.step < 50,
        next: s => {
            const r = lcgNext(s.seed)
            const a = (r >> 8) % len
            const b = (r >> 20) % len
            const lo = a < b ? a : b
            const hi = a < b ? b : a
            const val: i64 = ((r >> 32) & 63).try_i64.or_zero - 32
            const op = (r >> 4) & 7

            if (op.is_zero || op == 1) {
                rangeAdd(mut s.st, lo, hi, val)

                s.ref = loop({ k: lo, arr: s.ref }, {
                    while: t => t.k <= hi,
                    next: t => {
                        t.arr[t.k] += val
                        t.k += 1
                    },
                    return: t => t.arr
                })
            } else if (op == 2 || op == 3) {
                rangeSet(mut s.st, lo, hi, val)

                s.ref = loop({ k: lo, arr: s.ref }, {
                    while: t => t.k <= hi,
                    next: t => {
                        t.arr[t.k] = val
                        t.k += 1
                    },
                    return: t => t.arr
                })
            } else if (op == 4) {
                pointSet(mut s.st, lo, val)
                s.ref[lo] = val
            } else {
                const want = bruteQuery(s.ref, lo, hi)
                const got = rangeQuery(mut s.st, lo, hi)
                const got_sum = stRangeSum(mut s.st, lo, hi)
                const got_min = rangeMin(mut s.st, lo, hi)
                const got_max = rangeMax(mut s.st, lo, hi)
                const sum_bad = got.sum != want.sum || got_sum != want.sum
                const ext_bad = (
                    - got.min_val != want.min_val
                    - or got.max_val != want.max_val
                    - or got_min != want.min_val
                    - or got_max != want.max_val
                )

                if (sum_bad || ext_bad) {
                    s.bad += 1
                }
            }

            s.seed = r
            s.step += 1
        },
        return: s => s.bad
    })
}

function bruteQuery(arr: i64[], lo: u64, hi: u64): { sum: i64, min_val: i64, max_val: i64 } {
    return loop({
        k: lo + 1,
        sum: arr[lo],
        min_val: arr[lo],
        max_val: arr[lo]
    }, {
        while: s => s.k <= hi,
        next: s => {
            const v = arr[s.k]

            s.sum += v

            if (v < s.min_val) {
                s.min_val = v
            }

            if (v > s.max_val) {
                s.max_val = v
            }

            s.k += 1
        },
        return: s => ({ sum: s.sum, min_val: s.min_val, max_val: s.max_val })
    })
}

function testSegmentTree(): SegmentTreeReport {
    const mismatches_13 = diffSegmentTree(13, 0x123456789abcdef1)
    const mismatches_16 = diffSegmentTree(16, 0xfedcba9876543211)
    const st = stFromValues([-3, 4, -1, 7])
    const empty_q = rangeQuery(mut st, 3, 1)
    const oob_sum = stRangeSum(mut st, 10, 12)
    const empty_ok = empty_q.sum.is_zero && oob_sum.is_zero

    return {
        mismatches_13,
        mismatches_16,
        empty_ok
    }
}

function testMatrix(): MatrixReport {
    const a = mCreate(2, 2)

    const set_s0 = mSet(mut a, 0, 0, 1.0)
    const set_s1 = mSet(mut a, 0, 1, 2.0)
    const set_s2 = mSet(mut a, 1, 0, 3.0)
    const set_s3 = mSet(mut a, 1, 1, 4.0)

    const b = fromData(2, 2, [5.0, 6.0, 7.0, 8.0])
    const id2 = identity(2)
    const summed = mAdd(a, b)
    const diffed = sub(b, a)
    const scaled = scale(a, 2.0)
    const basic_ok = (
        - approxEq(mGet(summed, 0, 0).or_zero, 6.0)
        - and approxEq(mGet(summed, 1, 1).or_zero, 12.0)
        - and approxEq(mGet(diffed, 0, 1).or_zero, 4.0)
        - and approxEq(mGet(scaled, 1, 0).or_zero, 6.0)
        - and approxEq(mGet(id2, 0, 0).or_zero, 1.0)
        - and approxEq(mGet(id2, 0, 1).or_zero, 0.0)
    )

    const rows: u64 = 40
    const cols: u64 = 36
    const out0: f64[] = Array.withCapacity(rows * cols)
    const rect_data: f64[] = loop({ idx: 0, out: out0 }, {
        while: s => s.idx < rows * cols,
        next: s => {
            const r = s.idx / cols
            const c = s.idx % cols
            const v = (r * 3 + c).to_f64

            s.out = s.out.appendAssumeCapacity(v)
            s.idx += 1
        },
        return: s => s.out
    })

    const rect = fromData(rows, cols, rect_data)
    const rect_t = transpose(rect)
    const t_5_10 = approxEq(mGet(rect_t, 5, 10).or_zero, mGet(rect, 10, 5).or_zero)
    const t_35_39 = approxEq(mGet(rect_t, 35, 39).or_zero, mGet(rect, 39, 35).or_zero)
    const transpose_ok = (
        - rect_t.rows == cols
        - and rect_t.cols == rows
        - and t_5_10
        - and t_35_39
    )

    const prod = mul(rect, rect_t)
    const want_00 = loop({ c: 0, acc: 0.0 }, {
        while: s => s.c < cols,
        next: s => {
            const x = mGet(rect, 0, s.c).or_zero

            s.acc += x * x
            s.c += 1
        },
        return: s => s.acc
    })

    const want_39_1 = loop({ c: 0, acc: 0.0 }, {
        while: s => s.c < cols,
        next: s => {
            s.acc += mGet(rect, 39, s.c).or_zero * mGet(rect, 1, s.c).or_zero
            s.c += 1
        },
        return: s => s.acc
    })

    const mul_ok = (
        - prod.rows == rows
        - and prod.cols == rows
        - and approxEq(mGet(prod, 0, 0).or_zero, want_00)
        - and approxEq(mGet(prod, 39, 1).or_zero, want_39_1)
    )

    const trace_ok = approxEq(trace(summed), 18.0)

    const pivot_m = fromData(3, 3, [
        0.0, 2.0, 1.0,
        1.0, -2.0, -3.0,
        -1.0, 1.0, 2.0
    ])

    const singular_m = fromData(3, 3, [
        1.0, 2.0, 3.0,
        4.0, 5.0, 6.0,
        7.0, 8.0, 9.0
    ])

    const det_pivot_ok = approxEq(determinant(pivot_m), 1.0)
    const det_singular_ok = approxEq(determinant(singular_m), 0.0)

    const r1 = rowSlice(b, 1)
    const c1 = colCopy(b, 1)
    const slice_col_ok = (
        - r1.length == 2
        - and c1.length == 2
        - and approxEq(r1[0], 7.0)
        - and approxEq(r1[1], 8.0)
        - and approxEq(c1[0], 6.0)
        - and approxEq(c1[1], 8.0)
    )

    const ia = createInt(2, 3)

    const set_i0 = setInt(mut ia, 0, 0, 1)
    const set_i1 = setInt(mut ia, 0, 1, -2)
    const set_i2 = setInt(mut ia, 0, 2, 3)
    const set_i3 = setInt(mut ia, 1, 0, 4)
    const set_i4 = setInt(mut ia, 1, 1, 0)
    const set_i5 = setInt(mut ia, 1, 2, -1)

    const iat = transposeInt(ia)
    const ip = mulInt(ia, iat)
    const int_ok = (
        - iat.rows == 3
        - and iat.cols == 2
        - and getInt(ip, 0, 0) == 14
        - and getInt(ip, 0, 1) == 1
        - and getInt(ip, 1, 0) == 1
        - and getInt(ip, 1, 1) == 17
    )

    return {
        basic_ok,
        transpose_ok,
        mul_ok,
        trace_ok,
        det_pivot_ok,
        det_singular_ok,
        slice_col_ok,
        int_ok
    }
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.zx'),
            `import json from "std:json"
import process from "std:process"

import checkOrderedTrees from "./ordered_trees"
import checkRangeMatrix from "./range_matrix"

import type { OrderedReport } from "./model"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    const trees = checkOrderedTrees()
    const rm = checkRangeMatrix()

    const report: OrderedReport = {
        ordered_map: trees.ordered_map,
        ordered_set: trees.ordered_set,
        skip_list: trees.skip_list,
        fenwick_tree: rm.fenwick_tree,
        segment_tree: rm.segment_tree,
        matrix: rm.matrix
    }

    process.writeStdoutText(\`\${json.encode(report)}\\n\`)
}
`,
            'utf8'
        )

        const fmtMain = runCmd(
            zxcBin,
            ['format', '--write', 'model.zx', 'ordered_trees.zx', 'range_matrix.zx', 'main.zx'],
            tempRoot
        )
        assert.equal(fmtMain.ok, true, `zxc format failed:\n${fmtMain.stdout}\n${fmtMain.stderr}`)

        const chk = runCmd(zxcBin, ['check', 'main.rx', '--project', 'pkg.yaml'], tempRoot)
        assert.equal(chk.ok, true, `zxc check failed:\n${chk.stdout}\n${chk.stderr}`)

        const appBin = join(tempRoot, 'ordered_app')
        const bld = runCmd(
            zxcBin,
            ['build', 'main.rx', '--project', 'pkg.yaml', '--mode', 'app', '--out', appBin],
            tempRoot
        )
        assert.equal(bld.ok, true, `zxc build failed:\n${bld.stdout}\n${bld.stderr}`)

        const run = runCmd(appBin, [], tempRoot)
        assert.equal(run.ok, true, `ordered_app failed:\n${run.stdout}\n${run.stderr}`)

        const firstLine = run.stdout.trim().split(/\r?\n/)[0]
        const actual = JSON.parse(firstLine)
        assert.deepEqual(actual, {
            ordered_map: {
                empty_ok: true,
                put_flags_ok: true,
                split_size: 640,
                lookup_mismatches: 0,
                order_ok: true,
                range_count: 100,
                after_delete_size: 80,
                delete_mismatches: 0,
                reuse_ok: true,
                ord_tags: ['a', 'c'],
                ord_deleted_tag: 'b'
            },
            ordered_set: {
                empty_ok: true,
                size_after_add: 450,
                rank_mismatches: 0,
                order_ok: true,
                range_count: 50,
                size_after_delete: 100,
                union_size: 5,
                inter_size: 2,
                diff_size: 2
            },
            skip_list: {
                empty_ok: true,
                put_flags_ok: true,
                size_after_add: 450,
                rank_mismatches: 0,
                order_ok: true,
                range_count: 60,
                size_after_delete: 100,
                ord_tags: ['l', 'r'],
                ord_deleted_tag: 'm'
            },
            fenwick_tree: {
                prefix_vals: [0, 5, 16, 24],
                range_vals: [13, 15, 0, 0],
                lb_vals: [0, 0, 1, 2, 8],
                from_total: 15,
                f64_ok: true
            },
            segment_tree: {
                mismatches_13: 0,
                mismatches_16: 0,
                empty_ok: true
            },
            matrix: {
                basic_ok: true,
                transpose_ok: true,
                mul_ok: true,
                trace_ok: true,
                det_pivot_ok: true,
                det_singular_ok: true,
                slice_col_ok: true,
                int_ok: true
            }
        })
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})
