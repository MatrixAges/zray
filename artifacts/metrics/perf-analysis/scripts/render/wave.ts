import type { WaveRecord } from '../model.ts'

import { GROUPS, escapeHtml, formatClock, renderGroup } from './html.ts'

export default function renderWave(args: { wave: WaveRecord; recent_cutoff: number }): string {
    const { wave, recent_cutoff } = args
    const tag_cls =
        wave.phase === 'p0'
            ? 'bg-blue-500/15 border-blue-500/40 text-blue-400'
            : wave.phase === 'milestone'
              ? 'bg-emerald-400/15 border-emerald-400/35 text-emerald-400'
              : 'border-[#262936] bg-[#181a22] text-zinc-400'
    const commit_label = formatClock(wave.committed_at)
    const clock_html = commit_label
        ? `<span class="text-xs text-zinc-500 font-mono">${escapeHtml(commit_label)}</span>`
        : ''
    const notes_html = wave.notes
        .map(
            note =>
                `<span class="inline-block px-2 py-px rounded-md text-xs text-zinc-400 bg-[#181a22] border border-[#1e212c]">${escapeHtml(note)}</span>`
        )
        .join('')
    const measured_groups = GROUPS.filter(group => wave[group.field].some(row => !row.missing))
    const empty_groups = GROUPS.filter(group => wave[group.field].every(row => row.missing))
    const [main_status, ...extra_status] = wave.status
    const status_html =
        (main_status
            ? `<span class="inline-flex items-center px-2 py-0.5 rounded-md font-mono text-xs font-semibold bg-emerald-400/15 border border-emerald-400/35 text-emerald-400 whitespace-nowrap">${escapeHtml(main_status)}</span>`
            : '') + extra_status.map(item => `<span class="text-xs text-zinc-400">${escapeHtml(item)}</span>`).join('')
    const groups_html =
        measured_groups.length > 0
            ? `<div class="grid grid-cols-1 md:grid-cols-2 2xl:grid-cols-4 gap-3">${measured_groups.map(group => renderGroup({ title: group.title, sub: group.sub, rows: wave[group.field] })).join('')}</div>`
            : ''
    const empty_html =
        empty_groups.length > 0
            ? `<div class="text-xs text-zinc-500"><span class="inline-flex items-center px-2 py-0.5 rounded-md text-xs font-semibold bg-amber-400/15 border border-amber-400/35 text-amber-400">本波没测</span> ${escapeHtml(empty_groups.map(group => group.title).join('、'))}</div>`
            : ''
    const has_missing_bin = [...wave.user_bin, ...wave.boot_bin].some(row => row.missing) ? '1' : '0'
    const is_recent5 = wave.id >= recent_cutoff ? '1' : '0'
    const is_p0 = wave.phase === 'p0' ? '1' : '0'

    return `<article class="bg-[#111216] border border-[#1e212c] rounded-xl px-4 py-3.5 flex flex-col gap-3" data-id="${wave.id}" data-p0="${is_p0}" data-miss="${has_missing_bin}" data-r5="${is_recent5}"><div class="flex flex-wrap items-center justify-between gap-x-4 gap-y-2"><div class="flex flex-wrap items-center gap-2 min-w-0"><span class="font-mono font-bold text-[13px] text-zinc-100">${escapeHtml(wave.wave)}</span><span class="inline-block px-2 py-0.5 rounded-full text-xs font-medium border ${tag_cls}">${escapeHtml(wave.phase_label)}</span>${clock_html}<span class="text-[13px] font-medium text-zinc-100">${escapeHtml(wave.title)}</span>${notes_html}</div><div class="flex flex-wrap items-center gap-2">${status_html}</div></div>${groups_html}${empty_html}</article>`
}
