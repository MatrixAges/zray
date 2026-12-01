const std = @import("std");
const zx = @import("zx");
const Graph = @import("types.zig");
const enabled = @import("rx_options").generated_graph;
const generated = if (enabled) @import("generated_rx_object_view") else void;

pub const Kind = if (enabled) @FieldType(std.meta.Child(generated.Input), "kind") else enum {
    Unknown,
    Sequence,
    Known,
    Object,
    List,
    Optional,
    Tuple,
};

const Row = struct {
    parent: u32,
    kind: Kind,
    argument: u32,
    members: []const u32,
    span: zx.Span,
    allowed: ?u16 = null,
    fallback: ?u8 = null,
};

comptime {
    if (Graph.Mask.len > @bitSizeOf(u16)) @compileError("scalar constraints exceed the type graph mask column");
}

pub const Storage = std.MultiArrayList(Row);
pub const Encoded = struct { kind: Kind, argument: u32, members: []const u32 };

pub const Reservation = struct {
    rows: Storage.Slice,
    first: usize,
};

pub fn reserve(graph: *Graph, count: usize) std.mem.Allocator.Error!Reservation {
    std.debug.assert(count != 0);

    const first = graph.nodes.len;
    const end = std.math.add(usize, first, count) catch return error.OutOfMemory;

    _ = std.math.cast(u32, end - 1) orelse return error.OutOfMemory;

    try graph.nodes.ensureTotalCapacity(graph.allocator, end);

    var rows = graph.nodes.slice();

    rows.len = end;

    return .{ .rows = rows, .first = first };
}

pub fn append(graph: *Graph, value: Graph.Shape, span: zx.Span) zx.Error!Graph.Id {
    const parent = std.math.cast(u32, graph.nodes.len) orelse return error.OutOfMemory;

    try graph.nodes.append(graph.allocator, record(parent, value, span));

    return @fromBackingInt(parent);
}

fn encode(value: Graph.Shape) Encoded {
    return .{
        .kind = switch (value) {
            .unknown => .Unknown,
            .sequence => .Sequence,
            .known => .Known,
            .object => .Object,
            .list => .List,
            .optional => .Optional,
            .tuple => .Tuple,
        },
        .argument = switch (value) {
            .known => |id| @backingInt(id),
            .list, .optional => |child| @backingInt(child),
            else => 0,
        },
        .members = switch (value) {
            .object => |fields| @ptrCast(fields.values()),
            .tuple => |members| @ptrCast(members),
            else => &.{},
        },
    };
}

fn record(parent: u32, value: Graph.Shape, span: zx.Span) Row {
    const topology = encode(value);

    return .{
        .parent = parent,
        .kind = topology.kind,
        .argument = topology.argument,
        .members = topology.members,
        .span = span,
    };
}

pub fn shape(rows: Storage.Slice, index: usize) Graph.Shape {
    return switch (rows.items(.kind)[index]) {
        .Unknown => .unknown,
        .Sequence => .sequence,
        .Known => .{ .known = @fromBackingInt(rows.items(.argument)[index]) },
        .Object => .{ .object = Graph.Fields.viewFromValues(@ptrCast(rows.items(.members)[index])) },
        .List => .{ .list = @fromBackingInt(rows.items(.argument)[index]) },
        .Optional => .{ .optional = @fromBackingInt(rows.items(.argument)[index]) },
        .Tuple => .{ .tuple = @ptrCast(rows.items(.members)[index]) },
    };
}

pub fn allowed(rows: Storage.Slice, index: usize) ?Graph.Mask {
    const bits = rows.items(.allowed)[index] orelse return null;

    return .{ .bits = .{ .mask = @intCast(bits) } };
}

pub fn get(rows: Storage.Slice, index: usize) Graph.Node {
    const fallback = rows.items(.fallback)[index];

    return .{
        .shape = shape(rows, index),
        .span = rows.items(.span)[index],
        .allowed = allowed(rows, index),
        .fallback = if (fallback) |code| @fromBackingInt(@intCast(code)) else null,
    };
}

pub fn setShape(rows: Storage.Slice, index: usize, value: Graph.Shape) void {
    const row = encode(value);

    rows.items(.kind)[index] = row.kind;
    rows.items(.argument)[index] = row.argument;
    rows.items(.members)[index] = row.members;
}

pub const Container = enum { list, optional };

pub fn appendContainers(graph: *Graph, payload: ?Graph.Id, kind: Container, count: usize, span: zx.Span) zx.Error!Graph.Id {
    if (count == 0) return payload.?;

    if (comptime !@import("rx_options").generated_graph) {
        var child = payload orelse try graph.add(.unknown, span);

        for (0..count) |_| {
            child = try graph.add(switch (kind) {
                .list => .{ .list = child },
                .optional => .{ .optional = child },
            }, span);
        }

        return child;
    }

    const rows_count = std.math.add(usize, count, @intFromBool(payload == null)) catch return error.OutOfMemory;
    const reservation = try reserve(graph, rows_count);
    const writer = @import("generated_rx_inference_containers");
    const Input = std.meta.Child(writer.Input);

    const input: Input = .{
        .first = reservation.first,
        .end = reservation.rows.len,
        .payload = if (payload) |id| @backingInt(id) else null,
        .list = kind == .list,
    };

    var arena = std.heap.ArenaAllocator.init(graph.scratch);

    defer arena.deinit();

    var buf: [1024]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buf, arena.allocator());

    const result = zx.columns.invoke(writer.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    const parents = reservation.rows.items(.parent);
    const kinds = reservation.rows.items(.kind);
    const arguments = reservation.rows.items(.argument);
    const members = reservation.rows.items(.members);
    const spans = reservation.rows.items(.span);
    const alloweds = reservation.rows.items(.allowed);
    const fallbacks = reservation.rows.items(.fallback);

    for (result, reservation.first..) |item, index| {
        parents[index] = item.parent;
        kinds[index] = @fromBackingInt(@backingInt(item.kind));
        arguments[index] = item.argument;
        members[index] = &.{};
        spans[index] = span;
        alloweds[index] = null;
        fallbacks[index] = null;
    }

    graph.nodes.len = reservation.rows.len;

    return @fromBackingInt(@intCast(reservation.rows.len - 1));
}
