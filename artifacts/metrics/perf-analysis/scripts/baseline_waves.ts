import type { MetricRow, WavePhase, WaveRecord } from './model.ts'

import { parseMetricParts } from './delta.ts'

type RawMetricInput = {
    key: string
    series: string
    dot: string
    raw_text: string
    missing?: boolean
    note?: string
}

type RawWaveInput = {
    id: number
    wave: string
    phase: WavePhase
    phase_label: string
    title: string
    notes: Array<string>
    bins: Array<RawMetricInput>
    to_zig: Array<RawMetricInput>
    user_bin: Array<RawMetricInput>
    boot_bin: Array<RawMetricInput>
    status: Array<string>
}

export function buildMetricRow(input: RawMetricInput): MetricRow {
    const missing = input.missing === true

    return {
        key: input.key,
        series: input.series,
        dot: input.dot,
        missing,
        raw_text: input.raw_text,
        note: input.note,
        parts: missing ? [] : parseMetricParts(input.raw_text)
    }
}

export function buildWaveRecord(input: RawWaveInput): WaveRecord {
    return {
        id: input.id,
        wave: input.wave,
        phase: input.phase,
        phase_label: input.phase_label,
        title: input.title,
        notes: input.notes,
        bins: input.bins.map(buildMetricRow),
        to_zig: input.to_zig.map(buildMetricRow),
        user_bin: input.user_bin.map(buildMetricRow),
        boot_bin: input.boot_bin.map(buildMetricRow),
        status: input.status
    }
}

const BASELINE_INPUTS: Array<RawWaveInput> = [
    {
        id: 186,
        wave: 'W186',
        phase: 'baseline',
        phase_label: '基线',
        title: '端到端 100x 优化基线',
        notes: ['03e 共享索引 + Files.extra_arenas'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '11.38 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-miss', raw_text: '未记', missing: true }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.56s / 236 MB' },
            { key: '独立冷', series: 'to_zig:main_cold_alone', dot: 'dot-cold', raw_text: '5.18s' }
        ],
        user_bin: [{ key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '7.71–7.75s / 1,132 MB' }],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-cold', raw_text: '102.7–105.9s / 3.58–3.64 GB' }],
        status: ['Tier 1 PASS', '5 清单零差异']
    },
    {
        id: 193,
        wave: 'W193',
        phase: 'milestone',
        phase_label: 'Phase C2',
        title: 'Honest Floor 封关',
        notes: ['-fstrip -fno-unwind-tables', 'artifact.bin 内容寻址缓存'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '11.86 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '168,200 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '5.56–5.60s / 236–239 MB', note: 'W192' },
            { key: '热复用', series: 'to_zig:warm', dot: 'dot-warm', raw_text: '51 ms / 42.8 MB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '4.31s / 312.6 MiB' },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.45s / 313.1 MiB' },
            { key: '编辑', series: 'user_bin:inc', dot: 'dot-warm', raw_text: '0.709s / 173.2 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '18–39 ms / 13.8 MiB' }
        ],
        boot_bin: [
            { key: 'N=4 全冷', series: 'boot_bin:cold', dot: 'dot-cold', raw_text: '70.78s / 975.3 MiB', note: 'W192' },
            {
                key: 'N=12 全冷',
                series: 'boot_bin:cold_n12',
                dot: 'dot-cold',
                raw_text: '54.65s / 952.1 MiB',
                note: 'W192'
            },
            { key: '冷填充', series: 'boot_bin:fill', dot: 'dot-b1', raw_text: '55.35s / 927.1 MiB' },
            { key: '热无改', series: 'boot_bin:warm', dot: 'dot-warm', raw_text: '0.41s / 44.2 MiB' }
        ],
        status: ['Tier 2 不动点', 'Phase C2 [x]']
    },
    {
        id: 210,
        wave: 'W210',
        phase: 'milestone',
        phase_label: 'Tier 2',
        title: 'zxConvert + 归位 main',
        notes: ['泛型结构转换', 'execution -119 文件'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '11.35 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '167,304 B' }
        ],
        to_zig: [{ key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '5.99s / 252 MB' }],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '4.16s / 311.9 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '12.3 MiB' }
        ],
        boot_bin: [{ key: 'N=4 全冷', series: 'boot_bin:cold', dot: 'dot-cold', raw_text: '67.86s / 968.2 MiB' }],
        status: ['Tier 2 不动点', '4 清单零差异']
    },
    {
        id: 212,
        wave: 'W212',
        phase: 'milestone',
        phase_label: 'Tier 2',
        title: 'filter_trivial + @import 去重',
        notes: ['-59,342 operand_N', '生成物 -9.08 MB'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '11.39 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,248 B' }
        ],
        to_zig: [{ key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '5.92–5.95s / 252 MB' }],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '4.21s / 310.5 MiB' },
            { key: '填充', series: 'user_bin:fill', dot: 'dot-b1', raw_text: '0.60s' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.00s / 10.4 MiB' }
        ],
        boot_bin: [
            { key: 'N=4 全冷', series: 'boot_bin:cold', dot: 'dot-cold', raw_text: '70.85–70.97s / 989–992 MiB' }
        ],
        status: ['Tier 2 不动点', '10,048f 零差异']
    },
    {
        id: 213,
        wave: 'W213',
        phase: 'milestone',
        phase_label: 'Tier 2',
        title: '合并 Cache + 前端迁回 main',
        notes: ['__TEXT -341.6 KB', 'execution -1,144 文件'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '11.02 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '167,312 B' }
        ],
        to_zig: [{ key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.22–6.27s / 266–267 MB' }],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '4.30s / 311.95 MiB' },
            { key: '填充', series: 'user_bin:fill', dot: 'dot-b1', raw_text: '3.97s' },
            { key: '增量', series: 'user_bin:inc', dot: 'dot-warm', raw_text: '0.69s' }
        ],
        boot_bin: [
            { key: 'N=4 全冷', series: 'boot_bin:cold', dot: 'dot-cold', raw_text: '68.68–68.77s / 898–906 MiB' }
        ],
        status: ['Tier 2 不动点', '晋升 stage0']
    },
    {
        id: 214,
        wave: 'W214',
        phase: 'opt',
        phase_label: 'RSS 优化',
        title: 'splice(0) 保留 .cap + 256KiB 限额',
        notes: ['execution -103.5 MiB (-18%)'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '11.02 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '167,280 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.57–6.66s / 267 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '8.46s / 469.5 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '4.53s / 311.36 MiB' },
            { key: '填充', series: 'user_bin:fill', dot: 'dot-b1', raw_text: '0.69s' },
            { key: '增量', series: 'user_bin:inc', dot: 'dot-warm', raw_text: '0.70s' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['Tier 1 PASS']
    },
    {
        id: 215,
        wave: 'W215',
        phase: 'opt',
        phase_label: 'RSS 优化',
        title: '单 ZX 剥离 + 分析器标量化',
        notes: ['execution -42.7 MiB', 'main -13 MB'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '11.00 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '167,280 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.19–6.57s / 253–254 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.58s / 426.8 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '4.32s / 310.47 MiB' },
            { key: '填充', series: 'user_bin:fill', dot: 'dot-b1', raw_text: '4.47s' },
            { key: '增量', series: 'user_bin:inc', dot: 'dot-warm', raw_text: '0.71s' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['Tier 1 PASS']
    },
    {
        id: 216,
        wave: 'W216',
        phase: 'milestone',
        phase_label: 'Tier 2',
        title: 'RX fast_path 扩面至 90.2%',
        notes: ['execution -89.0 MiB (较 W213 -41%)'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '11.00 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '167,272 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.17–6.53s / 240 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.44s / 337.8 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '3.93s / 311.03 MiB' },
            { key: '填充', series: 'user_bin:fill', dot: 'dot-b1', raw_text: '4.06s' },
            { key: '增量', series: 'user_bin:inc', dot: 'dot-warm', raw_text: '0.68s' }
        ],
        boot_bin: [
            {
                key: '全空冷',
                series: 'boot_bin:cold',
                dot: 'dot-cold',
                raw_text: '98.39s / 900.47 MiB',
                note: 'N=4 含冷 std'
            }
        ],
        status: ['Tier 2 不动点', '晋升 stage0']
    },
    {
        id: 217,
        wave: 'W217',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: '只读不逃逸调用免 zx_weaken',
        notes: ['call_arg weaken -49.8%', '__TEXT -61.3 KB'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.94 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '167,272 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.20–6.57s / 232 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.48s / 338.3 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.38s / 312.14 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.00s / 11.8 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '回归全绿']
    },
    {
        id: 218,
        wave: 'W218',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: '解构字段级 Role.part 跟踪',
        notes: ['零 Zig 改动', '+4 项解构声音性测试'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.94 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '167,272 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.16–6.49s / 237–246 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.56s / 354.5 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.43s / 310.9 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.00s / 11.8 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '回归全绿']
    },
    {
        id: 219,
        wave: 'W219',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: '递归与外部函数 return_only 传播',
        notes: ['inline .cap=0 -23.5%', '总 .cap=0 -2,649'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.94 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,248 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.58s / 239–243 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.50s / 337.6 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '0.67s / 236.1 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.01s / 9.6 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '回归全绿']
    },
    {
        id: 220,
        wave: 'W220',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: '只读/已裁剪借用循环字段免弱化',
        notes: ['zx_weaken -14.5%', '__TEXT -57.4 KB'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.89 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,248 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.28–6.32s / 242–244 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.20s / 340.2 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.20s / 236.9 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.01s / 9.7 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '回归全绿']
    },
    {
        id: 221,
        wave: 'W221',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: 'Role.initial + IterationEffects',
        notes: ['loop_init weaken -52.4%', '零 Zig 改动'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.88 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '184,584 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '5.62–6.33s / 237–241 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.19s / 336.4 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.46s / 313.2 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.01s / 13.2 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '回归全绿']
    },
    {
        id: 222,
        wave: 'W222',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: 'CSR out_held + O(touched) 槽遍历',
        notes: ['main .cap=0 -50.7%', 'zx_weaken -23.1%'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.84 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '184,536 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '5.86–6.44s / 239–244 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.22s / 337.5 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.42s / 311.6 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.01s / 13.6 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '回归全绿']
    },
    {
        id: 223,
        wave: 'W223',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: '每函数槽位 read[callee][slot]',
        notes: ['总 .cap=0 -26.3%', '__TEXT -38.8 KB'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.80 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '184,536 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.42–6.84s / 237.4–242 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.83s / 334.6 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.74s / 314.0 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.01s / 13.5 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '回归全绿']
    },
    {
        id: 224,
        wave: 'W224',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: '分支与提前返回借用互斥判定',
        notes: ['sites/exclusive.zx', '零 Zig 改动'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.80 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,248 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.03–6.67s / 241.5–244 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.31s / 334.0 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.35s / 309.9 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.00s / 10.1 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', 'lifetime 10/10']
    },
    {
        id: 225,
        wave: 'W225',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: 'guard_iterations + 恢复 92 合约',
        notes: ['zx_weaken -121', '总 .cap=0 -655'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.78 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,248 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.07–6.78s / 240–246.4 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.33s / 334.2 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.35s / 311.1 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.00s / 10.0 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '合约 92/92']
    },
    {
        id: 226,
        wave: 'W226',
        phase: 'p0',
        phase_label: 'P0 Step A',
        title: 'Observed 借用视图调用放行',
        notes: ['zx_weaken -23', '零 Zig 改动'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.78 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,248 B' }
        ],
        to_zig: [
            { key: 'main', series: 'to_zig:main', dot: 'dot-zig', raw_text: '6.11–6.79s / 243.1–251 MB' },
            { key: 'exec', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.42s / 333.9 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.37s / 311.2 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.00s / 10.0 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '合约 95/95']
    },
    {
        id: 227,
        wave: 'W227',
        phase: 'p0',
        phase_label: 'P0 试点3a',
        title: '机制 1 收口 + 非 Store 循环 Arena',
        notes: ['210 模块 / 430 reset 位点', '200 轮 ≤ 32 KiB'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.89 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,248 B' }
        ],
        to_zig: [
            { key: 'smoke', series: 'to_zig:smoke', dot: 'dot-zig', raw_text: '6.52s / 249 MB' },
            { key: 'main 冷', series: 'to_zig:main', dot: 'dot-cold', raw_text: '6.23–6.96s / 252.5–260.9 MiB' },
            { key: 'exec 冷', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.60s / 335.9 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.30s / 309.7 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-miss', raw_text: '未记', missing: true }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '合约 100/100']
    },
    {
        id: 228,
        wave: 'W228',
        phase: 'p0',
        phase_label: 'P0 试点3b',
        title: '零原子单线程 ZxArena',
        notes: ['430 处 rewindRetainingCapacity', '清理缓存 +191.43 GiB'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.91 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,296 B' }
        ],
        to_zig: [
            { key: 'smoke', series: 'to_zig:smoke', dot: 'dot-zig', raw_text: '6.46s / 241 MB' },
            { key: 'main 冷', series: 'to_zig:main', dot: 'dot-cold', raw_text: '6.46s / 294.75 MiB' },
            { key: 'exec 冷', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.72s / 334.28 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '4.22s / 309.4 MiB' },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.53s / 308.8 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.00s / 9.9 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '合约 101/101']
    },
    {
        id: 229,
        wave: 'W229',
        phase: 'p0',
        phase_label: 'P0 试点3c',
        title: 'Template & List 字面量入 ZxArena',
        notes: ['211 模块 / 432 rewinds', '.cap=0 防误释放守卫'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.91 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,296 B' }
        ],
        to_zig: [
            { key: 'smoke', series: 'to_zig:smoke', dot: 'dot-zig', raw_text: '6.41s / 245 MB' },
            { key: 'main 冷', series: 'to_zig:main', dot: 'dot-cold', raw_text: '6.56s / 296.6 MiB' },
            { key: 'exec 冷', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.77s / 334.45 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '4.61s / 309.5 MiB' },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.50s / 310.6 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-warm', raw_text: '0.00s / 9.9 MiB' }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '合约 105/105']
    },
    {
        id: 230,
        wave: 'W230',
        phase: 'p0',
        phase_label: 'P0 Step B',
        title: '显式 copy(expr) + zxCopy 家族',
        notes: ['上下文敏感语法 + @unionInit', '2000 轮 ZxArena ≤ 16 KiB'],
        bins: [
            { key: 'bootstrap', series: 'bins:bootstrap', dot: 'dot-bin', raw_text: '10.95 MB' },
            { key: 'calc', series: 'bins:calc', dot: 'dot-bin', raw_text: '166,248 B' }
        ],
        to_zig: [
            { key: 'smoke', series: 'to_zig:smoke', dot: 'dot-zig', raw_text: '6.56s / 264 MB' },
            { key: 'main 冷', series: 'to_zig:main', dot: 'dot-cold', raw_text: '6.57s / 297.3 MiB' },
            { key: 'exec 冷', series: 'to_zig:exec', dot: 'dot-exec', raw_text: '7.72s / 334.4 MiB' }
        ],
        user_bin: [
            { key: '全冷', series: 'user_bin:cold', dot: 'dot-cold', raw_text: '4.16s / 310.1 MiB' },
            { key: 'B1', series: 'user_bin:b1', dot: 'dot-b1', raw_text: '1.32s / 309.5 MiB' },
            { key: '暖增量', series: 'user_bin:inc', dot: 'dot-warm', raw_text: '0.59s / 163.0 MiB' },
            { key: '热无改', series: 'user_bin:warm', dot: 'dot-miss', raw_text: '未记', missing: true }
        ],
        boot_bin: [{ key: '全冷', series: 'boot_bin:cold', dot: 'dot-miss', raw_text: '未测', missing: true }],
        status: ['stage2==3', '合约 110/110']
    }
]

export default function loadBaselineWaves(): Array<WaveRecord> {
    return BASELINE_INPUTS.map(buildWaveRecord)
}
