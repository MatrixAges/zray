import type { CycleMetadata, MetricRow, WaveRecord } from '../model.ts'

import { dotClass, escapeHtml, renderDeltaPair } from './html.ts'

function findRow(rows: Array<MetricRow>, series: string): MetricRow | null {
    return rows.find(item => item.series === series && !item.missing) || null
}

function lastMeasured(args: {
    waves: Array<WaveRecord>
    field: 'user_bin' | 'boot_bin'
    cycle_wave?: WaveRecord
    cycle_streak?: number
}): { wave: WaveRecord | null; streak: number } {
    const { waves, field, cycle_wave, cycle_streak } = args
    const in_view = [...waves].reverse().find(wave => wave[field].some(row => !row.missing))
    let streak = 0

    for (let index = waves.length - 1; index >= 0; index -= 1) {
        if (waves[index][field].every(row => row.missing)) streak += 1
        else break
    }

    return {
        wave: in_view || cycle_wave || null,
        streak: typeof cycle_streak === 'number' ? cycle_streak : streak
    }
}

function gapTag(info: { wave: WaveRecord | null; streak: number }, latest: WaveRecord): string {
    if (!info.wave) {
        return '<span class="inline-flex items-center px-2 py-0.5 rounded-md text-xs font-semibold bg-amber-400/15 border border-amber-400/35 text-amber-400">从未测过</span>'
    }
    if (info.streak === 0) {
        return `<span class="inline-block px-2 py-0.5 rounded-full text-xs font-medium bg-emerald-400/15 border border-emerald-400/35 text-emerald-400">${escapeHtml(latest.wave)} 已测</span>`
    }
    return `<span class="inline-flex items-center px-2 py-0.5 rounded-md text-xs font-semibold bg-amber-400/15 border border-amber-400/35 text-amber-400">已 ${info.streak} 波没测 · 下为 ${escapeHtml(info.wave.wave)}</span>`
}

function kpiItem(args: { label: string; dot: string; row: MetricRow | null; part_index: number }): string {
    const { label, dot, row, part_index } = args
    const part = row?.parts[part_index]
    if (!part) return ''

    return `<li class="grid grid-cols-[max-content_minmax(max-content,1fr)] items-center gap-2.5 text-xs"><span class="mk"><span class="w-1.5 h-1.5 rounded-full shrink-0 ${dotClass(dot)}"></span>${escapeHtml(label)}</span><div class="pi"><span class="mv">${escapeHtml(part.text)}</span>${renderDeltaPair(part)}</div></li>`
}

function kpiCard(args: { title: string; tag_html: string; items: Array<string> }): string {
    const { title, tag_html, items } = args
    const body = items.filter(Boolean).join('')
    const content = body
        ? `<ul class="list-none m-0 p-0 flex flex-col gap-1.5">${body}</ul>`
        : '<div class="flex"><span class="inline-flex items-center px-2 py-0.5 rounded-md text-xs font-semibold bg-amber-400/15 border border-amber-400/35 text-amber-400">还没有实测数据</span></div>'

    return `<div class="bg-[#111216] border border-[#1e212c] rounded-xl px-3.5 py-3 flex flex-col gap-2"><div class="flex items-center justify-between gap-2"><span class="text-xs font-semibold text-zinc-400">${escapeHtml(title)}</span>${tag_html}</div>${content}</div>`
}

export default function renderKpis(args: { waves: Array<WaveRecord>; cycle?: CycleMetadata }): string {
    const { waves, cycle } = args
    const latest = waves.at(-1)
    if (!latest) return ''

    const user = lastMeasured({
        waves,
        field: 'user_bin',
        cycle_wave: cycle?.last_user_wave,
        cycle_streak: cycle?.missing_user_streak
    })
    const boot = lastMeasured({
        waves,
        field: 'boot_bin',
        cycle_wave: cycle?.last_boot_wave,
        cycle_streak: cycle?.missing_boot_streak
    })
    const zig_row = findRow(latest.to_zig, 'to_zig:smoke') || findRow(latest.to_zig, 'to_zig:main')
    const exec_row = findRow(latest.to_zig, 'to_zig:exec')
    const user_rows = user.wave ? user.wave.user_bin : []
    const boot_rows = boot.wave ? boot.wave.boot_bin : []
    const calc_wave = [...waves].reverse().find(wave => findRow(wave.bins, 'bins:calc'))
    const calc_row = calc_wave ? findRow(calc_wave.bins, 'bins:calc') : null

    const cards = [
        kpiCard({
            title: `编译到 .zig · ${latest.wave}`,
            tag_html:
                '<span class="inline-block px-2 py-0.5 rounded-full text-xs font-medium border border-[#262936] bg-[#181a22] text-zinc-400">12s 红线 · RSS 看历史曲线 (~330MB 基线)</span>',
            items: [
                kpiItem({ label: '耗时', dot: 'dot-zig', row: zig_row, part_index: 0 }),
                kpiItem({ label: '内存峰值', dot: 'dot-cold', row: zig_row, part_index: 1 }),
                kpiItem({ label: 'exec 内存', dot: 'dot-exec', row: exec_row, part_index: 1 })
            ]
        }),
        kpiCard({
            title: '编译用户程序 calc.zx',
            tag_html: gapTag(user, latest),
            items: [
                kpiItem({
                    label: '全冷耗时',
                    dot: 'dot-cold',
                    row: findRow(user_rows, 'user_bin:cold'),
                    part_index: 0
                }),
                kpiItem({
                    label: '全冷内存',
                    dot: 'dot-cold',
                    row: findRow(user_rows, 'user_bin:cold'),
                    part_index: 1
                }),
                kpiItem({ label: '暖耗时', dot: 'dot-b1', row: findRow(user_rows, 'user_bin:b1'), part_index: 0 })
            ]
        }),
        kpiCard({
            title: '编译器自举',
            tag_html: gapTag(boot, latest),
            items: [
                kpiItem({
                    label: '全冷耗时',
                    dot: 'dot-cold',
                    row: findRow(boot_rows, 'boot_bin:cold'),
                    part_index: 0
                }),
                kpiItem({ label: '全冷内存', dot: 'dot-cold', row: findRow(boot_rows, 'boot_bin:cold'), part_index: 1 })
            ]
        }),
        kpiCard({
            title: '产物体积',
            tag_html: `<span class="inline-flex items-center px-2 py-0.5 rounded-md font-mono text-xs font-semibold bg-emerald-400/15 border border-emerald-400/35 text-emerald-400 whitespace-nowrap">${escapeHtml(latest.status[0] || 'PASS')}</span>`,
            items: [
                kpiItem({
                    label: 'zxc-bootstrap',
                    dot: 'dot-bin',
                    row: findRow(latest.bins, 'bins:bootstrap'),
                    part_index: 0
                }),
                kpiItem({
                    label: calc_wave && calc_wave !== latest ? `calc（${calc_wave.wave}）` : 'calc',
                    dot: 'dot-bin',
                    row: calc_row,
                    part_index: 0
                })
            ]
        })
    ]

    return `<section class="grid grid-cols-1 md:grid-cols-2 2xl:grid-cols-4 gap-3">${cards.join('')}</section>`
}
