const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const project = @import("frontend").project;
const model = @import("model.zig");
const Diagnostic = @import("../../call/target.zig").Diagnostic;
const generated = @import("rx_options").generated_graph;
const Self = @This();
pub const Error = std.mem.Allocator.Error || error{InvalidGraph};

allocator: std.mem.Allocator,
backing: std.mem.Allocator,
target_allocator: std.mem.Allocator,
temporary: std.heap.ArenaAllocator,
options: project.Options,
modules: model.Modules.Slice,
sources: model.Sources,
paths: *const project.source_index.Map,
edges: std.ArrayList(model.Edge) = .empty,
targets: std.ArrayList(u64) = .empty,
owner: usize = 0,
source_text: []const u8 = "",
package_scope: ?project.ImportScope = null,
issue: ?Diagnostic = null,
fn ownerPath(self: *const Self) []const u8 {
    return self.modules.items(.path)[self.owner];
}

pub fn begin(self: *Self, owner: usize, source_text: []const u8) void {
    self.owner = owner;
    self.source_text = source_text;
    self.package_scope = null;
}

fn scope(self: *Self) project.ImportScope {
    if (self.package_scope) |previous| return previous;

    const current = project.ImportScope.init(self.options.package_scopes, self.ownerPath());

    self.package_scope = current;

    return current;
}

pub fn dependencies(self: *Self) []const project.Package {
    return self.scope().dependencies(self.options.packages);
}

pub fn store(self: *Self, path: []const u8, location: rx.ast.Location, owner: []const u8) Error!void {
    if (comptime generated) {
        return registered.source(self, location, .store, .{ .path = path }, .{ .boundary = self.scope(), .store_owner = owner, .relative = true });
    }

    const temporary = self.temporary.allocator();
    const absolute = try std.fs.path.resolve(temporary, &.{ self.options.root_dir, path });

    defer temporary.free(absolute);

    const index = self.paths.get(absolute);

    if (index == null or self.sources.at(index.?) != .store) {
        return self.missingStore(owner, location);
    }

    try self.checkBoundary(absolute, location);
    try self.sourceEdge(index.?, location, .store);
}

pub fn fail(self: *Self, location: rx.ast.Location, message: []const u8) Error {
    self.issue = .{
        .path = self.ownerPath(),
        .location = model.Edge.locatePosition(location, self.source_text),
        .code = "module",
        .message = try self.allocator.dupe(u8, message),
    };

    return error.InvalidGraph;
}

fn source(self: *Self, path: []const u8, location: rx.ast.Location, reference: model.Reference, selected_row: ?usize) Error!void {
    const row = if (self.options.source_index == self.paths) selected_row else null;
    const index = row orelse self.paths.get(path) orelse return self.fail(location, "source module dependency is missing from the registered input set");

    try self.sourceEdge(index, location, reference);
}

fn sourceEdge(self: *Self, index: usize, location: rx.ast.Location, reference: model.Reference) Error!void {
    try self.targets.append(self.target_allocator, index);
    try self.edges.append(self.allocator, .{ .target = .{ .source = index }, .location = location, .reference = reference });
}

pub fn local(self: *Self, path: []const u8, location: rx.ast.Location, reference: model.Reference) Error!void {
    if (comptime generated) return self.registerLocal(path, location, reference, null);

    const temporary = self.temporary.allocator();
    const absolute = try std.fs.path.resolve(temporary, &.{ self.options.root_dir, path });

    defer temporary.free(absolute);

    const resolved: project.SourceSelection = if (std.mem.endsWith(u8, absolute, ".zx"))
        try project.selectIndexedSource(temporary, absolute, self.options.source_index)
    else
        .{ .path = absolute };

    defer if (resolved.path.ptr != absolute.ptr) temporary.free(resolved.path);

    return self.localSelected(resolved, location, reference, false);
}

pub fn qualified(self: *Self, path: []const u8, member: []const u8, location: rx.ast.Location) Error!void {
    if (comptime generated) return self.registerLocal(path, location, .call, member.len);

    const temporary = self.temporary.allocator();
    const absolute = try std.fs.path.resolve(temporary, &.{ self.options.root_dir, path });

    defer temporary.free(absolute);

    var row: ?usize = null;
    const known = project.source_index.Known{ .paths = self.options.source_index.?, .matched_row = &row };
    const selected = try project.module_path.selectQualified(temporary, absolute, member, known);

    defer if (selected.path.ptr != absolute.ptr) temporary.free(selected.path);

    try self.localSelected(.{ .path = selected.path, .row = row }, location, .call, selected.named);
}

fn registerLocal(self: *Self, path: []const u8, location: rx.ast.Location, reference: model.Reference, member_width: ?usize) Error!void {
    return registered.source(self, location, reference, .{ .path = path }, .{ .boundary = self.scope(), .relative = true, .member_width = member_width });
}

fn localSelected(self: *Self, resolved: project.SourceSelection, location: rx.ast.Location, reference: model.Reference, named: bool) Error!void {
    try self.checkBoundary(resolved.path, location);
    try self.source(resolved.path, location, reference, resolved.row);

    self.edges.items[self.edges.items.len - 1].named = named;
}

fn missingStore(self: *Self, owner: []const u8, location: rx.ast.Location) Error {
    self.issue = .{ .path = self.allocator.dupe(u8, owner) catch return error.OutOfMemory, .location = location, .code = "capability", .message = "Store definition is not registered" };

    return error.InvalidGraph;
}

fn checkBoundary(self: *Self, path: []const u8, location: rx.ast.Location) Error!void {
    var reporter: zx.Reporter = .{};

    self.scope().checkFile(path, &reporter, .{ .start = location.offset, .end = location.offset }) catch
        return self.fail(location, reporter.diagnostic.?.message);
}

pub fn import(self: *Self, reference: []const u8, location: rx.ast.Location, role: model.Reference, known: ?project.PackageMatch) Error!void {
    return self.importPlanned(reference, location, role, project.importRoute(reference), known);
}

pub fn importPlanned(self: *Self, reference: []const u8, location: rx.ast.Location, role: model.Reference, route: project.ImportRoute, known: ?project.PackageMatch) Error!void {
    switch (route) {
        .Invalid => return self.fail(location, "invalid or unknown import specifier"),
        .Intrinsic, .Interface => return self.nativeImport(reference, location, role),
        .Package => {
            if (self.options.internalModule(reference)) |entry| {
                return self.nativeImport(entry.key(), location, role);
            }
        },
        .File => {},
    }

    return self.resolveImport(reference, location, role, route, known);
}

pub fn resolveImport(self: *Self, reference: []const u8, location: rx.ast.Location, role: model.Reference, route: project.ImportRoute, known: ?project.PackageMatch) Error!void {
    var reporter: zx.Reporter = .{};
    const temporary = self.temporary.allocator();

    const resolved = project.resolveIndexedTarget(.{ .source = temporary, .compiled = self.allocator }, self.ownerPath(), reference, route, self.options, self.scope(), known, &reporter, .{ .start = location.offset, .end = location.offset }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return self.fail(location, reporter.diagnostic.?.message);
    };

    switch (resolved.target) {
        .source => |path| {
            defer temporary.free(path);

            if (comptime generated) return registered.source(self, location, role, .{ .path = path, .row = resolved.source_row }, .{});
            try self.source(path, location, role, resolved.source_row);
        },
        .compiled => |compiled| {
            if (comptime generated) return registered.external(self, location, role, .{ .compiled = compiled });

            self.modules.items(.compiled_dependency)[self.owner] = true;

            try self.edges.append(self.allocator, .{ .target = .{ .compiled = compiled }, .location = location, .reference = role });
        },
    }
}

pub fn nativeImport(self: *Self, name: []const u8, location: rx.ast.Location, role: model.Reference) Error!void {
    const target: model.Target = .{ .native = try self.allocator.dupe(u8, name) };

    if (comptime generated) return registered.external(self, location, role, target);

    try self.edges.append(self.allocator, .{ .target = target, .location = location, .reference = role });
}

const rx_edges = @import("references/scan.zig");

pub const Scan = struct {
    collector: *Self,
    sources: []const project.Source,
    modules: []const rx.ModuleSource,
    stores: []const rx.ModuleSource,
    cache: ?*project.ParseCache,
    owns_cache: bool,
    parsed: project.ParseCache.Prefetched = .{},
    reused: usize = 0,
    pub fn deinit(self: *Scan) void {
        self.finish(false);
    }
    pub fn open(self: *Scan, paths: []const []const u8, buckets: []const u64) std.mem.Allocator.Error!void {
        const path_index = self.collector.paths;

        @memcpy(path_index.keys, paths);
        @memcpy(path_index.buckets, buckets);

        return self.prefetch();
    }
    pub fn prefetch(self: *Scan) std.mem.Allocator.Error!void {
        const paths = self.collector.modules.items(.path);

        self.parsed = try self.cache.?.prefetchRegistered(self.collector.backing, self.sources, paths[0..self.sources.len]);
    }

    pub fn finish(self: *Scan, retain_parses: bool) void {
        if (!retain_parses) self.parsed.deinit(self.collector.backing);

        const cache = self.cache orelse return;
        cache.reused += self.reused;

        if (self.owns_cache) cache.deinit();

        self.cache = null;
        _ = self.collector.temporary.reset(.free_all);
    }
    pub fn collectZX(self: *Scan, owner: usize) Error!void {
        const document = self.sources[owner];
        const parsed = self.parsed.module(owner);
        const collector = self.collector;

        collector.begin(owner, document.source);

        self.reused += 1;

        if (parsed.diagnostic()) |issue| {
            collector.issue = .{
                .path = collector.modules.items(.path)[owner],
                .location = rx.sourceLocation(document.source, issue.span.start),
                .code = @tagName(issue.code),
                .message = try collector.allocator.dupe(u8, issue.message),
            };

            return error.InvalidGraph;
        }

        try rx_edges.collectZx(collector, parsed);
    }
    pub fn collectRX(self: *Scan, owner: usize, module: rx.ModuleSource) Error!void {
        self.collector.begin(owner, "");

        try rx_edges.collect(self.collector, module);
    }

    pub fn collect(self: *Scan, request: anytype) Error![]const u64 {
        const owner: usize = @intCast(request.owner);
        const row: usize = @intCast(request.row);

        switch (request.kind) {
            .ZX => try self.collectZX(owner),
            .RX => try self.collectRX(owner, self.modules[row]),
            .Store => try self.collectRX(owner, self.stores[row]),
        }

        return self.publish(owner);
    }
    pub fn publish(self: *Scan, owner: usize) std.mem.Allocator.Error![]const u64 {
        const collector = self.collector;

        collector.modules.items(.dependencies)[owner] = try collector.edges.toOwnedSlice(collector.allocator);

        _ = collector.temporary.reset(.retain_capacity);

        return collector.targets.items;
    }
};

const registered = struct {
    const builtin = @import("builtin");
    const rule = @import("generated_rx_publish_source_graph_edge");
    const Input = std.meta.Child(rule.Input);
    const Source = std.meta.Child(@typeInfo(@FieldType(Input, "source")).optional.child);
    const Table = std.meta.Child(@FieldType(Source, "index"));
    const Scope = std.meta.Child(@typeInfo(@FieldType(Source, "scope")).optional.child);
    const Location = rx.ast.Location;

    const Publication = struct {
        fn publish(
            collector: *Self,
            location: Location,
            role: model.Reference,
            store_owner: ?[]const u8,
            external_target: model.Target,
            selection: ?*const Source,
            compiled: bool,
        ) Self.Error!void {
            const temporary = collector.temporary.allocator();

            const input: Input = .{
                .source = selection,
                .compiled = compiled,
                .release = @ptrCast(&temporary),
            };

            const result = zx.columns.invoke(rule.executeValue, temporary, &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.WriteFailed => return error.OutOfMemory,
                else => unreachable,
            };

            if (!result.ok) {
                const message = result.message.?;

                if (!result.store_error) return collector.fail(location, message);

                collector.issue = .{
                    .path = try collector.allocator.dupe(u8, store_owner.?),
                    .location = location,
                    .code = "capability",
                    .message = message,
                };

                return error.InvalidGraph;
            }

            if (result.compiled) {
                collector.modules.items(.compiled_dependency)[collector.owner] = true;
            }

            const target: model.Target = if (result.target) |value| blk: {
                const index: usize = @intCast(value);

                try collector.targets.append(collector.target_allocator, index);

                break :blk .{ .source = index };
            } else external_target;

            try collector.edges.append(collector.allocator, .{
                .target = target,
                .location = location,
                .reference = role,
                .named = result.named,
            });
        }
    };
    pub fn source(collector: *Self, location: Location, role: model.Reference, selection: project.SourceSelection, details: struct {
        store_owner: ?[]const u8 = null,
        relative: bool = false,
        member_width: ?usize = null,
        boundary: ?project.ImportScope = null,
    }) Self.Error!void {
        const roots = zx.memory.borrowTextColumn("root", if (details.boundary) |boundary_scope| boundary_scope.scopes else &.{});

        const boundary: Scope = .{
            .roots = &.{ .items = @ptrCast(&roots), .length = roots.count },
            .owner = if (details.boundary) |boundary_scope| boundary_scope.owner else null,
            .windows = builtin.os.tag == .windows,
        };

        const other = collector.options.source_index;
        const index = table(collector.paths);
        const alternate = if (other != collector.paths) table(other.?) else undefined;

        try Publication.publish(collector, location, role, details.store_owner, undefined, &.{
            .path = selection.path,
            .index = &index,
            .matched = if (other == collector.paths) selection.row else null,
            .scope = if (details.boundary != null and roots.count != 0) &boundary else null,
            .store_start = if (details.store_owner != null) collector.sources.rx_end else null,
            .root = if (details.relative) collector.options.root_dir else null,
            .member_width = details.member_width,
            .selection_index = if (other != collector.paths) &alternate else null,
        }, false);
    }

    fn table(index: *const project.source_index.Map) Table {
        return .{ .keys = index.keys, .buckets = @ptrCast(&index.buckets), .capacity = index.buckets.len };
    }
    pub fn external(collector: *Self, location: Location, role: model.Reference, target: model.Target) Self.Error!void {
        try Publication.publish(collector, location, role, null, target, null, target == .compiled);
    }
};
