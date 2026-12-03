const std = @import("std");
const zx = @import("zx");
const Types = @import("frontend").types;
const Nodes = @import("nodes.zig");
const Self = @This();
pub const Id = enum(u32) { _ };
pub const Watchlist = @import("watchlist.zig");
const OccursState = @import("occurs_state.zig");
pub const Mask = std.enums.EnumSet(zx.ir.Scalar);
pub const Field = Fields.Member;
pub const Shape = union(enum) { unknown, sequence, known: zx.ir.TypeId, object: Fields.View, list: Id, optional: Id, tuple: []const Id };
pub const Node = struct { shape: Shape, span: zx.Span, allowed: ?Mask = null, fallback: ?zx.ir.Scalar = null };

const Bindings = @import("bindings.zig");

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
occurs: OccursState = .{},
watchlist: ?Watchlist = null,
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
    known_types: KnownTable =
        &.{ .count = 0, .metadata = &.{}, .keys = &.{}, .values = &.{} },
    known_storage: KnownStorage = .{},
};

pub fn releasePending(self: *Self) void {
    self.occurs.deinit(self.scratch);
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

    var types = Types{ .allocator = memory.result, .scratch = memory.backing, .reporter = reporter, .declarations = &.{} };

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
const KnownTable = @FieldType(std.meta.Child(known_rule.Output), "table");

const KnownStorage = struct {
    table: std.meta.Child(KnownTable) = .{ .count = 0, .metadata = &.{}, .keys = &.{}, .values = &.{} },
    metadata: []u8 = &.{},
    keys: []u32 = &.{},
    values: []u32 = &.{},
    pub fn replace(self: *KnownStorage, allocator: std.mem.Allocator, next: KnownTable) std.mem.Allocator.Error!KnownTable {
        if (next.count == self.table.count and next.metadata.len == self.metadata.len) return &self.table;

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

        return &self.table;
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
    return zx.columns.view(Table, self.pending.known_types.*);
}

pub fn known(self: *Self, type_id: zx.ir.TypeId, span: zx.Span) zx.Error!Id {
    const lookup = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxKnownLookup", "rx_known_lookup");
    const Lookup = std.meta.Child(lookup.Input);
    const table = self.knownView(std.meta.Child(@FieldType(Lookup, "known")));
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const existing = zx.columns.invoke(lookup.executeIn, scratch.allocator(), &Lookup{
        .known = &table,
        .type_id = @backingInt(type_id),
        .type_count = self.types.items.count(),
    }) catch unreachable;

    if (existing.invalid) return self.invalidType(span);
    if (existing.value) |id| return @fromBackingInt(id);

    return @fromBackingInt((try self.registerKnown(&.{@backingInt(type_id)}, null, span)).value);
}

const Registration = std.meta.Child(known_rule.Output);

pub fn registerKnown(self: *Self, members: []const u32, remaining: ?u64, span: zx.Span) zx.Error!Registration {
    var arena = std.heap.ArenaAllocator.init(self.scratch);

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const result = known_rule.executeIn(scratch.allocator(), &.{
        .types = &.{ .kinds = self.types.items.kinds.items, .children = self.types.items.first.items },
        .members = members,
        .remaining = remaining,
        .end = self.nodes.len,
        .table = self.pending.known_types,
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

pub fn shape(self: *const Self, id: Id) Shape {
    return self.shapeAt(@backingInt(self.root(id)));
}

pub fn shapeAt(self: *const Self, index: usize) Shape {
    return Nodes.shape(self, self.nodes.slice(), index);
}

pub fn nodeAt(self: *const Self, index: usize) Node {
    return Nodes.get(self, self.nodes.slice(), index);
}

pub fn setShape(self: *Self, index: usize, value: Shape) void {
    Nodes.setShape(self, index, value);
}

pub fn unify(self: *Self, left: Id, right: Id, span: zx.Span) zx.Error!void {
    return Unification.run(self, left, right, span);
}

pub fn expect(self: *Self, value: Id, expected: Id, span: zx.Span) zx.Error!void {
    return self.expectRows(&.{value}, .{ .repeated = span }, .{ .repeated = expected });
}

pub const AssignmentTargets = union(enum) {
    repeated: Id,
    inferred: []const u32,
    declared: []const u32,
};

const AssignmentSpans = union(enum) {
    rows: []const zx.Span,
    repeated: zx.Span,
    fn at(self: AssignmentSpans, index: u64) zx.Span {
        return switch (self) {
            .rows => |spans| spans[@intCast(index)],
            .repeated => |span| span,
        };
    }
};

pub fn expectMany(self: *Self, values: []const Id, spans: []const zx.Span, targets: AssignmentTargets) zx.Error!void {
    std.debug.assert(values.len == spans.len);

    return self.expectRows(values, .{ .rows = spans }, targets);
}

pub fn expectFields(self: *Self, values: []const u32, targets: []const u32, span: zx.Span) zx.Error!void {
    return self.expectRows(@ptrCast(values), .{ .repeated = span }, .{ .inferred = targets });
}

fn expectRows(self: *Self, values: []const Id, spans: AssignmentSpans, targets: AssignmentTargets) zx.Error!void {
    const members = switch (targets) {
        .inferred, .declared => |ids| ids,
        .repeated => &.{},
    };

    std.debug.assert(targets == .repeated or values.len == members.len);

    if (values.len == 0) return;

    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxRegisterAssignmentSeries", "rx_register_assignment_series");

    const input: std.meta.Child(rule.Input) = .{
        .storage = &.{
            .keys = self.pending.assignments.items(.key),
            .parents = self.parents(),
            .buckets = self.pending.assignment_keys,
        },
        .values = @ptrCast(values),
        .targets = members,
        .repeated = if (targets == .repeated) @backingInt(targets.repeated) else null,
        .types = &.{ .kinds = self.types.items.kinds.items, .children = self.types.items.first.items },
        .declared = targets == .declared,
        .table = zx.columns.pointer(@FieldType(std.meta.Child(rule.Input), "table"), self.pending.known_types),
    };

    var arena = std.heap.ArenaAllocator.init(self.scratch);

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const result = rule.executeIn(scratch.allocator(), &input) catch |err| return registrationError(err);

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

        pending.assignments.appendAssumeCapacity(.{
            .value = @fromBackingInt(row.left),
            .expected = @fromBackingInt(row.right),
            .span = spans.at(row.span_index),
            .key = row.key,
        });
    }

    self.revision += result.rows.len;
}

pub fn requireValue(self: *Self, value: Id, span: zx.Span) zx.Error!void {
    return Bindings.requireValue(self, value, span);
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

pub fn OptionalTopology(comptime Request: type) type {
    const View = std.meta.Child(@FieldType(Request, "graph"));
    const OptionalTypes = std.meta.Child(@FieldType(View, "types"));

    return struct {
        graph: View,
        types: OptionalTypes,
        known: std.meta.Child(@FieldType(Request, "known")),
        pub fn bind(self: *@This(), source: *const Self) void {
            const rows = source.nodes.slice();

            self.bindTypes(source);

            self.known = source.knownView(@TypeOf(self.known));

            self.graph = .{
                .kinds = zx.columns.slice(@FieldType(View, "kinds"), @as([]const Nodes.Kind, rows.items(.kind))),
                .arguments = rows.items(.argument),
                .types = &self.types,
            };
        }

        pub fn bindTypes(self: *@This(), graph: *const Self) void {
            self.types = .{ .kinds = graph.types.items.kinds.items, .children = graph.types.items.first.items };
        }
    };
}

pub const Fields = struct {
    const Graph = Self;
    const Storage = @This();
    pub const Member = struct { name: []const u8, value: Graph.Id };
    const Table = std.MultiArrayList(Member);
    const Descriptor = @import("object_closure/replay.zig").Storage;
    // Node columns borrow these descriptors across hash table growth.
    const Buffer = struct { rows: Table.Slice, descriptor: Descriptor };
    pub const Buffers = std.AutoHashMapUnmanaged([*]const Graph.Id, *Buffer);

    pub const View = struct {
        names: []const []const u8 = &.{},
        values: []const Graph.Id = &.{},
        len: usize = 0,
        pub fn copyTo(self: View, destination: Storage) void {
            const columns = destination.buffer.?.rows;

            @memcpy(columns.items(.name)[0..self.len], self.names);
            @memcpy(columns.items(.value)[0..self.len], self.values);
        }

        pub fn at(self: View, index: usize) Member {
            return .{ .name = self.names[index], .value = self.values[index] };
        }
    };
    buffer: ?*Buffer = null,
    len: usize = 0,
    pub fn initRows(buffers: *Buffers, allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Storage {
        return grow(buffers, allocator, .{}, count, count);
    }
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

            const result: Storage = .{ .buffer = buffer, .len = count };

            if (before.len != 0) before.copyTo(result);

            return result;
        }

        existing.buffer.?.descriptor.published = count;

        return .{ .buffer = existing.buffer, .len = count };
    }
    pub fn storage(self: Storage) ?*const Descriptor {
        return if (self.buffer) |buffer| &buffer.descriptor else null;
    }

    pub fn view(self: Storage) View {
        const buffer = self.buffer orelse return .{};

        return .{
            .names = buffer.rows.items(.name)[0..self.len],
            .values = buffer.rows.items(.value)[0..self.len],
            .len = self.len,
        };
    }

    pub fn set(self: Storage, index: usize, name: []const u8, value: Graph.Id) void {
        self.buffer.?.rows.set(index, .{ .name = name, .value = value });
    }
};

const Unification = struct {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMergeUnification", "rx_merge_unification");
    const Input = std.meta.Child(rule.Input);
    const View = std.meta.Child(@FieldType(Input, "view"));
    const Forest = std.meta.Child(@FieldType(Input, "forest"));
    const KnownTypes = std.meta.Child(@FieldType(Forest, "known"));
    const Cursor = std.meta.Child(@typeInfo(@FieldType(Input, "cursor")).optional.child);
    const PushInput = std.meta.Child(@typeInfo(@FieldType(Input, "push")).optional.child);
    const FieldsInput = std.meta.Child(@typeInfo(@FieldType(Input, "fields")).optional.child);
    const ChildInput = std.meta.Child(@typeInfo(@FieldType(Input, "child")).optional.child);

    graph: *Self,
    span: zx.Span,
    view: View = undefined,
    forest: Forest = undefined,
    nodes: std.meta.Child(@FieldType(View, "graph")) = undefined,
    types: std.meta.Child(@FieldType(View, "types")) = undefined,
    known_types: KnownTypes = undefined,
    fn bind(self: *Unification) void {
        const graph = self.graph;
        const rows = graph.nodes.slice();
        const parent_rows = graph.parents();

        self.known_types = graph.knownView(KnownTypes);
        self.forest = .{ .parents = parent_rows, .known = &self.known_types };

        const kinds: []const Nodes.Kind = rows.items(.kind);

        self.nodes = .{
            .kinds = zx.columns.slice(@FieldType(@TypeOf(self.nodes), "kinds"), kinds),
            .members = rows.items(.members),
            .arguments = rows.items(.argument),
        };

        self.types = zx.columns.view(@TypeOf(self.types), graph.types.items.view());

        self.view = .{
            .parents = parent_rows,
            .graph = &self.nodes,
            .types = &self.types,
            .allowed = rows.items(.allowed),
            .fallback = rows.items(.fallback),
        };
    }
    fn run(graph: *Self, left: Id, right: Id, span: zx.Span) zx.Error!void {
        var arena = zx.Arena.init(graph.scratch);

        defer arena.deinit();

        var buffer: [4096]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        var work: Unification = .{ .graph = graph, .span = span };

        work.bind();

        try graph.occurs.ensure(graph.scratch, graph.nodes.len);

        var input: Input = .{
            .depth = 0,
            .view = &work.view,
            .forest = &work.forest,
            .seen_epoch = graph.occurs.epoch.items,
            .visit_epoch = graph.occurs.visit,
            .left = @backingInt(left),
            .right = @backingInt(right),
            .cursor = null,
            .push = null,
            .fields = null,
            .child = null,
        };

        var push_buf: PushInput = undefined;
        var fields_buf: FieldsInput = undefined;
        var child_buf: ChildInput = undefined;
        var cursor: ?*const Cursor = null;

        while (true) {
            const out = rule.executeIn(scratch.allocator(), &input) catch |err| return @import("frontend").project.executionError(err);

            graph.occurs.record(out.visit_epoch);

            cursor = out.cursor;
            input.visit_epoch = graph.occurs.visit;
            input.left = null;
            input.right = null;
            input.push = null;
            input.fields = null;
            input.child = null;
            input.cursor = cursor;

            switch (out.action) {
                .Done => {
                    if (out.publish) |effect| try publishNode(graph, span, effect, try publishMembers(graph, effect));

                    return;
                },
                .Reject => {
                    const issue = out.diagnostic.?;

                    return graph.reporter.fail(if (issue.depth) .unsupported else .type_mismatch, span, try graph.allocator.dupe(u8, issue.message));
                },
                .PushAlignment => {
                    const alignment = out.alignment.?;

                    push_buf = .{
                        .frame = out.frame.?,
                        .position = out.position,
                        .existing = alignment.existing_names orelse graph.mutableFields(alignment.existing_values).view().names,
                        .incoming = graph.mutableFields(alignment.incoming_values).view().names,
                    };

                    input.push = &push_buf;
                },
                .DescribeFields => {
                    const frame = out.frame.?;
                    const left_fields = graph.mutableFields(frame.left_members);
                    const right_fields = graph.mutableFields(frame.right_members).view();

                    fields_buf = .{
                        .left_names = left_fields.view().names,
                        .field_names = right_fields.names,
                        .field_values = @ptrCast(right_fields.values),
                        .prefix = left_fields.len,
                        .field_capacity = if (left_fields.buffer) |buffer_ptr| buffer_ptr.rows.len else 0,
                        .published = if (left_fields.buffer) |buffer_ptr| buffer_ptr.descriptor.published else 0,
                    };

                    input.fields = &fields_buf;
                },
                .PublishFields => {
                    const left_fields = graph.mutableFields(out.frame.?.left_members);
                    const merged = try publishFields(graph, left_fields, out.length, out.capacity, out.additions);

                    try publishNode(graph, span, out.publish.?, @ptrCast(merged));
                },
                .Publish => try publishNode(graph, span, out.publish.?, try publishMembers(graph, out.publish.?)),
                .Intern => {
                    const scan = out.scan.?;
                    const id = @backingInt(try graph.known(@fromBackingInt(scan.right), span));

                    work.bind();

                    try graph.occurs.ensure(graph.scratch, graph.nodes.len);

                    input.seen_epoch = graph.occurs.epoch.items;
                    child_buf = .{ .scan = scan, .right = id };
                    input.child = &child_buf;
                },
                .Step => {},
            }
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
        var parent = effect.parent;
        var child = effect.child;

        if (parent != child) {
            const ranks = rows.items(.rank);

            if (ranks[parent] < ranks[child]) {
                const swap = parent;
                parent = child;
                child = swap;
            }

            if (ranks[parent] == ranks[child]) ranks[parent] += 1;
        }

        const kinds = rows.items(.kind);
        const prev_parent = kinds[parent];
        const prev_child = if (parent != child) kinds[child] else prev_parent;
        const kind: Nodes.Kind = @fromBackingInt(@intCast(@backingInt(effect.kind)));
        const keys = rows.items(.readiness_key);
        const producers = rows.items(.readiness_producer);
        const child_key = if (parent != child) keys[child] else null;
        const child_producer = parent != child and producers[child];

        if (keys[parent] != null or child_key != null) {
            const parent_watched = keys[parent] != null;
            const child_watched = child_key != null;

            const rewired = parent_watched and (child_watched or child_producer) or
                child_watched and producers[parent];

            const was_known = kinds[if (parent_watched) parent else child] == .Known;

            graph.object_topology += @intFromBool(rewired);
            graph.object_revision += @intFromBool(rewired or was_known != (kind == .Known));

            if (keys[parent] == null) keys[parent] = child_key;
            if (parent != child) keys[child] = null;
        }

        producers[parent] = producers[parent] or child_producer;
        kinds[parent] = kind;

        rows.items(.argument)[parent] = effect.argument;
        rows.items(.members)[parent] = members;
        rows.items(.field_storage)[parent] = if (rows.items(.kind)[parent] == .Object) graph.mutableFields(members).storage() else null;

        if (parent != child) graph.parents()[child] = parent;

        rows.items(.fallback)[parent] = effect.fallback;

        if (effect.allowed) |mask| rows.items(.allowed)[parent] = mask;
        if (kind == .Known and effect.argument == @backingInt(Types.scalarId(.void))) graph.void_revision += 1;
        if (graph.watchlist) |*wl| wl.onMerge(rows, parent, child, prev_parent, prev_child, kind);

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
    const Query = std.meta.Child(rule.Input);
    const Response = valueType(rule.Output);
    pub const Domain = enum { numeric, signed, floating };
    pub const Shape = enum { open, scalar, concrete, structure };
    pub const Issue = enum { none, empty, operator, structure };
    pub const Form = @typeInfo(@FieldType(Response, "form")).optional.child;
    pub const Number = struct { allowed: Mask, fallback: zx.ir.Scalar };
    pub const Operator = struct { form: Form, allowed: ?Mask = null, use_hint: bool = false };
    pub const Restriction = struct { allowed: Mask, issue: Issue };
    pub const Constraints = struct { allowed: ?Mask, fallback: ?zx.ir.Scalar };

    comptime {
        for (std.enums.values(zx.ir.Scalar)) |scalar_type| {
            if (Mask.Indexer.indexOf(scalar_type) != @backingInt(scalar_type)) @compileError("scalar mask indices must match the shared scalar codes");
        }
    }

    pub fn domain(kind: Domain) Mask {
        const result = query(.{
            .domain = switch (kind) {
                .numeric => .Numeric,
                .signed => .Signed,
                .floating => .Floating,
            },
            .literal = null,
            .operator = null,
        });

        return fromBits(result.allowed.?);
    }

    pub fn literal(text: []const u8, negative: bool) Number {
        const result = query(.{
            .domain = null,
            .literal = &.{ .text = text, .negative = negative },
            .operator = null,
        });

        return .{ .allowed = fromBits(result.allowed.?), .fallback = @fromBackingInt(@intCast(result.fallback.?)) };
    }
    pub fn operator(value: zx.syntax.Operator) Operator {
        const result = query(.{
            .domain = null,
            .literal = null,
            .operator = @tagName(value),
        });

        return .{
            .form = result.form.?,
            .allowed = if (result.allowed) |value_bits| fromBits(value_bits) else null,
            .use_hint = result.use_hint.?,
        };
    }

    fn fromBits(value: u64) Mask {
        return .{ .bits = .{ .mask = @intCast(value) } };
    }

    fn valueType(comptime Abi: type) type {
        return if (@typeInfo(Abi) == .pointer) std.meta.Child(Abi) else Abi;
    }

    fn query(input: Query) Response {
        var bytes: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&bytes);
        const result = rule.executeIn(scratch.allocator(), &input) catch unreachable;

        return if (@typeInfo(rule.Output) == .pointer) result.* else result;
    }

    const Graph = Self;
    const restriction = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScalarRestriction", "rx_scalar_restriction");
    const RestrictionInput = std.meta.Child(restriction.Input);
    const RestrictionTarget = std.meta.Child(@FieldType(RestrictionInput, "target"));
    pub const RestrictionView = std.meta.Child(@FieldType(RestrictionTarget, "graph"));

    pub fn borrowRestriction(graph: *const Graph, parent_rows: []const u32) RestrictionView {
        const rows = graph.nodes.slice();
        const types = &graph.types.items;

        return .{
            .parents = parent_rows,
            .kinds = rows.items(.kind),
            .arguments = rows.items(.argument),
            .allowed = rows.items(.allowed),
            .type_kinds = types.kinds.items,
            .type_arguments = types.first.items,
        };
    }

    pub fn applyRestriction(graph: *Graph, id: Graph.Id, allowed: Mask, span: zx.Span) zx.Error!void {
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const input: RestrictionInput = .{
            .target = &.{ .graph = &borrowRestriction(graph, graph.parents()), .node = @backingInt(id) },
            .requested = allowed.bits.mask,
        };

        const outcome = zx.columns.invoke(restriction.executeIn, scratch.allocator(), &input) catch unreachable;

        if (outcome.allowed) |mask| graph.nodes.items(.allowed)[outcome.root] = mask;
        if (outcome.changed) graph.revision += 1;
        if (outcome.message) |text| return graph.reporter.fail(.type_mismatch, span, text);
    }
};

pub const FieldAccess = struct {
    const Graph = Self;
    const execution = @import("../project.zig").execution;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxReadField", "rx_read_field");
    const Input = std.meta.Child(rule.Input);
    const Site = std.meta.Child(@FieldType(Input, "site"));
    const Receiver = std.meta.Child(@FieldType(Site, "receiver"));
    const Members = std.meta.Child(@FieldType(Site, "members"));

    pub const Frame = struct {
        graph: *Graph,
        target: Graph.Id,
        root_id: Graph.Id,
        span: zx.Span,
        site: Site = undefined,
        receiver: Receiver = undefined,
        members: Members = undefined,
        pub fn prepare(self: *Frame, previous: ?*const View.Extent) View.Summary {
            const summary = View.describe(self.graph, self.root_id, previous);
            self.receiver = zx.columns.view(Receiver, summary);
            self.members = zx.columns.view(Members, summary);

            self.site = .{
                .receiver = &self.receiver,
                .members = &self.members,
                .prefix = summary.prefix,
                .capacity = summary.capacity,
                .published = summary.published,
            };

            return summary;
        }
    };

    fn read(graph: *Graph, target: Graph.Id, root_id: Graph.Id, name: []const u8, span: zx.Span, allow_open: bool) zx.Error!Graph.Id {
        var arena = std.heap.ArenaAllocator.init(graph.scratch);

        defer arena.deinit();

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        var frame: Frame = .{ .graph = graph, .target = target, .root_id = root_id, .span = span };
        _ = frame.prepare(null);

        const input: Input = .{ .site = &frame.site, .name = name, .open = allow_open };
        const outcome = rule.executeIn(scratch.allocator(), &input) catch |err| return @import("frontend").project.executionError(err);

        return applyOutcome(&frame, outcome);
    }
    pub fn applyOutcome(frame: *Frame, outcome: anytype) zx.Error!Graph.Id {
        return switch (outcome.action) {
            .Return => @fromBackingInt(outcome.value),
            .AppendMember => @fromBackingInt(try appendFieldMember(frame, outcome.name.?, outcome.capacity, outcome.revise)),
            .DeferLength => {
                const id = try frame.graph.add(.unknown, frame.span);

                try appendLengthProjection(frame, @backingInt(id));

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
        const existing = graph.mutableFields(frame.members.values);
        const count = existing.len + 1;
        const next = try Graph.Fields.grow(&graph.field_buffers, graph.allocator, existing, count, if (capacity) |size| std.math.cast(usize, size) orelse return error.OutOfMemory else null);

        next.set(existing.len, owned_name, value);

        Nodes.setShape(graph, @backingInt(frame.root_id), .{ .object = next.view() });

        graph.revision += @intFromBool(revise);

        return @backingInt(value);
    }
    fn appendLengthProjection(frame: *Frame, value: u32) std.mem.Allocator.Error!void {
        const pending = &frame.graph.pending;

        try pending.lengths.append(pending.allocator, .{
            .target = frame.target,
            .value = @fromBackingInt(value),
            .span = frame.span,
        });

        if (frame.graph.watchlist != null) try @import("../project/constraints/watchlist_run.zig").appendLength(frame.graph, pending.lengths.len - 1, @backingInt(frame.target));
    }

    pub const length_name = "length";

    pub fn field(graph: *Graph, target: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id {
        return at(graph, target, graph.root(target), name, span);
    }

    pub fn at(graph: *Graph, target: Graph.Id, root_id: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id {
        return read(graph, target, root_id, name, span, false);
    }

    pub fn open(graph: *Graph, root_id: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id {
        return read(graph, root_id, root_id, name, span, true);
    }
    pub const View = struct {
        const entry = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxObjectView", "rx_object_view");
        const ViewInput = std.meta.Child(entry.Input);
        const TypeRows = std.meta.Child(@FieldType(ViewInput, "types"));
        const Summary = std.meta.Child(entry.Output);
        pub const Mode = @FieldType(Summary, "mode");
        pub const Extent = std.meta.Child(std.meta.Child(@FieldType(ViewInput, "previous")));

        pub fn describe(graph: *const Graph, root_id: Graph.Id, previous: ?*const Extent) Summary {
            const index = @backingInt(root_id);
            const rows = graph.nodes.slice();
            const kind = rows.items(.kind)[index];
            const types = zx.columns.view(TypeRows, graph.types.items.view());
            const inferred = if (kind == .Object) graph.mutableFields(rows.items(.members)[index]) else Fields{};
            const columns = inferred.view();

            const input: ViewInput = .{
                .kind = kind,
                .argument = rows.items(.argument)[index],
                .restricted = rows.items(.allowed)[index] != null,
                .inferred_count = columns.len,
                .inferred = if (inferred.buffer) |buffer| &.{
                    .names = columns.names,
                    .values = @ptrCast(columns.values),
                    .capacity = buffer.rows.len,
                    .published = buffer.descriptor.published,
                } else null,
                .types = &types,
                .previous = previous,
            };

            var buffer: [512]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            return (entry.executeIn(scratch.allocator(), &input) catch unreachable).*;
        }
    };
};

pub const Resolution = struct {
    const Graph = Self;
    const frontend = @import("frontend");
    const Writer = frontend.type_publication_view;
    const Validation = std.meta.Child(@FieldType(@import("../project/constraints.zig").Solver.Solve, "validation"));
    const Session = std.meta.Child(@FieldType(Validation, "resolver"));
    const View = std.meta.Child(@FieldType(Session, "graph"));
    const Tables = std.meta.Child(@FieldType(Session, "tables"));
    const Table = std.meta.Child(@FieldType(Tables, "base"));
    const empty_table = zx.ir.TypeTable.borrow(Table, .{});

    pub const Cursor = struct {
        graph: *Graph = undefined,
        rows: Nodes.Storage.Slice = undefined,
        graph_view: View = undefined,
        view: Session = undefined,
        tables: Tables = undefined,
        base: Table = undefined,
        pub fn bind(self: *Cursor, graph: *Graph, _: *zx.memory.ArenaScope) void {
            const rows = graph.nodes.slice();
            const kinds: []const Nodes.Kind = rows.items(.kind);
            self.graph = graph;
            self.rows = rows;

            comptime std.debug.assert(@sizeOf(Nodes.Kind) == @sizeOf(u8));

            self.graph_view = .{
                .kinds = zx.columns.slice(@FieldType(View, "kinds"), kinds),
                .arguments = rows.items(.argument),
                .members = rows.items(.members),
                .allowed = rows.items(.allowed),
                .fallback = rows.items(.fallback),
                .fields = rows.items(.field_storage),
            };

            self.base = zx.ir.TypeTable.borrow(Table, graph.types.items.view());
            self.tables = .{ .base = &self.base, .delta = &empty_table };

            self.view = .{
                .graph = &self.graph_view,
                .parents = graph.parents(),
                .tables = &self.tables,
            };
        }
    };
    pub fn apply(frame: *Cursor, outcome: anytype) zx.Error!void {
        switch (outcome.kind) {
            .Complete => {},
            .Prepare => unreachable,
            .Record => {
                if (outcome.publication) |plan| {
                    try publishType(frame.graph, plan);

                    frame.base = zx.ir.TypeTable.borrow(Table, frame.graph.types.items.view());
                }

                recordType(frame, outcome.node, outcome.type_id.?);
            },
            .Reject => return reportFailure(frame, outcome.node, outcome.code.?, outcome.message.?),
            .RejectType => return frontend.reportTypeConstruction(&frame.graph.types, .{ .start = 0, .end = 0 }, outcome.code.?, outcome.message.?),
        }
    }
    fn recordType(frame: *Cursor, node: u32, type_id: u32) void {
        const graph = frame.graph;

        frame.rows.items(.argument)[node] = type_id;
        frame.rows.items(.kind)[node] = .Known;

        if (type_id == @backingInt(Types.scalarId(.void))) graph.void_revision += 1;
        if (graph.watchlist) |*wl| wl.wake(frame.rows, node);

        graph.object_revision += @intFromBool(frame.rows.items(.readiness_key)[node] != null);
    }
    fn reportFailure(frame: *Cursor, node: u32, code: []const u8, message: []const u8) zx.Error!void {
        const tag = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), code) orelse unreachable;

        return frame.graph.reporter.fail(tag, frame.rows.items(.span)[node], message);
    }
    fn publishType(graph: *Graph, plan: anytype) std.mem.Allocator.Error!void {
        var writer: Writer = undefined;

        writer.init(.{
            .allocator = graph.types.allocator,
            .payload = graph.types.allocator,
            .types = &graph.types.items,
            .origins = null,
            .text_mode = .Borrow,
        });

        try writer.commit(plan);
    }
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
const QueryInput = std.meta.Child(query_rule.Input);
const QueryView = std.meta.Child(@FieldType(QueryInput, "view"));

pub fn hintOptional(graph: *Self, source: Id) zx.Error!?Id {
    return queryOptional(graph, source, .Hint, null);
}

fn queryOptional(graph: *Self, source: Id, mode: @FieldType(QueryInput, "mode"), span: ?zx.Span) zx.Error!?Id {
    var topology: OptionalTopology(QueryView) = undefined;

    topology.bind(graph);

    const input: QueryInput = .{
        .view = &.{
            .graph = &topology.graph,
            .known = zx.columns.pointer(@FieldType(QueryView, "known"), graph.pending.known_types),
            .parents = graph.parents(),
            .allowed = graph.nodes.items(.allowed),
        },
        .mode = mode,
        .value = @backingInt(source),
    };

    var arena = std.heap.ArenaAllocator.init(graph.scratch);

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const result = query_rule.executeIn(scratch.allocator(), &input) catch |err| return registrationError(err);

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
