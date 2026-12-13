import type { HealthCheckSummary } from '../model.ts'

import { escapeHtml, formatClock } from './html.ts'

function renderHealthBlock(title: string, items: Array<string>): string {
    if (items.length === 0) return ''
    const rows = items
        .map(
            item =>
                `<li class="relative pl-3.5 before:content-[''] before:absolute before:left-0 before:top-2 before:w-1.5 before:h-1.5 before:rounded-full before:bg-zinc-500">${escapeHtml(item)}</li>`
        )
        .join('')

    return `<div class="space-y-1.5"><div class="text-sm font-semibold text-zinc-100">${escapeHtml(title)}</div><ul class="list-none m-0 p-0 flex flex-col gap-1.5 text-sm leading-relaxed text-zinc-400">${rows}</ul></div>`
}

export default function renderHealth(args: { health?: HealthCheckSummary; generated_at?: string }): string {
    const { health, generated_at } = args
    if (!health) return ''

    const is_drift = health.status === 'drift'
    const border_cls = is_drift ? 'border-red-400/45' : 'border-emerald-400/35'
    const badge = is_drift
        ? '<span class="inline-flex items-center px-2.5 py-0.5 rounded-md text-[13px] font-semibold bg-red-400/15 border border-red-400/40 text-red-400 whitespace-nowrap">⚠ 跑偏，已纠偏</span>'
        : '<span class="inline-flex items-center px-2.5 py-0.5 rounded-md font-mono text-[13px] font-semibold bg-emerald-400/15 border border-emerald-400/35 text-emerald-400 whitespace-nowrap">✓ 正常</span>'
    const session = health.session_id
        ? `<span class="text-[13px] text-zinc-400" title="${escapeHtml(health.session_id)}">会话 <code class="text-blue-300">${escapeHtml(health.session_id.slice(0, 8))}</code></span>`
        : ''
    const clock = formatClock(generated_at)
    const checked_at = clock ? `<span class="text-[13px] text-zinc-400">巡检于 ${escapeHtml(clock)}</span>` : ''
    const summary_html = health.summary
        ? `<div class="text-[15px] leading-relaxed font-medium text-zinc-100">${escapeHtml(health.summary)}</div>`
        : ''
    const blocks = [
        renderHealthBlock('需要注意', health.findings),
        renderHealthBlock('已处理', health.actions),
        renderHealthBlock('用户新指令', health.user_directives)
    ].filter(Boolean)
    const grid_cls = blocks.length >= 3 ? 'md:grid-cols-3' : blocks.length === 2 ? 'md:grid-cols-2' : 'md:grid-cols-1'
    const blocks_html =
        blocks.length > 0
            ? `<div class="border-t border-[#1e212c] grid grid-cols-1 ${grid_cls} gap-4 pt-3">${blocks.join('')}</div>`
            : ''

    return `<section class="bg-[#111216] border ${border_cls} rounded-xl px-4 py-4 flex flex-col gap-3.5"><div class="flex flex-col gap-2"><div class="flex flex-wrap items-center gap-2.5">${badge}${session}${checked_at}</div>${summary_html}</div>${blocks_html}</section>`
}
