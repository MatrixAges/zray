const std = @import("std");
const zx = @import("zx");
const Graph = @import("types.zig");
const generated = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxObjectView", "rx_object_view");
pub const Kind = @FieldType(std.meta.Child(generated.Input), "kind");
pub const no_watch: u32 = std.math.maxInt(u32);

const Row = struct {
    parent: u32,
    kind: Kind,
    rank: u8 = 0,
    watch_head: u32 = no_watch,
    watch_tail: u32 = no_watch,
    argument: u32,
    members: []const u32,
    field_storage: ?*const @import("object_closure/replay.zig").Storage = null,
    readiness_key: ?u32 = null,
    readiness_producer: bool = false,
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

    @memset(rows.items(.field_storage)[first..], null);
    @memset(rows.items(.readiness_key)[first..], null);
    @memset(rows.items(.readiness_producer)[first..], false);
    @memset(rows.items(.rank)[first..], 0);
    @memset(rows.items(.watch_head)[first..], no_watch);
    @memset(rows.items(.watch_tail)[first..], no_watch);

    return .{ .rows = rows, .first = first };
}

pub fn append(graph: *Graph, value: Graph.Shape, span: zx.Span) zx.Error!Graph.Id {
    const parent = std.math.cast(u32, graph.nodes.len) orelse return error.OutOfMemory;

    try graph.nodes.append(graph.allocator, record(graph, parent, value, span));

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
            .object => |fields| @ptrCast(fields.values),
            .tuple => |members| @ptrCast(members),
            else => &.{},
        },
    };
}

fn record(graph: *const Graph, parent: u32, value: Graph.Shape, span: zx.Span) Row {
    const topology = encode(value);

    return .{
        .parent = parent,
        .kind = topology.kind,
        .argument = topology.argument,
        .members = topology.members,
        .field_storage = if (topology.kind == .Object) graph.mutableFields(topology.members).storage() else null,
        .span = span,
    };
}

pub fn shape(graph: *const Graph, rows: Storage.Slice, index: usize) Graph.Shape {
    return switch (rows.items(.kind)[index]) {
        .Unknown => .unknown,
        .Sequence => .sequence,
        .Known => .{ .known = @fromBackingInt(rows.items(.argument)[index]) },
        .Object => .{ .object = graph.mutableFields(rows.items(.members)[index]).view() },
        .List => .{ .list = @fromBackingInt(rows.items(.argument)[index]) },
        .Optional => .{ .optional = @fromBackingInt(rows.items(.argument)[index]) },
        .Tuple => .{ .tuple = @ptrCast(rows.items(.members)[index]) },
    };
}

pub fn allowed(rows: Storage.Slice, index: usize) ?Graph.Mask {
    const bits = rows.items(.allowed)[index] orelse return null;

    return .{ .bits = .{ .mask = @intCast(bits) } };
}

pub fn get(graph: *const Graph, rows: Storage.Slice, index: usize) Graph.Node {
    const fallback = rows.items(.fallback)[index];

    return .{
        .shape = shape(graph, rows, index),
        .span = rows.items(.span)[index],
        .allowed = allowed(rows, index),
        .fallback = if (fallback) |code| @fromBackingInt(@intCast(code)) else null,
    };
}

pub fn setShape(graph: *Graph, index: usize, value: Graph.Shape) void {
    const rows = graph.nodes.slice();
    const row = encode(value);
    const kinds = rows.items(.kind);
    const prev_kind = kinds[index];

    if (rows.items(.readiness_key)[index] != null and (prev_kind == .Known) != (row.kind == .Known)) graph.object_revision += 1;

    kinds[index] = row.kind;

    rows.items(.argument)[index] = row.argument;
    rows.items(.members)[index] = row.members;
    rows.items(.field_storage)[index] = if (row.kind == .Object) graph.mutableFields(row.members).storage() else null;

    if (row.kind == .Known and row.argument == @backingInt(@import("frontend").types.scalarId(.void))) graph.void_revision += 1;

    if (graph.watchlist) |*wl| {
        if (prev_kind != row.kind and (prev_kind == .Unknown or prev_kind == .Sequence)) wl.wake(rows, @intCast(index));
    }
}

pub const Container = enum { list, optional };

pub fn appendContainers(graph: *Graph, payload: ?Graph.Id, kind: Container, count: usize, span: zx.Span) zx.Error!Graph.Id {
    if (count == 0) return payload.?;

    const rows_count = std.math.add(usize, count, @intFromBool(payload == null)) catch return error.OutOfMemory;
    const reservation = try reserve(graph, rows_count);
    const writer = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxInferenceContainers", "rx_inference_containers");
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

    const result = zx.columns.invoke(writer.executeIn, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    const columns = reservation.rows;
    const first = reservation.first;
    const kinds = columns.items(.kind)[first..];

    @memcpy(columns.items(.parent)[first..], result.parents);
    @memcpy(columns.items(.argument)[first..], result.arguments);
    @memset(kinds, @fromBackingInt(@backingInt(result.container)));

    kinds[0] = @fromBackingInt(@backingInt(result.first_kind));

    @memset(columns.items(.members)[first..], &.{});
    @memset(columns.items(.span)[first..], span);
    @memset(columns.items(.allowed)[first..], null);
    @memset(columns.items(.fallback)[first..], null);
    @memset(columns.items(.rank)[first..], 0);
    @memset(columns.items(.watch_head)[first..], no_watch);
    @memset(columns.items(.watch_tail)[first..], no_watch);

    graph.nodes.len = reservation.rows.len;

    return @fromBackingInt(@intCast(reservation.rows.len - 1));
}
