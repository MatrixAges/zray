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
    assert.ok(zxcBin, 'usage: spatial_test.ts <zxcBin> [repoRoot]')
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

test('packages/kit KIT-4 spatial and metric tree modules pass brute-force differential checks', () => {
    assert.ok(zxcBin, 'usage: spatial_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-kit-spatial-'))
    try {
        mkdirSync(join(tempRoot, 'pkgs'), { recursive: true })
        cpSync(join(repoRoot, 'packages', 'kit'), join(tempRoot, 'pkgs', 'kit'), { recursive: true })

        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            `name: kit_spatial_consumer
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

export type IntervalReport = {
    stab_mismatches: u64,
    overlap_mismatches: u64,
    ord_ok: bool
}

export type KdReport = {
    nn2d_mismatches: u64,
    knn2d_mismatches: u64,
    radius2d_mismatches: u64,
    nn3d_mismatches: u64,
    knn3d_mismatches: u64,
    radius3d_mismatches: u64,
    ord_ok: bool
}

export type BkReport = {
    str_mismatches: u64,
    str_dup_ok: bool,
    u64_mismatches: u64,
    u64_dup_ok: bool,
    ord_ok: bool
}

export type VpReport = {
    l1_radius_mismatches: u64,
    l1_knn_mismatches: u64,
    l2_radius_mismatches: u64,
    l2_knn_mismatches: u64,
    cos_radius_mismatches: u64,
    cos_knn_mismatches: u64,
    ord_ok: bool
}

export type SpatialReport = {
    interval_tree: IntervalReport,
    kd_tree: KdReport,
    bk_tree: BkReport,
    vp_tree: VpReport
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'interval_test.zx'),
            `import {
    build,
    overlap,
    overlapIndices,
    stab,
    stabIndices
} from "kit/interval_tree"

import type { IntervalReport, Order } from "./model"

export type Input = void

export type Output = IntervalReport

export default function checkInterval(): Output {
    const n: u64 = 120
    const lows0: f64[] = Array.withCapacity(n)
    const highs0: f64[] = Array.withCapacity(n)
    const vals0: u64[] = Array.withCapacity(n)

    const data = loop({ i: 0, lows: lows0, highs: highs0, vals: vals0 }, {
        while: s => s.i < n,
        next: s => {
            const r = mix(s.i +% 0x9e3779b97f4a7c15)
            const lo = (r & 1023).to_f64
            const hi = lo + ((r >> 12) & 127).to_f64

            s.lows = s.lows.appendAssumeCapacity(lo)
            s.highs = s.highs.appendAssumeCapacity(hi)
            s.vals = s.vals.appendAssumeCapacity(s.i)
            s.i += 1
        },
        return: s => ({ lows: s.lows, highs: s.highs, vals: s.vals })
    })

    const tree = build(data.lows, data.highs, data.vals)

    const stab_mismatches = loop({ q: 0, bad: 0 }, {
        while: s => s.q < 40,
        next: s => {
            const pt = (mix(s.q +% 0x1111) & 1023).to_f64
            const got = stab(tree, pt)
            const got_ids = stabIndices(tree, pt)
            const want0: u64[] = []

            const want = loop({ i: 0, out: want0 }, {
                while: st => st.i < n,
                next: st => {
                    const hit = data.lows[st.i] <= pt && pt <= data.highs[st.i]

                    if (hit) {
                        st.out = st.out.push(data.vals[st.i]).value
                    }

                    st.i += 1
                },
                return: st => st.out
            })

            const same_len = got_ids.length == got.length

            if (!same_len || !sameU64Set(got, want)) {
                s.bad += 1
            }

            s.q += 1
        },
        return: s => s.bad
    })

    const overlap_mismatches = loop({ q: 0, bad: 0 }, {
        while: s => s.q < 40,
        next: s => {
            const r = mix(s.q +% 0x2222)
            const q_lo = (r & 1023).to_f64
            const q_hi = q_lo + ((r >> 12) & 63).to_f64
            const got = overlap(tree, q_lo, q_hi)
            const got_ids = overlapIndices(tree, q_lo, q_hi)
            const want0: u64[] = []

            const want = loop({ i: 0, out: want0 }, {
                while: st => st.i < n,
                next: st => {
                    const hit = data.lows[st.i] <= q_hi && data.highs[st.i] >= q_lo

                    if (hit) {
                        st.out = st.out.push(data.vals[st.i]).value
                    }

                    st.i += 1
                },
                return: st => st.out
            })

            const same_len = got_ids.length == got.length

            if (!same_len || !sameU64Set(got, want)) {
                s.bad += 1
            }

            s.q += 1
        },
        return: s => s.bad
    })

    const ord_vals: Order[] = [
        { id: 1, tag: "a", amount: 10 },
        { id: 2, tag: "b", amount: 20 },
        { id: 3, tag: "c", amount: 30 }
    ]
    const otree = build([0.0, 10.0, 5.0], [12.0, 20.0, 8.0], ord_vals)
    const os = stab(otree, 11.0).map(o => o.tag).value
    const oo = overlap(otree, 7.0, 9.0).map(o => o.tag).value
    const os_s = copy(os).sort().value
    const oo_s = copy(oo).sort().value
    const os_ok = os_s.length == 2 && os_s[0] == "a" && os_s[1] == "b"
    const oo_ok = oo_s.length == 2 && oo_s[0] == "a" && oo_s[1] == "c"
    const ord_ok = os_ok && oo_ok

    return { stab_mismatches, overlap_mismatches, ord_ok }
}

function mix(x: u64): u64 {
    const a = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9
    const b = (a ^ (a >> 27)) *% 0x94d049bb133111eb

    return b ^ (b >> 31)
}

function sameU64Set(a: u64[], b: u64[]): bool {
    if (a.length != b.length) {
        return false
    }

    const sa = copy(a).sort().value
    const sb = copy(b).sort().value

    return loop({ i: 0, ok: true }, {
        while: st => st.i < sa.length && st.ok,
        next: st => {
            if (sa[st.i] != sb[st.i]) {
                st.ok = false
            }

            st.i += 1
        },
        return: st => st.ok
    })
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'kd_test.zx'),
            `import {
    build,
    build2d,
    kNearest,
    kNearest2d,
    nearest,
    nearest2d,
    withinRadius,
    withinRadius2d
} from "kit/kd_tree"

import type { KdReport, Order } from "./model"

export type Input = void

export type Output = KdReport

export default function checkKd(): Output {
    const n2: u64 = 120
    const xs0: f64[] = Array.withCapacity(n2)
    const ys0: f64[] = Array.withCapacity(n2)
    const vs0: u64[] = Array.withCapacity(n2)

    const p2 = loop({ i: 0, xs: xs0, ys: ys0, vs: vs0 }, {
        while: s => s.i < n2,
        next: s => {
            const r = mix(s.i +% 0x3333)

            s.xs = s.xs.appendAssumeCapacity((r & 1023).to_f64)
            s.ys = s.ys.appendAssumeCapacity(((r >> 10) & 1023).to_f64)
            s.vs = s.vs.appendAssumeCapacity(s.i)
            s.i += 1
        },
        return: s => ({ xs: s.xs, ys: s.ys, vs: s.vs })
    })

    const t2 = build2d(p2.xs, p2.ys, p2.vs)

    const res2 = loop({ q: 0, nn_bad: 0, knn_bad: 0, rad_bad: 0 }, {
        while: s => s.q < 30,
        next: s => {
            const r = mix(s.q +% 0x4444)
            const qx = (r & 1023).to_f64
            const qy = ((r >> 10) & 1023).to_f64
            const ds0: f64[] = Array.withCapacity(n2)
            const rad0: u32[] = []

            const bf = loop({ i: 0, ds: ds0, rad: rad0 }, {
                while: st => st.i < n2,
                next: st => {
                    const d = distSq2d({ x0: p2.xs[st.i], y0: p2.ys[st.i], x1: qx, y1: qy })

                    st.ds = st.ds.appendAssumeCapacity(d)

                    if (d <= 32400.0) {
                        st.rad = st.rad.push(st.i.trunc_u32).value
                    }

                    st.i += 1
                },
                return: st => ({ sorted: copy(st.ds).sort().value, rad: st.rad })
            })

            const nn = nearest2d(t2, qx, qy)

            if (nn.is_null || nn.dist_sq != bf.sorted[0]) {
                s.nn_bad += 1
            } else {
                const actual_d = distSq2d({
                    x0: p2.xs[nn.index],
                    y0: p2.ys[nn.index],
                    x1: qx,
                    y1: qy
                })

                if (actual_d != nn.dist_sq) {
                    s.nn_bad += 1
                }
            }

            const knn = kNearest2d(t2, qx, qy, 5)
            const k_ids = knn.map(h => h.index).value

            if (knn.length != 5 || !hasUniqueU32(k_ids)) {
                s.knn_bad += 1
            } else {
                const ok_k = loop({ j: 0, ok: true }, {
                    while: st => st.j < 5 && st.ok,
                    next: st => {
                        const h = knn[st.j]
                        const actual_d = distSq2d({
                            x0: p2.xs[h.index],
                            y0: p2.ys[h.index],
                            x1: qx,
                            y1: qy
                        })

                        if (h.dist_sq != bf.sorted[st.j] || actual_d != h.dist_sq) {
                            st.ok = false
                        }

                        st.j += 1
                    },
                    return: st => st.ok
                })

                if (!ok_k) {
                    s.knn_bad += 1
                }
            }

            const rad_hits = withinRadius2d(t2, qx, qy, 180.0)
            const rad_ids = rad_hits.map(h => h.index).value

            if (!sameU32Set(rad_ids, bf.rad)) {
                s.rad_bad += 1
            }

            s.q += 1
        },
        return: s => ({ nn_bad: s.nn_bad, knn_bad: s.knn_bad, rad_bad: s.rad_bad })
    })

    const n3: u64 = 80
    const coords0: f64[] = Array.withCapacity(n3 * 3)
    const vals3_0: u64[] = Array.withCapacity(n3)

    const p3 = loop({ i: 0, cs: coords0, vs: vals3_0 }, {
        while: s => s.i < n3,
        next: s => {
            const r = mix(s.i +% 0x5555)
            const next_cs = s.cs
                .appendAssumeCapacity((r & 255).to_f64)
                .appendAssumeCapacity(((r >> 8) & 255).to_f64)
                .appendAssumeCapacity(((r >> 16) & 255).to_f64)

            s.cs = next_cs
            s.vs = s.vs.appendAssumeCapacity(s.i)
            s.i += 1
        },
        return: s => ({ cs: s.cs, vs: s.vs })
    })

    const t3 = build(3, p3.cs, p3.vs)

    const res3 = loop({ q: 0, nn_bad: 0, knn_bad: 0, rad_bad: 0 }, {
        while: s => s.q < 20,
        next: s => {
            const r = mix(s.q +% 0x6666)
            const qv: f64[] = [
                (r & 255).to_f64,
                ((r >> 8) & 255).to_f64,
                ((r >> 16) & 255).to_f64
            ]
            const ds0: f64[] = Array.withCapacity(n3)
            const rad0: u32[] = []

            const bf = loop({ i: 0, ds: ds0, rad: rad0 }, {
                while: st => st.i < n3,
                next: st => {
                    const d = distSq3d(p3.cs, st.i, qv)

                    st.ds = st.ds.appendAssumeCapacity(d)

                    if (d <= 12100.0) {
                        st.rad = st.rad.push(st.i.trunc_u32).value
                    }

                    st.i += 1
                },
                return: st => ({ sorted: copy(st.ds).sort().value, rad: st.rad })
            })

            const nn = nearest(t3, qv)

            if (nn.is_null || nn.dist_sq != bf.sorted[0]) {
                s.nn_bad += 1
            } else if (distSq3d(p3.cs, nn.index, qv) != nn.dist_sq) {
                s.nn_bad += 1
            }

            const knn = kNearest(t3, qv, 5)
            const k_ids = knn.map(h => h.index).value

            if (knn.length != 5 || !hasUniqueU32(k_ids)) {
                s.knn_bad += 1
            } else {
                const ok_k = loop({ j: 0, ok: true }, {
                    while: st => st.j < 5 && st.ok,
                    next: st => {
                        const h = knn[st.j]
                        const actual_d = distSq3d(p3.cs, h.index, qv)

                        if (h.dist_sq != bf.sorted[st.j] || actual_d != h.dist_sq) {
                            st.ok = false
                        }

                        st.j += 1
                    },
                    return: st => st.ok
                })

                if (!ok_k) {
                    s.knn_bad += 1
                }
            }

            const rad_hits = withinRadius(t3, qv, 110.0)
            const rad_ids = rad_hits.map(h => h.index).value

            if (!sameU32Set(rad_ids, bf.rad)) {
                s.rad_bad += 1
            }

            s.q += 1
        },
        return: s => ({ nn_bad: s.nn_bad, knn_bad: s.knn_bad, rad_bad: s.rad_bad })
    })

    const ord_pts: Order[] = [
        { id: 0, tag: "p0", amount: 1 },
        { id: 1, tag: "p1", amount: 2 }
    ]
    const ot2 = build2d([0.0, 100.0], [0.0, 100.0], ord_pts)
    const onn2 = nearest2d(ot2, 1.0, 1.0)
    const ot3 = build(3, [0.0, 0.0, 0.0, 50.0, 50.0, 50.0], ord_pts)
    const onn3 = nearest(ot3, [49.0, 50.0, 51.0])
    const ord_ok = (
        - onn2.is_not_null
        - and onn2.value.tag == "p0"
        - and onn3.is_not_null
        - and onn3.value.tag == "p1"
    )

    return {
        nn2d_mismatches: res2.nn_bad,
        knn2d_mismatches: res2.knn_bad,
        radius2d_mismatches: res2.rad_bad,
        nn3d_mismatches: res3.nn_bad,
        knn3d_mismatches: res3.knn_bad,
        radius3d_mismatches: res3.rad_bad,
        ord_ok
    }
}

function mix(x: u64): u64 {
    const a = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9
    const b = (a ^ (a >> 27)) *% 0x94d049bb133111eb

    return b ^ (b >> 31)
}

function distSq2d(p: { x0: f64, y0: f64, x1: f64, y1: f64 }): f64 {
    const dx = p.x0 - p.x1
    const dy = p.y0 - p.y1

    return (dx * dx) + (dy * dy)
}

function distSq3d(p: f64[], idx: u64, q: f64[]): f64 {
    const base = idx * 3
    const dx = p[base] - q[0]
    const dy = p[base + 1] - q[1]
    const dz = p[base + 2] - q[2]

    return (dx * dx) + (dy * dy) + (dz * dz)
}

function sameU32Set(a: u32[], b: u32[]): bool {
    if (a.length != b.length) {
        return false
    }

    const sa = copy(a).sort().value
    const sb = copy(b).sort().value

    return loop({ i: 0, ok: true }, {
        while: st => st.i < sa.length && st.ok,
        next: st => {
            if (sa[st.i] != sb[st.i]) {
                st.ok = false
            }

            st.i += 1
        },
        return: st => st.ok
    })
}

function hasUniqueU32(ids: u32[]): bool {
    const s = copy(ids).sort().value

    return loop({ i: 1, ok: true }, {
        while: st => st.i < s.length && st.ok,
        next: st => {
            if (s[st.i] == s[st.i - 1]) {
                st.ok = false
            }

            st.i += 1
        },
        return: st => st.ok
    })
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'bk_test.zx'),
            `import encoding from "std:encoding"

import {
    empty,
    emptyU64,
    insert,
    insertU64,
    search,
    searchU64
} from "kit/bk_tree"

import type { BkTree, BkTreeU64 } from "kit/bk_tree"

import type { BkReport, Order } from "./model"

export type Input = void

export type Output = BkReport

export default function checkBk(): Output {
    const n_str: u64 = 50
    const words0: string[] = Array.withCapacity(n_str)
    const vals0: u64[] = Array.withCapacity(n_str)
    const bt0: BkTree<u64> = empty()

    const str_built = loop({ i: 0, ws: words0, vs: vals0, bt: bt0 }, {
        while: s => s.i < n_str,
        next: s => {
            const w = makeWord(s.i, 0x1010)
            const upd = insert(mut s.bt, w, s.i)

            if (!upd) {
                s.ws = s.ws.push(w).value
                s.vs = s.vs.push(s.i).value
            } else {
                const pos = s.ws.indexOf(w)

                if (pos.is_not_null) {
                    s.vs[pos] = s.i
                }
            }

            s.i += 1
        },
        return: s => ({ ws: s.ws, vs: s.vs, bt: s.bt })
    })

    mut dup_bt = str_built.bt
    const dup_res = insert(mut dup_bt, str_built.ws[0], 999)
    const str_dup_ok = dup_res && search(dup_bt, str_built.ws[0], 0).is_single

    const str_mismatches = loop({ q: 0, bad: 0 }, {
        while: s => s.q < 20,
        next: s => {
            const qw = makeWord(s.q, 0x2020)
            const hits = search(str_built.bt, qw, 2)
            const gd = hits.map(h => h.distance).value
            const gv = hits.map(h => h.value).value
            const wd0: u32[] = []
            const wv0: u64[] = []

            const bf = loop({ i: 0, ds: wd0, vs: wv0 }, {
                while: st => st.i < str_built.ws.length,
                next: st => {
                    const d = editDist(str_built.ws[st.i], qw)

                    if (d <= 2) {
                        st.ds = st.ds.push(d).value
                        st.vs = st.vs.push(str_built.vs[st.i]).value
                    }

                    st.i += 1
                },
                return: st => packHits(st.ds, st.vs)
            })

            if (!sameU64List(packHits(gd, gv), bf)) {
                s.bad += 1
            }

            s.q += 1
        },
        return: s => s.bad
    })

    const n_u64: u64 = 100
    const hs0: u64[] = []
    const hvs0: u64[] = []
    const ub0: BkTreeU64<u64> = emptyU64()

    const u_built = loop({ i: 0, hs: hs0, vs: hvs0, bt: ub0 }, {
        while: s => s.i < n_u64,
        next: s => {
            const key = makeHash(s.i, 0x3030)
            const upd = insertU64(mut s.bt, key, s.i)

            if (!upd) {
                s.hs = s.hs.push(key).value
                s.vs = s.vs.push(s.i).value
            } else {
                const pos = s.hs.indexOf(key)

                if (pos.is_not_null) {
                    s.vs[pos] = s.i
                }
            }

            s.i += 1
        },
        return: s => ({ hs: s.hs, vs: s.vs, bt: s.bt })
    })

    const udup = copy(u_built.bt)
    const udup_res = insertU64(mut udup, u_built.hs[0], 777)
    const u64_dup_ok = udup_res && searchU64(udup, u_built.hs[0], 0).is_single

    const u64_mismatches = loop({ q: 0, bad: 0 }, {
        while: s => s.q < 30,
        next: s => {
            const qh = makeHash(s.q, 0x4040)
            const hits = searchU64(u_built.bt, qh, 8)
            const gd = hits.map(h => h.distance).value
            const gv = hits.map(h => h.value).value
            const wd0: u32[] = []
            const wv0: u64[] = []

            const bf = loop({ i: 0, ds: wd0, vs: wv0 }, {
                while: st => st.i < u_built.hs.length,
                next: st => {
                    const d: u32 = (u_built.hs[st.i] ^ qh).ones_count

                    if (d <= 8) {
                        st.ds = st.ds.push(d).value
                        st.vs = st.vs.push(u_built.vs[st.i]).value
                    }

                    st.i += 1
                },
                return: st => packHits(st.ds, st.vs)
            })

            if (!sameU64List(packHits(gd, gv), bf)) {
                s.bad += 1
            }

            s.q += 1
        },
        return: s => s.bad
    })

    const obt0: BkTree<Order> = empty()

    mut obt = obt0
    const oi1 = insert(mut obt, "hello", { id: 1, tag: "hi", amount: 5 })
    const oi2 = insert(mut obt, "world", { id: 2, tag: "wd", amount: 9 })
    const ohits = search(obt, "helo", 1)
    const ord_ok = (
        - !oi1
        - and !oi2
        - and ohits.is_single
        - and ohits[0].value.tag == "hi"
    )

    return {
        str_mismatches,
        str_dup_ok,
        u64_mismatches,
        u64_dup_ok,
        ord_ok
    }
}

function mix(x: u64): u64 {
    const a = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9
    const b = (a ^ (a >> 27)) *% 0x94d049bb133111eb

    return b ^ (b >> 31)
}

function makeWord(idx: u64, seed: u64): string {
    const r = mix(idx +% seed)
    const len: u64 = 4 + (r % 5)
    const buf0: u8[] = Array.withCapacity(len)

    const buf = loop({ j: 0, b: buf0 }, {
        while: s => s.j < len,
        next: s => {
            const ch: u8 = 'a' + (mix(r +% (s.j *% 19)) % 6).trunc_u8

            s.b = s.b.appendAssumeCapacity(ch)
            s.j += 1
        },
        return: s => s.b
    })

    return encoding.decodeUtf8(copy(buf))
}

function editDist(a: string, b: string): u32 {
    const ab = a.bytes
    const bb = b.bytes
    const m = ab.length
    const n = bb.length
    const prev0: u32[] = Array.withCapacity(n + 1)

    const init_prev = loop({ j: 0, p: prev0 }, {
        while: s => s.j <= n,
        next: s => {
            s.p = s.p.appendAssumeCapacity(s.j.trunc_u32)
            s.j += 1
        },
        return: s => s.p
    })

    return loop({ i: 0, prev: init_prev }, {
        while: s => s.i < m,
        next: s => {
            const cur0: u32[] = Array.withCapacity(n + 1)
            const cur_start = cur0.appendAssumeCapacity((s.i + 1).trunc_u32)

            const next_row = loop({ j: 0, cur: cur_start }, {
                while: st => st.j < n,
                next: st => {
                    const cost: u32 = ab[s.i] == bb[st.j] ? 0 : 1
                    const del_c = s.prev[st.j + 1] + 1
                    const ins_c = st.cur[st.j] + 1
                    const sub_c = s.prev[st.j] + cost
                    const m1 = del_c < ins_c ? del_c : ins_c
                    const best = m1 < sub_c ? m1 : sub_c

                    st.cur = st.cur.appendAssumeCapacity(best)
                    st.j += 1
                },
                return: st => st.cur
            })

            s.prev = next_row
            s.i += 1
        },
        return: s => s.prev[n]
    })
}

function sameU64List(a: u64[], b: u64[]): bool {
    if (a.length != b.length) {
        return false
    }

    return loop({ i: 0, ok: true }, {
        while: s => s.i < a.length && s.ok,
        next: s => {
            if (a[s.i] != b[s.i]) {
                s.ok = false
            }

            s.i += 1
        },
        return: s => s.ok
    })
}

function packHits(dists: u32[], vals: u64[]): u64[] {
    const out0: u64[] = Array.withCapacity(dists.length)

    return loop({ i: 0, out: out0 }, {
        while: s => s.i < dists.length,
        next: s => {
            const d: u64 = dists[s.i]

            s.out = s.out.appendAssumeCapacity((d << 32) | vals[s.i])
            s.i += 1
        },
        return: s => copy(s.out).sort().value
    })
}

function makeHash(idx: u64, seed: u64): u64 {
    const base = mix((idx & 7) +% 0x9e3779b97f4a7c15)
    const r = mix(idx +% seed)
    const f0 = 1 << (r & 63)
    const f1 = 1 << ((r >> 8) & 63)
    const f2 = 1 << ((r >> 16) & 63)

    return base ^ f0 ^ f1 ^ f2
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'vp_test.zx'),
            `import {
    Metric,
    build,
    kNearest,
    withinRadius
} from "kit/vp_tree"

import type { Order, VpReport } from "./model"

export type Input = void

export type Output = VpReport

export default function checkVp(): Output {
    const n: u64 = 80
    const cs0: f64[] = Array.withCapacity(n * 4)
    const vs0: u64[] = Array.withCapacity(n)

    const pts = loop({ i: 0, cs: cs0, vs: vs0 }, {
        while: s => s.i < n,
        next: s => {
            const r = mix(s.i +% 0x8888)
            const next_cs = s.cs
                .appendAssumeCapacity((1 + (r & 99)).to_f64)
                .appendAssumeCapacity((1 + ((r >> 8) % 100)).to_f64)
                .appendAssumeCapacity((1 + ((r >> 16) % 100)).to_f64)
                .appendAssumeCapacity((1 + ((r >> 24) % 100)).to_f64)

            s.cs = next_cs
            s.vs = s.vs.appendAssumeCapacity(s.i)
            s.i += 1
        },
        return: s => ({ cs: s.cs, vs: s.vs })
    })

    const l1 = checkMetric({ cs: pts.cs, vs: pts.vs, metric: Metric.L1, radius: 100.0 })
    const l2 = checkMetric({ cs: pts.cs, vs: pts.vs, metric: Metric.L2, radius: 60.0 })
    const cos = checkMetric({ cs: pts.cs, vs: pts.vs, metric: Metric.Cosine, radius: 0.55 })

    const ord_vals: Order[] = [
        { id: 0, tag: "v0", amount: 1 },
        { id: 1, tag: "v1", amount: 2 }
    ]
    const ot = build(
        4,
        Metric.L1,
        [1.0, 1.0, 1.0, 1.0, 50.0, 50.0, 50.0, 50.0],
        ord_vals
    )
    const ohit = kNearest(ot, [2.0, 1.0, 1.0, 1.0], 1)
    const ord_ok = ohit.is_single && ohit[0].value.tag == "v0"

    return {
        l1_radius_mismatches: l1.value,
        l1_knn_mismatches: l1.part,
        l2_radius_mismatches: l2.value,
        l2_knn_mismatches: l2.part,
        cos_radius_mismatches: cos.value,
        cos_knn_mismatches: cos.part,
        ord_ok
    }
}

function mix(x: u64): u64 {
    const a = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9
    const b = (a ^ (a >> 27)) *% 0x94d049bb133111eb

    return b ^ (b >> 31)
}

function hasUniqueU32(ids: u32[]): bool {
    const s = copy(ids).sort().value

    return loop({ i: 1, ok: true }, {
        while: st => st.i < s.length && st.ok,
        next: st => {
            if (s[st.i] == s[st.i - 1]) {
                st.ok = false
            }

            st.i += 1
        },
        return: st => st.ok
    })
}

function metricDist(p: { cs: f64[], idx: u64, q: f64[], metric: Metric }): f64 {
    const base = p.idx * 4

    if (p.metric == Metric.L1) {
        const d0 = (p.cs[base] - p.q[0]).abs
        const d1 = (p.cs[base + 1] - p.q[1]).abs
        const d2 = (p.cs[base + 2] - p.q[2]).abs
        const d3 = (p.cs[base + 3] - p.q[3]).abs

        return d0 + d1 + d2 + d3
    }

    if (p.metric == Metric.L2) {
        const d0 = p.cs[base] - p.q[0]
        const d1 = p.cs[base + 1] - p.q[1]
        const d2 = p.cs[base + 2] - p.q[2]
        const d3 = p.cs[base + 3] - p.q[3]

        return ((d0 * d0) + (d1 * d1) + (d2 * d2) + (d3 * d3)).sqrt
    }

    const a0 = p.cs[base]
    const a1 = p.cs[base + 1]
    const a2 = p.cs[base + 2]
    const a3 = p.cs[base + 3]
    const dot = (a0 * p.q[0]) + (a1 * p.q[1]) + (a2 * p.q[2]) + (a3 * p.q[3])
    const na = ((a0 * a0) + (a1 * a1) + (a2 * a2) + (a3 * a3)).sqrt
    const nb = ((p.q[0] * p.q[0]) + (p.q[1] * p.q[1]) + (p.q[2] * p.q[2]) + (p.q[3] * p.q[3])).sqrt

    return (2.0 * (1.0 - (dot / (na * nb)))).sqrt
}

function checkMetric(args: { cs: f64[], vs: u64[], metric: Metric, radius: f64 }): [u64, u64] {
    const n: u64 = args.vs.length
    const tree = build(4, args.metric, args.cs, args.vs)
    const eps: f64 = 0.000000001

    return loop({ q: 0, rad_bad: 0, knn_bad: 0 }, {
        while: s => s.q < 20,
        next: s => {
            const r = mix(s.q +% 0x7777)
            const qv: f64[] = [
                (1 + (r & 99)).to_f64,
                (1 + ((r >> 8) % 100)).to_f64,
                (1 + ((r >> 16) % 100)).to_f64,
                (1 + ((r >> 24) % 100)).to_f64
            ]
            const ds0: f64[] = Array.withCapacity(n)

            const ds = loop({ i: 0, out: ds0 }, {
                while: st => st.i < n,
                next: st => {
                    const d = metricDist({ cs: args.cs, idx: st.i, q: qv, metric: args.metric })

                    st.out = st.out.appendAssumeCapacity(d)
                    st.i += 1
                },
                return: st => st.out
            })

            const sorted_ds = copy(ds).sort().value
            const rad_hits = withinRadius(tree, qv, args.radius)
            const rad_ids = rad_hits.map(h => h.index).value

            const bf_rad_ok = loop({ i: 0, ok: hasUniqueU32(rad_ids) }, {
                while: st => st.i < n && st.ok,
                next: st => {
                    const found = rad_ids.includes(st.i.trunc_u32)

                    if (ds[st.i] < args.radius - eps && !found) {
                        st.ok = false
                    } else if (ds[st.i] > args.radius + eps && found) {
                        st.ok = false
                    }

                    st.i += 1
                },
                return: st => st.ok
            })

            if (!bf_rad_ok) {
                s.rad_bad += 1
            }

            const knn = kNearest(tree, qv, 5)
            const k_ids = knn.map(h => h.index).value
            const k_ok = loop({ j: 0, ok: knn.length == 5 && hasUniqueU32(k_ids) }, {
                while: st => st.j < knn.length && st.ok,
                next: st => {
                    const h = knn[st.j]
                    const dist_diff = (h.distance - sorted_ds[st.j]).abs
                    const self_diff = (ds[h.index] - h.distance).abs

                    if (dist_diff > eps || self_diff > eps) {
                        st.ok = false
                    }

                    st.j += 1
                },
                return: st => st.ok
            })

            if (!k_ok) {
                s.knn_bad += 1
            }

            s.q += 1
        },
        return: s => [s.rad_bad, s.knn_bad]
    })
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.zx'),
            `import json from "std:json"
import process from "std:process"

import checkBk from "./bk_test"
import checkInterval from "./interval_test"
import checkKd from "./kd_test"
import checkVp from "./vp_test"

import type { SpatialReport } from "./model"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    const report: SpatialReport = {
        interval_tree: checkInterval(),
        kd_tree: checkKd(),
        bk_tree: checkBk(),
        vp_tree: checkVp()
    }

    process.writeStdoutText(\`\${json.encode(report)}\\n\`)
}
`,
            'utf8'
        )

        const fmtMain = runCmd(
            zxcBin,
            ['format', '--write', 'model.zx', 'interval_test.zx', 'kd_test.zx', 'bk_test.zx', 'vp_test.zx', 'main.zx'],
            tempRoot
        )
        assert.equal(fmtMain.ok, true, `zxc format failed:\n${fmtMain.stdout}\n${fmtMain.stderr}`)

        const chk = runCmd(zxcBin, ['check', 'main.rx', '--project', 'pkg.yaml'], tempRoot)
        assert.equal(chk.ok, true, `zxc check failed:\n${chk.stdout}\n${chk.stderr}`)

        const appBin = join(tempRoot, 'spatial_app')
        const bld = runCmd(
            zxcBin,
            ['build', 'main.rx', '--project', 'pkg.yaml', '--mode', 'app', '--out', appBin],
            tempRoot
        )
        assert.equal(bld.ok, true, `zxc build failed:\n${bld.stdout}\n${bld.stderr}`)

        const run = runCmd(appBin, [], tempRoot)
        assert.equal(run.ok, true, `spatial_app failed:\n${run.stdout}\n${run.stderr}`)

        const firstLine = run.stdout.trim().split(/\r?\n/)[0]
        const actual = JSON.parse(firstLine)
        assert.deepEqual(actual, {
            interval_tree: {
                stab_mismatches: 0,
                overlap_mismatches: 0,
                ord_ok: true
            },
            kd_tree: {
                nn2d_mismatches: 0,
                knn2d_mismatches: 0,
                radius2d_mismatches: 0,
                nn3d_mismatches: 0,
                knn3d_mismatches: 0,
                radius3d_mismatches: 0,
                ord_ok: true
            },
            bk_tree: {
                str_mismatches: 0,
                str_dup_ok: true,
                u64_mismatches: 0,
                u64_dup_ok: true,
                ord_ok: true
            },
            vp_tree: {
                l1_radius_mismatches: 0,
                l1_knn_mismatches: 0,
                l2_radius_mismatches: 0,
                l2_knn_mismatches: 0,
                cos_radius_mismatches: 0,
                cos_knn_mismatches: 0,
                ord_ok: true
            }
        })
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})
