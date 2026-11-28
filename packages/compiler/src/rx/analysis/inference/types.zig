const std = @import("std");
const zx = @import("zx");
const Types = @import("frontend").types;
const Scalar = @import("scalar.zig");
const FieldAccess = @import("fields/host.zig");
const Known = @import("known.zig");
const Nodes = @import("nodes.zig");
const Registration = @import("assignment/registration/host.zig");
const Self = @This();
pub const Id = enum(u32) { _ };
pub const Mask = Scalar.Mask;
pub const Fields = @import("fields.zig");
pub const Field = Fields.Field;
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
const Length = struct { target: Id, value: Id, span: zx.Span };

const Constraints = struct {
    allocator: std.mem.Allocator,
    lengths: std.MultiArrayList(Length) = .empty,
    indexes: std.MultiArrayList(@import("index.zig").Projection) = .empty,
    value_uses: std.MultiArrayList(Bindings.Use) = .empty,
    binding_collisions: std.MultiArrayList(Bindings.Collision) = .empty,
    binding_lookups: std.MultiArrayList(Bindings.Lookup) = .empty,
    assignments: std.MultiArrayList(Assignment) = .empty,
    assignment_keys: Registration = .{},
    constructions: std.MultiArrayList(@import("objects.zig").Object) = .empty,
    construction_parts: std.MultiArrayList(@import("objects.zig").Part) = .empty,
    selections: std.MultiArrayList(@import("selection.zig").Selection) = .empty,
    sequences: std.MultiArrayList(@import("sequences.zig").Sequence) = .empty,
    nonnull: std.MultiArrayList(@import("non_null.zig").Projection) = .empty,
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
    if (comptime @import("rx_options").generated_graph) return @import("unify/host.zig").merge(self, left, right, span, 0);

    return @import("unify/seed.zig").merge(self, left, right, span, 0);
}

pub const expect = Registration.expect;

pub fn requireValue(self: *Self, value: Id, span: zx.Span) zx.Error!void {
    return Bindings.requireValue(self, value, span);
}

pub const restrict = @import("scalar/restriction.zig").restrict;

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
