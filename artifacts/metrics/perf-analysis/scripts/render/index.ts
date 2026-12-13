import type { PerfSnapshot } from '../model.ts'

import renderHealth from './health.ts'
import { escapeHtml, formatClock } from './html.ts'
import renderKpis from './kpi.ts'
import renderWave from './wave.ts'

const CHIP_CLS =
    'border border-[#262936] bg-[#181a22] text-zinc-400 hover:border-blue-500 hover:text-zinc-100 rounded-full px-2.5 py-1 text-xs font-medium cursor-pointer transition-colors whitespace-nowrap'

function renderFilterBar(wave_count: number): string {
    const show_extended = wave_count > 5
    const filter_buttons =
        wave_count > 1
            ? `<div id="filterBar" class="flex flex-wrap items-center gap-2"><button type="button" class="${CHIP_CLS}" data-filter="all" data-active="1">全部 (${wave_count})</button>${show_extended ? `<button type="button" class="${CHIP_CLS}" data-filter="recent5">最近 5 波</button><button type="button" class="${CHIP_CLS}" data-filter="p0">P0 专项</button>` : ''}<button type="button" class="${CHIP_CLS}" data-filter="fullbin">bin 已测</button><button type="button" class="${CHIP_CLS}" data-filter="missing">bin 缺测</button></div>`
            : '<div></div>'

    const legend =
        '<div class="flex flex-wrap items-center gap-3 text-xs text-zinc-400">' +
        '<span class="inline-flex items-center gap-1.5"><span class="w-1.5 h-1.5 rounded-full bg-sky-400"></span>全冷：清空缓存从头编</span>' +
        '<span class="inline-flex items-center gap-1.5"><span class="w-1.5 h-1.5 rounded-full bg-indigo-400"></span>暖：编译器已就绪</span>' +
        '<span class="inline-flex items-center gap-1.5"><span class="w-1.5 h-1.5 rounded-full bg-emerald-400"></span>热：缓存命中</span>' +
        '<span class="inline-flex items-center gap-1 text-emerald-400 font-medium">↓ 变好</span>' +
        '<span class="inline-flex items-center gap-1 text-red-400 font-medium">↑ 变差</span>' +
        '</div>'

    return `<div class="flex flex-wrap items-center justify-between gap-3">${filter_buttons}${legend}</div>`
}

export default function renderPage(snapshot: PerfSnapshot): { title: string; body: string } {
    const asc_waves = snapshot.waves.slice().sort((left, right) => left.id - right.id)
    const desc_waves = asc_waves.slice().reverse()
    const first_wave = asc_waves[0]?.wave || 'W0'
    const last_wave = asc_waves.at(-1)?.wave || 'W0'
    const range_title = first_wave === last_wave ? first_wave : `${first_wave}–${last_wave}`
    const title = `zray 性能看板 · ${range_title}`
    const cycle_badge = snapshot.cycle ? snapshot.cycle.label : `共 ${asc_waves.length} 波`
    const recent_cutoff = asc_waves.length >= 5 ? asc_waves[asc_waves.length - 5].id : 0
    const meta_total = snapshot.cycle ? ` · 历史共 ${snapshot.cycle.total_waves_in_history} 波` : ''
    const sort_btn =
        asc_waves.length > 1 ? `<button id="sortBtn" type="button" class="${CHIP_CLS}">最新在前 ↓</button>` : ''

    const header =
        `<header class="border-b border-[#262936] flex flex-wrap items-start justify-between gap-3 pb-3">` +
        `<div class="space-y-1">` +
        `<div class="flex flex-wrap items-center gap-2">` +
        `<h1 class="text-base sm:text-lg font-semibold tracking-tight text-zinc-100">${escapeHtml(title)}</h1>` +
        `<span class="inline-block px-2 py-0.5 rounded-full text-xs font-medium bg-blue-500/15 border border-blue-500/40 text-blue-400">${escapeHtml(cycle_badge)}</span>` +
        `<span class="inline-block px-2 py-0.5 rounded-full text-xs font-medium border border-[#262936] bg-[#181a22] text-zinc-400" title="构建参数：-Doptimize=ReleaseSmall -Dgenerated-partitions=4">ReleaseSmall · 4 分区</span>` +
        `</div>` +
        `<p class="text-xs text-zinc-400">生成于 ${escapeHtml(formatClock(snapshot.generated_at))} · HEAD <code class="text-blue-300">${escapeHtml(snapshot.git_head)}</code>${escapeHtml(meta_total)} · <span title="${escapeHtml(snapshot.source_docs.join('\n'))}">数据取自性能诊断文档与波次记录</span></p>` +
        `</div>` +
        `<div class="flex flex-wrap items-center gap-2">` +
        `<div id="compareSwitch" class="inline-flex items-center p-0.5 rounded-full border border-[#262936] bg-[#181a22] gap-0.5" role="group" aria-label="百分比的对比对象">` +
        `<button type="button" class="border-0 bg-transparent text-zinc-400 rounded-full px-2.5 py-1 text-xs font-medium cursor-pointer whitespace-nowrap" data-compare="prev" data-active="1">比上次实测</button>` +
        `<button type="button" class="border-0 bg-transparent text-zinc-400 rounded-full px-2.5 py-1 text-xs font-medium cursor-pointer whitespace-nowrap" data-compare="baseline">比最早基线</button>` +
        `</div>${sort_btn}</div></header>`

    const health_html = renderHealth({ health: snapshot.health, generated_at: snapshot.generated_at })
    const kpi_html = renderKpis({ waves: asc_waves, cycle: snapshot.cycle })
    const filter_html = renderFilterBar(asc_waves.length)
    const waves_html =
        desc_waves.length > 0
            ? desc_waves.map(wave => renderWave({ wave, recent_cutoff })).join('')
            : '<div class="text-xs text-zinc-400">没有符合条件的波次</div>'
    const empty_msg =
        asc_waves.length > 1
            ? '<div id="emptyFilterMsg" class="hidden text-xs text-zinc-400">没有符合条件的波次</div>'
            : ''

    return {
        title,
        body: [
            header,
            health_html,
            kpi_html,
            filter_html,
            `<div id="waveList" class="flex flex-col gap-3">${waves_html}${empty_msg}</div>`
        ]
            .filter(Boolean)
            .join('\n')
    }
}
