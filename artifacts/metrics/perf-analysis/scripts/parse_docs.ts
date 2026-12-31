import type { MetricRow, PerfSnapshot, WaveRecord } from './model.ts'

import { execFileSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import loadBaselineWaves, { buildMetricRow } from './baseline_waves.ts'

const WAVE_ROW_RE = /^\|\s*\*\*Wave\s+(\d+)\*\*（([^）]+)）\s*\|(.+)\|\s*$/

function stripMarkdown(raw: string): string {
    return raw.replaceAll('**', '').replaceAll('`', '').trim()
}

function matchFirst(source: string, pattern: RegExp): string | null {
    const matched = pattern.exec(source)

    return matched ? matched[1].trim() : null
}

function combineTimeRss(time_text: string | null, rss_text: string | null): string | null {
    if (time_text && rss_text) return `${time_text} / ${rss_text}`
    if (time_text) return time_text
    if (rss_text) return rss_text
    return null
}

function parseDynamicWaveRow(args: {
    id: number
    summary: string
    cells: Array<string>
    repo_root: string
}): WaveRecord {
    const { id, summary, cells, repo_root } = args
    const bin_cell = stripMarkdown(cells[0] ?? '')
    const wall_cell = stripMarkdown(cells[1] ?? '')
    const rss_cell = stripMarkdown(cells[3] ?? '')
    const verify_cell = stripMarkdown(cells[5] ?? '')
    const wave_doc_path = join(repo_root, 'docs', '自举执行计划', 'waves', `wave-${id}.md`)
    const wave_doc = existsSync(wave_doc_path) ? readFileSync(wave_doc_path, 'utf8') : ''

    const bootstrap_bin = matchFirst(bin_cell, /([0-9.]+)\s*MB/i)
    const calc_bin = matchFirst(bin_cell, /calc\s*([0-9,]+\s*B)/i)
    const bins: Array<MetricRow> = [
        buildMetricRow({
            key: 'bootstrap',
            series: 'bins:bootstrap',
            dot: bootstrap_bin ? 'dot-bin' : 'dot-miss',
            raw_text: bootstrap_bin ? `${bootstrap_bin} MB` : '未记',
            missing: !bootstrap_bin
        }),
        buildMetricRow({
            key: 'calc',
            series: 'bins:calc',
            dot: calc_bin ? 'dot-bin' : 'dot-miss',
            raw_text: calc_bin ?? '未记',
            missing: !calc_bin
        })
    ]

    const smoke_wall = matchFirst(wave_doc, /wall=([0-9.]+s)/)
    const smoke_rss = matchFirst(rss_cell, /smoke\s*([0-9.]+\s*M[i]?B)/i)
    const main_wall = matchFirst(wall_cell, /main\s*([0-9.–-]+s)/i)
    const main_rss = matchFirst(rss_cell, /main\s*冷?\s*([0-9.–-]+\s*M[i]?B)/i)
    const exec_wall = matchFirst(wall_cell, /execution\s*([0-9.–-]+s)/i)
    const exec_rss = matchFirst(rss_cell, /execution\s*([0-9.–-]+\s*M[i]?B)/i)

    const to_zig: Array<MetricRow> = []
    const smoke_pair = combineTimeRss(smoke_wall, smoke_rss)
    const main_pair = combineTimeRss(main_wall, main_rss)
    const exec_pair = combineTimeRss(exec_wall, exec_rss)

    if (smoke_pair) {
        to_zig.push(buildMetricRow({ key: 'smoke', series: 'to_zig:smoke', dot: 'dot-zig', raw_text: smoke_pair }))
    }

    if (main_pair) {
        to_zig.push(buildMetricRow({ key: 'main 冷', series: 'to_zig:main', dot: 'dot-cold', raw_text: main_pair }))
    }

    if (exec_pair) {
        to_zig.push(buildMetricRow({ key: 'exec 冷', series: 'to_zig:exec', dot: 'dot-exec', raw_text: exec_pair }))
    }

    const user_cold_pair = combineTimeRss(
        matchFirst(wall_cell, /用户空冷\s*([0-9.–-]+s)/),
        matchFirst(rss_cell, /用户空冷\s*([0-9.–-]+\s*M[i]?B)/)
    )
    const user_b1_pair = combineTimeRss(
        matchFirst(wall_cell, /B1(?:（[^）]+）)?\s*([0-9.–-]+s)/),
        matchFirst(rss_cell, /B1\s*([0-9.–-]+\s*M[i]?B)/)
    )
    const user_inc_pair = combineTimeRss(
        matchFirst(wall_cell, /增量\s*([0-9.–-]+s)/),
        matchFirst(rss_cell, /暖\s*([0-9.–-]+\s*M[i]?B)/)
    )
    const user_warm_pair = combineTimeRss(
        matchFirst(wall_cell, /热\s*([0-9.–-]+\s*(?:ms|s))/),
        matchFirst(rss_cell, /热\s*([0-9.–-]+\s*M[i]?B)/)
    )

    const user_bin: Array<MetricRow> = [
        buildMetricRow({
            key: '全冷',
            series: 'user_bin:cold',
            dot: user_cold_pair ? 'dot-cold' : 'dot-miss',
            raw_text: user_cold_pair ?? '未测',
            missing: !user_cold_pair
        }),
        buildMetricRow({
            key: 'B1',
            series: 'user_bin:b1',
            dot: user_b1_pair ? 'dot-b1' : 'dot-miss',
            raw_text: user_b1_pair ?? '未测',
            missing: !user_b1_pair
        }),
        ...(user_inc_pair
            ? [buildMetricRow({ key: '暖增量', series: 'user_bin:inc', dot: 'dot-warm', raw_text: user_inc_pair })]
            : []),
        buildMetricRow({
            key: '热无改',
            series: 'user_bin:warm',
            dot: user_warm_pair ? 'dot-warm' : 'dot-miss',
            raw_text: user_warm_pair ?? '未记',
            missing: !user_warm_pair
        })
    ]

    const boot_cold_pair = combineTimeRss(
        matchFirst(wall_cell, /自举全(?:空)?冷[^0-9]*([0-9.–-]+s)/),
        matchFirst(rss_cell, /自举(?:全空)?冷\s*([0-9.–-]+\s*[GM]i?B)/)
    )
    const boot_bin: Array<MetricRow> = [
        buildMetricRow({
            key: '全冷',
            series: 'boot_bin:cold',
            dot: boot_cold_pair ? 'dot-cold' : 'dot-miss',
            raw_text: boot_cold_pair ?? '未测',
            missing: !boot_cold_pair
        })
    ]

    const contract_count = matchFirst(verify_cell, /test-ownership-contracts\s*([0-9]+\/[0-9]+)/)
    const status_items = [
        verify_cell.includes('stage2 == stage3') || verify_cell.includes('按位不动点') ? 'stage2==3' : 'Tier 1 PASS',
        ...(contract_count ? [`合约 ${contract_count}`] : [])
    ]

    const clean_summary = stripMarkdown(summary)
    const colon_index = clean_summary.indexOf('：')
    const headline = colon_index >= 0 ? clean_summary.slice(colon_index + 1).trim() : clean_summary
    const parts_summary = headline
        .split(/(?<!=)\s*\+\s*|\s*·\s*/)
        .map(segment => segment.trim())
        .filter(segment => segment.length > 0)
    const title = parts_summary[0] ?? clean_summary
    const notes = parts_summary.slice(1, 3)

    return {
        id,
        wave: `W${id}`,
        phase: clean_summary.includes('P0') ? 'p0' : 'opt',
        phase_label: clean_summary.includes('Step B') ? 'P0 Step B' : clean_summary.includes('P0') ? 'P0 专项' : '常规',
        title,
        notes,
        bins,
        to_zig,
        user_bin,
        boot_bin,
        status: status_items
    }
}

function readGitHead(repo_root: string): string {
    try {
        return execFileSync('git', ['-C', repo_root, 'rev-parse', '--short', 'HEAD'], {
            encoding: 'utf8'
        }).trim()
    } catch {
        return 'unknown'
    }
}

function readWaveCommitTimes(repo_root: string): Map<number, string> {
    const result = new Map<number, string>()

    try {
        const output = execFileSync(
            'git',
            [
                '-C',
                repo_root,
                '-c',
                'core.quotepath=false',
                'log',
                '--diff-filter=A',
                '--name-only',
                '--format=COMMIT:%cI',
                '--',
                'docs/自举执行计划/waves/wave-*.md'
            ],
            { encoding: 'utf8' }
        )

        let current_time = ''

        for (const raw_line of output.split(/\r?\n/)) {
            const line = raw_line.trim()

            if (!line) continue

            if (line.startsWith('COMMIT:')) {
                current_time = line.slice('COMMIT:'.length).trim()
                continue
            }

            const matched = /wave-(\d+)\.md$/.exec(line)

            if (matched && current_time) {
                const wave_id = Number(matched[1])

                if (!result.has(wave_id)) {
                    result.set(wave_id, current_time)
                }
            }
        }
    } catch {
        return result
    }

    return result
}

function parseWaveHeaderTitle(clean: string): string | null {
    const raw = matchFirst(clean, /^#\s+Wave\s+\d+(?:\s+Summary)?\s*(?:[:：—-]\s*|\s+)(.+)$/m)

    if (!raw) return null

    if (raw.startsWith('(') && raw.endsWith(')')) {
        let depth = 0
        let balanced = true

        for (let i = 0; i < raw.length; i += 1) {
            if (raw[i] === '(') depth += 1
            else if (raw[i] === ')') depth -= 1

            if (depth === 0 && i < raw.length - 1) {
                balanced = false
                break
            }
        }

        if (balanced && depth === 0) return raw.slice(1, -1).trim()
    }

    return raw
}

function parseSmokeMetrics(clean: string): { wall: string | null; rss: string | null } {
    const wall_eq = matchFirst(clean, /\bwall=([0-9.]+s)/i)
    const rss_eq = matchFirst(clean, /\bmax_rss=([0-9.]+\s*M[i]?B)/i)

    if (wall_eq && rss_eq) return { wall: wall_eq, rss: rss_eq }

    const pair = /\bsmoke_stage1(?:\.py)?(?:\([^)\n]*\))?\s*[:=][^\n]*?([0-9.]+s)\s*\/\s*([0-9.]+\s*M[i]?B)/i.exec(
        clean
    )
    const wall_fallback =
        wall_eq ??
        (pair ? pair[1].trim() : null) ??
        (() => {
            const m = /\bsmoke_stage1(?:\.py)?(?:\([^)\n]*\))?\s*[:=][^\n]*?\bwall\s+([0-9.]+)(?:s\b|\/)/i.exec(clean)

            return m ? `${m[1]}s` : null
        })()
    const rss_fallback =
        rss_eq ??
        (pair ? pair[2].trim() : null) ??
        (() => {
            const m =
                /\bsmoke_stage1(?:\.py)?(?:\([^)\n]*\))?\s*[:=][^\n]*?\bmax_rss\s+([0-9.]+)(?:\s*\/\s*[0-9.]+)*\s*(M[i]?B)/i.exec(
                    clean
                )

            return m ? `${m[1]} ${m[2]}` : null
        })()

    return { wall: wall_fallback, rss: rss_fallback }
}

function parseWaveMarkdown(id: number, content: string): WaveRecord | null {
    const clean = stripMarkdown(content)
    const header_title = parseWaveHeaderTitle(clean)
    const headline = header_title ?? `Wave ${id}`
    const parts_summary = headline
        .split(/(?<!=)\s*\+\s*|\s*·\s*/)
        .map(segment => segment.trim())
        .filter(segment => segment.length > 0)
    const title = parts_summary[0] ?? headline
    const notes = parts_summary.slice(1, 3)

    const bootstrap_bin =
        matchFirst(clean, /\b(?:stage1_)?bin=([0-9.]+\s*M[i]?B)/i) ??
        matchFirst(
            clean,
            /(?:Bootstrap:|(?:w\d+-)?stage[12]\s*==\s*(?:w\d+-)?stage[23])[^\n]*?\/\s*([0-9.]+\s*M[i]?B)/i
        )
    const calc_bin = matchFirst(clean, /\bcalc_bin=([0-9,]+\s*B)/i)
    const { wall: smoke_wall, rss: smoke_rss } = parseSmokeMetrics(clean)
    const user_cold_pair = matchFirst(clean, /\bcold=([0-9.]+s\s*\/\s*[0-9.]+\s*M[i]?B)/i)
    const user_b1_pair = matchFirst(clean, /\bb1=([0-9.]+s\s*\/\s*[0-9.]+\s*M[i]?B)/i)
    const user_inc_pair = matchFirst(clean, /\bwarm=([0-9.]+s\s*\/\s*[0-9.]+\s*M[i]?B)/i)
    const user_warm_pair = matchFirst(clean, /\bhot=([0-9.]+\s*(?:ms|s)\s*\/\s*[0-9.]+\s*M[i]?B)/i)
    const boot_cold_pair = matchFirst(clean, /\bboot_cold=([0-9.]+s\s*\/\s*[0-9.]+\s*[GM]i?B)/i)

    const smoke_pair = combineTimeRss(smoke_wall, smoke_rss)

    if (!bootstrap_bin && !smoke_pair && !user_cold_pair && !boot_cold_pair) {
        return null
    }

    const bins: Array<MetricRow> = [
        buildMetricRow({
            key: 'bootstrap',
            series: 'bins:bootstrap',
            dot: bootstrap_bin ? 'dot-bin' : 'dot-miss',
            raw_text: bootstrap_bin ?? '未记',
            missing: !bootstrap_bin
        }),
        buildMetricRow({
            key: 'calc',
            series: 'bins:calc',
            dot: calc_bin ? 'dot-bin' : 'dot-miss',
            raw_text: calc_bin ?? '未记',
            missing: !calc_bin
        })
    ]

    const to_zig: Array<MetricRow> = []

    if (smoke_pair) {
        to_zig.push(buildMetricRow({ key: 'smoke', series: 'to_zig:smoke', dot: 'dot-zig', raw_text: smoke_pair }))
    }

    const user_bin: Array<MetricRow> = [
        buildMetricRow({
            key: '全冷',
            series: 'user_bin:cold',
            dot: user_cold_pair ? 'dot-cold' : 'dot-miss',
            raw_text: user_cold_pair ?? '未测',
            missing: !user_cold_pair
        }),
        buildMetricRow({
            key: 'B1',
            series: 'user_bin:b1',
            dot: user_b1_pair ? 'dot-b1' : 'dot-miss',
            raw_text: user_b1_pair ?? '未测',
            missing: !user_b1_pair
        }),
        ...(user_inc_pair
            ? [buildMetricRow({ key: '暖增量', series: 'user_bin:inc', dot: 'dot-warm', raw_text: user_inc_pair })]
            : []),
        buildMetricRow({
            key: '热无改',
            series: 'user_bin:warm',
            dot: user_warm_pair ? 'dot-warm' : 'dot-miss',
            raw_text: user_warm_pair ?? '未记',
            missing: !user_warm_pair
        })
    ]

    const boot_bin: Array<MetricRow> = [
        buildMetricRow({
            key: '全冷',
            series: 'boot_bin:cold',
            dot: boot_cold_pair ? 'dot-cold' : 'dot-miss',
            raw_text: boot_cold_pair ?? '未测',
            missing: !boot_cold_pair
        })
    ]

    const contract_count = matchFirst(clean, /test-ownership-contracts\s*([0-9]+\/[0-9]+)/)
    const status = [
        clean.includes('stage2 == stage3') || clean.includes('按位不动点') ? 'stage2==3' : 'Tier 1 PASS',
        ...(contract_count ? [`合约 ${contract_count}`] : [])
    ]

    return {
        id,
        wave: `W${id}`,
        phase: headline.includes('P0') ? 'p0' : 'opt',
        phase_label: headline.includes('Step B') ? 'P0 Step B' : headline.includes('P0') ? 'P0 专项' : '常规',
        title,
        notes,
        bins,
        to_zig,
        user_bin,
        boot_bin,
        status
    }
}

export default function parseRepoSnapshot(repo_root: string): PerfSnapshot {
    const baseline = loadBaselineWaves()
    const known_ids = new Set(baseline.map(item => item.id))
    const diag_path = join(repo_root, 'docs', 'perf_rss_100x_diagnosis.md')
    const waves = baseline.slice()

    if (existsSync(diag_path)) {
        const lines = readFileSync(diag_path, 'utf8').split(/\r?\n/)

        for (const line of lines) {
            const matched = WAVE_ROW_RE.exec(line)

            if (!matched) continue

            const wave_id = Number(matched[1])

            if (known_ids.has(wave_id)) continue

            const cells = matched[3].split('|').map(cell => cell.trim())

            waves.push(parseDynamicWaveRow({ id: wave_id, summary: matched[2].trim(), cells, repo_root }))
            known_ids.add(wave_id)
        }
    }

    const waves_dir = join(repo_root, 'docs', '自举执行计划', 'waves')

    if (existsSync(waves_dir)) {
        for (const name of readdirSync(waves_dir)) {
            const matched = /^wave-(\d+)\.md$/.exec(name)

            if (!matched) continue

            const wave_id = Number(matched[1])

            if (wave_id < 381 || known_ids.has(wave_id)) continue

            const parsed = parseWaveMarkdown(wave_id, readFileSync(join(waves_dir, name), 'utf8'))

            if (!parsed) continue

            waves.push(parsed)
            known_ids.add(wave_id)
        }
    }

    const commit_times = readWaveCommitTimes(repo_root)
    const stamped_waves = waves
        .sort((left, right) => left.id - right.id)
        .map(wave => {
            const committed_at = commit_times.get(wave.id)

            return committed_at ? { ...wave, committed_at } : wave
        })

    return {
        generated_at: new Date().toISOString(),
        git_head: readGitHead(repo_root),
        source_docs: ['docs/perf_rss_100x_diagnosis.md', 'docs/自举执行计划/waves/wave-*.md'],
        waves: stamped_waves
    }
}
