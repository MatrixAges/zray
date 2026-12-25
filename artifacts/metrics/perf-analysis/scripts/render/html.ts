import type { MetricDelta, MetricRow, MetricValuePart } from '../model.ts'

export const ROW_LABELS: Record<string, string> = {
    smoke: '冒烟',
    'main 冷': 'main 清单',
    'exec 冷': 'exec 清单',
    全冷: '全冷',
    B1: '暖',
    暖增量: '暖·改一处',
    热无改: '热·无改动',
    bootstrap: 'zxc-bootstrap',
    calc: 'calc'
}

export const GROUPS: Array<{
    field: 'to_zig' | 'user_bin' | 'boot_bin' | 'bins'
    title: string
    sub: string
}> = [
    { field: 'to_zig', title: '编译到 .zig', sub: '冒烟 = smoke_stage1，12s 红线 + RSS 历史曲线（稳态 ~330MB）' },
    { field: 'user_bin', title: '编译用户程序', sub: 'zxc build calc.zx → 可执行文件' },
    { field: 'boot_bin', title: '编译器自举', sub: '源码 → bin/zxc-bootstrap' },
    { field: 'bins', title: '产物体积', sub: '红线 13MB' }
]

export const DOT_CLS: Record<string, string> = {
    'dot-cold': 'bg-sky-400',
    'dot-b1': 'bg-indigo-400',
    'dot-warm': 'bg-emerald-400',
    'dot-zig': 'bg-purple-400',
    'dot-exec': 'bg-orange-400',
    'dot-bin': 'bg-teal-400',
    'dot-miss': 'bg-amber-400'
}

export function escapeHtml(text: string): string {
    return String(text)
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;')
}

export function formatClock(iso?: string): string {
    if (!iso) return ''
    const date = new Date(iso)
    if (Number.isNaN(date.getTime())) return ''
    const pad = (value: number): string => String(value).padStart(2, '0')
    return `${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`
}

export function rowLabel(row: MetricRow): string {
    return ROW_LABELS[row.key] || row.key
}

export function dotClass(dot?: string): string {
    return (dot && DOT_CLS[dot]) || 'bg-[#262936]'
}

function renderDeltaPill(args: { delta: MetricDelta | null; mode_cls: string }): string {
    const { delta, mode_cls } = args
    if (!delta) {
        return `<span class="${mode_cls} dp dp-b" title="第一次测，作为基线">基线</span>`
    }

    const cls = delta.direction === 'down' ? 'dp-d' : delta.direction === 'up' ? 'dp-u' : 'dp-f'
    const icon_id = delta.direction === 'down' ? '#ad' : delta.direction === 'up' ? '#au' : '#af'
    const tip = `${delta.compare_wave} 时为 ${delta.compare_text}`

    return `<span class="${mode_cls} dp ${cls}" title="${escapeHtml(tip)}"><svg class="w-2.5 h-2.5 shrink-0" aria-hidden="true"><use href="${icon_id}"/></svg><span>${escapeHtml(delta.formatted)}</span></span>`
}

export function renderDeltaPair(part: MetricValuePart): string {
    return (
        renderDeltaPill({ delta: part.prev_delta, mode_cls: 'd-prev' }) +
        renderDeltaPill({ delta: part.baseline_delta, mode_cls: 'd-base' })
    )
}

export function renderMetricRow(row: MetricRow, label?: string): string {
    const parts_html = row.parts
        .map(part => `<li class="pi"><span class="mv">${escapeHtml(part.text)}</span>${renderDeltaPair(part)}</li>`)
        .join('')
    const note_html = row.note ? `<li class="text-xs text-zinc-400 text-right">${escapeHtml(row.note)}</li>` : ''

    return `<li class="grid grid-cols-[auto_1fr] items-start gap-2.5"><span class="mk pt-px"><span class="w-1.5 h-1.5 rounded-full shrink-0 ${dotClass(row.dot)}"></span>${escapeHtml(label || rowLabel(row))}</span><ul class="list-none m-0 p-0 flex flex-row flex-wrap justify-end gap-x-3.5 gap-y-0.5">${parts_html}${note_html}</ul></li>`
}

export function renderGroup(args: { title: string; sub: string; rows: Array<MetricRow> }): string {
    const { title, sub, rows } = args
    const measured = rows.filter(row => !row.missing)
    const missing = rows.filter(row => row.missing).map(rowLabel)
    const missing_html =
        missing.length > 0 ? `<div class="text-xs text-zinc-500">未测：${escapeHtml(missing.join('、'))}</div>` : ''

    return `<div class="bg-[#181a22] border border-[#1e212c] rounded-lg px-3 py-2.5 flex flex-col gap-2 min-w-0"><div class="flex items-center justify-between gap-2 text-xs font-semibold text-zinc-400" title="${escapeHtml(sub)}"><span>${escapeHtml(title)}</span></div><ul class="list-none m-0 p-0 flex flex-col gap-1.5">${measured.map(row => renderMetricRow(row)).join('')}</ul>${missing_html}</div>`
}
