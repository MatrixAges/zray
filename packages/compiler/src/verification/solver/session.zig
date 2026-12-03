const std = @import("std");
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

    const out = runOnce(io, allocator, solver, version, feasibility, correctness) catch blk: { resetPipe(io); break :blk runOnce(io, allocator, solver, version, feasibility, correctness) catch return .{ .verdict = .solver_failed, .version = version }; };

    if (out.verdict != .solver_failed and out.verdict != .invalid_response) cache.put(key, .{ .verdict = out.verdict, .pre_status = out.pre_status, .status = out.status, .model = out.model });

    return out;
}

fn ensureVersion(io: std.Io, solver: []const u8) ![]const u8 {
    if (cached_version.len != 0 and std.mem.eql(u8, cached_solver, solver)) return cached_version;

    const alloc = std.heap.smp_allocator;
    const res = try std.process.run(alloc, io, .{ .argv = &.{ solver, "--version" } });

    defer alloc.free(res.stderr);

    if (res.term != .exited or res.term.exited != 0 or res.stdout.len == 0) { alloc.free(res.stdout); return error.VersionFailed; }
    if (cached_solver.len != 0) { alloc.free(cached_solver); alloc.free(cached_version); }

    cached_solver = try alloc.dupe(u8, solver);
    cached_version = res.stdout;

    return cached_version;
}

fn resetPipe(io: std.Io) void { if (persistent) |*p| { p.close(io, std.heap.smp_allocator); persistent = null; } }

fn runOnce(io: std.Io, allocator: std.mem.Allocator, solver: []const u8, version: []const u8, feasibility: []const u8, correctness: []const u8) !Outcome {
    if (persistent == null or !std.mem.eql(u8, persistent.?.solver, solver)) { resetPipe(io); persistent = try pipe_mod.Pipe.spawn(io, std.heap.smp_allocator, solver); }

    const p = &persistent.?;
    const split = std.mem.lastIndexOf(u8, feasibility, "\n(assert ") orelse return error.InvalidQuery;

    try p.send(io, "(reset)\n(set-option :memory_max_size 2048)\n(set-option :timeout 10000)\n");
    try p.send(io, feasibility[0..split]);

    const pre = firstToken(try p.query(io, allocator, try std.mem.concat(allocator, u8, &.{ "\n(push 1)", feasibility[split..] })));

    try p.send(io, "(pop 1)\n");
    if (pre.len == 0 or pre[0] == '(') return .{ .verdict = .invalid_response, .version = version, .pre_status = pre };
    if (!std.mem.eql(u8, pre, "sat")) return .{ .verdict = .infeasible, .version = version, .pre_status = pre, .status = "not_proved" };

    const status = firstToken(try p.query(io, allocator, correctness[split..]));

    if (status.len == 0 or status[0] == '(') return .{ .verdict = .invalid_response, .version = version, .pre_status = pre, .status = status };
    if (std.mem.eql(u8, status, "unsat")) return .{ .verdict = .proved, .version = version, .pre_status = pre, .status = status };

    return if (!std.mem.eql(u8, status, "sat")) .{ .verdict = .unknown, .version = version, .pre_status = pre, .status = status } else .{ .verdict = .counterexample, .version = version, .pre_status = pre, .status = status, .model = try queryModel(p, io, allocator, feasibility[0..split]) };
}

const Decl = struct { name: []const u8, sort: []const u8 };

fn queryModel(p: *pipe_mod.Pipe, io: std.Io, allocator: std.mem.Allocator, header: []const u8) ![]u8 {
    var decls: std.ArrayList(Decl) = .empty;
    var lines = std.mem.splitScalar(u8, header, '\n');

    while (lines.next()) |raw| if (parseDecl(std.mem.trim(u8, raw, " \r\t"))) |d| try decls.append(allocator, d);

    if (decls.items.len != 0) {
        var cmd: std.ArrayList(u8) = .empty;

        try cmd.appendSlice(allocator, "(get-value (");

        for (decls.items, 0..) |d, i| { if (i != 0) try cmd.append(allocator, ' '); try cmd.appendSlice(allocator, d.name); }
        try cmd.appendSlice(allocator, "))");
        if (p.query(io, allocator, cmd.items)) |reply| { if (try formatValues(allocator, decls.items, reply)) |fmt| return fmt; } else |_| {}
    }

    return p.query(io, allocator, "(get-model)");
}

fn parseDecl(line: []const u8) ?Decl {
    if (line.len < 16 or line[line.len - 1] != ')') return null;

    const b = line[0 .. line.len - 1];
    const is_c = std.mem.startsWith(u8, b, "(declare-const ");
    const r = if (is_c) std.mem.trimStart(u8, b[15..], " \t") else if (std.mem.startsWith(u8, b, "(declare-fun ")) std.mem.trimStart(u8, b[13..], " \t") else return null;
    const sp = std.mem.indexOfAny(u8, r, " \t") orelse return null;
    const a = std.mem.trimStart(u8, r[sp..], " \t");

    return if (!is_c and !std.mem.startsWith(u8, a, "()")) null else .{ .name = r[0..sp], .sort = std.mem.trim(u8, if (is_c) a else a[2..], " \t") };
}

fn formatValues(allocator: std.mem.Allocator, decls: []const Decl, reply: []const u8) !?[]u8 {
    const t = std.mem.trim(u8, reply, " \r\n\t");

    if (t.len < 4 or t[0] != '(' or t[t.len - 1] != ')' or std.mem.startsWith(u8, t, "(error")) return null;

    var out: std.ArrayList(u8) = .empty;
    var pos: usize = 1;
    var count: usize = 0;

    try out.appendSlice(allocator, "(\n");

    while (pos < t.len - 1) : (count += 1) {
        while (pos < t.len - 1 and std.ascii.isWhitespace(t[pos])) pos += 1;
        if (pos >= t.len - 1) break else if (t[pos] != '(' or count >= decls.len) return null;

        var d: usize = 0;
        const end = for (t[pos..], pos..) |c, i| { if (c == '(') d += 1 else if (c == ')') { d -= 1; if (d == 0) break i + 1; } } else return null;
        const pair = std.mem.trim(u8, t[pos + 1 .. end - 1], " \r\n\t");
        const sp = std.mem.indexOfAny(u8, pair, " \r\n\t") orelse return null;
        const val = std.mem.trim(u8, pair[sp..], " \r\n\t");

        if (!std.mem.eql(u8, pair[0..sp], decls[count].name) or val.len == 0) return null;
        for ([_][]const u8{ "  (define-fun ", decls[count].name, " () ", decls[count].sort, "\n    ", val, ")\n" }) |s| try out.appendSlice(allocator, s);

        pos = end;
    }

    return if (count != decls.len) null else blk: { try out.append(allocator, ')'); break :blk try out.toOwnedSlice(allocator); };
}

fn firstToken(text: []const u8) []const u8 { const t = std.mem.trim(u8, text, " \r\n\t"); return t[0..(std.mem.indexOfAny(u8, t, " \r\n\t") orelse t.len)]; }
