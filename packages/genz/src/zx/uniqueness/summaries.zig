const Summaries = @This();
const std = @import("std");
const ir = @import("zx").ir;
const Basis = @import("basis.zig");
const Self = @This();
const generated_analysis = @import("genz_options").generated_analysis;

/// Per function: what every caller guarantees about each input list slot, what every return guarantees about each
/// output list slot, which input slots the output can hold, and which input slots the function may write in place.
/// `inputs` and `outputs` hold the properties some update downstream of each slot wants, so a growth copy pays off.
input: [][]Level = &.{},
output: [][]Level = &.{},
inputs: [][]Level = &.{},
outputs: [][]Level = &.{},
held: []const []const bool,
written: []const []const bool,
return_only: []const bool,
return_allocations: []const bool = &.{},
effects: Basis.Effects,
storage: if (generated_analysis) ?Storage.Model else void = if (generated_analysis) null else {},
pub fn independent(basis: *const Basis) Self {
    return .{ .held = basis.flow.held, .written = basis.flow.written, .return_only = basis.return_only, .effects = basis.effects };
}

pub fn createSeed(allocator: std.mem.Allocator, program: *const ir.Program, basis: *const Basis, active: []const bool) std.mem.Allocator.Error!Self {
    const slots = basis.slots;
    const count = program.functions.count();
    const input = try allocator.alloc([]Level, count);
    const output = try allocator.alloc([]Level, count);
    const inputs = try allocator.alloc([]Level, count);
    const outputs = try allocator.alloc([]Level, count);

    for (0..count) |index| {
        input[index] = try allocator.alloc(Level, slots.count(@fromBackingInt(program.functions.input_types[index])));
        output[index] = try allocator.alloc(Level, slots.count(@fromBackingInt(program.functions.output_types[index])));

        const initial: Level = if (active[index]) .all else .none;

        @memset(input[index], initial);
        @memset(output[index], initial);

        inputs[index] = try allocator.alloc(Level, input[index].len);
        outputs[index] = try allocator.alloc(Level, output[index].len);

        @memset(inputs[index], .none);
        @memset(outputs[index], .none);
    }

    return .{ .input = input, .output = output, .inputs = inputs, .outputs = outputs, .held = basis.flow.held, .written = basis.flow.written, .return_only = basis.return_only, .effects = {}, .storage = {} };
}

pub fn mayHold(self: Self, function: ir.FunctionId, slot: u32) bool {
    const values = self.held[@backingInt(function)];

    return slot >= values.len or values[slot];
}

pub fn mayMutate(self: Self, function: ir.FunctionId, slot: u32) bool {
    const values = self.written[@backingInt(function)];

    return slot >= values.len or values[slot];
}

/// With exclusive access, resets optimistic facts. Inputs stay unknown unless every caller is a known call site.
pub fn reset(self: Self, active: []const bool, known: []const bool) void {
    if (generated_analysis) return Lifecycle.apply(self, .Reset, active, known);

    for (self.input, self.output, known[0..self.input.len], 0..) |input, output, callers, index| {
        const internal = active[index];

        @memset(input, if (internal and callers) .all else .none);
        @memset(output, if (internal) .all else .none);
    }
}

/// Forgets facts when the caller exclusively owns the summaries.
pub fn clear(self: Self) void {
    if (generated_analysis) return Lifecycle.apply(self, .Clear, &.{}, &.{});
    for (self.input) |values| @memset(values, .none);
    for (self.output) |values| @memset(values, .none);
}

/// Forgets demands when the caller exclusively owns the summaries.
pub fn clearWants(self: Self) void {
    if (generated_analysis) return Lifecycle.apply(self, .ClearWants, &.{}, &.{});
    for (self.inputs) |values| @memset(values, .none);
    for (self.outputs) |values| @memset(values, .none);
}

pub const Updates = struct {
    const Function = @import("function.zig");
    const rows = @import("row_output.zig");

    pub fn contributions(allocator: std.mem.Allocator, summaries: *Summaries, values: []const Function.Contribution) std.mem.Allocator.Error![]const u64 {
        if (values.len == 0) return &.{};

        const entry = @import("generated_uniqueness_replay_contributions");
        const Input = std.meta.Child(entry.Input);
        const source = rows.ContributionRows.init(values);

        const input: Input = .{
            .inputs = @ptrCast(&summaries.input),
            .contributions = &source.view(rows.Target(Input, "contributions")),
        };

        var buffer: [4096]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const result = entry.executeIn(scratch.allocator(), &input) catch |err| return replayError(err);
        const changed = try allocator.dupe(u64, result.changed);

        commit(summaries.input, &.{}, result.updates);

        return changed;
    }
    /// Foreground visits publish while workers may still read these same bytes.
    pub fn commit(inputs: [][]Level, outputs: [][]Level, updates: anytype) void {
        for (updates) |update| {
            const target = if (update.output) outputs else inputs;
            const byte: *u8 = @ptrCast(&target[update.row][update.slot]);

            @atomicStore(u8, byte, update.value, .monotonic);
        }
    }

    fn replayError(err: anyerror) std.mem.Allocator.Error {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        std.debug.panic("summary replay failed: {s}", .{@errorName(err)});
    }
};

pub const Lifecycle = struct {
    const zx = @import("zx");
    const applying = @import("generated_uniqueness_summaries_lifecycle");
    const Input = std.meta.Child(applying.Input);
    const Layout = std.meta.Child(@FieldType(Input, "layout"));
    pub const Mode = @FieldType(Input, "mode");
    pub const Borrowed = struct {
        layout: Layout,
        guarantees: []u8,
        demands: []u8,
        pub fn init(summaries: *const Summaries) Borrowed {
            const storage = summaries.storage.?;

            return .{
                .layout = zx.columns.view(Layout, storage.layout),
                .guarantees = storage.guarantees,
                .demands = storage.demands,
            };
        }
        pub fn input(self: *const Borrowed, mode: Mode, active: []const bool, known: []const bool) Input {
            return .{
                .mode = mode,
                .layout = &self.layout,
                .active = active,
                .known = known,
            };
        }
    };

    pub fn apply(summaries: Summaries, mode: Mode, active: []const bool, known: []const bool) void {
        const state = Borrowed.init(&summaries);
        const input = state.input(mode, active, known);
        var scratch_buf: [4096]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());

        const cells = zx.columns.invoke(applying.executeValue, fallback.allocator(), &input) catch |err| {
            std.debug.panic("summary lifecycle failed: {s}", .{@errorName(err)});
        };

        const target = if (mode == .ClearWants) state.demands else state.guarantees;

        @memcpy(target, cells);
    }
};

pub const Storage = struct {
    const zx = @import("zx");
    const creating = @import("generated_uniqueness_prepare_program");
    const Calls = @import("root.zig").Calls;
    const Prepared = std.meta.Child(creating.Output);
    const Cells = @FieldType(Prepared, "cells");

    pub const Model = struct {
        layout: @FieldType(std.meta.Child(Cells), "layout"),
        guarantees: []u8,
        demands: []u8,
    };
    pub fn prepare(temporary: std.mem.Allocator, summary_memory: std.mem.Allocator, program: *const ir.Program, basis: *const Basis) std.mem.Allocator.Error!struct { calls: Calls, summaries: Self } {
        comptime {
            std.debug.assert(@sizeOf(Level) == @sizeOf(u8));
            std.debug.assert(@alignOf(Level) == @alignOf(u8));
        }

        const Input = std.meta.Child(creating.Input);
        const Bodies = std.meta.Child(@FieldType(Input, "bodies"));

        const input: Input = .{
            .bodies = &.{
                .expressions = zx.columns.slice(@FieldType(Bodies, "expressions"), program.functions.expressions),
                .native_modules = program.functions.native_modules,
                .entry = zx.columns.pointer(@FieldType(Bodies, "entry"), &program.expressions),
                .type_only = program.type_only,
            },
            .shape = &.{
                .counts = basis.slots.counts,
                .input_types = program.functions.input_types,
                .output_types = program.functions.output_types,
            },
        };

        const prepared = creating.executeIn(temporary, &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => std.debug.panic("ownership preparation failed: {s}", .{@errorName(err)}),
        };

        const prepared_layout = prepared.cells.layout;
        const guarantees = try summary_memory.dupe(u8, prepared.cells.guarantees);
        const demands = try summary_memory.dupe(u8, prepared.cells.demands);
        const layout = try summary_memory.create(std.meta.Child(@FieldType(std.meta.Child(Cells), "layout")));

        layout.* = .{
            .input_first = try summary_memory.dupe(u64, prepared_layout.input_first),
            .output_first = try summary_memory.dupe(u64, prepared_layout.output_first),
            .input_count = prepared_layout.input_count,
            .output_count = prepared_layout.output_count,
        };

        const model: Model = .{
            .layout = layout,
            .guarantees = guarantees,
            .demands = demands,
        };

        const input_rows = try sliceRows(summary_memory, layout.input_first, 0, layout.input_count, guarantees);
        const output_rows = try sliceRows(summary_memory, layout.output_first, layout.input_count, layout.output_count, guarantees);
        const input_wants = try sliceRows(summary_memory, layout.input_first, 0, layout.input_count, demands);
        const output_wants = try sliceRows(summary_memory, layout.output_first, layout.input_count, layout.output_count, demands);

        const result = Self{
            .input = input_rows,
            .output = output_rows,
            .inputs = input_wants,
            .outputs = output_wants,
            .held = basis.flow.held,
            .written = basis.flow.written,
            .return_only = basis.return_only,
            .effects = basis.effects,
            .storage = model,
        };

        const topology = prepared.topology;

        Lifecycle.apply(result, .Initialize, topology.active, &.{});

        return .{
            .calls = .{ .active = topology.active, .callees = topology.callees, .recursive = topology.recursive },
            .summaries = result,
        };
    }
    fn sliceRows(allocator: std.mem.Allocator, first: []const u64, base: u64, count: u64, bytes: []u8) std.mem.Allocator.Error![][]Level {
        const result = try allocator.alloc([]Level, first.len);
        const levels: []Level = @ptrCast(bytes);

        for (result, 0..) |*slot, index| {
            const start = first[index];
            const end = if (index + 1 == first.len) count else first[index + 1];

            slot.* = levels[@intCast(base + start)..@intCast(base + end)];
        }

        return result;
    }
};

/// What is known about one list slot of a value: a `headered` buffer came from a growth allocation and carries the
/// header an append consults to extend it in place at its frontier; a `unique` buffer is mutable and no other live
/// value sees it, so its elements may be written in place.
pub const Level = packed struct(u3) {
    headered: bool,
    unique: bool,
    deferred: bool = false,
    const generated = @import("genz_options").generated_analysis;

    pub const none: Level = if (generated) Tables.constant("None") else .{ .headered = false, .unique = false };
    pub const all: Level = if (generated) Tables.constant("All") else .{ .headered = true, .unique = true };
    pub const fresh: Level = if (generated) Tables.constant("Fresh") else .{ .headered = false, .unique = true };

    pub fn join(left: Level, right: Level) Level {
        if (generated) return Tables.join[left.index()][right.index()];

        const headered = left.headered or right.headered;

        return .{ .headered = headered, .unique = left.unique or right.unique, .deferred = !headered and (left.deferred or right.deferred) };
    }
    pub fn meet(left: Level, right: Level) Level {
        if (generated) return Tables.meet[left.index()][right.index()];

        const headered = left.headered and right.headered;

        return .{ .headered = headered, .unique = left.unique and right.unique, .deferred = !headered and (left.deferred or right.deferred or left.headered or right.headered) };
    }

    pub fn lacks(value: Level, want: Level) bool {
        if (generated) return Tables.lacks[value.index()][want.index()];

        return (want.headered and !value.headered and !value.deferred) or (want.unique and !value.unique);
    }

    pub fn materialized(value: Level, want: Level, linear: bool) Level {
        if (generated) return Tables.materialized[value.index()][@intFromBool(want.unique)][@intFromBool(linear)];
        if (want.unique) return .{ .headered = true, .unique = linear };

        return .{ .headered = value.headered, .unique = value.unique, .deferred = true };
    }
    pub fn written(value: Level) Level {
        if (generated) return Tables.written[value.index()];

        return if (value.unique) value else .{ .headered = value.headered, .unique = true };
    }
    fn index(value: Level) u3 {
        return @bitCast(value);
    }
    /// A summary level that background analyses may read while it is stored.
    pub fn load(value: *const Level) Level {
        return @bitCast(@as(u3, @truncate(@atomicLoad(u8, @as(*const u8, @ptrCast(value)), .monotonic))));
    }

    pub fn store(value: *Level, next: Level) void {
        @atomicStore(u8, @as(*u8, @ptrCast(value)), @as(u3, @bitCast(next)), .monotonic);
    }
};

const Tables = struct {
    const generated = @import("generated_uniqueness_level");
    const predicate = @import("generated_uniqueness_level_lacks");
    const Input = @typeInfo(@TypeOf(generated.executeValue)).@"fn".param_types[1].?;
    const Value = @FieldType(Input, "left");
    const states = 1 << @bitSizeOf(Level);
    pub const join = binary("Join");
    pub const meet = binary("Meet");
    pub const lacks = missing();
    pub const materialized = copies();
    pub const written = writes();

    pub fn constant(comptime operation: []const u8) Level {
        return evaluate(operation, @bitCast(@as(u3, 0)), @bitCast(@as(u3, 0)), false);
    }

    fn source(comptime T: type, value: Level) T {
        return .{ .headered = value.headered, .unique = value.unique, .deferred = value.deferred };
    }
    fn evaluate(comptime operation: []const u8, left: Level, right: Level, linear: bool) Level {
        var memory = std.heap.FixedBufferAllocator.init(&.{});
        const input = Input{ .operation = @field(@FieldType(Input, "operation"), operation), .left = source(Value, left), .right = source(Value, right), .linear = linear };
        const value = generated.executeValue(memory.allocator(), input) catch |err| @compileError(@errorName(err));

        return .{ .headered = value.headered, .unique = value.unique, .deferred = value.deferred };
    }
    fn binary(comptime operation: []const u8) [states][states]Level {
        @setEvalBranchQuota(1000000);

        var values: [states][states]Level = undefined;

        for (&values, 0..) |*row, left| for (row, 0..) |*value, right| {
            value.* = evaluate(operation, @bitCast(@as(u3, @intCast(left))), @bitCast(@as(u3, @intCast(right))), false);
        };

        return values;
    }

    fn missing() [states][states]bool {
        @setEvalBranchQuota(1000000);

        var values: [states][states]bool = undefined;

        for (&values, 0..) |*row, left| for (row, 0..) |*value, right| {
            const Raw = std.meta.Child(@FieldType(std.meta.Child(predicate.Input), "left"));
            const a = source(Raw, @bitCast(@as(u3, @intCast(left))));
            const b = source(Raw, @bitCast(@as(u3, @intCast(right))));
            var memory = std.heap.FixedBufferAllocator.init(&.{});
            value.* = predicate.executeIn(memory.allocator(), &.{ .left = &a, .right = &b }) catch |err| @compileError(@errorName(err));
        };

        return values;
    }

    fn copies() [states][2][2]Level {
        @setEvalBranchQuota(1000000);

        var values: [states][2][2]Level = undefined;

        for (&values, 0..) |*row, left| for (row, 0..) |*options, unique| for (options, 0..) |*value, linear| {
            value.* = evaluate("Materialized", @bitCast(@as(u3, @intCast(left))), .{ .headered = false, .unique = unique != 0 }, linear != 0);
        };

        return values;
    }

    fn writes() [states]Level {
        @setEvalBranchQuota(1000000);

        var values: [states]Level = undefined;

        for (&values, 0..) |*value, left| value.* = evaluate("Written", @bitCast(@as(u3, @intCast(left))), @bitCast(@as(u3, 0)), false);

        return values;
    }
};
