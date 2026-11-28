const std = @import("std");
const zx = @import("zx");
const Graph = @import("types.zig");
const bindings = @import("bindings.zig");
const paths = @import("frontend").binding_path;
const generated = @import("rx_options").generated_graph;

pub const Binding = struct { name: []const u8, value: Graph.Id, span: zx.Span = .{ .start = 0, .end = 0 } };
pub const Storage = std.MultiArrayList(Binding);

pub const Reference = struct {
    value: ?Graph.Id = null,
    implicit_input: bool = false,
    refined: bool = false,
};

pub fn rooted(names: []const []const u8, path: paths.Path, implicit_input: bool) bool {
    if (names.len == 0 and !implicit_input) return false;

    if (comptime generated) {
        const rule = @import("generated_rx_scope_rooted");
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return rule.executeValue(empty.allocator(), .{ .names = names, .path = path.text, .implicit_input = implicit_input }) catch unreachable;
    }

    if (implicit_input and path.rooted("$in")) return true;
    for (names) |name| if (path.rooted(name)) return true;

    return false;
}

pub fn read(graph: *Graph, rows: Storage.Slice, facts: []const []const u8, name: []const u8, identifier: bool, span: zx.Span) zx.Error!Reference {
    if (comptime !generated) return .{
        .value = try lookupSeed(graph, rows, name, span),
        .implicit_input = identifier and std.mem.eql(u8, name, "$in"),
        .refined = for (facts) |fact| {
            if (std.mem.eql(u8, fact, name)) break true;
        } else false,
    };

    return readGenerated(graph, rows, facts, name, identifier, span);
}

pub fn check(graph: *Graph, rows: Storage.Slice, end: usize, binding: Binding, message: []const u8) zx.Error!void {
    if (end == 0) return;
    if (comptime generated) return checkGenerated(graph, rows, end, binding, message);

    const names = rows.items(.name)[0..end];
    const values = rows.items(.value)[0..end];

    for (names, values) |name, value| {
        if (!paths.overlaps(name, binding.name)) continue;
        try bindings.distinct(graph, value, binding.value, binding.span, message, bindings.seedPair(graph, value, binding.value, false));
    }
}

pub fn publishParallel(graph: *Graph, active_scope: *Storage, allocator: std.mem.Allocator, saved: Storage.Slice) zx.Error!void {
    const message = "Parallel result binding paths must not overlap";

    if (!generated) {
        for (0..saved.len) |index| {
            const binding = saved.get(index);

            try check(graph, saved, index, binding, message);
            try active_scope.append(allocator, binding);
        }

        return;
    }

    try publishGenerated(graph, active_scope, allocator, saved, message);
}

fn lookupSeed(graph: *Graph, rows: Storage.Slice, name: []const u8, span: zx.Span) zx.Error!?Graph.Id {
    const allocator = graph.pending.allocator;
    var selected: ?Graph.Id = null;
    var candidates: std.ArrayList(Graph.Id) = .empty;

    errdefer candidates.deinit(allocator);

    for (rows.items(.name), rows.items(.value)) |path, value| {
        if (!std.mem.eql(u8, path, name) or bindings.isVoid(graph, value)) continue;

        if (selected) |previous| {
            if (candidates.items.len == 0) {
                try candidates.ensureTotalCapacityPrecise(allocator, 2);

                candidates.appendAssumeCapacity(previous);
            }

            try candidates.append(allocator, value);
        }

        selected = value;
    }

    if (candidates.items.len == 0) return selected;

    const value = try graph.add(.unknown, span);

    errdefer graph.nodes.len -= 1;

    try graph.pending.binding_lookups.append(allocator, .{ .candidates = candidates.items, .value = value, .span = span });

    return value;
}

const binding_host = @import("bindings/host.zig");
const errors = @import("../project/workflow/errors.zig");
const registration = @import("generated_rx_scope_register");
const Input = std.meta.Child(registration.Input);
const Topology = std.meta.Child(@FieldType(Input, "topology"));
const Active = std.meta.Child(@FieldType(Input, "active"));

const Parallel = struct {
    scope: *Storage,
    allocator: std.mem.Allocator,
};

fn checkGenerated(graph: *Graph, rows: Storage.Slice, end: usize, binding: Binding, message: []const u8) zx.Error!void {
    const active: Active = .{ .names = rows.items(.name)[0..end], .values = @ptrCast(rows.items(.value)[0..end]) };
    const incoming: Active = .{ .names = &.{binding.name}, .values = &.{@backingInt(binding.value)} };

    try register(graph, active, incoming, &.{binding.span}, message, null);
}

fn publishGenerated(graph: *Graph, scope: *Storage, allocator: std.mem.Allocator, saved: Storage.Slice, message: []const u8) zx.Error!void {
    if (saved.len == 0) return;

    const active: Active = .{ .names = saved.items(.name), .values = @ptrCast(saved.items(.value)) };

    try register(graph, active, active, saved.items(.span), message, .{ .scope = scope, .allocator = allocator });
}

fn register(graph: *Graph, active: Active, incoming: Active, spans: []const zx.Span, message: []const u8, batch: ?Parallel) zx.Error!void {
    const topology: Topology = .{ .graph = &binding_host.view(Topology, graph), .parents = graph.parents() };

    const input: Input = .{
        .topology = &topology,
        .active = &active,
        .incoming = &incoming,
        .parallel = batch != null,
    };

    var buf: [2048]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(graph.scratch);

    defer arena.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&buf, arena.allocator());
    const result = zx.columns.invoke(registration.executeValue, scratch.allocator(), &input) catch |err| return errors.errorSet(err);

    for (result.deferred) |item| {
        try graph.pending.binding_collisions.append(graph.pending.allocator, .{
            .left = @fromBackingInt(item.left),
            .right = @fromBackingInt(item.right),
            .span = spans[@intCast(item.row)],
            .message = message,
        });
    }

    if (batch) |out| {
        const count: usize = @intCast(result.accepted);

        try out.scope.ensureUnusedCapacity(out.allocator, count);

        for (0..count) |index| {
            out.scope.appendAssumeCapacity(.{
                .name = incoming.names[index],
                .value = @fromBackingInt(incoming.values[index]),
                .span = spans[index],
            });
        }
    }

    if (result.conflict_row) |row| {
        return graph.reporter.fail(.name, spans[@intCast(row)], message);
    }
}

const lookup = @import("generated_rx_scope_lookup");
const LookupInput = std.meta.Child(lookup.Input);
const LookupTopology = std.meta.Child(@FieldType(LookupInput, "topology"));

fn readGenerated(graph: *Graph, rows: Storage.Slice, facts: []const []const u8, name: []const u8, identifier: bool, span: zx.Span) zx.Error!Reference {
    const query: LookupInput = .{
        .topology = &.{ .graph = &binding_host.view(LookupTopology, graph), .parents = graph.parents() },
        .active = &.{ .names = rows.items(.name), .values = @ptrCast(rows.items(.value)) },
        .name = name,
        .start = 0,
        .facts = facts,
        .identifier = identifier,
    };

    const result = zx.columns.invoke(lookup.executeValue, graph.pending.allocator, &query) catch |err| return errors.errorSet(err);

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
        };
    }

    return .{
        .value = if (result.value) |id| @fromBackingInt(id) else null,
        .implicit_input = result.implicit_input,
        .refined = result.refined,
    };
}
