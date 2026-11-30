const publication = @import("../construction/publication.zig");
const std = @import("std");
const ir = @import("zx").ir;
const Lower = @import("../lower.zig");
const Context = @import("root.zig");
const zx = @import("zx");
const application = @import("generated_apply_iteration_result");
const seed = @import("result_seed.zig");
pub const eligible = @import("result_seed.zig").eligible;
pub const candidate = @import("result_seed.zig").candidate;
pub const lower = seed.lower;
pub const buffered = seed.buffered;

pub fn applyProjection(lowering: *Lower, request: anytype) Lower.Error!u32 {
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered_allocator = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = buffered_allocator.allocator();
    const context = if (request.buffered) lowering.iteration_resources.?.context else null;
    const previous_body = if (context) |owner| owner.active_body else null;

    if (request.buffered and request.row == null) {
        std.debug.assert(context.?.inline_lists);

        context.?.active_body = context.?.declarations;
    }

    defer if (context) |owner| {
        owner.active_body = previous_body;
    };

    const Input = std.meta.Child(application.Input);
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), lowering.program.types);
    const cached = lowering.cache.view(std.meta.Child(@FieldType(Input, "cached")));
    const ast_writer = publication.Writer.init(lowering);
    const writer = ast_writer.bind();

    const input: Input = .{
        .lower = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .types = &types,
        .cached = &cached,
        .row = request.row,
        .table = zx.columns.pointer(@FieldType(Input, "table"), @as(*const ir.ExpressionTable, &lowering.program.expressions)),
        .selected = lowering.state_plan.selected,
        .queries = zx.columns.slice(@FieldType(Input, "queries"), lowering.state_plan.queries),
        .element_storage = lowering.state_plan.element_storage,
        .active = lowering.state_active,
        .inline_lists = if (context) |owner| owner.inline_lists else false,
        .consumer = zx.columns.pointer(@FieldType(Input, "consumer"), request.consumer),
        .state = request.state,
        .buffered = request.buffered,
    };

    var publisher: ResultPublisher = .{ .lowering = lowering, .context = context };
    var stored: HistoryStore = &publisher.history;

    @field(publisher, history_slot) = &stored;
    defer lowering.cache.removeKeys(publisher.projections);

    return application.executeIn(temporary, &input, &publisher) catch |err| return publication.failure(err);
}

const history_slot = historySlot();
const HistoryStore = std.meta.Child(@FieldType(application.zx_pending, history_slot));

fn historySlot() []const u8 {
    inline for (@typeInfo(application.zx_pending).@"struct".field_names) |slot| {
        const State = std.meta.Child(std.meta.Child(@FieldType(application.zx_pending, slot)));

        if (@hasField(State, "transfer")) return slot;
    }

    unreachable;
}

const ResultPublisher = struct {
    lowering: *Lower,
    context: ?*Context,
    history: std.meta.Child(HistoryStore) = std.mem.zeroInit(std.meta.Child(HistoryStore), .{}),
    projections: []const u32 = &.{},
    store_0: if (std.mem.eql(u8, history_slot, "store_0")) *HistoryStore else void = undefined,
    store_1: if (std.mem.eql(u8, history_slot, "store_1")) *HistoryStore else void = undefined,
    pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |slot| {
            if (@field(pending, slot)) |next| {
                if (comptime std.mem.eql(u8, slot, history_slot)) {
                    if (next.projections) |ids| {
                        self.projections = ids;

                        return;
                    }

                    const context = self.context.?;

                    if (next.transfer) |transfer| {
                        try context.active_body.?.append(publication.unpackSpan(transfer.span));
                        try context.transfers.retain(self.lowering.allocator, transfer.type_id, transfer.owner, transfer.value, transfer.ready);

                        self.lowering.serial = @intCast(transfer.serial);
                        self.lowering.uses_allocator = self.lowering.uses_allocator or transfer.uses_allocator;
                    }

                    self.history = context.transfers.view(@TypeOf(self.history));

                    @field(self, slot).* = &self.history;
                } else {
                    try self.lowering.cache.put(self.lowering.allocator, @fromBackingInt(next.id), @fromBackingInt(next.value));
                }
            }
        }
    }
};
