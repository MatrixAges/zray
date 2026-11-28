const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const expression = @import("../expression.zig");
const Layout = @import("layout.zig");
pub const Value = union(enum) { program: zx.ir.Program, diagnostic: expression.Diagnostic };

pub const Options = struct {
    owner: []const u8,
    layout: Layout,
    first: u32,
    field_types: []const zx.ir.TypeId,
    types: *zx.ir.TypeStorage,
    native_modules: zx.ir.NativeModuleTable,
    aliases: frontend.expressions.BindingColumns,
};

pub fn compile(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Value {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    var state = State.init(allocator, backing, scratch.allocator(), &options);

    defer state.deinit();

    if (comptime @import("rx_options").generated_graph) return run(&state);

    return @import("initializer/seed.zig").run(&state);
}

const Declarations = @import("../project/declarations.zig");
const State = @import("initializer/state.zig");
const entry = @import("generated_rx_compile_store_initializer");
const Request = std.meta.Child(entry.Input);
const Error = std.mem.Allocator.Error;
const StoreState = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

const Frame = struct {
    state: *State,
    store_0: *StoreState,
    snapshot: *std.meta.Child(StoreState),
    pub fn commit(frame: *Frame, pending: anytype) zx.Error!void {
        const effect = pending.store_0 orelse return;
        const state = frame.state;

        switch (effect.step) {
            .Prepare => try state.prepare(@intCast(effect.index.?), false),
            .Evaluate => {
                try state.openField(@intCast(effect.index.?), Declarations.attribute(effect.name.?), Declarations.attribute(effect.value.?));

                frame.snapshot.* = effect.*;
                frame.snapshot.valid = try state.compileField();
                frame.store_0.* = frame.snapshot;
            },
            .Record => try state.recordField(@intCast(effect.index.?), false),
            .Link => {
                frame.snapshot.* = effect.*;
                frame.snapshot.valid = try state.linkField(@intCast(effect.index.?));
                frame.store_0.* = frame.snapshot;
            },
            .Release => state.releaseField(),
            .Resolve => {
                try state.resolveType();

                frame.snapshot.* = effect.*;
                frame.snapshot.source = state.names;
                frame.snapshot.canonical = state.table.?.get(state.output).object.names;
                frame.store_0.* = frame.snapshot;
            },
            .InvalidLink => return state.invalidLink(),
            .Finish => try state.finishObject(effect.positions.?),
            .AnalyzeOwnership => try state.analyzeOwnership(),
            .Verify => try state.verifyProgram(),
        }
    }
};

fn run(state: *State) Error!Value {
    const options = state.options;
    const Fields = std.meta.Child(@FieldType(Request, "fields"));
    const FieldLayout = std.meta.Child(@FieldType(Fields, "layout"));

    var snapshot: std.meta.Child(StoreState) = .{
        .step = .Prepare,
        .index = null,
        .name = null,
        .value = null,
        .positions = null,
        .valid = false,
        .source = &.{},
        .canonical = &.{},
    };

    var store: StoreState = &snapshot;
    var frame: Frame = .{ .state = state, .store_0 = &store, .snapshot = &snapshot };

    const input: Request = .{
        .layout = &.{ .offsets = options.layout.offsets, .next = options.layout.next },
        .fields = &.{
            .pointers = std.mem.sliceAsBytes(options.layout.fields),
            .width = @sizeOf(*const rx.ast.Node),
            .layout = &comptime rx.astLayout(FieldLayout),
        },
        .first = options.first,
    };

    var buffer: [4096]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, state.temporary);

    entry.executeIn(scratch.allocator(), &input, &frame) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        error.InvalidSource => return .{ .diagnostic = try state.report() },
        else => unreachable,
    };

    return if (state.diagnostic) |issue| .{ .diagnostic = issue } else .{ .program = state.program };
}
