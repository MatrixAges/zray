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
    assert.ok(zxcBin, 'usage: graph_test.ts <zxcBin> [repoRoot]')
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

test('packages/kit graph dynamic API and all CSR algorithms pass verification', () => {
    assert.ok(zxcBin, 'usage: graph_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-kit-graph-'))
    try {
        mkdirSync(join(tempRoot, 'pkgs'), { recursive: true })
        cpSync(join(repoRoot, 'packages', 'kit'), join(tempRoot, 'pkgs', 'kit'), { recursive: true })

        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            `name: kit_graph_consumer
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
            `export type DynamicReport = {
    mode_ok: bool,
    directed_ok: bool,
    undirected_ok: bool,
    mixed_ok: bool,
    multi_ok: bool,
    csr_match_ok: bool
}

export type StructAlgosReport = {
    bfs_ok: bool,
    dfs_ok: bool,
    topo_dag_ok: bool,
    topo_cycle_ok: bool,
    wcc_ok: bool,
    scc_ok: bool,
    bipartite_true_ok: bool,
    bipartite_false_ok: bool,
    kcore_ok: bool
}

export type PathAlgosReport = {
    bidir_found_ok: bool,
    bidir_miss_ok: bool,
    dijkstra_ok: bool,
    dijkstra_path_ok: bool,
    astar_ok: bool,
    bellman_ok: bool,
    bellman_neg_cycle_ok: bool,
    pagerank_ok: bool,
    louvain_ok: bool
}

export type GraphReport = {
    dynamic: DynamicReport,
    struct_algos: StructAlgosReport,
    path_algos: PathAlgosReport
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'dynamic_test.zx'),
            `import {
    GraphMode,
    addDirectedEdge,
    addEdge,
    addNode,
    addUndirectedEdge,
    bfs,
    createDirected,
    createMixed,
    createUndirected,
    getNodeAttr,
    hasEdge,
    hasNode,
    nodeId,
    none_id,
    outNeighbors,
    removeEdge,
    removeNode,
    toCsr
} from "kit/graph"

import type { Graph } from "kit/graph"

import type { DynamicReport } from "./model"

export type Input = void

export type Output = DynamicReport

export default function checkDynamic(): Output {
    const mode_ok = (
        - GraphMode.Directed != GraphMode.Undirected
        - and GraphMode.Directed != GraphMode.Mixed
        - and none_id == u32.max
    )

    const gd: Graph<u64, string, u64> = createDirected()
    const n0 = addNode(mut gd, 10, "a")
    const n1 = addNode(mut gd, 20, "b")
    const n2 = addNode(mut gd, 30, "c")
    const n3 = addNode(mut gd, 40, "d")
    const e01 = addEdge(mut gd, 10, 20, 1.0, 1)
    const e12 = addEdge(mut gd, 20, 30, 2.0, 2)
    const e02 = addEdge(mut gd, 10, 30, 5.0, 3)
    const e32 = addEdge(mut gd, 40, 30, 1.0, 4)
    const attr0 = getNodeAttr(gd, n0)
    const attr0_ok = attr0.is_not_null && attr0 == "a"
    const id1 = nodeId(gd, 20)
    const id1_ok = id1.is_not_null && id1 == n1
    const n0_nbrs_len = outNeighbors(gd, n0).collect().length
    const removed_e02 = removeEdge(mut gd, e02)
    const removed_n3 = removeNode(mut gd, 40)
    const removed_n3_again = removeNode(mut gd, 40)
    const dir_nodes_ok = (
        - hasNode(gd, 10)
        - and !hasNode(gd, 40)
        - and !removed_n3_again
        - and removed_n3
    )
    const dir_edges_ok = (
        - hasEdge(gd, 10, 20)
        - and !hasEdge(gd, 20, 10)
        - and !hasEdge(gd, 10, 30)
        - and removed_e02
    )
    const dir_ids_ok = (
        - e01 != none_id
        - and e12 != none_id
        - and e32 != none_id
        - and n2 != none_id
        - and n3 != none_id
    )
    const directed_ok = (
        - dir_nodes_ok
        - and dir_edges_ok
        - and dir_ids_ok
        - and attr0_ok
        - and id1_ok
        - and n0_nbrs_len == 2
    )

    const csr = toCsr(gd)
    const order = bfs(csr, n0)
    const csr_match_ok = (
        - order.length == 3
        - and order[0] == n0
        - and order.includes(n1)
        - and order.includes(n2)
    )

    const gu: Graph<u64, u64, u64> = createUndirected()
    const ua = addNode(mut gu, 1, 100)
    const ub = addNode(mut gu, 2, 200)
    const uc = addNode(mut gu, 3, 300)
    const ue1 = addEdge(mut gu, 1, 2, 1.0, 10)
    const ue2 = addEdge(mut gu, 2, 3, 1.0, 20)
    const u_nbrs_b = outNeighbors(gu, ub).collect()
    const u_csr = toCsr(gu)
    const u_bfs = bfs(u_csr, uc)
    const undirected_ok = (
        - ue1 != none_id
        - and ue2 != none_id
        - and ua != ub
        - and hasEdge(gu, 1, 2)
        - and hasEdge(gu, 2, 1)
        - and u_nbrs_b.length == 2
        - and u_bfs.length == 3
    )

    const gm: Graph<u64, u64, u64> = createMixed(false, false)
    const ma = addNode(mut gm, 1, 1)
    const mb = addNode(mut gm, 2, 2)
    const mc = addNode(mut gm, 3, 3)
    const me1 = addDirectedEdge(mut gm, 1, 2, 1.0, 1)
    const me2 = addUndirectedEdge(mut gm, 2, 3, 1.0, 2)
    const mb_nbrs = outNeighbors(gm, mb).collect()
    const ma_nbrs = outNeighbors(gm, ma).collect()
    const mc_nbrs = outNeighbors(gm, mc).collect()
    const gm_rem = removeEdge(mut gm, me1)
    const mixed_ok = (
        - me1 != none_id
        - and me2 != none_id
        - and gm_rem
        - and !hasEdge(gm, 1, 2)
        - and hasEdge(gm, 2, 3)
        - and hasEdge(gm, 3, 2)
        - and mb_nbrs.is_single
        - and ma_nbrs.is_single
        - and mc_nbrs.is_single
    )

    const gmulti: Graph<u64, u64, u64> = createMixed(true, true)
    const x0 = addNode(mut gmulti, 1, 1)
    const x1 = addNode(mut gmulti, 2, 2)
    const sl = addDirectedEdge(mut gmulti, 1, 1, 1.0, 1)
    const pe1 = addDirectedEdge(mut gmulti, 1, 2, 2.0, 2)
    const pe2 = addDirectedEdge(mut gmulti, 1, 2, 3.0, 3)
    const x0_nbrs = outNeighbors(gmulti, x0).collect()
    const rem_pe1 = removeEdge(mut gmulti, pe1)
    const multi_ok = (
        - x0 != x1
        - and sl != none_id
        - and pe1 != none_id
        - and pe2 != none_id
        - and pe1 != pe2
        - and hasEdge(gmulti, 1, 1)
        - and x0_nbrs.length == 3
        - and rem_pe1
        - and hasEdge(gmulti, 1, 2)
    )

    return {
        mode_ok,
        directed_ok,
        undirected_ok,
        mixed_ok,
        multi_ok,
        csr_match_ok
    }
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'algos_struct_test.zx'),
            `import {
    bfs,
    csrFromEdges,
    dfs,
    isBipartite,
    kCore,
    tarjanScc,
    topoSort,
    weakComponents
} from "kit/graph"

import type { StructAlgosReport } from "./model"

export type Input = void

export type Output = StructAlgosReport

export default function checkStructAlgos(): Output {
    const dag = csrFromEdges(
        6,
        true,
        [0, 0, 1, 2, 3, 4],
        [1, 2, 3, 3, 4, 5],
        [1.0, 1.0, 1.0, 1.0, 1.0, 1.0]
    )
    const b = bfs(dag, 0)
    const bfs_ok = (
        - b.length == 6
        - and b[0] == 0
        - and b[5] == 5
        - and hasUniqueU32(b)
    )
    const d = dfs(dag, 0)
    const dfs_ok = d.length == 6 && d[0] == 0 && hasUniqueU32(d)

    const t_dag = topoSort(dag)
    const order_ok = checkTopoOrder(t_dag.order, [0, 0, 1, 2, 3, 4], [1, 2, 3, 3, 4, 5])
    const topo_dag_ok = (
        - t_dag.is_dag
        - and t_dag.order.length == 6
        - and order_ok
    )

    const cyc = csrFromEdges(
        3,
        true,
        [0, 1, 2],
        [1, 2, 0],
        [1.0, 1.0, 1.0]
    )
    const t_cyc = topoSort(cyc)
    const topo_cycle_ok = !t_cyc.is_dag

    const two_comp = csrFromEdges(
        5,
        true,
        [0, 1, 3],
        [1, 2, 4],
        [1.0, 1.0, 1.0]
    )
    const wcc = weakComponents(two_comp)
    const wcc_ok = (
        - wcc.count == 2
        - and wcc.comp_of[0] == wcc.comp_of[1]
        - and wcc.comp_of[1] == wcc.comp_of[2]
        - and wcc.comp_of[3] == wcc.comp_of[4]
        - and wcc.comp_of[0] != wcc.comp_of[3]
    )

    const scc_g = csrFromEdges(
        6,
        true,
        [0, 1, 2, 2, 3, 4, 5],
        [1, 2, 0, 3, 4, 5, 3],
        [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0]
    )
    const scc = tarjanScc(scc_g)
    const scc_same_a = scc.comp_of[0] == scc.comp_of[1] && scc.comp_of[1] == scc.comp_of[2]
    const scc_same_b = scc.comp_of[3] == scc.comp_of[4] && scc.comp_of[4] == scc.comp_of[5]
    const scc_ok = (
        - scc.count == 2
        - and scc_same_a
        - and scc_same_b
        - and scc.comp_of[0] != scc.comp_of[3]
    )

    const bip_even = csrFromEdges(
        4,
        false,
        [0, 1, 2, 3],
        [1, 2, 3, 0],
        [1.0, 1.0, 1.0, 1.0]
    )
    const bp_t = isBipartite(bip_even)
    const bipartite_true_ok = (
        - bp_t.is_bipartite
        - and bp_t.color[0] != bp_t.color[1]
        - and bp_t.color[1] != bp_t.color[2]
        - and bp_t.color[2] != bp_t.color[3]
        - and bp_t.color[3] != bp_t.color[0]
    )

    const bip_odd = csrFromEdges(
        3,
        false,
        [0, 1, 2],
        [1, 2, 0],
        [1.0, 1.0, 1.0]
    )
    const bp_f = isBipartite(bip_odd)
    const bipartite_false_ok = !bp_f.is_bipartite

    const kcore_g = csrFromEdges(
        6,
        false,
        [0, 0, 0, 1, 1, 2, 3, 4],
        [1, 2, 3, 2, 3, 3, 4, 5],
        [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0]
    )
    const core = kCore(kcore_g)
    const kcore_clique = (
        - core[0] == 3
        - and core[1] == 3
        - and core[2] == 3
        - and core[3] == 3
    )
    const kcore_ok = (
        - core.length == 6
        - and kcore_clique
        - and core[4] == 1
        - and core[5] == 1
    )

    return {
        bfs_ok,
        dfs_ok,
        topo_dag_ok,
        topo_cycle_ok,
        wcc_ok,
        scc_ok,
        bipartite_true_ok,
        bipartite_false_ok,
        kcore_ok
    }
}

function hasUniqueU32(xs: u32[]): bool {
    const sorted = copy(xs).sort().value

    return loop({ i: 1, ok: true }, {
        while: s => s.i < sorted.length && s.ok,
        next: s => {
            if (sorted[s.i] == sorted[s.i - 1]) {
                s.ok = false
            }

            s.i += 1
        },
        return: s => s.ok
    })
}

function checkTopoOrder(order: u32[], froms: u32[], tos: u32[]): bool {
    return loop({ i: 0, ok: true }, {
        while: s => s.i < froms.length && s.ok,
        next: s => {
            const pu = order.indexOf(froms[s.i])
            const pv = order.indexOf(tos[s.i])

            const missing = pu.is_null || pv.is_null

            if (missing || pu >= pv) {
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
            join(tempRoot, 'algos_path_test.zx'),
            `import {
    aStar,
    bellmanFord,
    bidirBfs,
    csrFromEdges,
    dijkstra,
    dijkstraPath,
    louvain,
    pageRank
} from "kit/graph"

import type { PathAlgosReport } from "./model"

export type Input = void

export type Output = PathAlgosReport

export default function checkPathAlgos(): Output {
    const uw = csrFromEdges(
        6,
        true,
        [0, 0, 1, 2, 3],
        [1, 2, 3, 4, 4],
        [1.0, 1.0, 1.0, 1.0, 1.0]
    )
    const bf_hit = bidirBfs(uw, 0, 4)
    const bf_miss = bidirBfs(uw, 0, 5)
    const bidir_found_ok = (
        - bf_hit.found
        - and bf_hit.cost == 2.0
        - and bf_hit.nodes.length == 3
        - and bf_hit.nodes[0] == 0
        - and bf_hit.nodes[2] == 4
    )
    const bidir_miss_ok = !bf_miss.found

    const wg = csrFromEdges(
        5,
        true,
        [0, 0, 1, 1, 2, 3],
        [1, 2, 2, 3, 3, 4],
        [2.0, 10.0, 1.0, 8.0, 2.0, 1.0]
    )
    const dj = dijkstra(wg, 0)
    const dijkstra_ok = (
        - approxEq(dj.dist[0], 0.0)
        - and approxEq(dj.dist[1], 2.0)
        - and approxEq(dj.dist[2], 3.0)
        - and approxEq(dj.dist[3], 5.0)
        - and approxEq(dj.dist[4], 6.0)
    )

    const dp = dijkstraPath(wg, 0, 4)
    const dp_miss = dijkstraPath(wg, 4, 0)
    const dijkstra_path_ok = (
        - dp.found
        - and approxEq(dp.cost, 6.0)
        - and dp.nodes.length == 5
        - and dp.nodes[0] == 0
        - and dp.nodes[4] == 4
        - and !dp_miss.found
    )

    const heur: f64[] = [4.0, 3.0, 2.0, 1.0, 0.0]
    const ap = aStar(wg, 0, 4, heur)
    const astar_ok = (
        - ap.found
        - and approxEq(ap.cost, dp.cost)
        - and ap.nodes[0] == 0
        - and ap.nodes[ap.nodes.length - 1] == 4
    )

    const neg_ok_g = csrFromEdges(
        4,
        true,
        [0, 0, 1, 2],
        [1, 2, 2, 3],
        [4.0, 5.0, -3.0, 2.0]
    )
    const bf_ok = bellmanFord(neg_ok_g, 0)
    const bellman_ok = (
        - !bf_ok.has_neg_cycle
        - and approxEq(bf_ok.dist[1], 4.0)
        - and approxEq(bf_ok.dist[2], 1.0)
        - and approxEq(bf_ok.dist[3], 3.0)
    )

    const neg_cyc_g = csrFromEdges(
        3,
        true,
        [0, 1, 2],
        [1, 2, 0],
        [1.0, -5.0, 2.0]
    )
    const bf_cyc = bellmanFord(neg_cyc_g, 0)
    const bellman_neg_cycle_ok = bf_cyc.has_neg_cycle

    const star = csrFromEdges(
        5,
        true,
        [1, 2, 3, 4],
        [0, 0, 0, 0],
        [1.0, 1.0, 1.0, 1.0]
    )
    const pr = pageRank(star, 0.85, 40)
    const pr_sum = loop({ i: 0, sum: 0.0, all_ok: true }, {
        while: s => s.i < pr.length,
        next: s => {
            if (!pr[s.i].is_finite || pr[s.i].is_negative) {
                s.all_ok = false
            }

            s.sum += pr[s.i]
            s.i += 1
        },
        return: s => ({ sum: s.sum, all_ok: s.all_ok })
    })
    const pagerank_ok = (
        - pr.length == 5
        - and pr_sum.all_ok
        - and (pr_sum.sum - 1.0).abs < 0.05
        - and pr[0] > pr[1]
    )

    const two_cliques = csrFromEdges(
        8,
        false,
        [0, 0, 0, 1, 1, 2, 4, 4, 4, 5, 5, 6, 3],
        [1, 2, 3, 2, 3, 3, 5, 6, 7, 6, 7, 7, 4],
        [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0]
    )
    const lv = louvain(two_cliques, 10)
    const c_a = lv.comm_of[0] == lv.comm_of[1] && lv.comm_of[1] == lv.comm_of[2] && lv.comm_of[2] == lv.comm_of[3]
    const c_b = lv.comm_of[4] == lv.comm_of[5] && lv.comm_of[5] == lv.comm_of[6] && lv.comm_of[6] == lv.comm_of[7]
    const louvain_ok = (
        - lv.communities >= 2
        - and lv.modularity.is_positive
        - and c_a
        - and c_b
        - and lv.comm_of[0] != lv.comm_of[4]
    )

    return {
        bidir_found_ok,
        bidir_miss_ok,
        dijkstra_ok,
        dijkstra_path_ok,
        astar_ok,
        bellman_ok,
        bellman_neg_cycle_ok,
        pagerank_ok,
        louvain_ok
    }
}

function approxEq(a: f64, b: f64): bool {
    return (a - b).abs < 0.000001
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.zx'),
            `import json from "std:json"
import process from "std:process"

import checkPathAlgos from "./algos_path_test"
import checkStructAlgos from "./algos_struct_test"
import checkDynamic from "./dynamic_test"

import type { GraphReport } from "./model"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    const report: GraphReport = {
        dynamic: checkDynamic(),
        struct_algos: checkStructAlgos(),
        path_algos: checkPathAlgos()
    }

    process.writeStdoutText(\`\${json.encode(report)}\\n\`)
}
`,
            'utf8'
        )

        const fmtMain = runCmd(
            zxcBin,
            [
                'format',
                '--write',
                'model.zx',
                'dynamic_test.zx',
                'algos_struct_test.zx',
                'algos_path_test.zx',
                'main.zx'
            ],
            tempRoot
        )
        assert.equal(fmtMain.ok, true, `zxc format failed:\n${fmtMain.stdout}\n${fmtMain.stderr}`)

        const chk = runCmd(zxcBin, ['check', 'main.rx', '--project', 'pkg.yaml'], tempRoot)
        assert.equal(chk.ok, true, `zxc check failed:\n${chk.stdout}\n${chk.stderr}`)

        const appBin = join(tempRoot, 'graph_app')
        const bld = runCmd(
            zxcBin,
            ['build', 'main.rx', '--project', 'pkg.yaml', '--mode', 'app', '--out', appBin],
            tempRoot
        )
        assert.equal(bld.ok, true, `zxc build failed:\n${bld.stdout}\n${bld.stderr}`)

        const run = runCmd(appBin, [], tempRoot)
        assert.equal(run.ok, true, `graph_app failed:\n${run.stdout}\n${run.stderr}`)

        const firstLine = run.stdout.trim().split(/\r?\n/)[0]
        const actual = JSON.parse(firstLine)
        assert.deepEqual(actual, {
            dynamic: {
                mode_ok: true,
                directed_ok: true,
                undirected_ok: true,
                mixed_ok: true,
                multi_ok: true,
                csr_match_ok: true
            },
            struct_algos: {
                bfs_ok: true,
                dfs_ok: true,
                topo_dag_ok: true,
                topo_cycle_ok: true,
                wcc_ok: true,
                scc_ok: true,
                bipartite_true_ok: true,
                bipartite_false_ok: true,
                kcore_ok: true
            },
            path_algos: {
                bidir_found_ok: true,
                bidir_miss_ok: true,
                dijkstra_ok: true,
                dijkstra_path_ok: true,
                astar_ok: true,
                bellman_ok: true,
                bellman_neg_cycle_ok: true,
                pagerank_ok: true,
                louvain_ok: true
            }
        })
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})
