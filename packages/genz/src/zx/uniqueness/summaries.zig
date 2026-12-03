const Summaries = @This();
const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const Basis = @import("basis.zig");
const Kind = @import("memo.zig").Kind;
const Revisions = @import("work.zig").Round.Revisions;
const Self = @This();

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
storage: ?Storage.Model = null,
pub fn independent(basis: *const Basis) Self {
    return .{ .held = basis.flow.held, .written = basis.flow.written, .return_only = basis.return_only, .effects = basis.effects };
}

pub fn reviseGuarantees(self: *const Self, comptime kind: Kind, state: *Revisions, other: []const u8) ?usize {
    const current = self.storage.?.guarantees;

    if (std.mem.eql(u8, current, other)) return null;

    state.epoch += 1;
    var offset: usize = 0;
    const revisions = if (kind == .settled) .{ state.inputs, state.outputs } else .{ state.outputs, state.inputs };

    inline for (.{ self.input, self.output }, revisions) |rows, stamps| {
        for (rows, stamps[0..rows.len]) |row, *stamp| {
            const end = offset + row.len;

            if (!std.mem.eql(u8, current[offset..end], other[offset..end])) stamp.* = state.epoch;

            offset = end;
        }
    }

    return state.epoch;
}

pub const Updates = struct {
    /// Foreground visits publish while workers may still read these same bytes.
    pub fn commit(inputs: [][]Level, outputs: [][]Level, updates: anytype, revisions: ?*Revisions) void {
        var changed = false;

        for (updates) |update| {
            const target = if (update.output) outputs else inputs;
            const cell = &target[update.row][update.slot];

            if (cell.load() == update.value) continue;

            cell.store(@bitCast(update.value));

            if (revisions) |state| {
                const rows = if (update.output) state.outputs else state.inputs;

                if (!changed) state.epoch += 1;

                rows[update.row] = state.epoch;
                changed = true;
            }
        }
    }
};

pub const Storage = struct {
    const creating = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessPrepareProgram", "uniqueness_prepare_program");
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
pub const Level = packed struct(u8) {
    headered: bool,
    unique: bool,
    deferred: bool = false,
    padding: u5 = 0,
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
    pub fn load(value: *const Level) u8 {
        return @atomicLoad(u8, @as(*const u8, @ptrCast(value)), .monotonic);
    }

    pub fn store(value: *Level, next: Level) void {
        @atomicStore(u8, @as(*u8, @ptrCast(value)), @bitCast(next), .release);
    }
};
