const std = @import("std");
const zx = @import("zx");
const Graph = @import("../../inference/types.zig");
const Nodes = @import("../../inference/nodes.zig");
const SourceMap = @import("../../module.zig").SourceMap;
const Prepared = @import("../prepare.zig");
const Contracts = @import("../contracts.zig");

const Row = struct {
    input: Graph.Id,
    output: Graph.Id,
    input_fixed: bool,
    binding_end: u64 = 0,
    task_end: u64 = 0,
};

const Storage = std.MultiArrayList(Row);
pub const Slice = Storage.Slice;

pub fn reserve(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Slice {
    var storage: Storage = .empty;

    try storage.setCapacity(allocator, count);

    storage.len = count;

    return storage.slice();
}

pub fn initializeSeed(graph: *Graph, modules: []const Prepared.Module, source_map: SourceMap) zx.Error!Slice {
    const rows = try reserve(graph.types.allocator, modules.len);
    var declarations = zx.Arena.init(graph.scratch);

    defer declarations.deinit();

    const declared = try Contracts.resolve(declarations.allocator(), graph, modules, source_map);

    try seed(graph, rows, modules, source_map, declared);

    return rows;
}

fn seed(graph: *Graph, destination: Slice, modules: []const Prepared.Module, source_map: SourceMap, declared: Contracts.Ports) zx.Error!void {
    var rows = destination;
    var next = declared.seedAt(0);
    var position: usize = 0;

    while (position < modules.len) {
        const end = if (next) |pair| pair.owner else modules.len;

        if (position < end) {
            for (position..end) |index| {
                const span = origin(modules[index], source_map, index);

                rows.set(index, .{
                    .input = try graph.add(.unknown, span),
                    .output = try graph.add(.unknown, span),
                    .input_fixed = false,
                });
            }

            position = end;

            continue;
        }

        const pair = next.?;

        try publishDeclared(graph, &rows, modules, source_map, position, pair.input, pair.output);

        next = declared.seedAt(pair.next);
        position += 1;
    }
}

fn publishDeclared(graph: *Graph, rows: *Slice, modules: []const Prepared.Module, source_map: SourceMap, index: usize, input: zx.ir.TypeId, output: zx.ir.TypeId) zx.Error!void {
    const span = origin(modules[index], source_map, index);

    rows.set(index, .{
        .input = try graph.known(input, span),
        .output = try graph.known(output, span),
        .input_fixed = true,
    });
}

fn origin(module: Prepared.Module, map: SourceMap, index: usize) zx.Span {
    const offset = map.base(index) + module.source.node.location.offset;

    return .{ .start = offset, .end = offset };
}

pub fn publishBatch(graph: *Graph, rows: Slice, batch: anytype) zx.Error!void {
    if (batch.offsets.len != 0) try inferred(graph, rows, @intCast(batch.first), batch.offsets);
    if (batch.declared) |port| try installDeclared(graph, rows, port);
}

fn inferred(graph: *Graph, destination: Slice, first: usize, offsets: []const u64) std.mem.Allocator.Error!void {
    var rows = destination;
    const count = offsets.len;
    const reservation = try Nodes.reserve(graph, std.math.mul(usize, count, 2) catch return error.OutOfMemory);
    const node_parents = reservation.rows.items(.parent);
    const kinds = reservation.rows.items(.kind);
    const arguments = reservation.rows.items(.argument);
    const members = reservation.rows.items(.members);
    const spans = reservation.rows.items(.span);
    const alloweds = reservation.rows.items(.allowed);
    const fallbacks = reservation.rows.items(.fallback);

    for (offsets, 0..) |offset, index| {
        const node: usize = reservation.first + index * 2;
        const pos: usize = @intCast(offset);
        const span: zx.Span = .{ .start = pos, .end = pos };
        const input_id: u32 = @intCast(node);
        const output_id: u32 = @intCast(node + 1);
        node_parents[node] = input_id;
        node_parents[node + 1] = output_id;
        kinds[node] = .Unknown;
        kinds[node + 1] = .Unknown;
        arguments[node] = 0;
        arguments[node + 1] = 0;
        members[node] = &.{};
        members[node + 1] = &.{};
        spans[node] = span;
        spans[node + 1] = span;
        alloweds[node] = null;
        alloweds[node + 1] = null;
        fallbacks[node] = null;
        fallbacks[node + 1] = null;

        rows.set(first + index, .{
            .input = @fromBackingInt(input_id),
            .output = @fromBackingInt(output_id),
            .input_fixed = false,
        });
    }

    graph.nodes.len = reservation.rows.len;
}

fn installDeclared(graph: *Graph, destination: Slice, port: anytype) zx.Error!void {
    var rows = destination;
    const pos: usize = @intCast(port.offset);
    const span: zx.Span = .{ .start = pos, .end = pos };

    rows.set(@intCast(port.row), .{
        .input = try graph.known(@fromBackingInt(port.input), span),
        .output = try graph.known(@fromBackingInt(port.output), span),
        .input_fixed = true,
    });
}
