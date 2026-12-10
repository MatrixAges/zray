import type { DeltaDirection, MetricDelta, MetricRow, MetricValuePart, UnitKind, WaveRecord } from './model.ts'

type SeriesAnchor = {
    wave: string
    text: string
    numeric: number
}

const VALUE_UNIT_RE =
    /([0-9][0-9,]*(?:\.[0-9]+)?)(?:\s*[–-]\s*([0-9][0-9,]*(?:\.[0-9]+)?))?\s*(ms|s|GiB|GB|MiB|MB|KiB|KB|B)\b/i

function parseNumber(raw: string): number {
    return Number(raw.replaceAll(',', ''))
}

function normalizeUnit(args: { value: number; unit: string }): { numeric: number; unit_kind: UnitKind } {
    const { value, unit } = args
    const lowered = unit.toLowerCase()

    if (lowered === 'ms') return { numeric: value / 1000, unit_kind: 'time' }
    if (lowered === 's') return { numeric: value, unit_kind: 'time' }
    if (lowered === 'gb' || lowered === 'gib') return { numeric: value * 1024, unit_kind: 'bytes' }
    if (lowered === 'mb' || lowered === 'mib') return { numeric: value, unit_kind: 'bytes' }
    if (lowered === 'kb' || lowered === 'kib') return { numeric: value / 1024, unit_kind: 'bytes' }
    if (lowered === 'b') return { numeric: value / (1024 * 1024), unit_kind: 'bytes' }
    return { numeric: value, unit_kind: 'none' }
}

export function parseMetricParts(raw_text: string): Array<MetricValuePart> {
    const segments = raw_text
        .split(' / ')
        .map(segment => segment.trim())
        .filter(segment => segment.length > 0)

    return segments.map(segment => {
        const matched = VALUE_UNIT_RE.exec(segment)

        if (!matched) {
            return {
                text: segment,
                numeric: null,
                unit_kind: 'none',
                prev_delta: null,
                baseline_delta: null
            }
        }

        const first_value = parseNumber(matched[1])
        const second_value = matched[2] ? parseNumber(matched[2]) : first_value
        const midpoint = (first_value + second_value) / 2
        const normalized = normalizeUnit({ value: midpoint, unit: matched[3] })

        return {
            text: segment,
            numeric: normalized.numeric,
            unit_kind: normalized.unit_kind,
            prev_delta: null,
            baseline_delta: null
        }
    })
}

function buildDelta(args: { current: number; anchor: SeriesAnchor }): MetricDelta | null {
    const { current, anchor } = args

    if (anchor.numeric === 0 && current === 0) {
        return {
            direction: 'flat',
            percent: 0,
            formatted: '0.0%',
            compare_wave: anchor.wave,
            compare_text: anchor.text
        }
    }

    if (anchor.numeric === 0) return null

    const raw_pct = ((current - anchor.numeric) / anchor.numeric) * 100
    const rounded = Math.round(raw_pct * 10) / 10
    const direction: DeltaDirection = rounded > 0 ? 'up' : rounded < 0 ? 'down' : 'flat'

    return {
        direction,
        percent: rounded,
        formatted: `${Math.abs(rounded).toFixed(1)}%`,
        compare_wave: anchor.wave,
        compare_text: anchor.text
    }
}

function applyRowDeltas(args: {
    wave_label: string
    rows: Array<MetricRow>
    prev_map: Map<string, SeriesAnchor>
    base_map: Map<string, SeriesAnchor>
}): Array<MetricRow> {
    const { wave_label, rows, prev_map, base_map } = args

    return rows.map(row => {
        if (row.missing) return row

        const parts = row.parts.map(part => {
            if (part.numeric === null || part.unit_kind === 'none') return part

            const track_key = `${row.series}:${part.unit_kind}`
            const prev_anchor = prev_map.get(track_key)
            const base_anchor = base_map.get(track_key)
            const prev_delta = prev_anchor ? buildDelta({ current: part.numeric, anchor: prev_anchor }) : null
            const baseline_delta = base_anchor ? buildDelta({ current: part.numeric, anchor: base_anchor }) : null
            const next_anchor: SeriesAnchor = {
                wave: wave_label,
                text: part.text,
                numeric: part.numeric
            }

            prev_map.set(track_key, next_anchor)

            if (!base_anchor) {
                base_map.set(track_key, next_anchor)
            }

            return {
                ...part,
                prev_delta,
                baseline_delta
            }
        })

        return { ...row, parts }
    })
}

export default function attachWaveDeltas(waves: Array<WaveRecord>): Array<WaveRecord> {
    const ordered = waves.slice().sort((left, right) => left.id - right.id)
    const prev_map = new Map<string, SeriesAnchor>()
    const base_map = new Map<string, SeriesAnchor>()

    return ordered.map(wave => ({
        ...wave,
        bins: applyRowDeltas({ wave_label: wave.wave, rows: wave.bins, prev_map, base_map }),
        to_zig: applyRowDeltas({ wave_label: wave.wave, rows: wave.to_zig, prev_map, base_map }),
        user_bin: applyRowDeltas({ wave_label: wave.wave, rows: wave.user_bin, prev_map, base_map }),
        boot_bin: applyRowDeltas({ wave_label: wave.wave, rows: wave.boot_bin, prev_map, base_map })
    }))
}
