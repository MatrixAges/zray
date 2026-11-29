const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Iteration = @import("../iteration_value/root.zig");
const reuse = @import("reuse.zig");
const entry = @import("generated_lower_scope_bindings");
const Error = Lower.Error;
const inline_span_count = 32;
const inline_preparation_words = 4;
const recursive_scratch_bytes = 1024;

fn Store(comptime slot: []const u8) type {
    return std.meta.Child(@FieldType(entry.zx_pending, slot));
}

fn storeSlot(comptime field: []const u8) []const u8 {
    inline for (@typeInfo(entry.zx_pending).@"struct".field_names) |slot| {
        if (@hasField(std.meta.Child(Store(slot)), field)) return slot;
    }

    unreachable;
}

const continuation_slot = storeSlot("attempt");
const launch_slot = storeSlot("task");
const Continuation = @import("../iteration_consumer.zig").Continuation(Store(continuation_slot));
const Launch = @import("../tasks/worker.zig").Launch(Store(launch_slot));

fn ReadStore(comptime slot: []const u8) type {
    return if (std.mem.eql(u8, slot, continuation_slot) or std.mem.eql(u8, slot, launch_slot)) *Store(slot) else void;
}

const Host = struct {
    lowering: *Lower,
    continuation: Continuation = .{},
    launch: Launch = .{},
    store_0: ReadStore("store_0") = undefined,
    store_1: ReadStore("store_1") = undefined,
    store_2: ReadStore("store_2") = undefined,
    pub fn commit(self: *@This(), pending: anytype) Error!void {
        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |slot| {
            if (@field(pending, slot)) |next| {
                if (comptime std.mem.eql(u8, slot, continuation_slot)) {
                    @field(self, slot).* = try self.continuation.commit(self.lowering, next);
                } else if (comptime std.mem.eql(u8, slot, launch_slot)) {
                    @field(self, slot).* = try self.launch.commit(self.lowering, next);
                } else {
                    self.lowering.used[next.id] = true;
                }
            }
        }
    }
};

fn run(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool, aliases: ?*const reuse, comptime iteration_mode: bool) Error!node.ExpressionId {
    const Input = std.meta.Child(entry.Input);
    const Selection = std.meta.Child(@FieldType(Input, "selection"));
    const expressions: *const ir.ExpressionTable = &lowering.program.expressions;
    const stack = lowering.stack_symbols.current();
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), lowering.program.types);

    const selection: Selection = .{
        .symbols = scope.bindings.symbols,
        .values = scope.bindings.values,
        .kinds = zx.columns.slice(@FieldType(Selection, "kinds"), expressions.kinds),
        .types = expressions.types,
        .type_kinds = lowering.program.types.kinds,
        .used = lowering.used,
        .stack_keys = stack.keys.items,
        .stack_buckets = stack.buckets.items,
        .changes = if (aliases) |active| active.state.changes else &.{},
        .iteration = iteration_mode,
    };

    const input: Input = .{
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), expressions),
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(lowering),
        .result = @backingInt(scope.result),
        .layout = layout,
        .selection = &selection,
        .candidates = if (aliases) |active| zx.columns.pointer(std.meta.Child(@FieldType(Input, "candidates")), active.state.candidates) else null,
        .variables = if (aliases) |active| active.variables else &.{},
        .types = &types,
        .names = lowering.names,
        .symbol_types = lowering.program.symbols.types,
        .loop_fields = if (lowering.loop_fields) |fields| &.{
            .symbols = fields.symbols,
            .layout = @backingInt(fields.layout),
        } else null,
    };

    var host: Host = .{ .lowering = lowering };
    var state: Store(continuation_slot) = &host.continuation.state;
    var launch: Store(launch_slot) = &host.launch.state;

    @field(host, continuation_slot) = &state;
    @field(host, launch_slot) = &launch;

    const output = entry.executeIn(temporary, &input, &host) catch |err| return @import("../construction/publication.zig").failure(err);

    return @fromBackingInt(output);
}

pub fn regular(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool, aliases: ?*const reuse) Error!node.ExpressionId {
    var inline_spans: [inline_span_count + inline_preparation_words]u64 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(std.mem.sliceAsBytes(&inline_spans), temporary);

    return run(lowering, memory.allocator(), scope, layout, aliases, false);
}

pub fn iteration(self: *Iteration, scope: ir.ScopeRow) Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("../iteration_value/scope_seed.zig").lower(self, scope);

    const lowering = self.lowering;
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [recursive_scratch_bytes]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = memory.allocator();
    const before = self.symbols.checkpoint();

    try locals(self, temporary, scope.bindings.symbols);

    defer self.symbols.restore(before);

    return run(self.lowering, temporary, scope, false, null, true);
}

fn locals(self: *Iteration, temporary: std.mem.Allocator, symbols: []const ?u32) Error!void {
    if (symbols.len == 0) return;

    const locals_entry = @import("generated_iteration_scope_locals");
    const Input = std.meta.Child(locals_entry.Input);
    const lowering = self.lowering;
    const index = self.symbols.view(std.meta.Child(@FieldType(Input, "index")));

    const input: Input = .{
        .symbols = symbols,
        .symbol_types = lowering.program.symbols.types,
        .type_kinds = lowering.program.types.kinds,
        .layouts = zx.columns.slice(@FieldType(Input, "layouts"), lowering.layout_types),
        .inline_lists = self.inline_lists,
        .index = &index,
    };

    const keys = locals_entry.executeIn(temporary, &input) catch |err| return @import("../construction/publication.zig").failure(err);

    comptime std.debug.assert(@typeInfo(ir.SymbolId).@"enum".tag_type == u32);

    const entered = @as([*]const ir.SymbolId, @ptrCast(keys.ptr))[0..keys.len];

    return self.symbols.addMany(lowering.allocator, entered);
}
