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
    assert.ok(zxcBin, 'usage: persistent_test.ts <zxcBin> [repoRoot]')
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

test('packages/kit persistent collections and history achieve zero-leak plateau', () => {
    assert.ok(zxcBin, 'usage: persistent_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-kit-persistent-'))
    try {
        mkdirSync(join(tempRoot, 'pkgs'), { recursive: true })
        cpSync(join(repoRoot, 'packages', 'kit'), join(tempRoot, 'pkgs', 'kit'), { recursive: true })

        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            `name: kit_persistent_consumer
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
            `export type MapReport = {
    immut_ok: bool,
    retain_ok: bool,
    batch_drag_ok: bool,
    live_nodes: u64
}

export type SetReport = {
    immut_ok: bool,
    batch_ok: bool,
    live_nodes: u64
}

export type VecReport = {
    immut_ok: bool,
    batch_ok: bool,
    live_branches: u64,
    live_leaves: u64
}

export type StackReport = {
    fork_ok: bool,
    live_nodes: u64
}

export type HistoryReport = {
    nav_ok: bool,
    plateau_ok: bool,
    vec_live_branches: u64,
    vec_live_leaves: u64,
    map_live_nodes: u64
}

export type PersistentReport = {
    persistent_map: MapReport,
    persistent_set: SetReport,
    persistent_vec: VecReport,
    persistent_stack: StackReport,
    history: HistoryReport
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'map_set_test.zx'),
            `import {
    beginBatch as mapBeginBatch,
    commitBatch as mapCommitBatch,
    createPool as createMapPool,
    deleteKey as mapDeleteKey,
    deleteMut as mapDeleteMut,
    get as mapGet,
    has as mapHas,
    releaseSnap as mapReleaseSnap,
    retainSnap as mapRetainSnap,
    set as mapSet,
    setMut as mapSetMut
} from "kit/persistent_map"
import {
    add as setAdd,
    addMut as setAddMut,
    beginBatch as setBeginBatch,
    commitBatch as setCommitBatch,
    createPool as createSetPool,
    deleteKey as setDeleteKey,
    deleteMut as setDeleteMut,
    has as setHas,
    releaseSnap as setReleaseSnap
} from "kit/persistent_set"

import type { HamtPool } from "kit/persistent_map"
import type { HamtSetPool } from "kit/persistent_set"

import type { MapReport, SetReport } from "./model"

export type Input = void

export type Output = { map: MapReport, set: SetReport }

export default function checkMapSet(): Output {
    return { map: checkMap(), set: checkSet() }
}

function checkMap(): MapReport {
    const pool0: HamtPool<u64, u64> = createMapPool()
    const empty = copy(pool0.empty_snap)
    const s1 = mapSet(mut pool0, empty, 10, 100)
    const s2 = mapSet(mut pool0, s1, 10, 200)
    const s3 = mapDeleteKey(mut pool0, s2, 10)
    const v1 = mapGet(pool0, s1, 10)
    const v2 = mapGet(pool0, s2, 10)
    const immut_ok = (
        - v1.is_not_null
        - and v1 == 100
        - and v2.is_not_null
        - and v2 == 200
        - and !mapHas(pool0, s3, 10)
        - and s1.size == 1
        - and s3.size.is_zero
    )

    mapRetainSnap(mut pool0, s1)
    mapReleaseSnap(mut pool0, s1)

    const vr = mapGet(pool0, s1, 10)
    const retain_ok = mapHas(pool0, s1, 10) && vr.is_not_null && vr == 100

    const base_batch = mapBeginBatch(mut pool0, empty)
    const base_loop = loop({ p: pool0, b: base_batch, i: 0 }, {
        while: st => st.i < 500,
        next: st => {
            mapSetMut(mut st.p, mut st.b, st.i, st.i * 10)
            st.i += 1
        },
        return: st => ({ p: st.p, b: st.b })
    })

    mut p_after = base_loop.p
    const base_snap = mapCommitBatch(mut p_after, base_loop.b)
    const drag_batch = mapBeginBatch(mut p_after, base_snap)
    const drag_loop = loop({ p: p_after, b: drag_batch, i: 0, dels: 0 }, {
        while: st => st.i < 500,
        next: st => {
            if (st.i.is_even) {
                mapSetMut(mut st.p, mut st.b, st.i, (st.i * 100) + 1)
            } else {
                const deleted = mapDeleteMut(mut st.p, mut st.b, st.i)

                if (deleted) {
                    st.dels += 1
                }
            }

            st.i += 1
        },
        return: st => ({ p: st.p, b: st.b, dels: st.dels })
    })

    mut p_end = drag_loop.p
    const drag_snap = mapCommitBatch(mut p_end, drag_loop.b)

    const batch_drag_ok = loop({ i: 0, ok: drag_loop.dels == 250 && drag_snap.size == 250 }, {
        while: st => st.i < 500 && st.ok,
        next: st => {
            const bv = mapGet(p_end, base_snap, st.i)
            const dv = mapGet(p_end, drag_snap, st.i)

            if (bv.is_null || bv != st.i * 10) {
                st.ok = false
            }

            if (st.i.is_even) {
                if (dv.is_null || dv != (st.i * 100) + 1) {
                    st.ok = false
                }
            } else if (dv.is_not_null) {
                st.ok = false
            }

            st.i += 1
        },
        return: st => st.ok
    })

    mapReleaseSnap(mut p_end, drag_snap)
    mapReleaseSnap(mut p_end, base_snap)
    mapReleaseSnap(mut p_end, s3)
    mapReleaseSnap(mut p_end, s2)
    mapReleaseSnap(mut p_end, s1)

    return {
        immut_ok,
        retain_ok,
        batch_drag_ok,
        live_nodes: p_end.live_nodes
    }
}

function checkSet(): SetReport {
    const pool0: HamtSetPool<u64> = createSetPool()
    const empty = copy(pool0.empty_snap)
    const s1 = setAdd(mut pool0, empty, 7)
    const s2 = setAdd(mut pool0, s1, 42)
    const s3 = setDeleteKey(mut pool0, s2, 7)
    const immut_ok = (
        - setHas(pool0, s1, 7)
        - and !setHas(pool0, s1, 42)
        - and setHas(pool0, s2, 7)
        - and setHas(pool0, s2, 42)
        - and !setHas(pool0, s3, 7)
        - and setHas(pool0, s3, 42)
    )

    const b0 = setBeginBatch(mut pool0, s2)
    const res_loop = loop({ p: pool0, b: b0, i: 0, dels: 0 }, {
        while: st => st.i < 200,
        next: st => {
            setAddMut(mut st.p, mut st.b, st.i + 1000)

            if (st.i == 5) {
                const d = setDeleteMut(mut st.p, mut st.b, 42)

                if (d) {
                    st.dels += 1
                }
            }

            st.i += 1
        },
        return: st => ({ p: st.p, b: st.b, dels: st.dels })
    })

    mut p_end = res_loop.p
    const res_snap = setCommitBatch(mut p_end, res_loop.b)

    const batch_ok = (
        - res_loop.dels == 1
        - and setHas(p_end, s2, 42)
        - and !setHas(p_end, res_snap, 42)
        - and setHas(p_end, res_snap, 1000)
        - and setHas(p_end, res_snap, 1199)
        - and res_snap.size == 201
    )

    setReleaseSnap(mut p_end, res_snap)
    setReleaseSnap(mut p_end, s3)
    setReleaseSnap(mut p_end, s2)
    setReleaseSnap(mut p_end, s1)

    return {
        immut_ok,
        batch_ok,
        live_nodes: p_end.live_nodes
    }
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'vec_stack_test.zx'),
            `import {
    createPool as createStackPool,
    peek as stackPeek,
    pop as stackPop,
    push as stackPush,
    releaseSnap as stackReleaseSnap
} from "kit/persistent_stack"
import {
    beginBatch as vecBeginBatch,
    commitBatch as vecCommitBatch,
    createPool as createVecPool,
    get as vecGet,
    pop as vecPop,
    popMut as vecPopMut,
    push as vecPush,
    pushMut as vecPushMut,
    releaseSnap as vecReleaseSnap,
    set as vecSet,
    setMut as vecSetMut
} from "kit/persistent_vec"

import type { StackPool } from "kit/persistent_stack"
import type { VecTriePool } from "kit/persistent_vec"

import type { StackReport, VecReport } from "./model"

export type Input = void

export type Output = { vec: VecReport, stack: StackReport }

export default function checkVecStack(): Output {
    return { vec: checkVec(), stack: checkStack() }
}

function checkVec(): VecReport {
    const pool0: VecTriePool<u64> = createVecPool()
    const empty = copy(pool0.empty_snap)
    const b0 = vecBeginBatch(mut pool0, empty)
    const built_loop = loop({ p: pool0, b: b0, i: 0 }, {
        while: st => st.i < 1200,
        next: st => {
            vecPushMut(mut st.p, mut st.b, st.i * 3)
            st.i += 1
        },
        return: st => ({ p: st.p, b: st.b })
    })

    mut p1 = built_loop.p
    const built_snap = vecCommitBatch(mut p1, built_loop.b)
    const s_set = vecSet(mut p1, built_snap, 512, 999999)
    const s_push = vecPush(mut p1, s_set, 777777)
    const popped = vecPop(mut p1, s_push)
    const v_built = vecGet(p1, built_snap, 512)
    const v_set = vecGet(p1, s_set, 512)
    const p_val = popped.value
    const immut_ok = (
        - v_built.is_not_null
        - and v_built == 1536
        - and v_set.is_not_null
        - and v_set == 999999
        - and s_push.len == 1201
        - and popped.snap.len == 1200
        - and p_val.is_not_null
        - and p_val == 777777
    )

    const b1 = vecBeginBatch(mut p1, s_set)
    const batched_loop = loop({ p: p1, b: b1, i: 0, ok: true }, {
        while: st => st.i < 100,
        next: st => {
            vecSetMut(mut st.p, mut st.b, st.i.trunc_u32, st.i + 5000)

            vecPushMut(mut st.p, mut st.b, st.i + 9000)
            st.i += 1
        },
        return: st => ({ p: st.p, b: st.b, ok: st.ok })
    })

    mut p_end = batched_loop.p
    mut b_end = batched_loop.b
    const pv = vecPopMut(mut p_end, mut b_end)
    const batched_snap = vecCommitBatch(mut p_end, b_end)
    const v_orig = vecGet(p_end, s_set, 0)
    const v_head = vecGet(p_end, batched_snap, 0)
    const v_tail = vecGet(p_end, batched_snap, 1298)
    const batch_ok = (
        - batched_loop.ok
        - and pv.is_not_null
        - and pv == 9099
        - and batched_snap.len == 1299
        - and v_orig.is_not_null
        - and v_orig == 0
        - and v_head.is_not_null
        - and v_head == 5000
        - and v_tail.is_not_null
        - and v_tail == 9098
    )

    vecReleaseSnap(mut p_end, batched_snap)
    vecReleaseSnap(mut p_end, popped.snap)
    vecReleaseSnap(mut p_end, s_push)
    vecReleaseSnap(mut p_end, s_set)
    vecReleaseSnap(mut p_end, built_snap)

    return {
        immut_ok,
        batch_ok,
        live_branches: p_end.live_branches,
        live_leaves: p_end.live_leaves
    }
}

function checkStack(): StackReport {
    const pool0: StackPool<u64> = createStackPool()
    const empty = copy(pool0.empty_snap)

    const base_res = loop({ p: pool0, cur: empty, i: 0 }, {
        while: st => st.i < 64,
        next: st => {
            const prev = st.cur
            const next = stackPush(mut st.p, prev, st.i + 1)

            stackReleaseSnap(mut st.p, prev)
            st.cur = next
            st.i += 1
        },
        return: st => ({ p: st.p, base: st.cur })
    })

    mut pool = base_res.p
    const f1 = stackPush(mut pool, base_res.base, 111)
    const f2 = stackPush(mut pool, base_res.base, 222)
    const p1 = stackPop(mut pool, f1)
    const p2 = stackPop(mut pool, f2)
    const b_top = stackPeek(pool, base_res.base)
    const f1_top = stackPeek(pool, f1)
    const f2_top = stackPeek(pool, f2)
    const p1_top = stackPeek(pool, p1.snap)
    const p2_top = stackPeek(pool, p2.snap)
    const p1_val = p1.value
    const p2_val = p2.value
    const fork_ok = (
        - b_top.is_not_null
        - and b_top == 64
        - and f1_top.is_not_null
        - and f1_top == 111
        - and f2_top.is_not_null
        - and f2_top == 222
        - and p1_val.is_not_null
        - and p1_val == 111
        - and p2_val.is_not_null
        - and p2_val == 222
        - and p1_top.is_not_null
        - and p1_top == 64
        - and p2_top.is_not_null
        - and p2_top == 64
    )

    stackReleaseSnap(mut pool, p2.snap)
    stackReleaseSnap(mut pool, p1.snap)
    stackReleaseSnap(mut pool, f2)
    stackReleaseSnap(mut pool, f1)
    stackReleaseSnap(mut pool, base_res.base)

    return {
        fork_ok,
        live_nodes: pool.live_nodes
    }
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'history_test.zx'),
            `import {
    canRedo,
    canUndo,
    clearHistory,
    commit,
    createHistory,
    jumpTo,
    redo,
    timelineLength,
    undo
} from "kit/history"
import {
    beginBatch as mapBeginBatch,
    commitBatch as mapCommitBatch,
    createPool as createMapPool,
    releaseSnap as mapReleaseSnap,
    setMut as mapSetMut
} from "kit/persistent_map"
import {
    beginBatch as vecBeginBatch,
    commitBatch as vecCommitBatch,
    createPool as createVecPool,
    get as vecGet,
    pushMut as vecPushMut,
    releaseSnap as vecReleaseSnap,
    setMut as vecSetMut
} from "kit/persistent_vec"

import type { History } from "kit/history"
import type { HamtPool, MapSnap } from "kit/persistent_map"
import type { VecSnap, VecTriePool } from "kit/persistent_vec"

import type { HistoryReport } from "./model"

export type Input = void

export type Output = HistoryReport

export default function checkHistory(): Output {
    const nav_ok = checkNav()
    const vec_res = checkVecPlateau()
    const map_live_nodes = checkMapHistory()

    return {
        nav_ok,
        plateau_ok: vec_res.plateau_ok,
        vec_live_branches: vec_res.live_branches,
        vec_live_leaves: vec_res.live_leaves,
        map_live_nodes
    }
}

function checkNav(): bool {
    const h0: History<u64> = createHistory(10, 4)

    mut h = h0
    const ev1 = commit(mut h, 20)
    const ev2 = commit(mut h, 30)
    const ev3 = commit(mut h, 40)
    const ev4 = commit(mut h, 50)
    const ev5 = commit(mut h, 60)
    const u1 = undo(mut h)
    const u2 = undo(mut h)
    const after_u = h.present == 40 && canUndo(h) && canRedo(h)
    const r1 = redo(mut h)
    const after_r = h.present == 50
    const j1 = jumpTo(mut h, 0)
    const after_j = h.present == 20 && timelineLength(h) == 5
    const ev_branch = commit(mut h, 99)
    const after_branch = h.present == 99 && !canRedo(h) && canUndo(h)
    const cleared = clearHistory(mut h)
    const empty_evs = (
        - ev1.is_empty
        - and ev2.is_empty
        - and ev3.is_empty
        - and ev4.is_empty
    )

    const hb0: History<u64> = createHistory(10, 8)

    mut hb = hb0
    const hb_e1 = commit(mut hb, 20)
    const hb_e2 = commit(mut hb, 30)
    const hb_u1 = undo(mut hb)
    const hb_e3 = commit(mut hb, 99)
    const hb_u2 = undo(mut hb)
    const hb_at_20 = hb.present == 20
    const hb_u3 = undo(mut hb)
    const hb_at_10 = hb.present == 10
    const hb_ok = (
        - hb_e1.is_empty
        - and hb_e2.is_empty
        - and hb_u1
        - and hb_e3.is_single
        - and hb_u2
        - and hb_at_20
        - and hb_u3
        - and hb_at_10
    )

    return (
        - empty_evs
        - and ev5.is_single
        - and u1
        - and u2
        - and after_u
        - and r1
        - and after_r
        - and j1
        - and after_j
        - and ev_branch.is_not_empty
        - and after_branch
        - and cleared.is_not_empty
        - and hb_ok
        - and !canUndo(h)
        - and !canRedo(h)
    )
}

function checkVecPlateau(): { plateau_ok: bool, live_branches: u64, live_leaves: u64 } {
    const pool0: VecTriePool<u64> = createVecPool()
    const empty = copy(pool0.empty_snap)
    const b0 = vecBeginBatch(mut pool0, empty)
    const init_loop = loop({ p: pool0, b: b0, i: 0 }, {
        while: st => st.i < 64,
        next: st => {
            vecPushMut(mut st.p, mut st.b, st.i)
            st.i += 1
        },
        return: st => ({ p: st.p, b: st.b })
    })

    mut init_p = init_loop.p
    const init_snap = vecCommitBatch(mut init_p, init_loop.b)
    const h0: History<VecSnap> = createHistory(init_snap, 32)
    const done = loop({
        p: init_p,
        h: h0,
        step: 0,
        mid_br: 0,
        mid_lv: 0,
        end_br: 0,
        end_lv: 0,
        ok: true
    }, {
        while: st => st.step < 10000,
        next: st => {
            const phase = st.step & 127

            if (phase == 32) {
                const did_u = undo(mut st.h)

                if (!did_u) {
                    st.ok = false
                }
            } else if (phase == 33) {
                const did_r = redo(mut st.h)

                if (!did_r) {
                    st.ok = false
                }
            } else if ((st.step & 255) == 96) {
                const did_j = jumpTo(mut st.h, 0)

                if (!did_j) {
                    st.ok = false
                }
            } else {
                const cur = st.h.present
                const batch = vecBeginBatch(mut st.p, cur)
                const idx = (st.step % cur.len).trunc_u32

                mut b = batch
                vecSetMut(mut st.p, mut b, idx, st.step + 1)

                if ((st.step & 63).is_zero) {
                    vecPushMut(mut st.p, mut b, st.step)
                }

                const next_snap = vecCommitBatch(mut st.p, b)
                const evicted = commit(mut st.h, next_snap)
                const p_after = loop({ p: st.p, e: 0 }, {
                    while: es => es.e < evicted.length,
                    next: es => {
                        vecReleaseSnap(mut es.p, evicted[es.e])
                        es.e += 1
                    },
                    return: es => es.p
                })

                st.p = p_after
            }

            const probe = vecGet(st.p, st.h.present, 0)

            if (probe.is_null) {
                st.ok = false
            }

            if (st.step == 5000) {
                st.mid_br = st.p.live_branches
                st.mid_lv = st.p.live_leaves
            } else if (st.step == 9999) {
                st.end_br = st.p.live_branches
                st.end_lv = st.p.live_leaves
            }

            st.step += 1
        },
        return: st => ({
            p: st.p,
            h: st.h,
            mid_br: st.mid_br,
            mid_lv: st.mid_lv,
            end_br: st.end_br,
            end_lv: st.end_lv,
            ok: st.ok
        })
    })

    mut fh = done.h
    const dropped = clearHistory(mut fh)
    const present = fh.present
    const freed_loop = loop({ p: done.p, i: 0 }, {
        while: st => st.i < dropped.length,
        next: st => {
            vecReleaseSnap(mut st.p, dropped[st.i])
            st.i += 1
        },
        return: st => st.p
    })

    mut freed = freed_loop
    vecReleaseSnap(mut freed, present)

    const br_bounded = done.end_br <= (done.mid_br * 2) + 64
    const lv_bounded = done.end_lv <= (done.mid_lv * 2) + 64

    return {
        plateau_ok: done.ok && br_bounded && lv_bounded,
        live_branches: freed.live_branches,
        live_leaves: freed.live_leaves
    }
}

function checkMapHistory(): u64 {
    const pool0: HamtPool<u64, u64> = createMapPool()
    const empty = copy(pool0.empty_snap)
    const h0: History<MapSnap> = createHistory(empty, 16)
    const done = loop({ p: pool0, h: h0, step: 0 }, {
        while: st => st.step < 1000,
        next: st => {
            const cur = st.h.present
            const batch = mapBeginBatch(mut st.p, cur)

            mut b = batch
            mapSetMut(mut st.p, mut b, st.step & 63, st.step)
            const next_snap = mapCommitBatch(mut st.p, b)
            const evicted = commit(mut st.h, next_snap)
            const p_after = loop({ p: st.p, e: 0 }, {
                while: es => es.e < evicted.length,
                next: es => {
                    mapReleaseSnap(mut es.p, evicted[es.e])
                    es.e += 1
                },
                return: es => es.p
            })

            st.p = p_after
            st.step += 1
        },
        return: st => ({ p: st.p, h: st.h })
    })

    mut fh = done.h
    const dropped = clearHistory(mut fh)
    const present = fh.present
    const freed_loop = loop({ p: done.p, i: 0 }, {
        while: st => st.i < dropped.length,
        next: st => {
            mapReleaseSnap(mut st.p, dropped[st.i])
            st.i += 1
        },
        return: st => st.p
    })

    mut freed = freed_loop
    mapReleaseSnap(mut freed, present)

    return freed.live_nodes
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.zx'),
            `import json from "std:json"
import process from "std:process"

import checkHistory from "./history_test"
import checkMapSet from "./map_set_test"
import checkVecStack from "./vec_stack_test"

import type { PersistentReport } from "./model"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    const ms = checkMapSet()
    const vs = checkVecStack()
    const report: PersistentReport = {
        persistent_map: ms.map,
        persistent_set: ms.set,
        persistent_vec: vs.vec,
        persistent_stack: vs.stack,
        history: checkHistory()
    }

    process.writeStdoutText(\`\${json.encode(report)}\\n\`)
}
`,
            'utf8'
        )

        const fmtMain = runCmd(
            zxcBin,
            ['format', '--write', 'model.zx', 'map_set_test.zx', 'vec_stack_test.zx', 'history_test.zx', 'main.zx'],
            tempRoot
        )
        assert.equal(fmtMain.ok, true, `zxc format failed:\n${fmtMain.stdout}\n${fmtMain.stderr}`)

        const chk = runCmd(zxcBin, ['check', 'main.rx', '--project', 'pkg.yaml'], tempRoot)
        assert.equal(chk.ok, true, `zxc check failed:\n${chk.stdout}\n${chk.stderr}`)

        const appBin = join(tempRoot, 'persistent_app')
        const bld = runCmd(
            zxcBin,
            ['build', 'main.rx', '--project', 'pkg.yaml', '--mode', 'app', '--out', appBin],
            tempRoot
        )
        assert.equal(bld.ok, true, `zxc build failed:\n${bld.stdout}\n${bld.stderr}`)

        const run = runCmd(appBin, [], tempRoot)
        assert.equal(run.ok, true, `persistent_app failed:\n${run.stdout}\n${run.stderr}`)

        const firstLine = run.stdout.trim().split(/\r?\n/)[0]
        const actual = JSON.parse(firstLine)
        assert.deepEqual(actual, {
            persistent_map: {
                immut_ok: true,
                retain_ok: true,
                batch_drag_ok: true,
                live_nodes: 0
            },
            persistent_set: {
                immut_ok: true,
                batch_ok: true,
                live_nodes: 0
            },
            persistent_vec: {
                immut_ok: true,
                batch_ok: true,
                live_branches: 0,
                live_leaves: 0
            },
            persistent_stack: {
                fork_ok: true,
                live_nodes: 0
            },
            history: {
                nav_ok: true,
                plateau_ok: true,
                vec_live_branches: 0,
                vec_live_leaves: 0,
                map_live_nodes: 0
            }
        })
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})
