const std = @import("std");
const zx = @import("zx");
const pipe_mod = @import("pipe.zig");
const cache = @import("cache.zig");
pub const Verdict = cache.Verdict;
pub const Outcome = struct { verdict: Verdict, version: []const u8 = "", pre_status: []const u8 = "", status: []const u8 = "", model: []const u8 = "" };
var mutex: std.Io.Mutex = .init;
var persistent: ?pipe_mod.Pipe = null;
var cached_solver: []u8 = &.{};
var cached_version: []u8 = &.{};

pub fn solve(io: std.Io, allocator: std.mem.Allocator, solver_opt: ?[]const u8, feasibility: []const u8, correctness: []const u8) !Outcome {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);

    const solver = solver_opt orelse "z3";
    const version = ensureVersion(io, solver) catch return .{ .verdict = .version_failed };
    const key = cache.digest(version, feasibility, correctness);

    if (cache.get(key)) |hit| return .{ .verdict = hit.verdict, .version = version, .pre_status = hit.pre_status, .status = hit.status, .model = hit.model };

    const out = runOnce(io, allocator, solver, version, feasibility, correctness) catch blk: {
        resetPipe(io);

        break :blk runOnce(io, allocator, solver, version, feasibility, correctness) catch return .{ .verdict = .solver_failed, .version = version };
    };

    if (out.verdict != .solver_failed and out.verdict != .invalid_response) cache.put(key, .{ .verdict = out.verdict, .pre_status = out.pre_status, .status = out.status, .model = out.model });

    return out;
}

fn ensureVersion(io: std.Io, solver: []const u8) ![]const u8 {
    if (cached_version.len != 0 and std.mem.eql(u8, cached_solver, solver)) return cached_version;

    const alloc = std.heap.smp_allocator;
    const res = try std.process.run(alloc, io, .{ .argv = &.{ solver, "--version" } });

    defer alloc.free(res.stderr);

    if (res.term != .exited or res.term.exited != 0 or res.stdout.len == 0) {
        alloc.free(res.stdout);

        return error.VersionFailed;
    }

    if (cached_solver.len != 0) {
        alloc.free(cached_solver);
        alloc.free(cached_version);
    }

    cached_solver = try alloc.dupe(u8, solver);
    cached_version = res.stdout;

    return cached_version;
}

fn resetPipe(io: std.Io) void {
    if (persistent) |*p| {
        p.close(io, std.heap.smp_allocator);

        persistent = null;
    }
}

fn runOnce(io: std.Io, allocator: std.mem.Allocator, solver: []const u8, version: []const u8, feasibility: []const u8, correctness: []const u8) !Outcome {
    if (persistent == null or !std.mem.eql(u8, persistent.?.solver, solver)) {
        resetPipe(io);

        persistent = try pipe_mod.Pipe.spawn(io, std.heap.smp_allocator, solver);
    }

    const p = &persistent.?;
    const prep_op = zx.facade.Operation(@import("generated_execution_compiler_facade"), "SolverSessionPrepare", "solver_session_prepare");
    const prep = try prep_op.executeCanonical(allocator, feasibility);

    if (!prep.valid) return error.InvalidQuery;

    const split: usize = @intCast(prep.split);
    const header = feasibility[0..split];

    try p.send(io, "(reset)\n(set-option :memory_max_size 2048)\n(set-option :timeout 10000)\n");
    try p.send(io, header);

    const pre = firstToken(try p.query(io, allocator, prep.pre_query));

    try p.send(io, "(pop 1)\n");
    if (pre.len == 0 or pre[0] == '(') return .{ .verdict = .invalid_response, .version = version, .pre_status = pre };
    if (!std.mem.eql(u8, pre, "sat")) return .{ .verdict = .infeasible, .version = version, .pre_status = pre, .status = "not_proved" };

    const status = firstToken(try p.query(io, allocator, correctness[split..]));

    if (status.len == 0 or status[0] == '(') return .{ .verdict = .invalid_response, .version = version, .pre_status = pre, .status = status };
    if (std.mem.eql(u8, status, "unsat")) return .{ .verdict = .proved, .version = version, .pre_status = pre, .status = status };
    if (!std.mem.eql(u8, status, "sat")) return .{ .verdict = .unknown, .version = version, .pre_status = pre, .status = status };

    if (prep.get_value_query) |cmd| if (p.query(io, allocator, cmd)) |reply| {
        const format_op = zx.facade.Operation(@import("generated_execution_compiler_facade"), "SolverSessionFormat", "solver_session_format");

        if ((try format_op.executeCanonical(allocator, .{ .header = header, .reply = reply })).text) |formatted| {
            return .{ .verdict = .counterexample, .version = version, .pre_status = pre, .status = status, .model = formatted };
        }
    } else |_| {};

    return .{ .verdict = .counterexample, .version = version, .pre_status = pre, .status = status, .model = try p.query(io, allocator, "(get-model)") };
}

fn firstToken(text: []const u8) []const u8 {
    const t = std.mem.trim(u8, text, " \r\n\t");

    return t[0..(std.mem.indexOfAny(u8, t, " \r\n\t") orelse t.len)];
}
