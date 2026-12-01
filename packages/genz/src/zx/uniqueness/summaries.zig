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
    for (self.input, self.output, known[0..self.input.len], 0..) |input, output, callers, index| {
        const internal = active[index];

        @memset(input, if (internal and callers) .all else .none);
        @memset(output, if (internal) .all else .none);
    }
}

/// Forgets facts when the caller exclusively owns the summaries.
pub fn clear(self: Self) void {
    for (self.input) |values| @memset(values, .none);
    for (self.output) |values| @memset(values, .none);
}

pub const Updates = struct {
    /// Foreground visits publish while workers may still read these same bytes.
    pub fn commit(inputs: [][]Level, outputs: [][]Level, updates: anytype) void {
        for (updates) |update| {
            const target = if (update.output) outputs else inputs;
            const byte: *u8 = @ptrCast(&target[update.row][update.slot]);

            @atomicStore(u8, byte, update.value, .monotonic);
        }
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
    pub const Request = struct {
        program: *const ir.Program,
        basis: *const Basis,
        return_allocations: []const bool,
        persistent: bool,
        trace_exports: ?[]const ir.FunctionId,
    };
    pub fn prepare(temporary: std.mem.Allocator, request: Request) std.mem.Allocator.Error!struct { calls: Calls, summaries: Self, keys: @FieldType(Prepared, "keys") } {
        const program = request.program;
        const basis = request.basis;

        comptime {
            std.debug.assert(@sizeOf(Level) == @sizeOf(u8));
            std.debug.assert(@alignOf(Level) == @alignOf(u8));
        }

        const Input = std.meta.Child(creating.Input);
        const Bodies = std.meta.Child(@FieldType(Input, "bodies"));
        const Identity = std.meta.Child(std.meta.Child(@FieldType(Input, "identity")));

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
            .identity = if (request.persistent) &Identity{
                .types = &basis.types,
                .input_types = program.functions.input_types,
                .output_types = program.functions.output_types,
                .native_modules = program.functions.native_modules,
                .held = @ptrCast(basis.flow.held),
                .written = @ptrCast(basis.flow.written),
                .return_only = std.mem.sliceAsBytes(basis.return_only),
                .return_allocations = std.mem.sliceAsBytes(request.return_allocations),
            } else null,
            .trace_exports = if (request.trace_exports) |ids| std.mem.sliceAsBytes(ids) else null,
        };

        const prepared = creating.executeIn(temporary, &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => std.debug.panic("ownership preparation failed: {s}", .{@errorName(err)}),
        };

        const model: Model = .{
            .layout = prepared.cells.layout,
            .guarantees = @constCast(prepared.cells.guarantees),
            .demands = @constCast(prepared.cells.demands),
        };

        // Preparation owns the allocated cells and their descriptors until the analysis ends.
        const result = Self{
            .input = adoptRows(prepared.rows.input),
            .output = adoptRows(prepared.rows.output),
            .inputs = adoptRows(prepared.rows.inputs),
            .outputs = adoptRows(prepared.rows.outputs),
            .held = basis.flow.held,
            .written = basis.flow.written,
            .return_only = basis.return_only,
            .effects = basis.effects,
            .storage = model,
            .return_allocations = request.return_allocations,
        };

        const topology = prepared.topology;

        return .{
            .calls = .{ .active = topology.active, .callees = topology.callees, .recursive = topology.recursive },
            .summaries = result,
            .keys = prepared.keys,
        };
    }
    fn adoptRows(rows: []const []const u8) [][]Level {
        return @ptrCast(@constCast(rows));
    }
};

/// What is known about one list slot of a value: a `headered` buffer came from a growth allocation and carries the
/// header an append consults to extend it in place at its frontier; a `unique` buffer is mutable and no other live
/// value sees it, so its elements may be written in place.
pub const Level = packed struct(u3) {
    headered: bool,
    unique: bool,
    deferred: bool = false,
    pub const none: Level = .{ .headered = false, .unique = false };
    pub const all: Level = .{ .headered = true, .unique = true };
    pub const fresh: Level = .{ .headered = false, .unique = true };

    pub fn join(left: Level, right: Level) Level {
        const headered = left.headered or right.headered;

        return .{ .headered = headered, .unique = left.unique or right.unique, .deferred = !headered and (left.deferred or right.deferred) };
    }
    pub fn meet(left: Level, right: Level) Level {
        const headered = left.headered and right.headered;

        return .{ .headered = headered, .unique = left.unique and right.unique, .deferred = !headered and (left.deferred or right.deferred or left.headered or right.headered) };
    }

    pub fn lacks(value: Level, want: Level) bool {
        return (want.headered and !value.headered and !value.deferred) or (want.unique and !value.unique);
    }

    pub fn materialized(value: Level, want: Level, linear: bool) Level {
        if (want.unique) return .{ .headered = true, .unique = linear };

        return .{ .headered = value.headered, .unique = value.unique, .deferred = true };
    }
    pub fn written(value: Level) Level {
        return if (value.unique) value else .{ .headered = value.headered, .unique = true };
    }

    pub fn store(value: *Level, next: Level) void {
        @atomicStore(u8, @as(*u8, @ptrCast(value)), @as(u3, @bitCast(next)), .monotonic);
    }
};
