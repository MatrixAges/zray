const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const analysis = @import("../iteration_layout.zig");
const generated = @import("genz_options").generated_analysis;
const Self = @This();

pub const Statements = if (generated)
    @import("../../node/blocks.zig").Sequence

else
    std.ArrayList(node.Statement);

pub const Resources = struct {
    context: *Self,
    previous: ?*const Resources,
    pub fn push(entry: *Resources, context: *Self) void {
        const lower = context.lowering;

        entry.* = .{ .context = context, .previous = lower.iteration_resources };
        lower.iteration_resources = entry;
    }
    pub fn pop(entry: *const Resources) void {
        entry.context.lowering.iteration_resources = entry.previous;
    }
};

lowering: *Lower,
declarations: *Statements,

inline_lists: bool = false,
types: @import("../expression_map.zig").Map(ir.TypeId) = .empty,
symbols: @import("../members.zig") = .empty,
cache: @import("../expression_map.zig").Map(ir.ExprId) = .empty,
reads: @import("../expression_map.zig").ReadCounter = .empty,
transfers: TransferHistory = .empty,
argument: ?struct { id: ir.ExprId, value: node.ExpressionId } = null,

active_body: ?*Statements = null,
argument_binding: ?@import("../expression_map.zig").Map(ir.ExprId).Binding = null,
pub fn represented(self: *const Self, id: ir.TypeId) bool {
    return analysis.represented(self.lowering, id) or self.buffered(id);
}

pub fn buffered(self: *const Self, id: ir.TypeId) bool {
    return self.inline_lists and self.lowering.program.typeOf(id) == .list;
}

pub fn bufferedPath(self: *const Self, id: ir.TypeId, path: []const u32) bool {
    var current = id;

    for (path) |step| {
        while (self.lowering.program.typeOf(current) == .optional) current = self.lowering.program.typeOf(current).optional;

        current = switch (self.lowering.program.typeOf(current)) {
            .object => |fields| fields.at(step).type_id,
            .tuple => |items| items.at(step),
            else => return false,
        };
    }

    return self.buffered(current);
}

pub const Evaluation = struct {
    const zx = @import("zx");
    const aggregate = @import("../aggregate.zig");
    const Probe = @import("../expression_map.zig").Probe;

    pub fn lower(self: *Self, id: ir.ExprId, probe: Probe) Lower.Error!node.ExpressionId {
        return @import("../expressions/evaluate.zig").iteration(self, id, select(self, id, probe));
    }

    const entry = @import("generated_iteration_evaluation");
    const Plan = @typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload;

    fn select(self: *const Self, id: ir.ExprId, probe: Probe) Plan {
        const Input = std.meta.Child(entry.Input);
        const lowering = self.lowering;
        const program: *const ir.Program = &lowering.program;
        const expressions = zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), &program.expressions);
        const Cache = std.meta.Child(@FieldType(Input, "cache"));
        const cache = self.cache.view(Cache);
        const regular = lowering.cache.view(std.meta.Child(@FieldType(Input, "regular")));
        const symbols = self.symbols.view(std.meta.Child(@FieldType(Input, "symbols")));
        const checked = probe.view(std.meta.Child(@FieldType(Input, "probe")));

        const input: Input = .{
            .expressions = &expressions,
            .type_kinds = program.types.kinds,
            .layouts = zx.columns.slice(@FieldType(Input, "layouts"), lowering.layout_types),
            .inline_lists = self.inline_lists,
            .cache = &cache,
            .regular = &regular,
            .probe = &checked,
            .symbols = &symbols,
            .value_functions = lowering.value_functions,
            .argument = if (self.argument) |argument| @backingInt(argument.id) else null,
            .id = @backingInt(id),
        };

        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return zx.columns.invoke(entry.executeValue, empty.allocator(), &input) catch unreachable;
    }
    pub fn unpack(self: *Self, id: ir.ExprId, input: node.ExpressionId) Lower.Error!node.ExpressionId {
        const lowering = self.lowering;
        var body: Statements = if (generated) lowering.builder.statementSequence(lowering.workspace) else .empty;

        defer if (generated) body.deinit();

        const value = try aggregate.bind(lowering, &body, input);
        const type_id: ir.TypeId = @fromBackingInt(lowering.program.expressions.types[@backingInt(id)]);

        return aggregate.finish(lowering, &body, try @import("conversion.zig").convert(self, type_id, value, false));
    }
};

pub const Literals = struct {
    const entry = @import("generated_iteration_literals");

    pub fn lowerList(context: *Self, id: ir.TypeId, items: []const ir.ExprId) Lower.Error!node.ExpressionId {
        const self = context.lowering;
        const element = try @import("types.zig").get(context, self.program.typeOf(id).list);

        return emit(context, id, .List, null, @backingInt(element), items, null, &.{});
    }
    pub fn lowerAggregate(context: *Self, id: ir.ExprId) Lower.Error!node.ExpressionId {
        const self = context.lowering;
        const expression = self.program.expression(id);
        const layout = try @import("types.zig").get(context, expression.type_id);

        if (expression.value == .tuple) {
            return emit(context, expression.type_id, .Tuple, @backingInt(layout), 0, expression.value.tuple, null, &.{});
        }

        const object = expression.value.object;
        var arena = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [1024]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        defer arena.deinit();

        const saved = try context.cache.snapshot(scratch.allocator(), object.evaluation);

        defer context.cache.restore(self.allocator, object.evaluation, saved);

        const fields = object.fields.values[0..object.fields.len];

        return emit(context, expression.type_id, .Object, @backingInt(layout), 0, object.evaluation, fields, object.fields.indices);
    }

    const Input = std.meta.Child(entry.Input);
    const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

    const Publisher = struct {
        lowering: *Lower,
        store_0: *Store,
        observation: @import("../expression_map.zig").Observation(Store) = .{},
        pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
            const operand = pending.store_0 orelse return;

            self.store_0.* = try self.observation.commit(self.lowering, operand);
        }
    };
    fn emit(context: *Self, id: ir.TypeId, mode: @FieldType(Input, "mode"), layout: ?u32, element: u32, operands: []const ir.ExprId, fields: ?[]const u32, indices: []const u32) Lower.Error!node.ExpressionId {
        const self = context.lowering;
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const input: Input = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .mode = mode,
            .types = &types,
            .type_id = @backingInt(id),
            .layout = layout,
            .element = element,
            .operands = @ptrCast(operands),
            .fields = fields,
            .field_indices = indices,
        };

        var arena = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        defer arena.deinit();

        var state: Store = undefined;
        var publisher: Publisher = .{ .lowering = self, .store_0 = &state };
        state = &publisher.observation.state;
        const result = entry.executeIn(scratch.allocator(), &input, &publisher) catch |err| return @import("../construction/publication.zig").failure(err);

        return @fromBackingInt(result);
    }
};

const TransferHistory = struct {
    const zx = @import("zx");
    const writing = @import("generated_transfer_append");
    const State = if (generated) @typeInfo(@typeInfo(@TypeOf(writing.executeState)).@"fn".return_type.?).error_union.payload else std.ArrayList(Record);
    const History = @This();
    pub const Record = struct { type_id: ir.TypeId, owner: node.ExpressionId, value: node.ExpressionId, ready: node.ExpressionId };

    state: State = if (generated) .{
        .types = .{ .items = &.{}, .storage = .plain },
        .owners = .{ .items = &.{}, .storage = .plain },
        .values = .{ .items = &.{}, .storage = .plain },
        .ready = .{ .items = &.{}, .storage = .plain },
    } else .empty,
    pub const empty: History = .{};

    pub fn append(self: *History, allocator: std.mem.Allocator, record: Record) std.mem.Allocator.Error!void {
        return self.state.append(allocator, record);
    }
    pub fn retain(self: *History, allocator: std.mem.Allocator, type_id: u32, owner: u32, value: u32, ready: u32) std.mem.Allocator.Error!void {
        const Input = @typeInfo(@TypeOf(writing.executeState)).@"fn".param_types[1].?;
        const Target = std.meta.Child(@FieldType(Input, "record"));

        const record: Target = .{
            .type_id = type_id,
            .owner = owner,
            .value = value,
            .ready = ready,
        };

        self.state = writing.executeState(allocator, .{
            .state = self.state,
            .record = &record,
        }) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };
    }

    pub fn view(self: *const History, comptime Target: type) Target {
        return .{ .types = self.state.types.items, .owners = self.state.owners.items, .values = self.state.values.items, .ready = self.state.ready.items };
    }

    pub fn len(self: *const History) usize {
        return if (generated) self.state.types.items.len else self.state.items.len;
    }

    pub fn at(self: *const History, index: usize) Record {
        return self.state.items[index];
    }
    pub fn iterator(self: *const History) Iterator {
        return .{ .owner = self };
    }
    pub const Iterator = struct {
        owner: *const History,
        index: usize = 0,
        pub fn next(self: *@This()) ?Record {
            if (self.index == self.owner.len()) return null;

            const value = self.owner.at(self.index);

            self.index += 1;

            return value;
        }
    };
};
