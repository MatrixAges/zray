const std = @import("std");
const zx = @import("zx");
const Types = @import("frontend").types;
const Nodes = @import("nodes.zig");
const Self = @This();
pub const Id = enum(u32) { _ };
pub const Mask = std.enums.EnumSet(zx.ir.Scalar);
pub const Shape = union(enum) { unknown, sequence, known: zx.ir.TypeId, object: Fields.View, list: Id, optional: Id, tuple: []const Id };

const Bindings = struct {
    pub const Use = struct { value: Id, span: zx.Span };
    pub const Collision = struct { left: Id, right: Id, span: zx.Span, message: []const u8 };
    pub const Lookup = struct { candidates: []const Id, value: Id, span: zx.Span };
};

allocator: std.mem.Allocator,
scratch: std.mem.Allocator,
reporter: *zx.Reporter,
types: Types,
nodes: Nodes.Storage = .empty,
field_buffers: Fields.Buffers = .empty,
pending: Constraints,
revision: u64 = 0,
void_revision: u64 = 0,
object_revision: u64 = 0,
object_topology: u64 = 0,
watch_events: std.ArrayList(u32) = .empty,
const Assignment = struct { value: Id, expected: Id, span: zx.Span, key: u64 = 0 };

const AssignmentIndex = []u32;
const Length = struct { target: Id, value: Id, span: zx.Span };

const Constraints = struct {
    allocator: std.mem.Allocator,
    lengths: std.MultiArrayList(Length) = .empty,
    indexes: std.MultiArrayList(@import("sequences.zig").Index) = .empty,
    value_uses: std.MultiArrayList(Bindings.Use) = .empty,
    binding_collisions: std.MultiArrayList(Bindings.Collision) = .empty,
    binding_lookups: std.MultiArrayList(Bindings.Lookup) = .empty,
    assignments: std.MultiArrayList(Assignment) = .empty,
    assignment_keys: AssignmentIndex = &.{},
    constructions: std.MultiArrayList(@import("objects.zig").Object) = .empty,
    construction_parts: std.MultiArrayList(@import("objects.zig").Part) = .empty,
    selections: std.MultiArrayList(@import("objects.zig").Projection.Selection) = .empty,
    sequences: std.MultiArrayList(@import("sequences.zig").Sequence) = .empty,
    nonnull: std.MultiArrayList(NonNullProjection) = .empty,
    known_types: KnownTable = empty_known_table,
    known_storage: KnownStorage = .{},
};

pub fn releasePending(self: *Self) void {
    self.pending.known_storage.deinit(self.scratch);
}

pub const Memory = struct {
    graph: std.mem.Allocator,
    pending: std.mem.Allocator,
    result: std.mem.Allocator,
    backing: std.mem.Allocator,
};

pub fn init(memory: Memory, reporter: *zx.Reporter, existing: zx.ir.TypeTable) zx.Error!Self {
    if (existing.count() != 0 and !@import("frontend").validateTypes(existing)) return reporter.fail(.contract, .{ .start = 0, .end = 0 }, "invalid inference type table");

    var types = Types{ .allocator = memory.result, .scratch = memory.backing, .reporter = reporter, .declarations = &.{}, .index_allocator = memory.graph };

    types.items = try @import("frontend").type_table.storage(memory.result, existing);

    try types.initialize();

    return .{ .allocator = memory.graph, .scratch = memory.backing, .pending = .{ .allocator = memory.pending }, .reporter = reporter, .types = types };
}

pub fn mutableFields(self: *const Self, column: []const u32) Fields {
    return if (column.len == 0) .{} else .{
        .buffer = self.field_buffers.get(@ptrCast(column.ptr)).?,
        .len = column.len,
    };
}

pub const add = Nodes.append;
const known_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxRegisterKnownTypes", "rx_register_known_types");
const KnownTable = @FieldType(known_rule.ValueOutput, "table");
const KnownTableValue = zx.facade.DerefOne(KnownTable);
const empty_known_table: KnownTableValue = .{ .count = 0, .metadata = &.{}, .keys = &.{}, .values = &.{} };

const KnownStorage = struct {
    table: KnownTableValue = .{ .count = 0, .metadata = &.{}, .keys = &.{}, .values = &.{} },
    metadata: []u8 = &.{},
    keys: []u32 = &.{},
    values: []u32 = &.{},
    pub fn replace(self: *KnownStorage, allocator: std.mem.Allocator, next: KnownTable) std.mem.Allocator.Error!KnownTable {
        if (next.count == self.table.count and next.metadata.len == self.metadata.len) return self.table;

        if (next.metadata.len != self.metadata.len) {
            const metadata = try allocator.dupe(u8, next.metadata);

            errdefer allocator.free(metadata);

            const keys = try allocator.dupe(u32, next.keys);

            errdefer allocator.free(keys);

            const values = try allocator.dupe(u32, next.values);

            self.deinit(allocator);

            self.metadata = metadata;
            self.keys = keys;
            self.values = values;
        } else {
            @memcpy(self.metadata, next.metadata);
            @memcpy(self.keys, next.keys);
            @memcpy(self.values, next.values);
        }

        self.table = .{ .count = next.count, .metadata = self.metadata, .keys = self.keys, .values = self.values };

        return self.table;
    }
    pub fn deinit(self: *KnownStorage, allocator: std.mem.Allocator) void {
        if (self.metadata.len == 0) return;

        allocator.free(self.metadata);
        allocator.free(self.keys);
        allocator.free(self.values);

        self.* = .{};
    }
};

pub fn knownView(self: *const Self, comptime Table: type) Table {
    return zx.columns.view(Table, self.pending.known_types);
}

pub const GraphState = @import("../project/constraints.zig").Solver.GraphStateType;

pub fn graphState(self: *const Self, comptime State: type, base_index: anytype) State {
    const NodesType = @FieldType(State, "nodes");
    const TablesType = @FieldType(State, "tables");
    const TableType = @FieldType(TablesType, "base");
    const BaseIndexOpt = @FieldType(State, "base_index");
    const rows = self.nodes.slice();
    const kinds: []const Nodes.Kind = rows.items(.kind);
    const fields: []const @TypeOf(rows.items(.field_storage)[0]) = rows.items(.field_storage);
    const empty_table = zx.ir.TypeTable.borrow(TableType, .{});

    return .{
        .nodes = .{
            .parents = self.parents(),
            .kinds = zx.columns.slice(@FieldType(NodesType, "kinds"), kinds),
            .arguments = rows.items(.argument),
            .members = rows.items(.members),
            .fields = zx.columns.slice(@FieldType(NodesType, "fields"), fields),
            .allowed = rows.items(.allowed),
            .fallback = rows.items(.fallback),
            .readiness_keys = rows.items(.readiness_key),
            .ranks = rows.items(.rank),
            .readiness_producers = rows.items(.readiness_producer),
        },
        .tables = .{
            .base = zx.ir.TypeTable.borrow(TableType, self.types.items.view()),
            .delta = empty_table,
        },
        .known = self.knownView(@FieldType(State, "known")),
        .assignment_keys = self.pending.assignments.items(.key),
        .assignment_buckets = self.pending.assignment_keys,
        .base_index = if (@TypeOf(base_index) == @TypeOf(null)) null else zx.facade.ref(@typeInfo(BaseIndexOpt).optional.child, base_index),
    };
}

pub fn known(self: *Self, type_id: zx.ir.TypeId, span: zx.Span) zx.Error!Id {
    return @fromBackingInt((try self.registerKnown(&.{@backingInt(type_id)}, null, span)).value);
}

const Registration = known_rule.ValueOutput;

pub fn registerKnown(self: *Self, members: []const u32, remaining: ?u64, span: zx.Span) zx.Error!Registration {
    var arena = std.heap.ArenaAllocator.init(self.scratch);

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const result = known_rule.executeCanonical(scratch.allocator(), .{
        .graph = self.graphState(GraphState, null),
        .members = members,
        .remaining = remaining,
    }) catch |err| return registrationError(err);

    try self.publishKnown(result.created, span);

    self.pending.known_types = try self.pending.known_storage.replace(self.scratch, result.table);

    if (result.failure) |failure| return if (failure == .Invalid) self.invalidType(span) else error.OutOfMemory;

    return .{ .value = result.value, .remaining = result.remaining, .table = self.pending.known_types, .created = &.{}, .failure = result.failure };
}

fn publishKnown(self: *Self, created: []const u32, span: zx.Span) zx.Error!void {
    try self.nodes.ensureUnusedCapacity(self.allocator, created.len);
    for (created) |type_id| _ = try self.add(.{ .known = @fromBackingInt(type_id) }, span);
}

fn invalidType(self: *Self, span: zx.Span) zx.Error {
    return self.reporter.fail(.contract, span, "inference type is outside the shared table");
}

fn registrationError(err: anyerror) zx.Error {
    return switch (err) {
        error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => @import("frontend").project.executionError(err),
    };
}

pub fn scalar(self: *Self, value: zx.ir.Scalar, span: zx.Span) zx.Error!Id {
    return self.known(Types.scalarId(value), span);
}

pub fn root(self: *const Self, id: Id) Id {
    const links = self.parents();
    var current = @backingInt(id);

    while (links[current] != current) {
        const parent = links[current];
        const grandparent = links[parent];

        links[current] = grandparent;
        current = grandparent;
    }

    return @fromBackingInt(current);
}

pub fn watchObject(self: *Self, id: Id, role: enum { source, result }) void {
    const row = @backingInt(self.root(id));

    if (role == .source) {
        self.nodes.items(.readiness_key)[row] = row;
    } else {
        self.nodes.items(.readiness_producer)[row] = true;
    }
}

pub fn parents(self: *const Self) []u32 {
    return self.nodes.items(.parent);
}

pub fn unify(self: *Self, left: Id, right: Id, span: zx.Span) zx.Error!void {
    return Unification.run(self, left, right, span);
}

pub fn expect(self: *Self, value: Id, expected: Id, span: zx.Span) zx.Error!void { return self.expectRows(&.{value}, .{ .repeated = span }, .{ .repeated = expected }); }

pub const AssignmentTargets = union(enum) { repeated: Id, inferred: []const u32, declared: []const u32 };

const AssignmentSpans = union(enum) {
    rows: []const zx.Span,
    repeated: zx.Span,
    fn at(self: AssignmentSpans, index: u64) zx.Span { return switch (self) { .rows => |spans| spans[@intCast(index)], .repeated => |span| span }; }
};

pub fn expectMany(self: *Self, values: []const Id, spans: []const zx.Span, targets: AssignmentTargets) zx.Error!void {
    std.debug.assert(values.len == spans.len);

    return self.expectRows(values, .{ .rows = spans }, targets);
}

pub fn expectFields(self: *Self, values: []const u32, targets: []const u32, span: zx.Span) zx.Error!void { return self.expectRows(@ptrCast(values), .{ .repeated = span }, .{ .inferred = targets }); }

fn expectRows(self: *Self, values: []const Id, spans: AssignmentSpans, targets: AssignmentTargets) zx.Error!void {
    const members = switch (targets) { .inferred, .declared => |ids| ids, .repeated => &.{} };

    std.debug.assert(targets == .repeated or values.len == members.len);

    if (values.len == 0) return;

    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxRegisterAssignmentSeries", "rx_register_assignment_series");
    const Input = rule.ValueInput;

    const input: Input = .{
        .graph = self.graphState(GraphState, null),
        .values = @ptrCast(values),
        .targets = members,
        .repeated = if (targets == .repeated) @backingInt(targets.repeated) else null,
        .declared = targets == .declared,
    };

    var arena = std.heap.ArenaAllocator.init(self.scratch);

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const result = rule.executeCanonical(scratch.allocator(), input) catch |err| return registrationError(err);

    try self.nodes.ensureUnusedCapacity(self.allocator, result.declared.len);
    for (result.declared) |row| _ = try self.add(.{ .known = @fromBackingInt(row.type_id) }, spans.at(row.span_index));
    if (targets == .declared) self.pending.known_types = try self.pending.known_storage.replace(self.scratch, zx.columns.pointer(KnownTable, result.table));
    if (result.failure) |failure| return if (failure.action == .Invalid) self.invalidType(spans.at(failure.span_index)) else error.OutOfMemory;
    if (result.overflow) return error.OutOfMemory;

    const pending = &self.pending;

    try pending.assignments.ensureUnusedCapacity(pending.allocator, @intCast(result.rows.len));

    if (result.buckets) |buckets| {
        const index = try pending.allocator.dupe(u32, buckets);

        pending.allocator.free(pending.assignment_keys);

        pending.assignment_keys = index;
    }

    for (result.rows) |row| {
        if (result.buckets == null) pending.assignment_keys[@intCast(row.slot)] = @intCast(pending.assignments.len);

        pending.assignments.appendAssumeCapacity(.{ .value = @fromBackingInt(row.left), .expected = @fromBackingInt(row.right), .span = spans.at(row.span_index), .key = row.key });
    }

    self.revision += result.rows.len;
}

pub const restrict = Scalar.applyRestriction;

pub fn number(self: *Self, text: []const u8, negative: bool, span: zx.Span) zx.Error!Id {
    const node = try self.add(.unknown, span);
    const number_type = Scalar.literal(text, negative);
    const rows = self.nodes.slice();
    const index = @backingInt(node);

    rows.items(.allowed)[index] = @intCast(number_type.allowed.bits.mask);
    rows.items(.fallback)[index] = @backingInt(number_type.fallback);

    self.revision += 1;

    return node;
}

pub const field = FieldAccess.field;
pub const addContainers = Nodes.appendContainers;

pub fn payload(self: *Self, id: Id, kind: Nodes.Container, span: zx.Span) zx.Error!Id {
    const child: Id = @fromBackingInt(@intCast(self.nodes.len));
    const container = try self.addContainers(null, kind, 1, span);

    try self.unify(id, container, span);

    return child;
}

pub const Fields = struct {
    const Graph = Self;
    const Storage = @This();
    pub const Member = struct { name: []const u8, value: Graph.Id };
    const Table = std.MultiArrayList(Member);
    const Descriptor = @import("../project/constraints.zig").Solver.FieldStorage;
    const Buffer = struct { rows: Table.Slice, descriptor: Descriptor };
    pub const Buffers = std.AutoHashMapUnmanaged([*]const Graph.Id, *Buffer);
    pub const View = struct { names: []const []const u8 = &.{}, values: []const Graph.Id = &.{}, len: usize = 0 };
    buffer: ?*Buffer = null,
    len: usize = 0,
    pub fn grow(buffers: *Buffers, allocator: std.mem.Allocator, existing: Storage, count: usize, capacity: ?usize) std.mem.Allocator.Error!Storage {
        if (capacity) |size| {
            if (size == 0) return .{};

            const before = existing.view();

            _ = std.math.cast(u32, size) orelse return error.OutOfMemory;
            _ = std.math.mul(usize, size, @sizeOf(Member)) catch return error.OutOfMemory;
            var table: Table = .empty;

            try table.setCapacity(allocator, size);

            errdefer table.deinit(allocator);

            table.len = size;

            const rows = table.slice();
            const buffer = try allocator.create(Buffer);

            errdefer allocator.destroy(buffer);

            buffer.* = .{ .rows = rows, .descriptor = .{ .names = rows.items(.name), .published = count } };

            try buffers.putNoClobber(allocator, rows.items(.value).ptr, buffer);

            if (before.len != 0) {
                @memcpy(rows.items(.name)[0..before.len], before.names);
                @memcpy(rows.items(.value)[0..before.len], before.values);
            }

            return .{ .buffer = buffer, .len = count };
        }

        existing.buffer.?.descriptor.published = count;

        return .{ .buffer = existing.buffer, .len = count };
    }

    const StorageSlot = @import("../project/constraints.zig").Solver.StorageSlot;

    pub fn storage(self: Storage) StorageSlot {
        const buffer = self.buffer orelse return null;

        return buffer.descriptor;
    }

    pub fn view(self: Storage) View {
        const buffer = self.buffer orelse return .{};

        return .{ .names = buffer.rows.items(.name)[0..self.len], .values = buffer.rows.items(.value)[0..self.len], .len = self.len };
    }

    pub fn set(self: Storage, index: usize, name: []const u8, value: Graph.Id) void { self.buffer.?.rows.set(index, .{ .name = name, .value = value }); }
};

pub fn watchObjects(self: *Self) void {
    const objects = self.pending.constructions.slice();
    const parts = self.pending.construction_parts.slice();
    const selections = self.pending.selections.slice();

    for (objects.items(.result)) |node| self.watchObject(node, .result);

    for (parts.items(.name), parts.items(.value)) |name, node| {
        if (name == null) self.watchObject(node, .source);
    }

    for (selections.items(.source), selections.items(.result)) |source, result| {
        self.watchObject(source, .source);
        self.watchObject(result, .result);
    }
}

const Unification = struct {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMergeUnification", "rx_merge_unification");
    const Input = rule.ValueInput;

    fn run(graph: *Self, left: Id, right: Id, span: zx.Span) zx.Error!void {
        var arena = zx.Arena.init(graph.scratch);

        defer arena.deinit();

        var buffer: [4096]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        var input: Input = .{
            .depth = 0,
            .graph = graph.graphState(GraphState, null),
            .void_type = @backingInt(Types.scalarId(.void)),
            .left = @backingInt(left),
            .right = @backingInt(right),
            .cursor = null,
            .child = null,
        };

        while (true) {
            const out = rule.executeCanonical(scratch.allocator(), input) catch |err| return @import("frontend").project.executionError(err);

            input.left = null;
            input.right = null;
            input.child = null;
            input.cursor = out.cursor;

            if (out.diagnostic) |issue| return graph.reporter.fail(if (issue.depth) .unsupported else .type_mismatch, span, try graph.allocator.dupe(u8, issue.message));

            if (out.publish) |effect| {
                const members: []const u32 = if (out.frame) |frame|
                    @ptrCast(try publishFields(graph, graph.mutableFields(frame.left_members), out.length, out.capacity, out.additions))

                else
                    try publishMembers(graph, effect);
                try publishNode(graph, span, effect, members);
            }

            if (out.scan) |scan| {
                const id = @backingInt(try graph.known(@fromBackingInt(scan.right), span));

                input.graph = graph.graphState(GraphState, null);
                input.child = .{ .scan = scan, .right = id };

                continue;
            }

            if (out.done) return;
        }
    }

    fn publishMembers(graph: *Self, effect: anytype) std.mem.Allocator.Error![]const u32 {
        if (effect.members.len == 0) return &.{};

        const kind: Nodes.Kind = @fromBackingInt(@intCast(@backingInt(effect.kind)));

        if (kind == .Object) return effect.members;

        return graph.allocator.dupe(u32, effect.members);
    }
    fn publishNode(graph: *Self, span: zx.Span, effect: anytype, members: []const u32) zx.Error!void {
        const rows = graph.nodes.slice();
        const parent = effect.parent;
        const child = effect.child;
        const prev_kind = rows.items(.kind)[parent];
        const kind: Nodes.Kind = @fromBackingInt(@intCast(@backingInt(effect.kind)));

        if (effect.bump_rank) rows.items(.rank)[parent] += 1;
        if (effect.rewired) graph.object_topology += 1;
        if (effect.object_revision) graph.object_revision += 1;
        if (effect.parent_key) |key| rows.items(.readiness_key)[parent] = key;
        if (effect.clear_child_key) rows.items(.readiness_key)[child] = null;

        rows.items(.readiness_producer)[parent] = effect.parent_producer;
        rows.items(.kind)[parent] = kind;
        rows.items(.argument)[parent] = effect.argument;
        rows.items(.members)[parent] = members;
        rows.items(.field_storage)[parent] = if (kind == .Object) graph.mutableFields(members).storage() else null;

        if (parent != child) {
            graph.parents()[child] = parent;

            try graph.watch_events.append(graph.allocator, child);
        }

        if (prev_kind != kind and (prev_kind == .Unknown or prev_kind == .Sequence)) try graph.watch_events.append(graph.allocator, parent);

        rows.items(.fallback)[parent] = effect.fallback;

        if (effect.allowed) |mask| rows.items(.allowed)[parent] = mask;
        if (effect.void_revision) graph.void_revision += 1;

        graph.revision += 1;

        if (effect.message) |message| return graph.reporter.fail(.type_mismatch, span, try graph.allocator.dupe(u8, message));
    }
    fn publishFields(graph: *Self, left: Fields, length: u64, reserved: ?u64, additions: anytype) std.mem.Allocator.Error![]const Id {
        if (length == left.len) return left.view().values;

        const capacity = if (reserved) |size| std.math.cast(usize, size) orelse return error.OutOfMemory else null;
        const published = try Fields.grow(&graph.field_buffers, graph.allocator, left, @intCast(length), capacity);

        for (additions) |item| {
            published.set(@intCast(item.position), try graph.types.allocator.dupe(u8, item.name), @fromBackingInt(item.value));
        }

        return published.view().values;
    }
};

pub const Scalar = struct {
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScalarOperator", "rx_scalar_operator");
    const Query = rule.ValueInput;
    const Response = rule.ValueOutput;
    pub const Domain = enum { numeric, signed, floating };
    pub const Form = @typeInfo(@FieldType(Response, "form")).optional.child;
    pub const Number = struct { allowed: Mask, fallback: zx.ir.Scalar };
    pub const Operator = struct { form: Form, allowed: ?Mask = null, use_hint: bool = false };

    comptime {
        for (std.enums.values(zx.ir.Scalar)) |scalar_type| {
            if (Mask.Indexer.indexOf(scalar_type) != @backingInt(scalar_type)) @compileError("scalar mask indices must match the shared scalar codes");
        }
    }

    pub fn domain(kind: Domain) Mask {
        return .{ .bits = .{ .mask = @intCast(query(.{ .domain = switch (kind) { .numeric => .Numeric, .signed => .Signed, .floating => .Floating }, .literal = null, .operator = null }).allowed.?) } };
    }
    pub fn literal(text: []const u8, negative: bool) Number {
        const LiteralOptChild = @typeInfo(@FieldType(Query, "literal")).optional.child;
        const lit_val: zx.facade.DerefOne(LiteralOptChild) = .{ .text = text, .negative = negative };
        const result = query(.{ .domain = null, .literal = lit_val, .operator = null });

        return .{ .allowed = .{ .bits = .{ .mask = @intCast(result.allowed.?) } }, .fallback = @fromBackingInt(@intCast(result.fallback.?)) };
    }
    pub fn operator(value: zx.syntax.Operator) Operator {
        const result = query(.{ .domain = null, .literal = null, .operator = @tagName(value) });

        return .{ .form = result.form.?, .allowed = if (result.allowed) |bits| .{ .bits = .{ .mask = @intCast(bits) } } else null, .use_hint = result.use_hint.? };
    }
    fn query(input: Query) Response {
        var bytes: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&bytes);

        return rule.executeCanonical(scratch.allocator(), input) catch unreachable;
    }

    const Graph = Self;
    const restriction = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScalarRestriction", "rx_scalar_restriction");
    const RestrictionInput = restriction.ValueInput;

    pub fn applyRestriction(graph: *Graph, id: Graph.Id, allowed: Mask, span: zx.Span) zx.Error!void {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const input: RestrictionInput = .{
            .graph = graph.graphState(@FieldType(RestrictionInput, "graph"), null),
            .node = @backingInt(id),
            .requested = allowed.bits.mask,
        };

        const outcome = zx.columns.invoke(restriction.executeCanonical, scratch.allocator(), &input) catch unreachable;

        if (outcome.allowed) |mask| graph.nodes.items(.allowed)[outcome.root] = mask;
        if (outcome.changed) graph.revision += 1;
        if (outcome.message) |text| return graph.reporter.fail(.type_mismatch, span, text);
    }
};

pub const FieldAccess = struct {
    const Graph = Self;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxReadField", "rx_read_field");
    const Input = rule.ValueInput;

    pub const Frame = struct {
        graph: *Graph,
        target: Graph.Id,
        root_id: Graph.Id,
        span: zx.Span,
    };

    fn read(graph: *Graph, target: Graph.Id, root_id: Graph.Id, name: []const u8, span: zx.Span, allow_open: bool) zx.Error!Graph.Id {
        var arena = std.heap.ArenaAllocator.init(graph.scratch);

        defer arena.deinit();

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        var frame: Frame = .{ .graph = graph, .target = target, .root_id = root_id, .span = span };

        const input: Input = .{
            .graph = graph.graphState(GraphState, null),
            .root = @backingInt(root_id),
            .name = name,
            .open = allow_open,
        };

        const outcome = rule.executeCanonical(scratch.allocator(), input) catch |err| return @import("frontend").project.executionError(err);

        return applyOutcome(&frame, outcome);
    }
    pub fn applyOutcome(frame: *Frame, outcome: anytype) zx.Error!Graph.Id {
        return switch (outcome.action) {
            .Return => @fromBackingInt(outcome.value),
            .AppendMember => @fromBackingInt(try appendFieldMember(frame, outcome.name.?, outcome.capacity, outcome.revise)),
            .DeferLength => {
                const id = try frame.graph.add(.unknown, frame.span);

                try frame.graph.pending.lengths.append(frame.graph.pending.allocator, .{ .target = frame.target, .value = id, .span = frame.span });

                return id;
            },
            .RequireList => {
                _ = try frame.graph.payload(frame.target, .list, frame.span);

                return frame.graph.known(@fromBackingInt(outcome.value), frame.span);
            },
            .RegisterType => frame.graph.known(@fromBackingInt(outcome.value), frame.span),
            .Reject => frame.graph.reporter.fail(.type_mismatch, frame.span, try frame.graph.allocator.dupe(u8, outcome.message.?)),
        };
    }
    fn appendFieldMember(frame: *Frame, name: []const u8, capacity: ?u64, revise: bool) zx.Error!u32 {
        const graph = frame.graph;
        const value = try graph.add(.unknown, frame.span);
        const owned_name = try graph.types.allocator.dupe(u8, name);
        const root_index = @backingInt(frame.root_id);
        const prev_kind = graph.nodes.items(.kind)[root_index];
        const existing = if (prev_kind == .Object) graph.mutableFields(graph.nodes.items(.members)[root_index]) else Fields{};
        const next = try Graph.Fields.grow(&graph.field_buffers, graph.allocator, existing, existing.len + 1, if (capacity) |size| std.math.cast(usize, size) orelse return error.OutOfMemory else null);

        next.set(existing.len, owned_name, value);

        Nodes.setShape(graph, root_index, .{ .object = next.view() });

        if (prev_kind != .Object and (prev_kind == .Unknown or prev_kind == .Sequence)) try graph.watch_events.append(graph.allocator, @intCast(root_index));

        graph.revision += @intFromBool(revise);

        return @backingInt(value);
    }
    pub const length_name = "length";

    pub fn field(graph: *Graph, target: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id { return read(graph, target, graph.root(target), name, span, false); }
    pub fn open(graph: *Graph, root_id: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id { return read(graph, root_id, root_id, name, span, true); }
};

const NonNullProjection = struct { source: Id, value: Id, span: zx.Span };

pub fn readNonNull(graph: *Self, source: Id, span: zx.Span) zx.Error!Id {
    const narrowed = try queryOptional(graph, source, .Guard, span);

    if (narrowed) |value| return value;

    const value = try graph.add(.unknown, span);

    errdefer {
        graph.nodes.len -= 1;
    }

    try graph.pending.nonnull.append(graph.pending.allocator, .{ .source = source, .value = value, .span = span });

    return value;
}

const query_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxOptionalQuery", "rx_optional_query");
const QueryInput = query_rule.ValueInput;

pub fn hintOptional(graph: *Self, source: Id) zx.Error!?Id {
    return queryOptional(graph, source, .Hint, null);
}

fn queryOptional(graph: *Self, source: Id, mode: @FieldType(QueryInput, "mode"), span: ?zx.Span) zx.Error!?Id {
    const input: QueryInput = .{
        .graph = graph.graphState(GraphState, null),
        .mode = mode,
        .value = @backingInt(source),
    };

    var arena = std.heap.ArenaAllocator.init(graph.scratch);

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const result = query_rule.executeCanonical(scratch.allocator(), input) catch |err| return registrationError(err);

    for (result.published) |batch| {
        const origin = span orelse graph.nodes.items(.span)[batch.root];

        try graph.publishKnown(batch.types, origin);
    }

    graph.pending.known_types = try graph.pending.known_storage.replace(graph.scratch, zx.columns.pointer(KnownTable, result.table));

    if (result.failure) |failure| return if (failure.action == .Invalid)
        graph.invalidType(span orelse graph.nodes.items(.span)[failure.root])
    else
        error.OutOfMemory;

    if (result.diagnostic) |issue| return graph.reporter.fail(.unsupported, graph.nodes.items(.span)[issue.root], try graph.allocator.dupe(u8, issue.message));

    return if (result.value) |id| @fromBackingInt(id) else null;
}
