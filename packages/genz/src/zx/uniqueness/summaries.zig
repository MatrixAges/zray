const Summaries = @This();
const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const Basis = @import("basis.zig");
const Self = @This();

/// Per function: what every caller guarantees about each input list slot, what every return guarantees about each
/// output list slot, which input slots the output can hold, and which input slots the function may write in place.
/// `inputs` and `outputs` hold the properties some update downstream of each slot wants, so a growth copy pays off.
input: [][]Level = &.{},
output: [][]Level = &.{},
inputs: [][]Level = &.{},
outputs: [][]Level = &.{},
held: []const []const bool,
text_held: []const []const bool,
written: []const []const bool,
read: []const []const bool,
out_held: []const []const u32,
return_only: []const bool,
return_allocations: []const bool = &.{},
effects: Basis.Effects,
storage: ?Storage.Model = null,
pub fn independent(basis: *const Basis) Self {
    return .{ .held = basis.flow.held, .text_held = basis.flow.text_held, .written = basis.flow.written, .read = basis.flow.read, .out_held = basis.flow.out_held, .return_only = basis.return_only, .effects = basis.effects };
}

pub const Updates = struct {
    /// Foreground visits publish while workers may still read these same bytes.
    pub fn commit(inputs: [][]Level, outputs: [][]Level, updates: anytype) void {
        for (updates) |update| {
            const target = if (update.output) outputs else inputs;
            const cell = &target[update.row][update.slot];

            if (cell.load() == update.value) continue;

            cell.store(@bitCast(update.value));
        }
    }
};

pub const Storage = struct {
    const creating = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessPrepareProgram", "uniqueness_prepare_program");
    const Calls = @import("root.zig").Calls;
    const Prepared = zx.facade.DerefOne(creating.Output);
    const Cells = @FieldType(Prepared, "cells");

    pub const Model = struct {
        layout: @FieldType(zx.facade.DerefOne(Cells), "layout"),
        guarantees: []u8,
        demands: []u8,
    };
    pub const Request = struct {
        program: *const ir.Program,
        basis: *const Basis,
        return_allocations: []const bool,
        persistent: bool,
        roots: []const ir.FunctionId,
        trace_exports: ?[]const ir.FunctionId,
    };
    pub fn prepare(temporary: std.mem.Allocator, request: Request) @import("root.zig").Error!struct { calls: Calls, summaries: Self, keys: @FieldType(Prepared, "keys") } {
        const program = request.program;
        const basis = request.basis;

        comptime {
            std.debug.assert(@sizeOf(Level) == @sizeOf(u8));
            std.debug.assert(@alignOf(Level) == @alignOf(u8));
        }

        const Input = zx.facade.DerefOne(creating.Input);
        const Bodies = zx.facade.DerefField(Input, "bodies");
        const Shape = zx.facade.DerefField(Input, "shape");
        const Identity = zx.facade.DerefOptionalField(Input, "identity");
        const root_ids = try temporary.alloc(u32, request.roots.len);

        for (request.roots, root_ids) |id, *dst| dst.* = @backingInt(id);

        const bodies_val: Bodies = .{
            .expressions = zx.columns.slice(@FieldType(Bodies, "expressions"), program.functions.expressions),
            .externals = program.functions.externals,
            .entry = zx.columns.pointer(@FieldType(Bodies, "entry"), &program.expressions),
            .roots = root_ids,
            .type_only = program.type_only,
        };

        const shape_val: Shape = .{
            .counts = basis.slots.counts,
            .input_types = program.functions.input_types,
            .output_types = program.functions.output_types,
        };

        const identity_val: Identity = if (request.persistent) .{
            .types = &basis.types,
            .input_types = program.functions.input_types,
            .output_types = program.functions.output_types,
            .externals = program.functions.externals,
            .held = @ptrCast(basis.flow.held),
            .written = @ptrCast(basis.flow.written),
            .read = @ptrCast(basis.flow.read),
            .return_only = std.mem.sliceAsBytes(basis.return_only),
            .return_allocations = std.mem.sliceAsBytes(request.return_allocations),
        } else undefined;

        const input: Input = .{
            .bodies = zx.facade.ref(@FieldType(Input, "bodies"), &bodies_val),
            .shape = zx.facade.ref(@FieldType(Input, "shape"), &shape_val),
            .identity = if (request.persistent) zx.facade.ref(@FieldType(Input, "identity"), &identity_val) else null,
            .trace_exports = if (request.trace_exports) |ids| std.mem.sliceAsBytes(ids) else null,
        };

        const prepared = creating.executeCanonical(temporary, input) catch |err| switch (err) {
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
            .text_held = basis.flow.text_held,
            .written = basis.flow.written,
            .read = basis.flow.read,
            .out_held = basis.flow.out_held,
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

    pub fn load(value: *const Level) u8 {
        return @atomicLoad(u8, @as(*const u8, @ptrCast(value)), .monotonic);
    }

    pub fn store(value: *Level, next: Level) void {
        @atomicStore(u8, @as(*u8, @ptrCast(value)), @bitCast(next), .release);
    }
};
