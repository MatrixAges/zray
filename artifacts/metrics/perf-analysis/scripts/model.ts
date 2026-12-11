export type DeltaDirection = 'up' | 'down' | 'flat'

export type UnitKind = 'time' | 'bytes' | 'count' | 'none'

export type MetricDelta = {
    direction: DeltaDirection
    percent: number
    formatted: string
    compare_wave: string
    compare_text: string
}

export type MetricValuePart = {
    text: string
    numeric: number | null
    unit_kind: UnitKind
    prev_delta: MetricDelta | null
    baseline_delta: MetricDelta | null
}

export type MetricRow = {
    key: string
    series: string
    dot: string
    missing: boolean
    raw_text: string
    note?: string
    parts: Array<MetricValuePart>
}

export type WavePhase = 'baseline' | 'milestone' | 'opt' | 'p0'

export type WaveRecord = {
    id: number
    wave: string
    phase: WavePhase
    phase_label: string
    title: string
    committed_at?: string
    notes: Array<string>
    bins: Array<MetricRow>
    to_zig: Array<MetricRow>
    user_bin: Array<MetricRow>
    boot_bin: Array<MetricRow>
    status: Array<string>
}

export type CycleScope = 'cycle' | 'explicit' | 'all'

export type CycleMetadata = {
    scope: CycleScope
    label: string
    window_hours?: number
    since?: string
    until: string
    total_waves_in_history: number
    fallback_latest: boolean
    missing_boot_streak: number
    last_boot_wave?: WaveRecord
    missing_user_streak: number
    last_user_wave?: WaveRecord
}

export type HealthStatus = 'healthy' | 'drift'

export type HealthCheckSummary = {
    status: HealthStatus
    session_id?: string
    summary?: string
    user_directives: Array<string>
    findings: Array<string>
    actions: Array<string>
}

export type PerfSnapshot = {
    generated_at: string
    git_head: string
    source_docs: Array<string>
    cycle?: CycleMetadata
    health?: HealthCheckSummary
    waves: Array<WaveRecord>
}

export type InsertArgs = {
    snapshot?: PerfSnapshot
    input_path?: string
    health_json_path?: string
    health?: HealthCheckSummary
    artifact_name?: string
    max_history?: number
    repo_root?: string
    history_dir?: string
    include_all?: boolean
    window_hours?: number
    since?: string
    until?: string
    wave_ids?: Array<number>
}

export type InsertResult = {
    written_path: string
    file_name: string
    scope: CycleScope
    cycle_label: string
    wave_count: number
    waves: Array<string>
    latest_wave: string
    kept_files: Array<string>
    removed_files: Array<string>
}
