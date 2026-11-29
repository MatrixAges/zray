const std = @import("std");
const zx = @import("zx");
const Types = @import("frontend").types;
const Known = @import("known.zig");
const Nodes = @import("nodes.zig");
const generated = @import("rx_options").generated_graph;
const Self = @This();
pub const Id = enum(u32) { _ };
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
/// Changes that affect the roots or known types seen by object rules.
object_revision: u64 = 0,
const Assignment = struct { value: Id, expected: Id, span: zx.Span, key: u64 = 0 };
const AssignmentIndex = if (generated) []u32 else std.AutoHashMapUnmanaged([2]Id, void);
const Length = struct { target: Id, value: Id, span: zx.Span };

const Constraints = struct {
    allocator: std.mem.Allocator,
    lengths: std.MultiArrayList(Length) = .empty,
    indexes: std.MultiArrayList(@import("sequences.zig").Index) = .empty,
    value_uses: std.MultiArrayList(Bindings.Use) = .empty,
    binding_collisions: std.MultiArrayList(Bindings.Collision) = .empty,
    binding_lookups: std.MultiArrayList(Bindings.Lookup) = .empty,
    assignments: std.MultiArrayList(Assignment) = .empty,
    assignment_keys: AssignmentIndex = if (generated) &.{} else .empty,
    constructions: std.MultiArrayList(@import("objects.zig").Object) = .empty,
    construction_parts: std.MultiArrayList(@import("objects.zig").Part) = .empty,
    selections: std.MultiArrayList(@import("objects.zig").Projection.Selection) = .empty,
    sequences: std.MultiArrayList(@import("sequences.zig").Sequence) = .empty,
    nonnull: std.MultiArrayList(NonNullProjection) = .empty,
    known_types: Known = .{},
};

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
    return Fields.fromValues(&self.field_buffers, @ptrCast(column));
}

pub const add = Nodes.append;
pub const known = Known.intern;

pub fn scalar(self: *Self, value: zx.ir.Scalar, span: zx.Span) zx.Error!Id {
    return self.known(Types.scalarId(value), span);
}

pub fn root(self: *const Self, id: Id) Id {
    const links = self.parents();
    const index = @backingInt(id);
    const first = links[index];

    if (first == index or links[first] == first) return @fromBackingInt(first);
    if (comptime !@import("rx_options").generated_graph) return @fromBackingInt(@import("unify/seed.zig").compressRoot(links, index, first));

    var empty = std.heap.FixedBufferAllocator.init(&.{});

    const result = @import("generated_rx_forest_root").executeValue(empty.allocator(), .{
        .parents = links,
        .value = index,
    }) catch unreachable;

    return @fromBackingInt(result);
}

pub fn parents(self: *const Self) []u32 {
    return self.nodes.items(.parent);
}

pub fn shape(self: *const Self, id: Id) Shape {
    return self.shapeAt(@backingInt(self.root(id)));
}

pub fn shapeAt(self: *const Self, index: usize) Shape {
    return Nodes.shape(self.nodes.slice(), index);
}

pub fn nodeAt(self: *const Self, index: usize) Node {
    return Nodes.get(self.nodes.slice(), index);
}

pub fn setShape(self: *Self, index: usize, value: Shape) void {
    Nodes.setShape(self.nodes.slice(), index, value);
}

pub fn unify(self: *Self, left: Id, right: Id, span: zx.Span) zx.Error!void {
    if (comptime @import("rx_options").generated_graph) return Unification.run(self, left, right, span);

    return @import("unify/seed.zig").merge(self, left, right, span, 0);
}

pub fn expect(self: *Self, value: Id, expected: Id, span: zx.Span) zx.Error!void {
    if (comptime !generated) return @import("assignment/seed/base.zig").register(self, value, expected, span);

    return self.expectMany(&.{value}, &.{span}, .{ .repeated = expected });
}

pub const AssignmentTargets = union(enum) {
    repeated: Id,
    inferred: []const u32,
    declared: []const u32,
};

pub fn expectMany(self: *Self, values: []const Id, spans: []const zx.Span, targets: AssignmentTargets) zx.Error!void {
    const members = switch (targets) {
        .inferred, .declared => |ids| ids,
        .repeated => &.{},
    };

    std.debug.assert(values.len == spans.len);
    std.debug.assert(targets == .repeated or values.len == members.len);

    if (values.len == 0) return;

    const Rows = AssignmentRows;
    const rule = Rows.rule;
    const initial = @import("../project.zig").execution.snapshot(std.meta.Child(Rows.Store), .{ .registration_step = .Append });
    var store: Rows.Store = &initial;
    var rows: Rows = .{ .graph = self, .spans = spans, .store_0 = &store };

    rows.bindRows();

    if (targets == .declared) rows.bindKnown();

    const input: Rows.Input = .{
        .storage = &rows.storage,
        .position = self.pending.assignments.len,
        .values = @ptrCast(values),
        .targets = members,
        .repeated = if (targets == .repeated) @backingInt(targets.repeated) else null,
        .known = if (targets == .declared) &rows.known_types else null,
    };

    var arena = std.heap.ArenaAllocator.init(self.scratch);

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    return rule.executeIn(scratch.allocator(), &input, &rows) catch |err| switch (@as(anyerror, err)) {
        error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => @import("frontend").project.executionError(err),
    };
}

const AssignmentRows = struct {
    const rule = @import("generated_rx_register_assignment_series");
    const Input = std.meta.Child(rule.Input);
    const Storage = std.meta.Child(@FieldType(Input, "storage"));
    const KnownTypes = std.meta.Child(@typeInfo(@FieldType(Input, "known")).optional.child);
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    graph: *Self,
    spans: []const zx.Span,
    store_0: *Store = undefined,
    known_types: KnownTypes = undefined,
    storage: Storage = undefined,
    fn bindRows(self: *AssignmentRows) void {
        const pending = &self.graph.pending.assignments;
        var reserved = pending.slice();
        reserved.len = reserved.capacity;
        const keys = reserved.items(.key);

        self.storage = .{
            .keys = keys,
            .parents = self.graph.parents(),
            .buckets = self.graph.pending.assignment_keys,
            .capacity = keys.len,
        };
    }
    fn bindKnown(self: *AssignmentRows) void {
        self.storage.parents = self.graph.parents();
        self.known_types = self.graph.pending.known_types.borrow(KnownTypes);
    }
    pub fn commit(self: *AssignmentRows, pending: rule.zx_pending) zx.Error!void {
        const effect = pending.store_0 orelse return;
        const graph = self.graph;
        const constraints = &graph.pending;

        switch (effect.registration_step) {
            .Overflow => return error.OutOfMemory,
            .Grow => {
                try constraints.assignments.ensureUnusedCapacity(constraints.allocator, 1);

                self.bindRows();
            },
            .ReplaceIndex => {
                const fresh = try constraints.allocator.dupe(u32, effect.buckets.?);

                constraints.allocator.free(constraints.assignment_keys);

                constraints.assignment_keys = fresh;
                self.storage.buckets = fresh;
            },
            .Append => {
                const row = effect.row.?;
                const index: u32 = @intCast(constraints.assignments.len);

                constraints.assignments.appendAssumeCapacity(.{
                    .value = @fromBackingInt(row.left),
                    .expected = @fromBackingInt(row.right),
                    .span = self.spans[@intCast(row.span_index)],
                    .key = row.key,
                });

                constraints.assignment_keys[@intCast(row.slot)] = index;

                graph.revision += 1;

                self.bindRows();
            },
            .RegisterTarget => {
                _ = try graph.known(@fromBackingInt(effect.type_id.?), self.spans[@intCast(effect.span_index.?)]);

                self.bindKnown();
            },
        }
    }
};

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
        parents: []u32,
        pub fn bind(self: *@This(), graph: *const Self) void {
            const rows = graph.nodes.slice();
            const kinds: []const Nodes.Kind = rows.items(.kind);

            self.bindTypes(graph);

            self.graph = .{
                .kinds = zx.columns.slice(@FieldType(View, "kinds"), kinds),
                .arguments = rows.items(.argument),
                .types = &self.types,
            };

            self.known = graph.pending.known_types.borrow(@TypeOf(self.known));
            self.parents = graph.parents();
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
    pub const Buffers = std.AutoHashMapUnmanaged([*]const Graph.Id, [*]u8);
    const Name = []const u8;
    const Header = extern struct { capacity: u32, published: u32 };
    const row_bytes = @sizeOf(Name) + @sizeOf(Graph.Id);

    pub const Layout = struct {
        prefix: u64,
        capacity: u64,
        published: u64,
    };
    pub const View = struct {
        bytes: [*]const u8 = undefined,
        len: usize = 0,
        pub fn names(self: View) []const []const u8 {
            if (self.len == 0) return &.{};

            const start = self.bytes - @as(usize, self.header().capacity) * @sizeOf(Name);

            return @as([*]const Name, @ptrCast(@alignCast(start)))[0..self.len];
        }

        pub fn values(self: View) []const Graph.Id {
            if (self.len == 0) return &.{};

            return @as([*]const Graph.Id, @ptrCast(@alignCast(self.bytes + @sizeOf(Header))))[0..self.len];
        }
        pub fn copyTo(self: View, destination: Storage) void {
            @memcpy(destination.nameColumn()[0..self.len], self.names());
            @memcpy(destination.valueColumn()[0..self.len], self.values());
        }
        pub fn at(self: View, index: usize) Member {
            return .{ .name = self.names()[index], .value = self.values()[index] };
        }

        fn header(self: View) *const Header {
            return @ptrCast(@alignCast(self.bytes));
        }
    };
    bytes: [*]u8 = undefined,
    len: usize = 0,
    pub fn initRows(buffers: *Buffers, allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Storage {
        const fields = try allocate(buffers, allocator, count, count);

        if (count != 0) fields.header().published = @intCast(count);

        return fields;
    }

    pub fn layout(fields: Storage) Layout {
        const header_value = if (fields.len == 0) Header{ .capacity = 0, .published = 0 } else fields.header().*;

        return .{
            .prefix = fields.len,
            .capacity = header_value.capacity,
            .published = header_value.published,
        };
    }
    pub fn grow(buffers: *Buffers, allocator: std.mem.Allocator, existing: Storage, count: usize, capacity: ?usize) std.mem.Allocator.Error!Storage {
        if (capacity) |size| {
            const next = try allocate(buffers, allocator, count, size);

            if (existing.len != 0) existing.copyTo(next);
            if (count != 0) next.header().published = @intCast(count);

            return next;
        }

        var resized = existing;

        resized.len = count;

        if (count != 0) resized.header().published = @intCast(count);

        return resized;
    }
    fn allocate(buffers: *Buffers, allocator: std.mem.Allocator, count: usize, capacity: usize) std.mem.Allocator.Error!Storage {
        if (capacity == 0) return .{};

        const reserved = std.math.cast(u32, capacity) orelse return error.OutOfMemory;
        const rows = std.math.mul(usize, capacity, row_bytes) catch return error.OutOfMemory;
        const size = std.math.add(usize, rows, @sizeOf(Header)) catch return error.OutOfMemory;
        const storage = try allocator.alignedAlloc(u8, .of(Name), size);
        const fields: Storage = .{ .bytes = storage.ptr + capacity * @sizeOf(Name), .len = count };

        fields.header().capacity = reserved;

        try buffers.put(allocator, fields.valuePtr(), fields.bytes);

        return fields;
    }

    /// Reconstruct a read-only descriptor from the complete value column of this layout.
    pub fn viewFromValues(column: []const Graph.Id) View {
        if (column.len == 0) return .{};

        const data: [*]const u8 = @ptrCast(column.ptr);

        return .{ .bytes = data - @sizeOf(Header), .len = column.len };
    }
    pub fn fromValues(buffers: *const Buffers, column: []const Graph.Id) Storage {
        if (column.len == 0) return .{};

        return .{ .bytes = buffers.get(column.ptr).?, .len = column.len };
    }

    pub fn view(self: Storage) View {
        return .{ .bytes = self.bytes, .len = self.len };
    }
    pub fn names(self: Storage) []const []const u8 {
        return self.nameColumn();
    }

    pub fn values(self: Storage) []const Graph.Id {
        return self.valueColumn();
    }

    pub fn set(self: Storage, index: usize, name: []const u8, value: Graph.Id) void {
        self.nameColumn()[index] = name;
        self.valueColumn()[index] = value;
    }

    pub fn copyTo(self: Storage, destination: Storage) void {
        @memcpy(destination.nameColumn()[0..self.len], self.names());
        @memcpy(destination.valueColumn()[0..self.len], self.values());
    }

    pub fn nameColumn(self: Storage) []Name {
        if (self.len == 0) return &.{};

        const start = self.bytes - @as(usize, self.header().capacity) * @sizeOf(Name);

        return @as([*]Name, @ptrCast(@alignCast(start)))[0..self.len];
    }

    pub fn valueColumn(self: Storage) []Graph.Id {
        if (self.len == 0) return &.{};

        return self.valuePtr()[0..self.len];
    }

    fn valuePtr(self: Storage) [*]Graph.Id {
        return @ptrCast(@alignCast(self.bytes + @sizeOf(Header)));
    }

    fn header(self: Storage) *Header {
        return @ptrCast(@alignCast(self.bytes));
    }
};

const Unification = struct {
    const rule = @import("generated_rx_merge_unification");
    const Input = std.meta.Child(rule.Input);
    const View = std.meta.Child(@FieldType(Input, "view"));
    const Forest = std.meta.Child(@FieldType(Input, "forest"));
    const ScalarInput = std.meta.Child(@FieldType(Input, "scalar"));
    const KnownTypes = std.meta.Child(@FieldType(Forest, "known"));
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    graph: *Self,
    span: zx.Span,
    view: View = undefined,
    forest: Forest = undefined,
    scalar: ScalarInput = undefined,
    nodes: std.meta.Child(@FieldType(View, "graph")) = undefined,
    types: std.meta.Child(@FieldType(View, "types")) = undefined,
    known_types: KnownTypes = undefined,
    reply: *std.meta.Child(Store),
    store_0: *Store,
    fn bind(self: *Unification) void {
        const graph = self.graph;
        const rows = graph.nodes.slice();
        const types = &graph.types.items;
        const parent_rows = graph.parents();

        self.scalar = zx.columns.view(ScalarInput, ScalarRules.borrowRestriction(graph, parent_rows));
        self.known_types = graph.pending.known_types.borrow(KnownTypes);
        self.forest = .{ .parents = parent_rows, .known = &self.known_types };

        const kinds: []const Nodes.Kind = rows.items(.kind);

        self.nodes = .{
            .kinds = zx.columns.slice(@FieldType(@TypeOf(self.nodes), "kinds"), kinds),
            .members = rows.items(.members),
            .arguments = rows.items(.argument),
        };

        self.types = .{
            .kinds = types.kinds.items,
            .arguments = types.first.items,
            .sizes = types.second.items,
            .children = types.children.items,
            .field_names = types.field_names.items,
            .field_values = types.field_types.items,
        };

        self.view = .{
            .parents = parent_rows,
            .graph = &self.nodes,
            .types = &self.types,
            .kind_bytes = std.mem.sliceAsBytes(rows.items(.kind)),
            .allowed = rows.items(.allowed),
            .fallback = rows.items(.fallback),
        };
    }

    const ScalarRules = Self.Scalar;

    fn run(graph: *Self, left: Id, right: Id, span: zx.Span) zx.Error!void {
        const execution = @import("../project.zig").execution;

        var reply = execution.snapshot(std.meta.Child(Store), .{
            .step = .ReadAlignment,
            .id = @as(u32, 0),
            .merged = @as([]const u32, &.{}),
            .left_names = @as([]const []const u8, &.{}),
            .field_names = @as([]const []const u8, &.{}),
            .field_values = @as([]const u32, &.{}),
            .prefix = @as(u64, 0),
            .field_capacity = @as(u64, 0),
            .published = @as(u64, 0),
        });

        var store: Store = &reply;
        var work: Unification = .{ .graph = graph, .span = span, .reply = &reply, .store_0 = &store };

        work.bind();

        var arena = std.heap.ArenaAllocator.init(graph.scratch);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const result = rule.executeIn(scratch.allocator(), &.{
            .left = @backingInt(left),
            .right = @backingInt(right),
            .forest = &work.forest,
            .scalar = &work.scalar,
            .view = &work.view,
            .depth = 0,
        }, &work) catch |err| return switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => @import("frontend").project.executionError(err),
        };

        if (result) |issue| return graph.reporter.fail(if (issue.depth) .unsupported else .type_mismatch, span, issue.message);
    }
    pub fn commit(self: *Unification, pending: rule.zx_pending) zx.Error!void {
        const effect = pending.store_0 orelse return;
        const graph = self.graph;
        const reply = self.reply;

        switch (effect.step) {
            .ReadAlignment => {
                reply.left_names = effect.existing_names orelse Fields.viewFromValues(@ptrCast(effect.existing_values.?)).names();
                reply.field_names = Fields.viewFromValues(@ptrCast(effect.incoming_values.?)).names();
            },
            .DescribeFields => {
                const left = graph.mutableFields(effect.existing_values.?);
                const right = Fields.viewFromValues(@ptrCast(effect.incoming_values.?));
                const layout = Fields.layout(left);
                reply.field_names = right.names();
                reply.field_values = @ptrCast(right.values());
                reply.prefix = layout.prefix;
                reply.field_capacity = layout.capacity;
                reply.published = layout.published;
            },
            .PublishFields => {
                const left = graph.mutableFields(effect.existing_values.?);
                reply.merged = @ptrCast(try publishFields(graph, left, effect.length.?, effect.capacity, effect.additions.?));
            },
            .PublishShape => {
                const rows = graph.nodes.slice();
                const parent = effect.parent.?;
                const child = effect.child.?;

                rows.items(.kind)[parent] = @fromBackingInt(@intCast(effect.kind.?));
                rows.items(.argument)[parent] = effect.argument.?;
                rows.items(.members)[parent] = effect.members.?;

                if (parent != child) graph.parents()[child] = parent;
            },
            .PublishConstraints => {
                const rows = graph.nodes.slice();
                const parent = effect.parent.?;

                rows.items(.fallback)[parent] = effect.fallback;

                if (effect.allowed) |mask| rows.items(.allowed)[parent] = mask;

                graph.revision += 1;
                graph.object_revision += 1;

                if (effect.message) |message| return graph.reporter.fail(.type_mismatch, self.span, message);
            },
            .Intern => {
                reply.id = @backingInt(try graph.known(@fromBackingInt(effect.type_id.?), self.span));

                self.bind();
            },
        }
    }
    fn publishFields(graph: *Self, left: Fields, length: u64, reserved: ?u64, additions: anytype) std.mem.Allocator.Error![]const Id {
        if (length == left.len) return left.values();

        const capacity = if (reserved) |size| std.math.cast(usize, size) orelse return error.OutOfMemory else null;
        const published = try Fields.grow(&graph.field_buffers, graph.allocator, left, @intCast(length), capacity);

        for (additions) |item| {
            published.set(@intCast(item.position), item.name, @fromBackingInt(item.value));
        }

        return published.values();
    }
};

pub const Scalar = struct {
    const seed = @import("scalar/seed.zig");
    const enabled = @import("rx_options").generated_graph;
    const rule = if (enabled) @import("generated_rx_scalar_operator") else void;
    const Query = if (enabled) std.meta.Child(rule.Input) else void;
    const Response = if (enabled) valueType(rule.Output) else void;
    pub const Domain = enum { numeric, signed, floating };
    pub const Shape = enum { open, scalar, concrete, structure };
    pub const Issue = enum { none, empty, operator, structure };
    pub const Form = if (enabled) @typeInfo(@FieldType(Response, "form")).optional.child else enum { And, Or, Coalesce, Compare, Arithmetic, Not, NegativeLiteral, Negative, Conditional };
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
        if (comptime !enabled) return seed.domain(kind);

        const result = query(.{
            .domain = switch (kind) {
                .numeric => .Numeric,
                .signed => .Signed,
                .floating => .Floating,
            },
            .literal = null,
            .operator = null,
            .fallback = null,
        });

        return fromBits(result.allowed.?);
    }

    pub fn literal(text: []const u8, negative: bool) Number {
        if (comptime !enabled) return seed.literal(text, negative);

        const result = query(.{
            .domain = null,
            .literal = &.{ .text = text, .negative = negative },
            .operator = null,
            .fallback = null,
        });

        return .{ .allowed = fromBits(result.allowed.?), .fallback = @fromBackingInt(@intCast(result.fallback.?)) };
    }
    pub fn operator(value: zx.syntax.Operator) Operator {
        if (comptime !enabled) return seed.operator(value);

        const result = query(.{
            .domain = null,
            .literal = null,
            .operator = @tagName(value),
            .fallback = null,
        });

        return .{
            .form = result.form.?,
            .allowed = if (result.allowed) |value_bits| fromBits(value_bits) else null,
            .use_hint = result.use_hint.?,
        };
    }
    pub fn default(allowed: ?Mask, fallback: zx.ir.Scalar) ?zx.ir.Scalar {
        if (comptime !enabled) return seed.default(allowed, fallback);

        const result = query(.{
            .domain = null,
            .literal = null,
            .operator = null,
            .fallback = &.{ .allowed = bits(allowed), .fallback = @backingInt(fallback) },
        });

        return if (result.fallback) |value| @fromBackingInt(@intCast(value)) else null;
    }
    fn bits(value: ?Mask) ?u64 {
        return if (value) |mask| mask.bits.mask else null;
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
    const restriction = if (enabled) @import("generated_rx_scalar_restriction") else void;
    const RestrictionInput = if (enabled) std.meta.Child(restriction.Input) else void;
    const RestrictionTarget = if (enabled) std.meta.Child(@FieldType(RestrictionInput, "target")) else void;
    pub const RestrictionView = if (enabled) std.meta.Child(@FieldType(RestrictionTarget, "graph")) else void;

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
        if (!enabled) return seed.restrictGraph(graph, id, allowed, span);

        var scratch = std.heap.FixedBufferAllocator.init(&.{});

        const input: RestrictionInput = .{
            .target = &.{ .graph = &borrowRestriction(graph, graph.parents()), .node = @backingInt(id) },
            .requested = allowed.bits.mask,
        };

        const outcome = zx.columns.invoke(restriction.executeValue, scratch.allocator(), &input) catch unreachable;

        if (outcome.allowed) |mask| graph.nodes.items(.allowed)[outcome.root] = mask;
        if (outcome.changed) graph.revision += 1;
        if (outcome.message) |text| return graph.reporter.fail(.type_mismatch, span, text);
    }
};

pub const FieldAccess = struct {
    const Graph = Self;
    const execution = @import("../project.zig").execution;
    const rule = @import("generated_rx_read_field");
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
        inferred: Graph.Fields = .{},
        pub fn prepare(self: *Frame) View.Descriptor {
            const graph = self.graph;
            const node_shape = View.describe(graph, self.root_id);
            const types = &graph.types.items;
            const argument = if (node_shape.kind == .Known) types.first.items[node_shape.argument] else 0;

            self.receiver = .{
                .kind = zx.columns.view(@FieldType(Receiver, "kind"), node_shape.kind),
                .type_kind = node_shape.type_kind,
                .type_argument = argument,
                .restricted = node_shape.restricted,
            };

            self.members = .{ .names = &.{}, .values = &.{} };
            self.site = .{ .receiver = &self.receiver, .members = &self.members, .prefix = 0, .capacity = 0, .published = 0 };

            return node_shape;
        }
        fn bindMembers(self: *Frame, mode: View.Mode) void {
            const graph = self.graph;

            switch (mode) {
                .Inferred => {
                    const members = graph.nodes.items(.members)[@backingInt(self.root_id)];

                    self.inferred = graph.mutableFields(members);
                    self.members = .{ .names = self.inferred.names(), .values = members };

                    const layout = Graph.Fields.layout(self.inferred);

                    self.site.prefix = layout.prefix;
                    self.site.capacity = layout.capacity;
                    self.site.published = layout.published;
                },
                .Declared => {
                    const types = &graph.types.items;
                    const type_id = graph.nodes.items(.argument)[@backingInt(self.root_id)];
                    const first = self.receiver.type_argument;
                    const count = types.second.items[type_id];

                    self.members = .{
                        .names = types.field_names.items[first..][0..count],
                        .values = types.field_types.items[first..][0..count],
                    };
                },
                else => {},
            }
        }
    };

    fn read(graph: *Graph, target: Graph.Id, root_id: Graph.Id, name: []const u8, span: zx.Span, allow_open: bool) zx.Error!Graph.Id {
        var frame: Frame = .{ .graph = graph, .target = target, .root_id = root_id, .span = span };
        _ = frame.prepare();

        const input: Input = .{ .site = &frame.site, .name = name, .open = allow_open };
        const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

        const Host = struct {
            frame: *Frame,
            reply: *std.meta.Child(Store),
            store_0: *Store,
            pub fn commit(host: *@This(), pending: rule.zx_pending) zx.Error!void {
                const effect = pending.store_0 orelse return;

                try apply(host.frame, effect, host.reply);
            }
        };

        var reply = execution.snapshot(std.meta.Child(Store), .{ .object_step = .AddNode, .id = 0, .ready = false });
        var store: Store = &reply;
        var host: Host = .{ .frame = &frame, .reply = &reply, .store_0 = &store };
        var arena = std.heap.ArenaAllocator.init(graph.scratch);

        defer arena.deinit();

        var bytes: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&bytes, arena.allocator());

        const outcome = rule.executeIn(scratch.allocator(), &input, &host) catch |err| return switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => @import("frontend").project.executionError(err),
        };

        return @fromBackingInt(outcome.value);
    }

    pub fn apply(frame: *Frame, effect: anytype, reply: anytype) zx.Error!void {
        switch (effect.object_step) {
            .BindFieldMembers => frame.bindMembers(@fromBackingInt(@intCast(@backingInt(effect.mode.?)))),
            .TrackFieldRevision => frame.graph.revision += 1,
            .AddNode => reply.id = @backingInt(try frame.graph.add(.unknown, frame.span)),
            .AppendMember => reply.id = try appendFieldMember(frame, effect.name.?, effect.capacity),
            .RegisterType => reply.id = @backingInt(try frame.graph.known(@fromBackingInt(effect.type_id.?), frame.span)),
            .RequireList => _ = try frame.graph.payload(frame.target, .list, frame.span),
            .AppendLength => try appendLengthProjection(frame, effect.source.?),
            .RejectAccess => return frame.graph.reporter.fail(.type_mismatch, frame.span, effect.message.?),
            else => unreachable,
        }
    }
    fn appendFieldMember(frame: *Frame, name: []const u8, capacity: ?u64) zx.Error!u32 {
        const graph = frame.graph;
        const value = try graph.add(.unknown, frame.span);
        const owned_name = try graph.types.allocator.dupe(u8, name);
        const existing = frame.inferred;
        const count = existing.len + 1;
        const next = try Graph.Fields.grow(&graph.field_buffers, graph.allocator, existing, count, if (capacity) |size| std.math.cast(usize, size) orelse return error.OutOfMemory else null);

        next.set(existing.len, owned_name, value);
        Nodes.setShape(graph.nodes.slice(), @backingInt(frame.root_id), .{ .object = next.view() });

        return @backingInt(value);
    }
    fn appendLengthProjection(frame: *Frame, value: u32) std.mem.Allocator.Error!void {
        const pending = &frame.graph.pending;

        try pending.lengths.append(pending.allocator, .{
            .target = frame.target,
            .value = @fromBackingInt(value),
            .span = frame.span,
        });
    }

    pub const length_name = "length";

    pub fn field(graph: *Graph, target: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id {
        return at(graph, target, graph.root(target), name, span);
    }

    pub fn at(graph: *Graph, target: Graph.Id, root_id: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id {
        if (comptime !@import("rx_options").generated_graph) return @import("fields/seed.zig").at(graph, target, root_id, name, span);

        return read(graph, target, root_id, name, span, false);
    }

    pub fn open(graph: *Graph, root_id: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id {
        return read(graph, root_id, root_id, name, span, true);
    }
    pub const View = struct {
        const entry = @import("generated_rx_object_view");
        const ViewSelf = @This();
        const ViewInput = std.meta.Child(entry.Input);
        const ViewOutput = @typeInfo(@TypeOf(entry.executeValue(undefined, undefined))).error_union.payload;
        pub const Mode = @FieldType(ViewOutput, "mode");
        const Extent = std.meta.Child(@typeInfo(@FieldType(ViewInput, "previous")).optional.child);

        pub const Descriptor = struct {
            kind: Nodes.Kind,
            type_kind: u8,
            argument: u32,
            restricted: bool,
        };
        mode: Mode,
        names: []const []const u8 = &.{},
        values: []const u32 = &.{},
        pub fn describe(graph: *const Graph, root_id: Graph.Id) Descriptor {
            const index = @backingInt(root_id);
            const rows = graph.nodes.slice();
            const kind = rows.items(.kind)[index];
            const argument = rows.items(.argument)[index];

            return .{
                .kind = kind,
                .type_kind = if (kind == .Known) graph.types.items.kinds.items[argument] else 0,
                .argument = argument,
                .restricted = rows.items(.allowed)[index] != null,
            };
        }
        pub fn read(graph: *const Graph, root_id: Graph.Id) ViewSelf {
            return readMode(graph, root_id, classify(describe(graph, root_id), 0, null).mode);
        }
        fn classify(node_shape: Descriptor, count: usize, previous: ?*const Extent) ViewOutput {
            const input: ViewInput = .{
                .kind = node_shape.kind,
                .type_kind = node_shape.type_kind,
                .count = count,
                .previous = previous,
            };

            var buffer: [64]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            return zx.columns.invoke(entry.executeValue, scratch.allocator(), &input) catch unreachable;
        }
        pub fn readMode(graph: *const Graph, root_id: Graph.Id, mode: Mode) ViewSelf {
            switch (mode) {
                .Inferred => {
                    const members = graph.nodes.items(.members)[@backingInt(root_id)];
                    const fields = Graph.Fields.viewFromValues(@ptrCast(members));

                    return .{ .mode = mode, .names = fields.names(), .values = members };
                },
                .Declared => {
                    const types = &graph.types.items;
                    const type_id = graph.nodes.items(.argument)[@backingInt(root_id)];
                    const first = types.first.items[type_id];
                    const count = types.second.items[type_id];

                    return .{ .mode = mode, .names = types.field_names.items[first..][0..count], .values = types.field_types.items[first..][0..count] };
                },
                else => return .{ .mode = mode },
            }
        }
    };

    const ReplayInput = @import("object_closure/replay.zig").SelectionRow;
    const ReplayBinding = std.meta.Child(@FieldType(ReplayInput, "field_view"));
    const ReplayObject = std.meta.Child(@FieldType(ReplayBinding, "object"));
    const ReplayKnown = std.meta.Child(@FieldType(ReplayBinding, "known"));

    pub const Replay = struct {
        graph: *Graph,
        result: Graph.Id,
        span: zx.Span,
        access: Frame = undefined,
        view: ReplayBinding = undefined,
        object: ReplayObject = undefined,
        known: ReplayKnown = undefined,
        bound: bool = false,
        fn refresh(self: *Replay) void {
            const previous: View.Extent = if (self.bound) .{
                .kind = zx.columns.view(@FieldType(View.Extent, "kind"), self.access.receiver.kind),
                .count = self.access.members.values.len,
            } else undefined;

            self.access = .{
                .graph = self.graph,
                .target = self.result,
                .root_id = self.graph.root(self.result),
                .span = self.span,
            };

            const node_shape = self.access.prepare();

            self.access.bindMembers(View.classify(node_shape, 0, null).mode);

            const classification = View.classify(node_shape, self.access.members.values.len, if (self.bound) &previous else null);

            self.object = .{
                .mode = @fromBackingInt(@backingInt(classification.mode)),
                .restricted = node_shape.restricted,
                .names = self.access.members.names,
                .values = self.access.members.values,
            };

            self.known = self.graph.pending.known_types.borrow(ReplayKnown);
            self.view = .{ .object = &self.object, .parents = self.graph.parents(), .known = &self.known, .site = &self.access.site };
            self.bound = true;

            if (classification.revised) self.graph.revision += 1;
        }
    };

    pub fn applyReplay(frame: *Replay, effect: anytype, reply: anytype) zx.Error!void {
        switch (effect.object_step) {
            .RefreshFields => frame.refresh(),
            .ExpectField => try frame.graph.expect(@fromBackingInt(effect.source.?), @fromBackingInt(effect.target.?), frame.span),
            .RegisterFields => try @import("known.zig").registerMembers(frame.graph, effect.members.?, frame.span),
            .UnifyFields => try frame.graph.unify(@fromBackingInt(effect.target.?), @fromBackingInt(effect.source.?), frame.span),
            .RejectField => return frame.graph.reporter.fail(if (effect.name_error.?) .name else .type_mismatch, frame.span, effect.message.?),
            else => try apply(&frame.access, effect, reply),
        }
    }
};

pub fn ScopedBuffer(comptime size: usize) type {
    return struct {
        const Buffer = @This();

        bytes: [size]u8 = undefined,
        arena: std.heap.ArenaAllocator = undefined,
        front: std.heap.BufferFirstAllocator = undefined,
        previous: ?std.mem.Allocator = null,
        pub fn open(self: *Buffer, scope: *zx.memory.ArenaScope, allocator: std.mem.Allocator) std.mem.Allocator {
            self.arena = .init(allocator);
            self.front = .init(&self.bytes, self.arena.allocator());
            self.previous = scope.active;
            scope.active = self.front.allocator();

            return scope.active;
        }

        pub fn close(self: *Buffer, scope: *zx.memory.ArenaScope) void {
            const previous = self.previous orelse return;

            scope.active = previous;
            self.previous = null;

            self.arena.deinit();
        }
    };
}

pub const Resolution = struct {
    const Graph = Self;
    const frontend = @import("frontend");
    const Writer = frontend.type_publication_view;
    const Scratch = ScopedBuffer(512);
    const Validation = std.meta.Child(@FieldType(@import("../project/constraints.zig").Solver.Solve, "validation"));
    const Session = std.meta.Child(@FieldType(Validation, "resolver"));
    const View = std.meta.Child(@FieldType(Session, "graph"));
    const Tables = std.meta.Child(@FieldType(Session, "tables"));
    const Table = std.meta.Child(@FieldType(Tables, "base"));
    const empty_table = zx.ir.TypeTable.borrow(Table, .{});

    pub const Cursor = struct {
        graph: *Graph = undefined,
        rows: Nodes.Storage.Slice = undefined,
        scope: *zx.memory.ArenaScope = undefined,
        scratch: Scratch = .{},
        graph_view: View = undefined,
        view: Session = undefined,
        tables: Tables = undefined,
        base: Table = undefined,
        payload: std.meta.Child(@FieldType(Session, "payload")) = undefined,
        pub fn bind(self: *Cursor, graph: *Graph, scope: *zx.memory.ArenaScope) void {
            const rows = graph.nodes.slice();
            const kinds: []const Nodes.Kind = rows.items(.kind);
            self.graph = graph;
            self.rows = rows;
            self.scope = scope;

            comptime std.debug.assert(@sizeOf(Nodes.Kind) == @sizeOf(u8));

            self.graph_view = .{
                .kinds = zx.columns.slice(@FieldType(View, "kinds"), kinds),
                .arguments = rows.items(.argument),
                .members = rows.items(.members),
                .allowed = rows.items(.allowed),
                .fallback = rows.items(.fallback),
            };

            self.tables = .{ .base = &self.base, .delta = &empty_table };

            self.view = .{
                .graph = &self.graph_view,
                .parents = graph.parents(),
                .tables = &self.tables,
                .payload = &self.payload,
            };
        }
        pub fn close(self: *Cursor) void {
            if (self.scratch.previous != null) self.scratch.close(self.scope);
        }
    };
    pub fn commit(frame: *Cursor, effect: anytype) zx.Error!void {
        switch (effect.resolve_step) {
            .Record => recordType(frame, effect.node.?, effect.type_id.?),
            .Reject => return reportFailure(frame, effect.node.?, effect.code.?, effect.message.?),
            .Prepare => prepareConstruction(frame, effect.node.?, effect.object.?),
            .RejectType => return frontend.reportTypeConstruction(&frame.graph.types, .{ .start = 0, .end = 0 }, effect.code.?, effect.message.?),
            .Publish => try publishType(frame, effect),
            .Finish => frame.close(),
        }
    }

    fn recordType(frame: *Cursor, node: u32, type_id: u32) void {
        const graph = frame.graph;

        frame.rows.items(.argument)[node] = type_id;
        frame.rows.items(.kind)[node] = .Known;

        graph.object_revision += 1;
    }
    fn reportFailure(frame: *Cursor, node: u32, code: []const u8, message: []const u8) zx.Error!void {
        const tag = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), code) orelse unreachable;

        return frame.graph.reporter.fail(tag, frame.rows.items(.span)[node], message);
    }
    fn prepareConstruction(frame: *Cursor, node: u32, object: bool) void {
        const names = if (object) Graph.Fields.viewFromValues(@ptrCast(frame.rows.items(.members)[node])).names() else &.{};

        frame.base = zx.ir.TypeTable.borrow(Table, frame.graph.types.items.view());
        frame.payload = .{ .names = names };
        _ = frame.scratch.open(frame.scope, frame.graph.scratch);
    }
    fn publishType(frame: *Cursor, effect: anytype) std.mem.Allocator.Error!void {
        const graph = frame.graph;

        const delta: zx.ir.TypeTable = .{
            .kinds = &.{effect.kind.?},
            .first = &.{effect.first.?},
            .second = &.{effect.second.?},
            .labels = &.{effect.label.?},
            .children = effect.children.?,
            .field_types = effect.field_types.?,
            .field_names = effect.field_names.?,
            .names = effect.names.?,
        };

        const empty = .{
            .ids = @as([]const u32, &.{}),
            .kinds = @as([]const u8, &.{}),
            .owners = @as([]const []const u8, &.{}),
            .members = @as([]const []const u8, &.{}),
        };

        var writer: Writer = undefined;

        writer.init(.{
            .allocator = graph.types.allocator,
            .payload = graph.types.allocator,
            .types = &graph.types.items,
            .origins = null,
            .text_mode = .Borrow,
        });

        var pending = try writer.prepare(frame.scope.active, delta, empty);

        pending.publish();
    }
};

const optional_seed = @import("optional/seed.zig");
const NonNullProjection = struct { source: Id, value: Id, span: zx.Span };

pub fn readNonNull(graph: *Self, source: Id, span: zx.Span) zx.Error!Id {
    if (comptime generated) {
        const result = try queryOptional(graph, source, .Guard, span);

        if (!result.project) return result.value.?;
    } else if (try optional_seed.guarded(graph, source, span)) |value| {
        return value;
    }

    const value = try graph.add(.unknown, span);

    errdefer {
        if (comptime generated) graph.nodes.len -= 1;
    }

    try graph.pending.nonnull.append(graph.pending.allocator, .{ .source = source, .value = value, .span = span });

    return value;
}

const query_rule = @import("generated_rx_optional_query");
const QueryInput = std.meta.Child(query_rule.Input);
const QueryView = std.meta.Child(@FieldType(QueryInput, "view"));
const QueryStore = std.meta.Child(@FieldType(query_rule.zx_pending, "store_0"));
const QueryEffect = std.meta.Child(QueryStore);

const QueryFrame = struct {
    graph: *Self,
    topology: OptionalTopology(QueryView) = undefined,
    view: QueryView = undefined,
    spans: []const zx.Span = undefined,
    fn bind(self: *QueryFrame) void {
        const rows = self.graph.nodes.slice();

        self.topology.bind(self.graph);

        self.spans = rows.items(.span);

        self.view = .{
            .graph = &self.topology.graph,
            .known = &self.topology.known,
            .parents = self.topology.parents,
            .allowed = rows.items(.allowed),
        };
    }
};

pub fn hintOptional(graph: *Self, source: Id) zx.Error!?Id {
    if (comptime !generated) return optional_seed.hint(graph, source);

    const result = try queryOptional(graph, source, .Hint, null);

    return result.value;
}

const OptionalResult = struct { value: ?Id, project: bool };

fn queryOptional(graph: *Self, source: Id, mode: @FieldType(QueryInput, "mode"), span: ?zx.Span) zx.Error!OptionalResult {
    var frame: QueryFrame = .{ .graph = graph };

    frame.bind();

    const input: QueryInput = .{
        .view = &frame.view,
        .mode = mode,
        .value = @backingInt(source),
    };

    const Host = struct {
        frame: *QueryFrame,
        span: ?zx.Span,
        reply: *QueryEffect,
        store_0: *QueryStore,
        pub fn commit(host: *@This(), pending: query_rule.zx_pending) zx.Error!void {
            const command = pending.store_0 orelse return;
            const current = host.frame;
            const result = try Known.registerPayload(current.graph, command.value, command.remaining, host.span orelse current.spans[command.root]);

            current.bind();

            host.reply.* = .{
                .root = command.root,
                .value = @backingInt(result.node),
                .remaining = result.remaining,
            };
        }
    };

    var reply: QueryEffect = .{ .root = 0, .value = 0, .remaining = 0 };
    var store: QueryStore = &reply;
    var host: Host = .{ .frame = &frame, .span = span, .reply = &reply, .store_0 = &store };
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, graph.scratch);
    const result = query_rule.executeIn(scratch.allocator(), &input, &host) catch |err| return @import("frontend").project.executionError(err);

    if (result.diagnostic) |issue| return graph.reporter.fail(.unsupported, frame.spans[issue.root], issue.message);

    return .{ .value = if (result.value) |id| @fromBackingInt(id) else null, .project = result.project };
}
