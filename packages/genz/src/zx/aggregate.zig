const std = @import("std");
const AstWriterStorage = @import("construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const object_fields = ObjectFields;
const operands = Operands;
const File = @This();
const Object = @FieldType(@FieldType(ir.ExpressionRow, "value"), "object");

pub fn object(self: *Lower, id: ir.ExprId, value: @FieldType(@FieldType(ir.ExpressionRow, "value"), "object")) Lower.Error!node.ExpressionId {
    return objectMode(self, id, value, false);
}

pub fn objectValue(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return objectMode(self, id, self.program.expression(id).value.object, true);
}

fn objectMode(self: *Lower, id: ir.ExprId, value: @FieldType(@FieldType(ir.ExpressionRow, "value"), "object"), layout: bool) Lower.Error!node.ExpressionId {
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

    const plan = try ObjectLayout.plan(self, temporary, .{
        .id = id,
        .type_id = type_id,
        .layout_only = layout,
        .updated = updated != null,
        .indices = value.fields.indices[0..value.fields.len],
    });

    if (updated) |result| {
        try operands.retire(self, temporary, &body, observation);

        return finish(self, &body, if (plan.construct) try self.construct(type_id, result) else result);
    }

    const field_names = self.program.typeOf(type_id).object.names;
    const fields = try object_fields.allocate(self, temporary, value.fields.len);

    for (0..value.fields.len) |index| {
        const field = value.fields.at(index);
        const expression = try self.expr(field.value);

        const represented = switch (plan.field(index, field.index)) {
            .Direct => expression,
            .Borrowed => try BorrowedField.field(self, expression, plan.projection.?.seed, field_names[field.index]),
            .Pointer => try @import("state_value/conversion.zig").convert(self, &body, self.program.expression(field.value).type_id, try bind(self, &body, expression), .pointer),
        };

        fields[index] = object_fields.operand(field_names, field.index, represented);
    }

    try operands.retire(self, temporary, &body, observation);

    const object_type = if (plan.projection) |projection| projection.layout else try self.layoutExpr(type_id);

    const result = try object_fields.lower(self, temporary, .{
        .type_expr = object_type,
        .names = field_names,
        .indices = value.fields.indices,
        .fields = fields,
    });

    return finish(self, &body, if (plan.construct) try self.construct(type_id, result) else result);
}

fn lowerGeneratedObject(self: *Lower, temporary: std.mem.Allocator, id: ir.ExprId, source: Object, layout_only: bool) Lower.Error!node.ExpressionId {
    const entry = @import("generated_object_update_expression");
    const type_id = self.program.expression(id).type_id;
    const field_indices = source.fields.indices[0..source.fields.len];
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
        .expression_types = self.program.expressions.types,
        .id = @backingInt(id),
        .type_id = @backingInt(type_id),
        .layout_only = layout_only,
        .state_active = self.state_active,
        .selected = self.state_plan.selected[@backingInt(type_id)],
        .loop_states = if (self.loop_fields) |context| context.states else null,
        .borrowed = if (self.loop_fields) |context| context.borrowed else null,
        .projection_seed = if (self.loop_fields) |context| @backingInt(context.seed) else null,
        .projection_layout = if (self.loop_fields) |context| @backingInt(context.layout) else null,
        .evaluation = @ptrCast(source.evaluation),
        .field_indices = field_indices,
        .fields = source.fields.values[0..source.fields.len],
        .field_names = self.program.typeOf(type_id).object.names,
        .cache_reads = self.cache_reads,
    };

    return @fromBackingInt(entry.executeIn(temporary, &input, &host) catch |err| return @import("construction/publication.zig").failure(err));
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

pub fn bind(self: *Lower, body: anytype, expression: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("aggregate/binding_seed.zig").bind(self, body, expression);

    return Binding.bind(self, body, expression);
}

pub fn finish(self: *Lower, body: anytype, result: node.ExpressionId) Lower.Error!node.ExpressionId {
    const span = try self.builder.finishStatements(body);

    return finishStored(self, span, result, null);
}

pub fn finishGuarded(self: *Lower, body: anytype, condition: node.ExpressionId, value: node.ExpressionId, fallback: node.ExpressionId) Lower.Error!node.ExpressionId {
    const span = try self.builder.finishStatements(body);

    return finishStored(self, span, value, .{ .condition = condition, .fallback = fallback });
}

pub const Guard = Binding.Guard;

/// The block ends at the current statement tail.
pub fn finishStored(self: *Lower, body: node.Block, value: node.ExpressionId, guard: ?Guard) Lower.Error!node.ExpressionId {
    std.debug.assert(@as(usize, body.start) + body.len == self.builder.nodes.statements.tags.items.len);

    if (!@import("genz_options").generated_analysis) {
        const result = if (guard) |check| try self.builder.expression(.{ .conditional = .{
            .condition = check.condition,
            .yes = value,
            .no = check.fallback,
        } }) else value;

        return @import("aggregate/binding_seed.zig").finish(self, body, result);
    }

    return Binding.finish(self, body, value, guard);
}

pub const Operands = struct {
    pub const generated = @import("genz_options").generated_analysis;

    pub const Observation = struct {
        evaluation: []const ir.ExprId,
        prior: []const u64,
        references: []const node.ExpressionId,
    };
    pub fn retire(self: *Lower, scratch: std.mem.Allocator, body: anytype, observation: Observation) Lower.Error!void {
        _ = scratch;

        for (observation.evaluation, observation.prior, observation.references) |item, prior, reference| {
            if (self.cache_reads[@backingInt(item)] == prior) try body.append(self.allocator, .{ .discard = reference });
        }
    }
};

pub const ObjectFields = struct {
    pub const Field = node.Field;

    pub fn allocate(self: *Lower, scratch: std.mem.Allocator, count: usize) Lower.Error![]Field {
        _ = scratch;

        return self.allocator.alloc(Field, count);
    }
    pub fn operand(names: []const []const u8, index: u32, value: node.ExpressionId) Field {
        return .{ .name = names[index], .value = value };
    }

    pub const Request = struct {
        type_expr: node.ExpressionId,
        names: []const []const u8,
        indices: []const u32,
        fields: []const Field,
    };

    pub fn lower(self: *Lower, scratch: std.mem.Allocator, request: Request) Lower.Error!node.ExpressionId {
        _ = scratch;

        return self.builder.expression(.{ .object = .{ .type_expr = request.type_expr, .fields = request.fields } });
    }
};

pub const BorrowedField = struct {
    pub fn field(self: *Lower, value: node.ExpressionId, seed: node.ExpressionId, name: []const u8) Lower.Error!node.ExpressionId {
        var body: std.ArrayList(node.Statement) = .empty;

        try body.append(self.allocator, .{ .discard = value });

        const pointer = try self.builder.expression(.{ .address_of = try self.field(seed, name) });

        return File.finish(self, &body, pointer);
    }
};

pub const ObjectLayout = struct {
    const Projection = @import("iteration/fields/root.zig");
    const Route = enum { Direct, Pointer, Borrowed };

    pub const Plan = struct {
        projection: ?*const Projection = null,
        plain: Route = .Direct,
        construct: bool,
        pub fn field(self: Plan, ordinal: usize, index: u32) Route {
            _ = ordinal;

            if (self.projection) |projection| {
                if (projection.borrowed[index]) return .Borrowed;
            }

            return self.plain;
        }
    };
    pub const Request = struct {
        id: ir.ExprId,
        type_id: ir.TypeId,
        layout_only: bool,
        updated: bool,
        indices: []const u32,
    };

    pub fn plan(self: *const Lower, scratch: std.mem.Allocator, request: Request) Lower.Error!Plan {
        _ = scratch;

        const selected = self.state_plan.selected[@backingInt(request.type_id)];

        if (request.updated) return .{ .construct = !request.layout_only and !selected };

        const context = if (self.loop_fields) |value| (if (value.expression(request.id)) value else null) else null;

        return .{
            .projection = context,
            .plain = if (self.state_active and !selected) .Pointer else .Direct,
            .construct = !request.layout_only and context == null,
        };
    }
};

pub const Binding = struct {
    const failure = @import("construction/publication.zig").failure;
    const Sequence = @import("../node/blocks.zig").Sequence;
    pub const Guard = struct { condition: node.ExpressionId, fallback: node.ExpressionId };

    pub fn bind(self: *Lower, body: *Sequence, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        const entry = @import("generated_operand_binding");
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const input: std.meta.Child(entry.Input) = .{
            .writer = @ptrCast(&writer),
            .frame = @ptrCast(self),
            .value = @backingInt(value),
        };

        return execute(self, entry, &input, body);
    }
    pub fn finish(self: *Lower, body: node.Block, value: node.ExpressionId, guard: ?Binding.Guard) Lower.Error!node.ExpressionId {
        const entry = @import("generated_result_block");
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const input: std.meta.Child(entry.Input) = .{
            .writer = @ptrCast(&writer),
            .frame = @ptrCast(self),
            .block = &.{
                .value = @backingInt(value),
                .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
                .statement_base = body.start,
                .body_count = body.len,
                .serial = self.serial,
            },
            .guard = if (guard) |check| &.{
                .condition = @backingInt(check.condition),
                .yes = @backingInt(value),
                .no = @backingInt(check.fallback),
            } else null,
        };

        return execute(self, entry, &input, null);
    }
    fn execute(self: *Lower, comptime entry: type, input: entry.Input, body: anytype) Lower.Error!node.ExpressionId {
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const result = entry.executeIn(buffered.allocator(), input) catch |err| return failure(err);

        if (@TypeOf(body) != @TypeOf(null)) try body.append(@import("construction/publication.zig").unpackSpan(result.span));

        return @fromBackingInt(if (entry.Output == u32) result else result.root);
    }
};
