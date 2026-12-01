const std = @import("std");
const publication = @import("construction/publication.zig");
const AstWriterStorage = publication.Writer;
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const operands = Operands;
const Object = @FieldType(@FieldType(ir.ExpressionRow, "value"), "object");

pub fn object(self: *Lower, id: ir.ExprId, value: Object) Lower.Error!node.ExpressionId {
    return objectMode(self, id, value, false);
}

pub fn objectValue(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return objectMode(self, id, self.program.expression(id).value.object, true);
}

fn objectMode(self: *Lower, id: ir.ExprId, value: Object, layout: bool) Lower.Error!node.ExpressionId {
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: @TypeOf(self.cache).SnapshotBuffer = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = memory.allocator();
    const saved = try self.cache.snapshot(temporary, value.evaluation);

    defer self.cache.restore(self.allocator, value.evaluation, saved);

    if (operands.generated) return lowerGeneratedObject(self, temporary, id, value, layout);

    var body: std.ArrayList(node.Statement) = .empty;
    const length = value.evaluation.len;
    const counts = try temporary.alloc(u64, length);
    const references = try temporary.alloc(node.ExpressionId, length);

    for (value.evaluation, counts, references) |item, *count, *reference| {
        const name = try self.fresh("operand");
        const expression = try self.expr(item);

        try body.append(self.allocator, .{ .constant = .{ .name = name, .value = expression } });

        reference.* = try self.builder.identifier(name);
        count.* = self.cache_reads[@backingInt(item)];

        try self.cache.put(self.allocator, item, reference.*);
    }

    const observation: operands.Observation = .{
        .evaluation = value.evaluation,
        .prior = counts,
        .references = references,
    };

    const update = @import("object_update/seed.zig");
    const updated = if (update.matchEvaluated(self, id)) |change| try update.lower(self, change, &body) else null;
    const type_id = self.program.expression(id).type_id;
    const selected = self.state_plan.selected[@backingInt(type_id)];

    if (updated) |result| {
        try operands.retire(self, &body, observation);

        return finish(self, &body, if (!layout and !selected) try self.construct(type_id, result) else result);
    }

    const projection = if (self.loop_fields) |context| (if (context.expression(id)) context else null) else null;
    const convert = self.state_active and !selected;
    const field_names = self.program.typeOf(type_id).object.names;
    const fields = try self.allocator.alloc(node.Field, value.fields.len);

    for (0..value.fields.len) |index| {
        const field = value.fields.at(index);
        const expression = try self.expr(field.value);
        const seed = if (projection) |context| (if (context.borrowed[field.index]) context.seed else null) else null;

        const represented = if (seed) |borrowed|
            try borrowedField(self, expression, borrowed, field_names[field.index])

        else if (convert)
            try @import("state_value/conversion.zig").convert(self, &body, self.program.expression(field.value).type_id, try bind(self, &body, expression), .pointer)
        else
            expression;

        fields[index] = .{ .name = field_names[field.index], .value = represented };
    }

    try operands.retire(self, &body, observation);

    const object_type = if (projection) |context| context.layout else try self.layoutExpr(type_id);
    const result = try self.builder.expression(.{ .object = .{ .type_expr = object_type, .fields = fields } });

    return finish(self, &body, if (!layout and projection == null) try self.construct(type_id, result) else result);
}

fn lowerGeneratedObject(self: *Lower, temporary: std.mem.Allocator, id: ir.ExprId, source: Object, layout_only: bool) Lower.Error!node.ExpressionId {
    const entry = @import("generated_object_update_expression");
    const Host = ObjectHost(entry);
    var host: Host = .{ .lowering = self };
    var observed: Host.ObservationStore = &host.observer.state;
    var facts: Host.FactsStore = &.{ .matching = null };

    @field(host, Host.observation_slot) = &observed;
    @field(host, Host.facts_slot) = &facts;

    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    const input: std.meta.Child(entry.Input) = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .id = @backingInt(id),
        .layout_only = layout_only,
        .loop_states = if (self.loop_fields) |context| context.states else null,
        .borrowed = if (self.loop_fields) |context| context.borrowed else null,
        .projection_seed = if (self.loop_fields) |context| @backingInt(context.seed) else null,
        .projection_layout = if (self.loop_fields) |context| @backingInt(context.layout) else null,
        .evaluation = @ptrCast(source.evaluation),
        .cache_reads = self.cache_reads,
    };

    return @fromBackingInt(entry.executeIn(temporary, &input, &host) catch |err| return publication.failure(err));
}

fn ObjectHost(comptime entry: type) type {
    return struct {
        const Self = @This();
        const observation_slot = slot("prior");
        const facts_slot = slot("matching");
        const ObservationStore = Store(observation_slot);
        const FactsStore = Store(facts_slot);
        lowering: *Lower,
        store_0: *Store("store_0") = undefined,
        store_1: *Store("store_1") = undefined,
        observer: @import("expression_map.zig").Observation(ObservationStore) = .{},
        snapshot: @import("scope/reuse.zig").Matching = undefined,
        matching: std.meta.Child(@typeInfo(@FieldType(std.meta.Child(FactsStore), "matching")).optional.child) = undefined,
        facts: std.meta.Child(FactsStore) = undefined,
        fn Store(comptime field: []const u8) type {
            return std.meta.Child(@FieldType(entry.zx_pending, field));
        }
        fn slot(comptime field: []const u8) []const u8 {
            inline for (@typeInfo(entry.zx_pending).@"struct".field_names) |name| {
                if (@hasField(std.meta.Child(Store(name)), field)) return name;
            }

            unreachable;
        }
        pub fn commit(self: *Self, pending: anytype) Lower.Error!void {
            if (@field(pending, observation_slot)) |next| {
                @field(self, observation_slot).* = try self.observer.commit(self.lowering, next);
            }

            if (@field(pending, facts_slot) != null) {
                const snapshot = self.snapshot.view(self.lowering);

                self.matching = @import("zx").columns.view(@TypeOf(self.matching), snapshot);
                self.facts = .{ .matching = &self.matching };

                @field(self, facts_slot).* = &self.facts;
            }
        }
    };
}

pub fn bind(self: *Lower, body: anytype, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (comptime @TypeOf(body) != *@import("../node/blocks.zig").Sequence) return @import("aggregate/binding_seed.zig").bind(self, body, value);

    const entry = @import("generated_operand_binding");
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    var arena = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const result = entry.executeIn(scratch.allocator(), &.{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .value = @backingInt(value),
    }) catch |err| return publication.failure(err);

    try body.append(publication.unpackSpan(result.span));

    return @fromBackingInt(result.root);
}

pub fn finish(self: *Lower, body: anytype, result: node.ExpressionId) Lower.Error!node.ExpressionId {
    const span = try self.builder.finishStatements(body);

    return finishStored(self, span, result, null);
}

pub fn finishGuarded(self: *Lower, body: anytype, condition: node.ExpressionId, value: node.ExpressionId, fallback: node.ExpressionId) Lower.Error!node.ExpressionId {
    const span = try self.builder.finishStatements(body);

    return finishStored(self, span, value, .{ .condition = condition, .fallback = fallback });
}

pub const Guard = struct { condition: node.ExpressionId, fallback: node.ExpressionId };

/// The block ends at the current statement tail.
pub fn finishStored(self: *Lower, body: node.Block, value: node.ExpressionId, guard: ?Guard) Lower.Error!node.ExpressionId {
    std.debug.assert(@as(usize, body.start) + body.len == self.builder.nodes.statements.tags.items.len);

    if (operands.generated) {
        const entry = @import("generated_result_block");
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        return @import("expressions/evaluate.zig").invokeBuffered(self, entry, &.{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .statement_base = body.start,
            .body_count = body.len,
            .value = @backingInt(value),
            .guard = if (guard) |check| &.{
                .condition = @backingInt(check.condition),
                .fallback = @backingInt(check.fallback),
            } else null,
        }, 512);
    }

    const result = if (guard) |check| try self.builder.expression(.{ .conditional = .{
        .condition = check.condition,
        .yes = value,
        .no = check.fallback,
    } }) else value;

    return @import("aggregate/binding_seed.zig").finish(self, body, result);
}

pub const Operands = struct {
    pub const generated = @import("genz_options").generated_analysis;

    pub const Observation = struct {
        evaluation: []const ir.ExprId,
        prior: []const u64,
        references: []const node.ExpressionId,
    };
    pub fn retire(self: *Lower, body: anytype, observation: Observation) Lower.Error!void {
        for (observation.evaluation, observation.prior, observation.references) |item, prior, reference| {
            if (self.cache_reads[@backingInt(item)] == prior) try body.append(self.allocator, .{ .discard = reference });
        }
    }
};

fn borrowedField(self: *Lower, value: node.ExpressionId, seed: node.ExpressionId, name: []const u8) Lower.Error!node.ExpressionId {
    var body: std.ArrayList(node.Statement) = .empty;

    try body.append(self.allocator, .{ .discard = value });

    const pointer = try self.builder.expression(.{ .address_of = try self.field(seed, name) });

    return finish(self, &body, pointer);
}
