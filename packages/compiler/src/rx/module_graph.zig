const std = @import("std");
const dsl = @import("dsl");
const modules = @import("modules.zig");

pub const Selection = struct { path: []const u8, marks: ?[]const u32 = null };

pub fn validate(allocator: std.mem.Allocator, backing: std.mem.Allocator, registry: *const modules.Registry, sources: []const modules.Source, entries: []const []const u8, selection: ?*Selection, source_index: *usize, reporter: *dsl.Reporter) dsl.Error![]const usize {
    if (!@import("rx_options").generated_graph) return @import("dependency_graph/seed.zig").validate(allocator, sources, entries, source_index, reporter);

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const temporary = arena.allocator();
    const prepared = try PreparedGraph.build(temporary, registry, sources, entries);
    const execute = @import("generated_graph").executeValue;
    const Parameter = @typeInfo(@TypeOf(execute)).@"fn".param_types[1].?;
    const native_width = @sizeOf(usize) == @sizeOf(u64) and @alignOf(u64) >= @alignOf(usize);

    const input: PreparedGraph.Input = .{
        .offsets = prepared.offsets,
        .targets = prepared.targets,
        .issues = prepared.issues,
    };

    const entry = if (selection) |request| requestedEntry(registry, sources, request.path) else null;

    if (entry) |root| {
        const result = @import("generated_graph_selection").executeValue(temporary, &.{
            .graph = &input,
            .selection = &.{ .root = root },
        }) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            error.IndexOutOfBounds => unreachable,
        };

        if (result.message) |message| return fail(temporary, &prepared, sources, source_index, reporter, result.owner, result.edge, message);

        std.debug.assert(result.count == sources.len and result.order.len == sources.len);

        const marks = try allocator.dupe(u32, result.marks);

        errdefer allocator.free(marks);

        const order = try copyOrder(allocator, result.order, native_width);

        selection.?.marks = marks;

        return order;
    }

    const result = execute(temporary, if (@typeInfo(Parameter) == .pointer) &input else input) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        error.IndexOutOfBounds => unreachable,
    };

    if (result.message) |message| return fail(temporary, &prepared, sources, source_index, reporter, result.owner, result.edge, message);

    std.debug.assert(result.count == sources.len and result.order.len == sources.len);

    return copyOrder(allocator, result.order, native_width);
}

fn copyOrder(allocator: std.mem.Allocator, rows: []const u64, comptime native_width: bool) std.mem.Allocator.Error![]const usize {
    if (comptime native_width) return allocator.dupe(usize, @ptrCast(rows));

    const order = try allocator.alloc(usize, rows.len);

    for (order, rows) |*target, value| target.* = @intCast(value);

    return order;
}

fn fail(temporary: std.mem.Allocator, prepared: anytype, sources: []const modules.Source, source_index: *usize, reporter: *dsl.Reporter, owner: u64, edge: u64, message: []const u8) dsl.Error![]const usize {
    const owner_index: usize = @intCast(owner);
    const row = prepared.references[@intCast(edge)];
    const link = try PreparedGraph.link(temporary, &sources[owner_index], row);

    source_index.* = owner_index;

    return reporter.fail(.{
        .code = .context,
        .location = link.attribute.value_location,
        .element = link.node.name,
        .attribute = link.attribute.name,
        .message = message,
    });
}

fn requestedEntry(registry: *const modules.Registry, sources: []const modules.Source, path: []const u8) ?usize {
    const entry = registry.get(path) orelse return null;

    return if (std.mem.eql(u8, sources[entry].path, path)) entry else null;
}

const PreparedGraph = struct {
    const graph_rule = @import("generated_graph");
    const publish = @import("generated_graph_edges");
    const Tree = @import("dependency_graph/reference.zig").Tree;
    const memory = @import("zx").memory;
    const GraphParameter = @typeInfo(@TypeOf(graph_rule.executeValue)).@"fn".param_types[1].?;
    pub const Input = if (@typeInfo(GraphParameter) == .pointer) std.meta.Child(GraphParameter) else GraphParameter;
    const Issue = @typeInfo(@FieldType(Input, "issues")).pointer.child;
    const Edges = std.meta.Child(publish.Input);
    const Registry = std.meta.Child(@FieldType(Edges, "registry"));
    const batch_size = 16;
    const Link = struct { node: *const dsl.ast.Node, attribute: *const dsl.ast.Attribute };
    const Result = struct { offsets: []const u64, targets: []const u64, issues: []const Issue, references: []const u64 };

    comptime {
        std.debug.assert(@sizeOf(Issue) == @sizeOf(u8) and @alignOf(Issue) == @alignOf(u8));
        std.debug.assert(@backingInt(Issue.None) == 0 and @backingInt(Issue.InvalidPath) == 1 and @backingInt(Issue.Missing) == 2);
    }
    pub fn build(allocator: std.mem.Allocator, registered: *const modules.Registry, sources: []const modules.Source, entries: []const []const u8) std.mem.Allocator.Error!Result {
        var graph: Graph = .{ .offsets = try allocator.alloc(u64, sources.len + 1) };
        var cursor: Tree.Cursor = .{};
        var references: [batch_size][]const u8 = undefined;
        var package_allowed: [batch_size]u8 = undefined;

        const registry: Registry = .{
            .keys = registered.keys,
            .buckets = @ptrCast(&registered.buckets),
            .capacity = registered.buckets.len,
        };

        defer cursor.deinit(allocator);

        for (sources, 0..) |*source, owner| {
            if (source.indexedGraphReferences()) |indexed| {
                if (indexed.count == 0) continue;

                const values = memory.borrowIndirectTextColumn("attribute", "value", indexed.entries);
                const graph_column = memory.borrowReadColumn(bool, "graph", indexed.entries);
                const package_column = memory.borrowReadColumn(bool, "package_allowed", indexed.entries);
                const packages = memory.borrowTextColumn("specifier", source.packages);

                try graph.append(allocator, owner, .{
                    .directory = std.fs.path.dirname(entries[owner]) orelse ".",
                    .packages = &.{ .items = @ptrCast(&packages), .length = packages.count },
                    .registry = &registry,
                    .candidates = &.{
                        .references = &.{},
                        .package_allowed = &.{},
                        .first = 0,
                        .indexed = &.{
                            .values = @ptrCast(&values),
                            .graph = @ptrCast(&graph_column),
                            .packages = @ptrCast(&package_column),
                            .count = indexed.entries.len,
                        },
                    },
                });

                continue;
            }

            cursor.reset(&source.node);

            const directory = std.fs.path.dirname(entries[owner]) orelse ".";
            const packages = memory.borrowTextColumn("specifier", source.packages);
            var first: usize = 0;

            while (try cursor.batch(allocator, &references, &package_allowed)) |count| {
                try graph.append(allocator, owner, .{
                    .directory = directory,
                    .packages = &.{ .items = @ptrCast(&packages), .length = packages.count },
                    .registry = &registry,
                    .candidates = &.{ .references = references[0..count], .package_allowed = package_allowed[0..count], .first = first, .indexed = null },
                });

                first += count;
            }
        }

        @memset(graph.offsets[graph.next_owner .. sources.len + 1], graph.targets.items.len);

        return .{
            .offsets = graph.offsets,
            .targets = graph.targets.items,
            .issues = @ptrCast(graph.issues.items),
            .references = graph.references.items,
        };
    }
    pub fn link(allocator: std.mem.Allocator, source: *const modules.Source, row: u64) std.mem.Allocator.Error!Link {
        if (source.indexedGraphReferences()) |indexed| {
            const selection = indexed.entries[@intCast(row)];

            return .{ .node = selection.node, .attribute = selection.attribute.? };
        }

        var cursor: Tree.Cursor = .{};

        defer cursor.deinit(allocator);
        cursor.reset(&source.node);

        const selection = (try cursor.seek(allocator, true, row)).?;

        return .{ .node = selection.node, .attribute = selection.attribute.? };
    }

    const Graph = struct {
        offsets: []u64,
        targets: std.ArrayList(u64) = .empty,
        issues: std.ArrayList(u8) = .empty,
        references: std.ArrayList(u64) = .empty,
        next_owner: usize = 0,
        fn append(self: *Graph, allocator: std.mem.Allocator, owner: usize, request: Edges) std.mem.Allocator.Error!void {
            @memset(self.offsets[self.next_owner .. owner + 1], self.targets.items.len);

            self.next_owner = owner + 1;
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            var buffer: [512]u8 = undefined;
            var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

            const result = publish.executeValue(scratch.allocator(), &request) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            try self.targets.appendSlice(allocator, result.targets);
            try self.issues.appendSlice(allocator, result.issues);
            try self.references.appendSlice(allocator, result.references);
        }
    };
};
