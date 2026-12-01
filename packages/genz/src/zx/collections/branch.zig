const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const Lower = @import("../lower.zig");
const Error = Lower.Error;
const entry = @import("generated_run_list_update");
const Self = @This();
const collection = @import("generated_run_collection_operation");
pub const View = std.meta.Child(@FieldType(collection.zx_pending, "store_0"));
const State = std.meta.Child(View);

lowering: *Lower,

state: State = .{ .construct = null, .result = 0, .parts = &.{}, .last = 0 },

pub fn lowerUpdate(self: *Lower, id: ir.ExprId) Error!node.ExpressionId {
    const Input = std.meta.Child(entry.Input);
    const Ast = std.meta.Child(@FieldType(Input, "ast"));
    const Elements = std.meta.Child(@FieldType(Ast, "elements"));
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    const Buffer = std.meta.Child(@FieldType(Input, "buffer"));
    const cache = self.cache.view(std.meta.Child(@FieldType(Buffer, "cache")));

    defer scratch.deinit();

    var element_types: std.meta.Child(@FieldType(Elements, "types")) = undefined;
    const elements = @import("../state_value/element_emission.zig").borrowSource(Elements, self, &element_types);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .ast = &.{
            .lower = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .elements = &elements,
        },
        .buffer = &.{
            .table = zx.columns.pointer(@FieldType(Buffer, "table"), @as(*const ir.ExpressionTable, &self.program.expressions)),
            .cache = &cache,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
            .store_backed = self.placement.store_backed,
            .deferred_lists = self.deferred_lists,
            .iteration = self.iteration_value != null or self.loop_fields != null,
        },
        .id = @backingInt(id),
        .flags = std.mem.sliceAsBytes(self.plan.flags),
        .may_grow = self.may_grow,
        .shared = self.shared_types,
    };

    var state: entry.State = .{ .arena = &scratch };

    defer state.deinit();
    state.initialize() catch |err| return @import("../construction/publication.zig").failure(err);

    var request = state.request();

    defer request.deinit();

    return @fromBackingInt(request.execute(&input) catch |err| return @import("../construction/publication.zig").failure(err));
}

pub fn runCollectionWork(self: *Self, view: *View, pending: ?View) Lower.Error!void {
    const next = pending orelse return;

    const construct = next.construct orelse {
        view.* = next;

        return;
    };

    self.state = next.*;

    self.state.result = @backingInt(try self.lowering.constructWithLayout(
        @fromBackingInt(construct.type_id),
        @fromBackingInt(construct.value),
        @fromBackingInt(construct.layout),
    ));

    view.* = &self.state;
}
