const std = @import("std");
const zx = @import("zx");
const Graph = @import("types.zig");
const bindings = @import("bindings.zig");
const paths = @import("frontend").binding_path;
pub const Binding = struct { name: []const u8, value: Graph.Id, span: zx.Span = .{ .start = 0, .end = 0 } };
pub const Storage = std.MultiArrayList(Binding);

pub const Reference = struct {
    value: ?Graph.Id = null,
    implicit_input: bool = false,
    refined: bool = false,
    require_pending: bool = false,
};

pub fn rooted(names: []const []const u8, path: paths.Path, implicit_input: bool) bool {
    if (names.len == 0 and !implicit_input) return false;

    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScopeRooted", "rx_scope_rooted");
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return rule.executeIn(scratch.allocator(), &.{ .names = names, .path = path.text, .implicit_input = implicit_input }) catch unreachable;
}

pub fn publishResult(graph: *Graph, active: Storage.Slice, output: *Storage, allocator: std.mem.Allocator, binding: Binding) zx.Error!void {
    const message = "flow result paths must not overlap; each visible Call target name must be unique";

    return register(graph, columns(active), .{ .names = &.{binding.name}, .values = &.{@backingInt(binding.value)} }, &.{binding.span}, message, output, allocator, false);
}

pub fn publishParallel(graph: *Graph, active_scope: *Storage, allocator: std.mem.Allocator, saved: Storage.Slice) zx.Error!void {
    const message = "Parallel result binding paths must not overlap";

    if (saved.len == 0) return;

    const incoming = columns(saved);

    try register(graph, incoming, incoming, saved.items(.span), message, active_scope, allocator, true);
}

const binding_host = @import("bindings.zig");
const registration = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxScopeRegister", "rx_scope_register");
const Input = std.meta.Child(registration.Input);
const Topology = std.meta.Child(@FieldType(Input, "topology"));
const Active = std.meta.Child(@FieldType(Input, "active"));

fn columns(rows: Storage.Slice) Active {
    return .{ .names = rows.items(.name), .values = @ptrCast(rows.items(.value)) };
}

fn register(graph: *Graph, active: Active, incoming: Active, spans: []const zx.Span, message: []const u8, output: *Storage, allocator: std.mem.Allocator, parallel: bool) zx.Error!void {
    const topology: Topology = .{ .graph = &binding_host.view(Topology, graph), .parents = graph.parents() };

    const input: Input = .{
        .topology = &topology,
        .active = &active,
        .incoming = &incoming,
        .parallel = parallel,
    };

    var buf: [2048]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(graph.scratch);

    defer arena.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&buf, arena.allocator());
    const result = zx.columns.invoke(registration.executeIn, scratch.allocator(), &input) catch |err| return @import("frontend").project.executionError(err);

    for (result.deferred) |item| {
        try graph.pending.binding_collisions.append(graph.pending.allocator, .{
            .left = @fromBackingInt(item.left),
            .right = @fromBackingInt(item.right),
            .span = spans[@intCast(item.row)],
            .message = message,
        });
    }

    const count: usize = @intCast(result.accepted);

    if (count != 0) {
        const first = output.len;

        try output.resize(allocator, first + count);

        @memcpy(output.items(.name)[first..], incoming.names[0..count]);
        @memcpy(output.items(.value)[first..], @as([]const Graph.Id, @ptrCast(incoming.values[0..count])));
        @memcpy(output.items(.span)[first..], spans[0..count]);
    }

    if (result.conflict_row) |row| {
        return graph.reporter.fail(.name, spans[@intCast(row)], message);
    }
}

const lookup = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxScopeLookup", "rx_scope_lookup");
const LookupInput = std.meta.Child(lookup.Input);
const LookupTopology = std.meta.Child(@FieldType(LookupInput, "topology"));

pub fn read(graph: *Graph, rows: Storage.Slice, facts: []const []const u8, name: []const u8, identifier: bool, span: zx.Span) zx.Error!Reference {
    const query: LookupInput = .{
        .topology = &.{ .graph = &binding_host.view(LookupTopology, graph), .parents = graph.parents() },
        .active = &.{ .names = rows.items(.name), .values = @ptrCast(rows.items(.value)) },
        .name = name,
        .start = 0,
        .facts = facts,
        .identifier = identifier,
    };

    const result = zx.columns.invoke(lookup.executeIn, graph.pending.allocator, &query) catch |err| return @import("frontend").project.executionError(err);

    if (result.require_message) |message| return graph.reporter.fail(.name, span, message);

    if (result.candidates) |list| {
        const value = try graph.add(.unknown, span);

        errdefer graph.nodes.len -= 1;

        try graph.pending.binding_lookups.append(graph.pending.allocator, .{
            .candidates = @ptrCast(list),
            .value = value,
            .span = span,
        });

        return .{
            .value = value,
            .implicit_input = result.implicit_input,
            .refined = result.refined,
            .require_pending = result.require_pending,
        };
    }

    return .{
        .value = if (result.value) |id| @fromBackingInt(id) else null,
        .implicit_input = result.implicit_input,
        .refined = result.refined,
        .require_pending = result.require_pending,
    };
}
