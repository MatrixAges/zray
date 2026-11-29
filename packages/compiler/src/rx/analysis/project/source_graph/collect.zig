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

        try references.collectZx(collector, parsed);
    }
    pub fn collectRX(self: *Scan, owner: usize, module: rx.ModuleSource) Error!void {
        self.collector.begin(owner, "");

        try references.collect(self.collector, module);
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
            };

            const result = rule.executeIn(temporary, &input) catch |err| switch (@as(anyerror, err)) {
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

pub const references = struct {
    const Reference = @import("model.zig").Reference;
    const Edge = @import("model.zig").Edge;
    const rule = @import("generated_rx_scan_source_graph");
    const Input = std.meta.Child(rule.Input);
    const NativeImports = std.meta.Child(std.meta.Child(@FieldType(Input, "native_imports")));
    const ScanInput = std.meta.Child(@FieldType(Input, "scan"));
    const Registry = std.meta.Child(@typeInfo(@FieldType(ScanInput, "internal")).optional.child);
    const internal_fields = .{ .names = "module", .specifiers = "specifier", .identities = "identity" };
    const Deliveries = rule.Output;
    const Delivery = std.meta.Elem(Deliveries);
    const Cursor = rx.dependency_reference.Tree.Cursor;
    const Entry = rx.dependency_reference.Entry;
    const missing_attribute: @FieldType(Entry, "attribute") = null;
    const Target = @FieldType(Entry, "target");
    const Role = @FieldType(Entry, "role");
    const Location = rx.ast.Location;

    comptime {
        std.debug.assert(@sizeOf(Target) == 1 and @sizeOf(Role) == 1);
        std.debug.assert(@backingInt(Target.Module) == 0 and @backingInt(Target.Function) == 1 and @backingInt(Target.Store) == 2);
        std.debug.assert(@backingInt(Role.Dependency) == @backingInt(Reference.dependency));
        std.debug.assert(@backingInt(Role.Call) == @backingInt(Reference.call));
        std.debug.assert(@backingInt(Role.TypeImport) == @backingInt(Reference.type_import));
    }

    fn collectGenerated(collector: anytype, module: rx.ModuleSource) @TypeOf(collector.*).Error!void {
        const indexed = module.indexedReferences();

        if (indexed != null and indexed.?.len == 0) return;

        const discovering = @TypeOf(collector) != *Self;
        const internal = internalColumns(if (discovering) &.{} else collector.options.internal_modules);
        const packages = zx.memory.borrowTextColumn("specifier", collector.dependencies());
        const allocator = collector.temporary.allocator();
        var cursor: Cursor = .{};

        defer cursor.deinit(allocator);

        if (indexed == null) cursor.reset(&module.node);

        const Tree = std.meta.Child(std.meta.Child(@FieldType(Input, "cursor")));
        const Layout = std.meta.Child(@FieldType(Tree, "layout"));

        try execute(collector, &.{
            .scan = &.{
                .internal = if (discovering) null else &internalView(&internal),
                .packages = &.{ .items = @ptrCast(&packages), .length = packages.count },
                .intrinsic = if (indexed == null) project.intrinsic_import else null,
                .discover = discovering,
            },
            .xml = &.{
                .owner = module.path,
                .directory = std.fs.path.dirname(module.path) orelse ".",
                .layout = &comptime rx.astLayout(Layout),
            },
            .indexed = if (indexed) |entries| &.{
                .bytes = std.mem.sliceAsBytes(entries),
                .width = @sizeOf(Entry),
                .node = @offsetOf(Entry, "node"),
                .attribute = @offsetOf(Entry, "attribute"),
                .target = @offsetOf(Entry, "target"),
                .role = @offsetOf(Entry, "role"),
                .package_allowed = @offsetOf(Entry, "package_allowed"),
                .node_pointer_width = @sizeOf(@FieldType(Entry, "node")),
                .missing_attribute = std.mem.asBytes(&missing_attribute),
                .node_width = @sizeOf(rx.ast.Node),
                .attribute_width = @sizeOf(rx.ast.Attribute),
                .count = entries.len,
            } else null,
            .cursor = if (indexed == null) &cursor.borrow(Tree, &allocator) else null,
            .imports = null,
            .native_imports = null,
        });
    }

    fn collectIndexedZx(collector: anytype, header: anytype) @TypeOf(collector.*).Error!void {
        const imports = header.storage.imports;

        if (imports.len == 0) return;

        const Imports = std.meta.Child(std.meta.Child(@FieldType(Input, "imports")));

        return scanZx(collector, &.{
            .source = header.source,
            .rows = zx.columns.slice(@FieldType(Imports, "rows"), imports),
        }, null);
    }
    pub fn collectNativeZx(collector: anytype, imports: []const zx.ast.Import) @TypeOf(collector.*).Error!void {
        if (imports.len == 0) return;

        const paths = zx.memory.borrowTextColumn("path", imports);
        const offsets = zx.memory.borrowNestedColumn(usize, &.{ "span", "start" }, imports);

        return scanZx(collector, null, &.{
            .paths = @ptrCast(&paths),
            .offsets = @ptrCast(&offsets),
            .count = imports.len,
        });
    }

    fn scanZx(collector: anytype, imports: @FieldType(Input, "imports"), native_imports: ?*const NativeImports) @TypeOf(collector.*).Error!void {
        const discovering = @TypeOf(collector) != *Self;
        const internal = internalColumns(if (discovering) &.{} else collector.options.internal_modules);
        const packages = zx.memory.borrowTextColumn("specifier", collector.dependencies());

        return execute(collector, &.{
            .scan = &.{
                .internal = if (discovering) null else &internalView(&internal),
                .packages = &.{ .items = @ptrCast(&packages), .length = packages.count },
                .intrinsic = project.intrinsic_import,
                .discover = discovering,
            },
            .xml = null,
            .indexed = null,
            .cursor = null,
            .imports = imports,
            .native_imports = native_imports,
        });
    }

    fn execute(collector: anytype, input: *const Input) @TypeOf(collector.*).Error!void {
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, collector.temporary.allocator());

        const deliveries = rule.executeIn(scratch.allocator(), input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        for (deliveries) |delivery| try apply(collector, delivery);
    }

    fn apply(collector: anytype, delivery: Delivery) @TypeOf(collector.*).Error!void {
        const discovering = @TypeOf(collector) != *Self;

        const location = if (delivery.location) |bytes|
            @as(*const Location, @ptrCast(@alignCast(bytes.ptr))).*
        else
            Edge.atOffset(@intCast(delivery.offset), delivery.approximate orelse discovering);

        const role: Reference = @fromBackingInt(@intCast(delivery.role));

        const selection: ?project.PackageMatch = if (delivery.package_route) .{
            .first = if (delivery.first) |row| @intCast(row) else null,
            .duplicate = delivery.duplicate,
        } else null;

        return switch (delivery.kind) {
            .Diagnostic => collector.fail(location, delivery.value.?),
            .Source => if (delivery.member) |member|
                collector.qualified(delivery.path.?, member, location)
            else
                collector.local(delivery.path.?, location, role),
            .Store => collector.store(delivery.path.?, location, delivery.value.?),
            .Import => if (comptime discovering)
                collector.import(delivery.value.?, location, role, selection)
            else
                collector.resolveImport(delivery.value.?, location, role, if (delivery.package_route) .Package else .File, selection),
            .Native => if (comptime discovering) unreachable else collector.nativeImport(delivery.value.?, location, role),
        };
    }

    fn internalColumns(rows: []const project.NativeInterface) zx.memory.ReadFields(internal_fields) {
        return zx.memory.borrowReadFields(internal_fields, rows);
    }

    fn internalView(columns: *const zx.memory.ReadFields(internal_fields)) Registry {
        var registry: Registry = undefined;

        columns.fill(&registry);

        registry.length = columns.count;

        return registry;
    }

    pub const collect = if (generated) collectGenerated else @import("seed.zig").collectSeed;

    pub fn collectZx(collector: anytype, parsed: *const project.ParseCache.ModuleResult) @TypeOf(collector.*).Error!void {
        switch (parsed.*) {
            .native => |*native| {
                const program = native.value.parsed.ast;

                if (comptime generated) return collectNativeZx(collector, program.imports);

                return @import("seed.zig").collectZxSeed(collector, zx.syntax.header.Native{ .program = program });
            },
            .indexed => |*indexed| if (project.ParseCache.indexed_enabled)
                return collectIndexedZx(collector, indexed.header())
            else
                unreachable,
        }
    }
};
