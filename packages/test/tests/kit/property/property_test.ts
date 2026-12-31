import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative, resolve } from 'node:path'
import { test } from 'node:test'

type CmdResult = { ok: boolean; stdout: string; stderr: string }

type SuiteOutput = {
    suite: string
    ok: boolean
    cases: number
    reach_ok: boolean
    missing_tags: string[]
    mutations_caught: number
    mutations_total: number
    escaped_mutations: string[]
    replay_token: string
    failure_detail: string
}

const zxcBin = process.argv[2] ? resolve(process.argv[2]) : ''
const repoRoot = resolve(process.argv[3] ?? process.cwd())

function runCmd(cmd: string, args: string[], cwd: string, extraEnv: Record<string, string> = {}): CmdResult {
    try {
        const stdout = execFileSync(cmd, args, {
            cwd,
            env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0', ...extraEnv },
            encoding: 'utf8',
            stdio: ['ignore', 'pipe', 'pipe'],
            timeout: 180_000
        })
        return { ok: true, stdout, stderr: '' }
    } catch (error) {
        const err = error as { stdout?: string | Buffer; stderr?: string | Buffer }
        const stdout = typeof err.stdout === 'string' ? err.stdout : (err.stdout?.toString('utf8') ?? '')
        const stderr = typeof err.stderr === 'string' ? err.stderr : (err.stderr?.toString('utf8') ?? '')
        return { ok: false, stdout, stderr }
    }
}

function collectFiles(dir: string): string[] {
    const results: string[] = []
    const entries = readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))
    for (const entry of entries) {
        const full = join(dir, entry.name)
        if (entry.isDirectory()) {
            results.push(...collectFiles(full))
        } else if (entry.isFile()) {
            results.push(full)
        }
    }
    return results
}

function stageWorkspace(tempRoot: string): string[] {
    mkdirSync(join(tempRoot, 'pkgs'), { recursive: true })
    cpSync(join(repoRoot, 'packages', 'kit'), join(tempRoot, 'pkgs', 'kit'), { recursive: true })
    cpSync(join(repoRoot, 'packages', 'test', 'src', 'verify'), join(tempRoot, 'src', 'verify'), { recursive: true })
    cpSync(join(repoRoot, 'packages', 'test', 'tests', 'kit', 'property', 'suite'), join(tempRoot, 'suite'), {
        recursive: true
    })

    writeFileSync(
        join(tempRoot, 'pkg.yaml'),
        `name: kit_property_consumer
version: 0.1.0
entry: suite/main.rx

workspace:
    packages: ["pkgs/*"]

dependencies:
    kit: "workspace:*"
`,
        'utf8'
    )

    return collectFiles(join(tempRoot, 'suite'))
        .filter(file => file.endsWith('.zx') || file.endsWith('.rx'))
        .map(file => relative(tempRoot, file))
}

function findCoreBuildDir(buildRoot: string): string {
    const entries = readdirSync(buildRoot, { withFileTypes: true })
    for (const entry of entries) {
        if (!entry.isDirectory()) {
            continue
        }
        const dir = join(buildRoot, entry.name)
        const cmdPath = join(dir, 'command.json')
        const progPath = join(dir, 'program.zig')
        if (existsSync(cmdPath) && existsSync(progPath)) {
            const prog = readFileSync(progPath, 'utf8')
            if (prog.includes('pub const Input = u64;')) {
                return dir
            }
        }
        const nested = findCoreBuildDir(dir)
        if (nested.length > 0) {
            return nested
        }
    }
    return ''
}

test('packages/kit stays pure ZX and passes format, lint, and semantic lint', () => {
    assert.ok(zxcBin, 'usage: property_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const kitRoot = join(repoRoot, 'packages', 'kit')
    const pkgYaml = join(kitRoot, 'pkg.yaml')
    const kitSrc = join(kitRoot, 'src')

    const allFiles = collectFiles(kitRoot)
    const forbidden = allFiles.filter(file => file.endsWith('.zig') || file.endsWith('.d.zx'))
    assert.deepEqual(forbidden, [], `forbidden native files in packages/kit: ${forbidden.join(', ')}`)

    const zxFiles = collectFiles(kitSrc).filter(file => file.endsWith('.zx'))
    assert.ok(zxFiles.length > 0, 'expected .zx files under packages/kit/src')

    const targets = [pkgYaml, ...zxFiles].map(file => relative(repoRoot, file))
    const fmt = runCmd(zxcBin, ['format', '--check', ...targets], repoRoot)
    assert.equal(fmt.ok, true, `zxc format --check failed:\n${fmt.stdout}\n${fmt.stderr}`)

    const lint = runCmd(zxcBin, ['lint', '--no-comments', ...targets], repoRoot)
    assert.equal(lint.ok, true, `zxc lint --no-comments failed:\n${lint.stdout}\n${lint.stderr}`)

    const sem = runCmd(zxcBin, ['lint', '--semantic', '--no-comments', 'packages/kit/src/index.zx'], repoRoot)
    assert.equal(sem.ok, true, `zxc lint --semantic failed:\n${sem.stdout}\n${sem.stderr}`)
})

test('KIT-7 pure ZX Tape differential suite passes all 37 structures, replay, and scrub/guard', () => {
    assert.ok(zxcBin, 'usage: property_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-kit-property-suite-'))
    try {
        const suiteTargets = stageWorkspace(tempRoot)

        const fmt = runCmd(zxcBin, ['format', '--check', ...suiteTargets], tempRoot)
        assert.equal(fmt.ok, true, `suite format --check failed:\n${fmt.stdout}\n${fmt.stderr}`)

        const lint = runCmd(zxcBin, ['lint', '--no-comments', ...suiteTargets], tempRoot)
        assert.equal(lint.ok, true, `suite lint --no-comments failed:\n${lint.stdout}\n${lint.stderr}`)

        const fastBin = join(tempRoot, 'property_fast')
        const buildFast = runCmd(
            zxcBin,
            [
                'build',
                'suite/main.rx',
                '--project',
                'pkg.yaml',
                '--mode',
                'app',
                '--optimize',
                'fast',
                '--out',
                fastBin
            ],
            tempRoot
        )
        assert.equal(buildFast.ok, true, `fast build failed:\n${buildFast.stdout}\n${buildFast.stderr}`)

        const runNormal = runCmd(fastBin, [], tempRoot)
        assert.equal(runNormal.ok, true, `fast run failed:\n${runNormal.stdout}\n${runNormal.stderr}`)
        const suite = JSON.parse(runNormal.stdout.trim()) as SuiteOutput
        assert.equal(suite.ok, true, suite.failure_detail)
        assert.equal(suite.cases, 16)
        assert.equal(suite.reach_ok, true)
        assert.deepEqual(suite.missing_tags, [])
        assert.equal(suite.mutations_caught, suite.mutations_total)
        assert.ok(suite.mutations_total >= 2)
        assert.ok(suite.replay_token.startsWith('bt1_'))

        const runReplay = runCmd(fastBin, ['--replay', suite.replay_token], tempRoot)
        assert.equal(runReplay.ok, true, `replay run failed:\n${runReplay.stdout}\n${runReplay.stderr}`)
        const replayed = JSON.parse(runReplay.stdout.trim()) as SuiteOutput
        assert.equal(replayed.ok, true, replayed.failure_detail)
        assert.equal(replayed.replay_token, suite.replay_token)

        const safeBin = join(tempRoot, 'property_safe')
        const buildSafe = runCmd(
            zxcBin,
            [
                'build',
                'suite/main.rx',
                '--project',
                'pkg.yaml',
                '--mode',
                'app',
                '--optimize',
                'safe',
                '--out',
                safeBin
            ],
            tempRoot
        )
        assert.equal(buildSafe.ok, true, `safe build failed:\n${buildSafe.stdout}\n${buildSafe.stderr}`)

        const runGuarded = runCmd(safeBin, [], tempRoot, { ZXC_RT_SCRUB: '1', ZXC_RT_GUARD: '1' })
        assert.equal(runGuarded.ok, true, `guarded safe run failed:\n${runGuarded.stdout}\n${runGuarded.stderr}`)
        const guarded = JSON.parse(runGuarded.stdout.trim()) as SuiteOutput
        assert.equal(guarded.ok, true, guarded.failure_detail)
        assert.equal(guarded.reach_ok, true)
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})

test('KIT-7 core.rx achieves zero-leak execution under CountingAllocator, scrub/guard, and OOM sweep', () => {
    assert.ok(zxcBin, 'usage: property_test.ts <zxcBin> [repoRoot]')
    assert.ok(existsSync(zxcBin), `zxc binary not found: ${zxcBin}`)

    const tempRoot = mkdtempSync(join(tmpdir(), 'zxc-kit-property-oom-'))
    try {
        stageWorkspace(tempRoot)

        const coreBin = join(tempRoot, 'property_core')
        const buildCore = runCmd(
            zxcBin,
            [
                'build',
                'suite/core.rx',
                '--project',
                'pkg.yaml',
                '--mode',
                'app',
                '--optimize',
                'safe',
                '--out',
                coreBin
            ],
            tempRoot
        )
        assert.equal(buildCore.ok, true, `core build failed:\n${buildCore.stdout}\n${buildCore.stderr}`)

        const buildDir = findCoreBuildDir(join(tempRoot, '.zxc', 'build'))
        assert.ok(buildDir.length > 0, 'could not locate core.rx build directory containing pub const Input = u64;')

        const harnessZigPath = join(tempRoot, 'alloc_harness.zig')
        const harnessBin = join(tempRoot, 'alloc_harness')
        writeFileSync(
            harnessZigPath,
            `const std = @import("std");
const application = @import("application");

const CountingAllocator = struct {
    child: std.mem.Allocator,
    live_bytes: usize = 0,
    alloc_count: usize = 0,
    free_count: usize = 0,

    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .remap = remap,
                .free = free,
            },
        };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.live_bytes += len;
        self.alloc_count += 1;
        return ptr;
    }

    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
        if (new_len >= buf.len) {
            self.live_bytes += new_len - buf.len;
        } else {
            self.live_bytes -= buf.len - new_len;
        }
        return true;
    }

    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        if (new_len >= buf.len) {
            self.live_bytes += new_len - buf.len;
        } else {
            self.live_bytes -= buf.len - new_len;
        }
        return ptr;
    }

    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        self.live_bytes -= buf.len;
        self.free_count += 1;
        self.child.rawFree(buf, alignment, ret_addr);
    }
};

const full_mask: u64 = (@as(u64, 1) << 37) - 1;

test "CountingAllocator zero-leak normal seeds" {
    const seeds = [_]u64{ 1, 7, 19 };
    for (seeds) |seed| {
        var counting: CountingAllocator = .{ .child = std.testing.allocator };
        var arena = application.zx_abi.zx.Arena.initExec(counting.allocator());
        const mask = try application.executeIn(arena.allocator(), seed);
        arena.deinit();
        try std.testing.expectEqual(full_mask, mask);
        try std.testing.expect(counting.alloc_count > 0);
        try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
    }
}

test "FailingAllocator OOM sweep zero-leak" {
    var reached_success = false;
    var fail_idx: usize = 0;
    while (fail_idx < 4096) : (fail_idx += 1) {
        var counting: CountingAllocator = .{ .child = std.testing.allocator };
        var failing = std.testing.FailingAllocator.init(counting.allocator(), .{ .fail_index = fail_idx });
        {
            var arena = application.zx_abi.zx.Arena.initExec(failing.allocator());
            defer arena.deinit();
            if (application.executeIn(arena.allocator(), 0x8000_0001)) |mask| {
                try std.testing.expectEqual(full_mask, mask);
                reached_success = true;
            } else |err| {
                try std.testing.expectEqual(error.OutOfMemory, err);
                try std.testing.expect(failing.has_induced_failure);
            }
        }
        try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        if (reached_success) break;
    }
    try std.testing.expect(reached_success);
    try std.testing.expect(fail_idx > 0);
}
`,
            'utf8'
        )

        const rawCmd = JSON.parse(readFileSync(join(buildDir, 'command.json'), 'utf8')) as string[]
        const testArgv: string[] = []
        for (let i = 0; i < rawCmd.length; i += 1) {
            const arg = rawCmd[i]
            if (arg === 'build-exe') {
                testArgv.push('test')
            } else if (arg.startsWith('-femit-bin=')) {
                testArgv.push(`-femit-bin=${harnessBin}`, '--test-no-exec')
            } else if (arg.startsWith('-Mroot=')) {
                const prevTwo = testArgv.slice(-2)
                if (!(prevTwo[0] === '--dep' && prevTwo[1] === 'zxc_abi')) {
                    testArgv.push('--dep', 'zxc_abi')
                }
                testArgv.push(`-Mroot=${harnessZigPath}`)
            } else {
                testArgv.push(arg)
            }
        }

        const buildHarness = runCmd(testArgv[0], testArgv.slice(1), tempRoot)
        assert.equal(
            buildHarness.ok,
            true,
            `alloc_harness build failed:\n${buildHarness.stdout}\n${buildHarness.stderr}`
        )

        const runPlain = runCmd(harnessBin, [], tempRoot)
        assert.equal(runPlain.ok, true, `alloc_harness failed:\n${runPlain.stdout}\n${runPlain.stderr}`)

        const runScrub = runCmd(harnessBin, [], tempRoot, { ZXC_RT_SCRUB: '1', ZXC_RT_GUARD: '1' })
        assert.equal(runScrub.ok, true, `alloc_harness scrub/guard failed:\n${runScrub.stdout}\n${runScrub.stderr}`)
    } finally {
        rmSync(tempRoot, { recursive: true, force: true })
    }
})
