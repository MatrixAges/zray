import type {
    CycleMetadata,
    CycleScope,
    HealthCheckSummary,
    HealthStatus,
    InsertArgs,
    InsertResult,
    PerfSnapshot,
    WaveRecord
} from './model.ts'

import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import attachWaveDeltas from './delta.ts'
import parseRepoSnapshot from './parse_docs.ts'
import { escapeHtml } from './render/html.ts'
import renderPage from './render/index.ts'

const MAX_HISTORY_DEFAULT = 10
const DEFAULT_CYCLE_HOURS = 1
const TITLE_TOKEN_RE = /<!--__TITLE__-->/
const BODY_TOKEN_RE = /<!--__BODY__-->/

function formatTimestamp(date: Date): string {
    const pad = (value: number): string => String(value).padStart(2, '0')

    return (
        `${date.getFullYear()}${pad(date.getMonth() + 1)}${pad(date.getDate())}-` +
        `${pad(date.getHours())}${pad(date.getMinutes())}${pad(date.getSeconds())}`
    )
}

function formatClock(date: Date): string {
    const pad = (value: number): string => String(value).padStart(2, '0')

    return `${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`
}

function sanitizeSlug(raw: string): string {
    const cleaned = raw
        .toLowerCase()
        .replace(/[^a-z0-9_-]+/g, '-')
        .replace(/^-+|-+$/g, '')

    return cleaned.length > 0 ? cleaned : 'report'
}

function buildUniqueName(args: { history_dir: string; base_name: string }): string {
    const { history_dir, base_name } = args
    let candidate = `${base_name}.html`
    let suffix = 1

    while (existsSync(join(history_dir, candidate))) {
        candidate = `${base_name}-${String(suffix).padStart(2, '0')}.html`
        suffix += 1
    }

    return candidate
}

function pruneHistory(args: { history_dir: string; max_history: number }): {
    kept_files: Array<string>
    removed_files: Array<string>
} {
    const { history_dir, max_history } = args
    const html_entries = readdirSync(history_dir)
        .filter(name => name.endsWith('.html'))
        .map(name => ({
            name,
            mtime_ms: statSync(join(history_dir, name)).mtimeMs
        }))
        .sort((left, right) => {
            if (right.mtime_ms !== left.mtime_ms) return right.mtime_ms - left.mtime_ms
            return right.name.localeCompare(left.name)
        })

    const html_files = html_entries.map(entry => entry.name)
    const kept_files = html_files.slice(0, max_history)
    const removed_files = html_files.slice(max_history)

    for (const file_name of removed_files) {
        rmSync(join(history_dir, file_name), { force: true })
    }

    return { kept_files, removed_files }
}

type GapGroup = 'boot_bin' | 'user_bin'

function computeGap(waves: Array<WaveRecord>, group: GapGroup): { streak: number; last_wave?: WaveRecord } {
    let streak = 0

    for (let index = waves.length - 1; index >= 0; index -= 1) {
        if (waves[index][group].every(row => row.missing)) streak += 1
        else break
    }

    const last_wave = [...waves].reverse().find(wave => wave[group].some(row => !row.missing))

    return { streak, last_wave }
}

function computeGaps(waves: Array<WaveRecord>): {
    missing_boot_streak: number
    last_boot_wave?: WaveRecord
    missing_user_streak: number
    last_user_wave?: WaveRecord
} {
    const boot = computeGap(waves, 'boot_bin')
    const user = computeGap(waves, 'user_bin')

    return {
        missing_boot_streak: boot.streak,
        last_boot_wave: boot.last_wave,
        missing_user_streak: user.streak,
        last_user_wave: user.last_wave
    }
}

function selectCycleWaves(args: { all_waves: Array<WaveRecord>; options: InsertArgs; now: Date }): {
    waves: Array<WaveRecord>
    cycle: CycleMetadata
} {
    const { all_waves, options, now } = args
    const until_date = options.until ? new Date(options.until) : now
    const gaps = computeGaps(all_waves)

    if (options.include_all) {
        return {
            waves: all_waves,
            cycle: {
                scope: 'all',
                label: `全部历史 ${all_waves.length} 波`,
                until: until_date.toISOString(),
                total_waves_in_history: all_waves.length,
                fallback_latest: false,
                ...gaps
            }
        }
    }

    if (options.wave_ids && options.wave_ids.length > 0) {
        const id_set = new Set(options.wave_ids)
        const selected = all_waves.filter(wave => id_set.has(wave.id))

        return {
            waves: selected,
            cycle: {
                scope: 'explicit',
                label: `指定 ${selected.map(wave => wave.wave).join(', ')}`,
                until: until_date.toISOString(),
                total_waves_in_history: all_waves.length,
                fallback_latest: false,
                ...gaps
            }
        }
    }

    const window_hours = options.window_hours ?? DEFAULT_CYCLE_HOURS
    const since_date = options.since
        ? new Date(options.since)
        : new Date(until_date.getTime() - window_hours * 3600 * 1000)
    const since_ms = since_date.getTime()
    const until_ms = until_date.getTime()

    const in_cycle = all_waves.filter(wave => {
        if (!wave.committed_at) return false
        const commit_ms = Date.parse(wave.committed_at)

        return Number.isFinite(commit_ms) && commit_ms >= since_ms && commit_ms <= until_ms
    })

    const fallback_latest = in_cycle.length === 0 && all_waves.length > 0
    const selected = fallback_latest ? all_waves.slice(-1) : in_cycle
    const until_clock = formatClock(until_date)
    const same_day = formatClock(since_date).slice(0, 5) === until_clock.slice(0, 5)
    const range_text = `${formatClock(since_date)}–${same_day ? until_clock.slice(6) : until_clock}`
    const base_label = `本周期 ${range_text}`
    const label = fallback_latest ? `${base_label}（无新提交，显示最近 1 波）` : base_label

    return {
        waves: selected,
        cycle: {
            scope: 'cycle',
            label,
            window_hours: options.since ? undefined : window_hours,
            since: since_date.toISOString(),
            until: until_date.toISOString(),
            total_waves_in_history: all_waves.length,
            fallback_latest,
            ...gaps
        }
    }
}

function parseWaveIdList(raw: string): Array<number> {
    return raw
        .split(',')
        .map(item => Number(item.trim().replace(/^w/i, '')))
        .filter(num => Number.isInteger(num) && num > 0)
}

function parseCliArgs(argv: Array<string>): InsertArgs {
    const result: InsertArgs = {}
    let health_status: HealthStatus | undefined
    let session_id: string | undefined
    let summary_text: string | undefined
    const user_directives: Array<string> = []
    const findings: Array<string> = []
    const actions: Array<string> = []

    for (let index = 0; index < argv.length; index += 1) {
        const flag = argv[index]
        const next_value = argv[index + 1]

        if (flag === '--all') {
            result.include_all = true
        } else if (flag === '--input' && next_value) {
            result.input_path = resolve(next_value)
            index += 1
        } else if (flag === '--health-json' && next_value) {
            result.health_json_path = resolve(next_value)
            index += 1
        } else if (flag === '--status' && (next_value === 'healthy' || next_value === 'drift')) {
            health_status = next_value
            index += 1
        } else if (flag === '--session' && next_value) {
            session_id = next_value
            index += 1
        } else if (flag === '--summary' && next_value) {
            summary_text = next_value
            index += 1
        } else if (flag === '--directive' && next_value) {
            user_directives.push(next_value)
            index += 1
        } else if (flag === '--finding' && next_value) {
            findings.push(next_value)
            index += 1
        } else if (flag === '--action' && next_value) {
            actions.push(next_value)
            index += 1
        } else if (flag === '--name' && next_value) {
            result.artifact_name = next_value
            index += 1
        } else if (flag === '--since' && next_value) {
            result.since = next_value
            index += 1
        } else if (flag === '--until' && next_value) {
            result.until = next_value
            index += 1
        } else if (flag === '--window-hours' && next_value) {
            const parsed = Number(next_value)

            if (Number.isFinite(parsed) && parsed > 0) {
                result.window_hours = parsed
            }

            index += 1
        } else if (flag === '--waves' && next_value) {
            result.wave_ids = parseWaveIdList(next_value)
            index += 1
        } else if (flag === '--max-history' && next_value) {
            const parsed = Number(next_value)

            if (Number.isInteger(parsed) && parsed > 0) {
                result.max_history = parsed
            }

            index += 1
        }
    }

    if (
        health_status ||
        session_id ||
        summary_text ||
        user_directives.length > 0 ||
        findings.length > 0 ||
        actions.length > 0
    ) {
        result.health = {
            status: health_status ?? 'healthy',
            session_id,
            summary: summary_text,
            user_directives,
            findings,
            actions
        }
    }

    return result
}

// 健康结论写作规则：巡检报告给人看，只写这次才有的信息；数字看板已经展示，不要复述。
export const HEALTH_GUIDE = `健康结论写作规则（insert.ts 会校验，不合规直接报错）：
  --summary   必填，一句话（≤ ${60} 字）：谁在做什么 + 是否正常。
              例：「db2b3f09 在做 W268（Part C2），进展正常。」
  --finding   只写异常、风险或和上次不一样的变化，带数字和后果（每条 ≤ ${70} 字，最多 4 条）。
              例：「smoke 内存从 241MB 涨到 293MB（+22%），已连续 5 波没回落。」
  --action    只写这次实际做了什么；什么都没做就不传（最多 3 条）。
  --directive 只写本周期用户新增或改口的指令；没有就不传（最多 2 条）。
  不要写：每次都成立的检查项（无 worktree / 无残留进程 / REPO_RULES=PASS / 越界零新增 / 无卡死撞车）、
          内部状态码（RUN_STATE_*）、总步数和压缩次数、完整会话 UUID（用前 8 位）、
          照抄看板里的单波数字（引用数字只用于说明趋势或越线）。`

const HEALTH_LIMITS = { summary: 60, item: 70, finding: 4, action: 3, directive: 2 }

const HEALTH_BANNED: Array<{ pattern: RegExp; reason: string }> = [
    { pattern: /RUN_STATE_/, reason: '内部状态码，读者看不懂' },
    { pattern: /总步数|压缩次数|次压缩/, reason: '步数/压缩次数不是有效信息' },
    { pattern: /零新增|无卡死|无越界|无撞车|无退化|撞车/, reason: '每次都成立的检查项，只在不通过时写' },
    {
        pattern: /REPO_RULES=PASS|extra_wt|serve_procs|zig_procs|worktree\s*=?\s*0/,
        reason: '每次都成立的环境检查，只在不通过时写'
    },
    { pattern: /已核验|已读取|已确认用户/, reason: '描述巡检过程而不是结论' },
    { pattern: /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i, reason: '用会话 ID 前 8 位即可' }
]

function charLength(text: string): number {
    return [...text].length
}

export function validateHealth(health: HealthCheckSummary): Array<string> {
    const errors: Array<string> = []
    const check = (label: string, text: string, limit: number): void => {
        if (charLength(text) > limit) errors.push(`${label} 超过 ${limit} 字（${charLength(text)} 字）：${text}`)
        for (const rule of HEALTH_BANNED) {
            if (rule.pattern.test(text)) errors.push(`${label} ${rule.reason}：${text}`)
        }
    }

    if (!health.summary || health.summary.trim().length === 0) errors.push('--summary 必填')
    else check('--summary', health.summary, HEALTH_LIMITS.summary)

    const groups: Array<[string, Array<string>, number]> = [
        ['--finding', health.findings, HEALTH_LIMITS.finding],
        ['--action', health.actions, HEALTH_LIMITS.action],
        ['--directive', health.user_directives, HEALTH_LIMITS.directive]
    ]

    for (const [label, items, max_count] of groups) {
        if (items.length > max_count)
            errors.push(`${label} 最多 ${max_count} 条（当前 ${items.length} 条），只留最重要的`)
        items.forEach(item => check(label, item, HEALTH_LIMITS.item))
    }

    return errors
}

function resolveHealthSummary(args: InsertArgs, snapshot_health?: HealthCheckSummary): HealthCheckSummary | undefined {
    if (args.health) return args.health

    if (args.health_json_path) {
        const parsed = JSON.parse(readFileSync(args.health_json_path, 'utf8')) as Partial<HealthCheckSummary>

        return {
            status: parsed.status === 'drift' ? 'drift' : 'healthy',
            session_id: parsed.session_id,
            summary: parsed.summary,
            user_directives: Array.isArray(parsed.user_directives) ? parsed.user_directives : [],
            findings: Array.isArray(parsed.findings) ? parsed.findings : [],
            actions: Array.isArray(parsed.actions) ? parsed.actions : []
        }
    }

    return snapshot_health
}

export class HealthTextError extends Error {
    problems: Array<string>

    constructor(problems: Array<string>) {
        super(`健康结论不合规：\n${problems.map(item => `  - ${item}`).join('\n')}\n\n${HEALTH_GUIDE}`)
        this.problems = problems
    }
}

export default function insertArtifact(args: InsertArgs = {}): InsertResult {
    const script_dir = dirname(fileURLToPath(import.meta.url))
    const artifact_root = resolve(script_dir, '..')
    const repo_root = args.repo_root ? resolve(args.repo_root) : resolve(artifact_root, '..', '..', '..')
    const template_path = join(artifact_root, 'template.html')
    const history_dir = args.history_dir ? resolve(args.history_dir) : join(artifact_root, 'history')
    const max_history = args.max_history ?? MAX_HISTORY_DEFAULT
    const now = new Date()

    const raw_snapshot: PerfSnapshot = args.snapshot
        ? args.snapshot
        : args.input_path
          ? (JSON.parse(readFileSync(args.input_path, 'utf8')) as PerfSnapshot)
          : parseRepoSnapshot(repo_root)

    const full_waves = attachWaveDeltas(raw_snapshot.waves)
    const scoped = selectCycleWaves({ all_waves: full_waves, options: args, now })

    const health = resolveHealthSummary(args, raw_snapshot.health)
    const health_errors = health && (args.health || args.health_json_path) ? validateHealth(health) : []

    if (health_errors.length > 0) {
        throw new HealthTextError(health_errors)
    }

    const final_snapshot: PerfSnapshot = {
        ...raw_snapshot,
        generated_at: now.toISOString(),
        cycle: scoped.cycle,
        health,
        waves: scoped.waves
    }

    const template_html = readFileSync(template_path, 'utf8')

    if (!TITLE_TOKEN_RE.test(template_html) || !BODY_TOKEN_RE.test(template_html)) {
        throw new Error('Template is missing <!--__TITLE__--> or <!--__BODY__--> placeholder')
    }

    const { title, body } = renderPage(final_snapshot)
    const rendered_html = template_html
        .replace(TITLE_TOKEN_RE, () => escapeHtml(title))
        .replace(BODY_TOKEN_RE, () => body)
    const latest_wave = final_snapshot.waves.at(-1)?.wave ?? 'W0'
    const scope_suffix: CycleScope = scoped.cycle.scope
    const base_name = args.artifact_name
        ? sanitizeSlug(args.artifact_name)
        : `${formatTimestamp(now)}-${scope_suffix}-${latest_wave.toLowerCase()}`

    mkdirSync(history_dir, { recursive: true })

    const file_name = buildUniqueName({ history_dir, base_name })
    const written_path = join(history_dir, file_name)

    writeFileSync(written_path, rendered_html, 'utf8')

    const { kept_files, removed_files } = pruneHistory({ history_dir, max_history })

    return {
        written_path,
        file_name,
        scope: scoped.cycle.scope,
        cycle_label: scoped.cycle.label,
        wave_count: final_snapshot.waves.length,
        waves: final_snapshot.waves.map(wave => wave.wave),
        latest_wave,
        kept_files,
        removed_files
    }
}

const is_direct_run = process.argv[1] !== undefined && resolve(process.argv[1]) === fileURLToPath(import.meta.url)

if (is_direct_run) {
    const argv = process.argv.slice(2)

    if (argv.includes('--help') || argv.includes('-h')) {
        process.stdout.write(`${HEALTH_GUIDE}\n`)
        process.exit(0)
    }

    try {
        const summary = insertArtifact(parseCliArgs(argv))

        process.stdout.write(`${JSON.stringify(summary, null, 2)}\n`)
    } catch (error) {
        if (!(error instanceof HealthTextError)) throw error
        process.stderr.write(`${error.message}\n请按规则改写后重新运行。\n`)
        process.exit(2)
    }
}
