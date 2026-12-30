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
    assert.ok(zxcBin, 'usage: text_test.ts <zxcBin> [repoRoot]')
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

test('packages/kit KIT-4 text and search modules work end-to-end', () => {
    assert.ok(zxcBin, 'usage: text_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-kit-text-'))
    try {
        mkdirSync(join(tempRoot, 'pkgs'), { recursive: true })
        cpSync(join(repoRoot, 'packages', 'kit'), join(tempRoot, 'pkgs', 'kit'), { recursive: true })

        writeFileSync(
            join(tempRoot, 'pkg.yaml'),
            `name: kit_text_consumer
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

export type TrieReport = {
    empty_ok: bool,
    add_flags_ok: bool,
    has_ok: bool,
    longest_ok: bool,
    prefix_words: string[],
    all_words: string[],
    after_delete_ok: bool,
    after_delete_words: string[]
}

export type TrieMapReport = {
    empty_ok: bool,
    put_flags_ok: bool,
    get_ok: bool,
    longest_ok: bool,
    prefix_keys: string[],
    prefix_vals: u64[],
    after_delete_ok: bool,
    ord_ok: bool,
    ord_tags: string[]
}

export type SuffixArrayReport = {
    empty_ok: bool,
    banana_ok: bool,
    banana_offsets: u32[],
    banana_lrs: string,
    miss_ok: bool,
    miss_offsets: u32[],
    miss_lrs: string,
    multi_doc_map_ok: bool,
    multi_no_bleed_ok: bool,
    multi_aba_docs: u32[]
}

export type InvertedIndexReport = {
    postings_ok: bool,
    and_ids: u32[],
    or_ids: u32[],
    and_not_ids: u32[],
    text_docs_ok: bool,
    ord_and_tags: string[],
    ord_or_tags: string[],
    ord_not_tags: string[]
}

export type SymSpellReport = {
    dist_ok: bool,
    freq_accum_ok: bool,
    exact_word: string,
    transp_word: string,
    two_edit_word: string,
    ranked_words: string[],
    limit_ok: bool,
    utf8_word: string,
    utf8_dist: u32
}

export type FuzzyMapReport = {
    myers_short_ok: bool,
    myers_long_ok: bool,
    exact_ok: bool,
    best_key: string,
    best_dist: u32,
    topk_keys: string[],
    topk_dists: u32[],
    ord_ok: bool,
    ord_keys: string[]
}

export type TextReport = {
    trie: TrieReport,
    trie_map: TrieMapReport,
    suffix_array: SuffixArrayReport,
    inverted_index: InvertedIndexReport,
    symspell: SymSpellReport,
    fuzzy_map: FuzzyMapReport
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'tries_test.zx'),
            `import {
    add,
    deleteWord,
    empty,
    has,
    longestPrefix,
    wordsWithPrefix
} from "kit/trie"
import {
    deleteKey,
    empty as tmEmpty,
    entriesWithPrefix,
    get,
    longestPrefix as tmLongest,
    put
} from "kit/trie_map"

import type { TrieMap } from "kit/trie_map"

import type { Order, TrieMapReport, TrieReport } from "./model"

export type TriesBundle = {
    trie: TrieReport,
    trie_map: TrieMapReport
}

export type Input = void

export type Output = TriesBundle

export default function checkTries(): Output {
    return {
        trie: testTrie(),
        trie_map: testTrieMap()
    }
}

function testTrie(): TrieReport {
    const empty_t = empty()
    const empty_words = wordsWithPrefix(empty_t, "").collect()
    const empty_ok = (
        - empty_t.size.is_zero
        - and !has(empty_t, "a")
        - and longestPrefix(empty_t, "abc").is_empty
        - and empty_words.is_empty
    )

    const t = empty()
    const a1 = add(mut t, "apple")
    const a2 = add(mut t, "apple")
    const a3 = add(mut t, "app")
    const a4 = add(mut t, "apply")
    const a5 = add(mut t, "apricot")
    const a6 = add(mut t, "bandana")
    const a7 = add(mut t, "band")
    const a8 = add(mut t, "b")
    const a9 = add(mut t, "banana")
    const a10 = add(mut t, "car")
    const a11 = add(mut t, "")

    const add_flags_ok = (
        - a1
        - and !a2
        - and a3
        - and a4
        - and a5
        - and a6
        - and a7
        - and a8
        - and a9
        - and a10
        - and a11
        - and t.size == 10
    )

    const has_ok = (
        - has(t, "app")
        - and has(t, "apple")
        - and has(t, "apply")
        - and has(t, "apricot")
        - and has(t, "band")
        - and has(t, "bandana")
        - and has(t, "b")
        - and has(t, "banana")
        - and has(t, "car")
        - and has(t, "")
        - and !has(t, "ap")
        - and !has(t, "ban")
        - and !has(t, "zebra")
    )

    const longest_ok = (
        - longestPrefix(t, "application") == "app"
        - and longestPrefix(t, "applying") == "apply"
        - and longestPrefix(t, "apples") == "apple"
        - and longestPrefix(t, "bandit") == "band"
        - and longestPrefix(t, "bandanas") == "bandana"
        - and longestPrefix(t, "zz").is_empty
    )

    const prefix_words = wordsWithPrefix(t, "ap").collect()
    const all_words = wordsWithPrefix(t, "").collect()

    const d_miss = deleteWord(mut t, "missing")
    const d_apply = deleteWord(mut t, "apply")
    const d_app = deleteWord(mut t, "app")
    const d_empty = deleteWord(mut t, "")
    const d_repeat = deleteWord(mut t, "app")

    const after_delete_ok = (
        - !d_miss
        - and d_apply
        - and d_app
        - and d_empty
        - and !d_repeat
        - and t.size == 7
        - and !has(t, "app")
        - and !has(t, "apply")
        - and !has(t, "")
        - and has(t, "apple")
        - and has(t, "apricot")
    )

    const after_delete_words = wordsWithPrefix(t, "ap").collect()

    return {
        empty_ok,
        add_flags_ok,
        has_ok,
        longest_ok,
        prefix_words,
        all_words,
        after_delete_ok,
        after_delete_words
    }
}

function testTrieMap(): TrieMapReport {
    const empty_tm: TrieMap<u64> = tmEmpty()
    const empty_ok = (
        - empty_tm.size.is_zero
        - and get(empty_tm, "a").is_null
        - and tmLongest(empty_tm, "abc").is_null
    )

    const tm: TrieMap<u64> = tmEmpty()
    const p1 = put(mut tm, "apple", 10)
    const p2 = put(mut tm, "apple", 11)
    const p3 = put(mut tm, "app", 5)
    const p4 = put(mut tm, "apply", 20)
    const p5 = put(mut tm, "apricot", 30)
    const p6 = put(mut tm, "bat", 40)

    const put_flags_ok = (
        - !p1
        - and p2
        - and !p3
        - and !p4
        - and !p5
        - and !p6
        - and tm.size == 5
    )

    const g_apple = get(tm, "apple")
    const g_app = get(tm, "app")
    const g_apply = get(tm, "apply")
    const g_apricot = get(tm, "apricot")
    const g_bat = get(tm, "bat")
    const get_ok = (
        - g_apple.is_not_null
        - and g_apple == 11
        - and g_app.is_not_null
        - and g_app == 5
        - and g_apply.is_not_null
        - and g_apply == 20
        - and g_apricot.is_not_null
        - and g_apricot == 30
        - and g_bat.is_not_null
        - and g_bat == 40
        - and get(tm, "ap").is_null
    )

    const lp1 = tmLongest(tm, "applying")
    const lp2 = tmLongest(tm, "appstore")
    const lp3 = tmLongest(tm, "zz")

    const longest_ok = (
        - lp1.is_not_null
        - and lp1.value == "apply"
        - and lp1.part == 20
        - and lp2.is_not_null
        - and lp2.value == "app"
        - and lp2.part == 5
        - and lp3.is_null
    )

    const ap_entries = entriesWithPrefix(tm, "ap").collect()
    const prefix_keys = ap_entries.map(e => e.value).value
    const prefix_vals = ap_entries.map(e => e.part).value

    const d_miss = deleteKey(mut tm, "missing")
    const d_app = deleteKey(mut tm, "app")
    const re_put = put(mut tm, "apricot_pie", 99)

    const g_pie = get(tm, "apricot_pie")
    const after_delete_ok = (
        - d_miss.is_null
        - and d_app.is_not_null
        - and d_app == 5
        - and !re_put
        - and tm.size == 5
        - and get(tm, "app").is_null
        - and g_pie.is_not_null
        - and g_pie == 99
    )

    const om: TrieMap<Order> = tmEmpty()
    const op1 = put(mut om, "ord:a", { id: 1, tag: "alpha", amount: 100 })
    const op2 = put(mut om, "ord:c", { id: 3, tag: "gamma", amount: 300 })
    const op3 = put(mut om, "ord:b", { id: 2, tag: "beta", amount: 200 })
    const od = deleteKey(mut om, "ord:b")
    const og = get(om, "ord:a")
    const ord_tags = entriesWithPrefix(om, "ord:").map(e => e.part.tag).collect()

    const ord_ok = (
        - !op1
        - and !op2
        - and !op3
        - and od.is_not_null
        - and od.tag == "beta"
        - and og.is_not_null
        - and og.tag == "alpha"
        - and om.size == 2
    )

    return {
        empty_ok,
        put_flags_ok,
        get_ok,
        longest_ok,
        prefix_keys,
        prefix_vals,
        after_delete_ok,
        ord_ok,
        ord_tags
    }
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'index_search_test.zx'),
            `import {
    fromDocs,
    fromTextDocs,
    postingsOf,
    queryAnd,
    queryAndIds,
    queryAndNot,
    queryAndNotIds,
    queryOr,
    queryOrIds
} from "kit/inverted_index"
import {
    build,
    buildMulti,
    contains,
    count,
    docOfOffset,
    findAll,
    longestRepeatedSubstring
} from "kit/suffix_array"

import type { InvertedIndexReport, Order, SuffixArrayReport } from "./model"

export type IndexSearchBundle = {
    suffix_array: SuffixArrayReport,
    inverted_index: InvertedIndexReport
}

export type Input = void

export type Output = IndexSearchBundle

export default function checkIndexSearch(): Output {
    return {
        suffix_array: testSuffixArray(),
        inverted_index: testInvertedIndex()
    }
}

function testSuffixArray(): SuffixArrayReport {
    const empty_sa = build("")
    const empty_ok = (
        - !contains(empty_sa, "a")
        - and count(empty_sa, "a").is_zero
        - and findAll(empty_sa, "a").is_empty
        - and longestRepeatedSubstring(empty_sa).is_empty
    )

    const ban = build("banana")
    const banana_offsets = copy(findAll(ban, "ana")).sort().value
    const banana_lrs = longestRepeatedSubstring(ban)
    const banana_ok = (
        - contains(ban, "ana")
        - and contains(ban, "nan")
        - and !contains(ban, "xyz")
        - and count(ban, "ana") == 2
        - and count(ban, "a") == 3
        - and count(ban, "nana") == 1
    )

    const miss = build("mississippi")
    const miss_offsets = copy(findAll(miss, "issi")).sort().value
    const miss_lrs = longestRepeatedSubstring(miss)
    const miss_ok = (
        - count(miss, "issi") == 2
        - and count(miss, "i") == 4
        - and !contains(miss, "zzz")
    )

    const multi = buildMulti(["ababa", "babab", "zzzzz"])
    const d0a = docOfOffset(multi, 0)
    const d0b = docOfOffset(multi, 4)
    const d1a = docOfOffset(multi, 6)
    const d1b = docOfOffset(multi, 10)
    const d2a = docOfOffset(multi, 12)
    const d2b = docOfOffset(multi, 16)
    const doc_ok_0 = (
        - d0a.is_not_null
        - and d0a == 0
        - and d0b.is_not_null
        - and d0b == 0
    )
    const doc_ok_1 = (
        - d1a.is_not_null
        - and d1a == 1
        - and d1b.is_not_null
        - and d1b == 1
    )
    const doc_ok_2 = (
        - d2a.is_not_null
        - and d2a == 2
        - and d2b.is_not_null
        - and d2b == 2
    )
    const sep_ok = docOfOffset(multi, 5).is_null && docOfOffset(multi, 11).is_null

    const multi_doc_map_ok = (
        - doc_ok_0
        - and doc_ok_1
        - and doc_ok_2
        - and sep_ok
    )

    const multi_lrs = longestRepeatedSubstring(multi)
    const multi_no_bleed_ok = multi_lrs.bytes.length <= 4 && count(multi, "baba") == 2
    const aba_hits = findAll(multi, "aba")

    const multi_aba_docs0: u32[] = Array.withCapacity(aba_hits.length)

    const multi_aba_docs = loop({ i: 0, out: multi_aba_docs0 }, {
        while: s => s.i < aba_hits.length,
        next: s => {
            const did = docOfOffset(multi, aba_hits[s.i])

            if (did.is_not_null) {
                s.out = s.out.push(did).value
            }

            s.i += 1
        },
        return: s => copy(s.out).sort().value
    })

    return {
        empty_ok,
        banana_ok,
        banana_offsets,
        banana_lrs,
        miss_ok,
        miss_offsets,
        miss_lrs,
        multi_doc_map_ok,
        multi_no_bleed_ok,
        multi_aba_docs
    }
}

function testInvertedIndex(): InvertedIndexReport {
    const docs: u64[] = [10, 20, 30, 40, 50, 60]
    const doc_terms: string[][] = [
        ["common", "rare", "common"],
        ["common", "mid"],
        ["common", "mid", "exclude"],
        ["common", "rare", "mid"],
        ["mid", "exclude"],
        ["common", "rare", "mid", "exclude"]
    ]

    const idx = fromDocs(docs, doc_terms)
    const p_common = postingsOf(idx, "common")
    const p_rare = postingsOf(idx, "rare")
    const p_miss = postingsOf(idx, "missing")

    const pc_ok = (
        - p_common.length == 5
        - and p_common[0] == 0
        - and p_common[1] == 1
        - and p_common[2] == 2
        - and p_common[3] == 3
        - and p_common[4] == 5
    )
    const pr_ok = (
        - p_rare.length == 3
        - and p_rare[0] == 0
        - and p_rare[1] == 3
        - and p_rare[2] == 5
    )
    const postings_ok = pc_ok && pr_ok && p_miss.is_empty

    const and_ids = queryAndIds(idx, ["common", "rare", "mid"])
    const or_ids = queryOrIds(idx, ["rare", "exclude"])
    const and_not_ids = queryAndNotIds(idx, ["common", "mid"], ["exclude"])

    const tidx = fromTextDocs(
        [100, 200, 300],
        ["alpha beta gamma", "alpha delta", "beta gamma epsilon"]
    )
    const t_and = queryAnd(tidx, ["beta", "gamma"])
    const t_or = queryOr(tidx, ["delta", "epsilon"])
    const t_not = queryAndNot(tidx, ["alpha"], ["delta"])
    const t_and_ok = t_and.length == 2 && t_and[0] == 100 && t_and[1] == 300
    const t_or_ok = t_or.length == 2 && t_or[0] == 200 && t_or[1] == 300
    const t_not_ok = t_not.is_single && t_not[0] == 100
    const text_docs_ok = t_and_ok && t_or_ok && t_not_ok

    const ord_docs: Order[] = [
        { id: 1, tag: "o1", amount: 10 },
        { id: 2, tag: "o2", amount: 20 },
        { id: 3, tag: "o3", amount: 30 },
        { id: 4, tag: "o4", amount: 40 }
    ]
    const ord_terms: string[][] = [
        ["vip", "rush"],
        ["vip", "hold"],
        ["rush", "bulk"],
        ["vip", "rush", "hold"]
    ]
    const oidx = fromDocs(ord_docs, ord_terms)
    const ord_and_tags = queryAnd(oidx, ["vip", "rush"]).map(o => o.tag).value
    const ord_or_tags = queryOr(oidx, ["hold", "bulk"]).map(o => o.tag).value
    const ord_not_tags = queryAndNot(oidx, ["vip", "rush"], ["hold"]).map(o => o.tag).value

    return {
        postings_ok,
        and_ids,
        or_ids,
        and_not_ids,
        text_docs_ok,
        ord_and_tags,
        ord_or_tags,
        ord_not_tags
    }
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'fuzzy_test.zx'),
            `import {
    empty,
    getBest,
    getExact,
    myersDistance,
    put,
    searchTopK
} from "kit/fuzzy_map"
import { addWord, create, damerauDistance, lookup } from "kit/symspell"

import type { FuzzyMap } from "kit/fuzzy_map"

import type { FuzzyMapReport, Order, SymSpellReport } from "./model"

export type FuzzyBundle = {
    symspell: SymSpellReport,
    fuzzy_map: FuzzyMapReport
}

export type Input = void

export type Output = FuzzyBundle

export default function checkFuzzy(): Output {
    return {
        symspell: testSymSpell(),
        fuzzy_map: testFuzzyMap()
    }
}

function testSymSpell(): SymSpellReport {
    const dist_ok = (
        - damerauDistance("abc", "abc", 2).is_zero
        - and damerauDistance("ac", "abc", 2) == 1
        - and damerauDistance("abcd", "abc", 2) == 1
        - and damerauDistance("axc", "abc", 2) == 1
        - and damerauDistance("acb", "abc", 2) == 1
        - and damerauDistance("axcy", "abc", 2) == 2
        - and damerauDistance("abcdef", "xyz", 2) > 2
    )

    const sp0 = create(2)

    mut sp = sp0
    addWord(mut sp, "hello", 10)
    addWord(mut sp, "hello", 5)
    addWord(mut sp, "the", 50)
    addWord(mut sp, "help", 30)
    addWord(mut sp, "held", 80)
    addWord(mut sp, "helm", 20)
    addWord(mut sp, "café", 12)

    const exact_hits = lookup(sp, "hello", 2, 5)
    const freq_accum_ok = exact_hits.is_not_empty && exact_hits[0].freq == 15
    const exact_word = exact_hits.is_not_empty ? exact_hits[0].word : ""

    const transp_hits = lookup(sp, "hte", 2, 5)
    const transp_word = transp_hits.is_not_empty ? transp_hits[0].word : ""

    const two_hits = lookup(sp, "hxllx", 2, 5)
    const two_edit_word = two_hits.is_not_empty ? two_hits[0].word : ""

    const rank_hits = lookup(sp, "hela", 1, 5)
    const ranked_words = rank_hits.map(h => h.word).value

    const lim_hits = lookup(sp, "hela", 2, 2)
    const limit_ok = lim_hits.length == 2

    const utf8_hits = lookup(sp, "cafe", 2, 5)
    const utf8_word = utf8_hits.is_not_empty ? utf8_hits[0].word : ""
    const utf8_dist = utf8_hits.is_not_empty ? utf8_hits[0].distance : 99

    return {
        dist_ok,
        freq_accum_ok,
        exact_word,
        transp_word,
        two_edit_word,
        ranked_words,
        limit_ok,
        utf8_word,
        utf8_dist
    }
}

function testFuzzyMap(): FuzzyMapReport {
    const myers_short_ok = (
        - myersDistance("", "abc") == 3
        - and myersDistance("abc", "abc").is_zero
        - and myersDistance("kitten", "sitting") == 3
        - and myersDistance("saturday", "sunday") == 3
        - and myersDistance("ab", "acb") == 1
    )

    const long_a = "abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz0123456789"
    const long_b = "abcdefghijklmnopqrstuvwxyz0123456789abXdefghijklmnopqrstuvwxyz012345678Y"
    const myers_long_ok = myersDistance(long_a, long_b) == 2

    const fm: FuzzyMap<u64> = empty()
    const p1 = put(mut fm, "apple", 10)
    const p2 = put(mut fm, "apple", 15)
    const p3 = put(mut fm, "apply", 20)
    const p4 = put(mut fm, "ample", 30)
    const p5 = put(mut fm, "banana", 40)

    const apple_exact = getExact(fm, "apple")
    const exact_ok = (
        - !p1
        - and p2
        - and !p3
        - and !p4
        - and !p5
        - and apple_exact.is_not_null
        - and apple_exact == 15
        - and getExact(fm, "missing").is_null
    )

    const best = getBest(fm, "aple", 2)
    const best_key = best.is_not_null ? best.key : ""
    const best_dist = best.is_not_null ? best.distance : 99

    const topk = searchTopK(fm, "applx", 2, 3)
    const topk_keys = topk.map(h => h.key).value
    const topk_dists = topk.map(h => h.distance).value

    const ofm: FuzzyMap<Order> = empty()
    const op1 = put(mut ofm, "widget", { id: 1, tag: "w1", amount: 10 })
    const op2 = put(mut ofm, "gadget", { id: 2, tag: "g2", amount: 20 })
    const ob = getBest(ofm, "widgt", 2)
    const oexact = getExact(ofm, "gadget")
    const ord_keys = searchTopK(ofm, "widgt", 2, 2).map(h => h.key).value

    const ord_ok = (
        - !op1
        - and !op2
        - and ob.is_not_null
        - and ob.value.tag == "w1"
        - and oexact.is_not_null
        - and oexact.tag == "g2"
    )

    return {
        myers_short_ok,
        myers_long_ok,
        exact_ok,
        best_key,
        best_dist,
        topk_keys,
        topk_dists,
        ord_ok,
        ord_keys
    }
}
`,
            'utf8'
        )

        writeFileSync(
            join(tempRoot, 'main.zx'),
            `import json from "std:json"
import process from "std:process"

import checkFuzzy from "./fuzzy_test"
import checkIndexSearch from "./index_search_test"
import checkTries from "./tries_test"

import type { TextReport } from "./model"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    const tries = checkTries()
    const is = checkIndexSearch()
    const fz = checkFuzzy()

    const report: TextReport = {
        trie: tries.trie,
        trie_map: tries.trie_map,
        suffix_array: is.suffix_array,
        inverted_index: is.inverted_index,
        symspell: fz.symspell,
        fuzzy_map: fz.fuzzy_map
    }

    process.writeStdoutText(\`\${json.encode(report)}\\n\`)
}
`,
            'utf8'
        )

        const fmtMain = runCmd(
            zxcBin,
            ['format', '--write', 'model.zx', 'tries_test.zx', 'index_search_test.zx', 'fuzzy_test.zx', 'main.zx'],
            tempRoot
        )
        assert.equal(fmtMain.ok, true, `zxc format failed:\n${fmtMain.stdout}\n${fmtMain.stderr}`)

        const chk = runCmd(zxcBin, ['check', 'main.rx', '--project', 'pkg.yaml'], tempRoot)
        assert.equal(chk.ok, true, `zxc check failed:\n${chk.stdout}\n${chk.stderr}`)

        const appBin = join(tempRoot, 'text_app')
        const bld = runCmd(
            zxcBin,
            ['build', 'main.rx', '--project', 'pkg.yaml', '--mode', 'app', '--out', appBin],
            tempRoot
        )
        assert.equal(bld.ok, true, `zxc build failed:\n${bld.stdout}\n${bld.stderr}`)

        const run = runCmd(appBin, [], tempRoot)
        assert.equal(run.ok, true, `text_app failed:\n${run.stdout}\n${run.stderr}`)

        const firstLine = run.stdout.trim().split(/\r?\n/)[0]
        const actual = JSON.parse(firstLine)
        assert.deepEqual(actual, {
            trie: {
                empty_ok: true,
                add_flags_ok: true,
                has_ok: true,
                longest_ok: true,
                prefix_words: ['app', 'apple', 'apply', 'apricot'],
                all_words: ['', 'app', 'apple', 'apply', 'apricot', 'b', 'banana', 'band', 'bandana', 'car'],
                after_delete_ok: true,
                after_delete_words: ['apple', 'apricot']
            },
            trie_map: {
                empty_ok: true,
                put_flags_ok: true,
                get_ok: true,
                longest_ok: true,
                prefix_keys: ['app', 'apple', 'apply', 'apricot'],
                prefix_vals: [5, 11, 20, 30],
                after_delete_ok: true,
                ord_ok: true,
                ord_tags: ['alpha', 'gamma']
            },
            suffix_array: {
                empty_ok: true,
                banana_ok: true,
                banana_offsets: [1, 3],
                banana_lrs: 'ana',
                miss_ok: true,
                miss_offsets: [1, 4],
                miss_lrs: 'issi',
                multi_doc_map_ok: true,
                multi_no_bleed_ok: true,
                multi_aba_docs: [0, 0, 1]
            },
            inverted_index: {
                postings_ok: true,
                and_ids: [3, 5],
                or_ids: [0, 2, 3, 4, 5],
                and_not_ids: [1, 3],
                text_docs_ok: true,
                ord_and_tags: ['o1', 'o4'],
                ord_or_tags: ['o2', 'o3', 'o4'],
                ord_not_tags: ['o1']
            },
            symspell: {
                dist_ok: true,
                freq_accum_ok: true,
                exact_word: 'hello',
                transp_word: 'the',
                two_edit_word: 'hello',
                ranked_words: ['held', 'help', 'helm'],
                limit_ok: true,
                utf8_word: 'café',
                utf8_dist: 2
            },
            fuzzy_map: {
                myers_short_ok: true,
                myers_long_ok: true,
                exact_ok: true,
                best_key: 'ample',
                best_dist: 1,
                topk_keys: ['apple', 'apply', 'ample'],
                topk_dists: [1, 1, 2],
                ord_ok: true,
                ord_keys: ['widget']
            }
        })
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})
