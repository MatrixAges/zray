const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const project = @import("frontend").project;
const model = @import("model.zig");
const Diagnostic = @import("../../call/target.zig").Diagnostic;
const Self = @This();
pub const Error = rx.HostError || error{InvalidGraph};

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

pub fn fail(self: *Self, location: rx.ast.Location, message: []const u8) Error {
    self.issue = .{
        .path = self.ownerPath(),
        .location = model.Edge.locatePosition(location, self.source_text),
        .code = "module",
        .message = try self.allocator.dupe(u8, message),
    };

    return error.InvalidGraph;
}

fn source(self: *Self, path: []const u8, location: rx.ast.Location, reference: model.Reference, selected_row: ?usize, named: bool) Error!void {
    const row = if (self.options.source_index == self.paths) selected_row else null;
    const index = row orelse self.paths.get(path) orelse return self.fail(location, "source module dependency is missing from the registered input set");

    try self.sourceEdge(index, location, reference, named);
}

fn sourceEdge(self: *Self, index: usize, location: rx.ast.Location, reference: model.Reference, named: bool) Error!void {
    try self.targets.append(self.target_allocator, index);
    try self.edges.append(self.allocator, .{ .target = .{ .source = index }, .location = location, .reference = reference, .named = named });
}

fn missingStore(self: *Self, owner: []const u8, location: rx.ast.Location) Error {
    self.issue = .{ .path = self.allocator.dupe(u8, owner) catch return error.OutOfMemory, .location = location, .code = "capability", .message = "State definition is not registered" };

    return error.InvalidGraph;
}

pub fn resolveImport(self: *Self, reference: []const u8, location: rx.ast.Location, role: model.Reference, route: project.ImportRoute, known: ?project.PackageMatch, named: bool) Error!void {
    var reporter: zx.Reporter = .{};

    defer if (reporter.diagnostic) |d| d.deinit();

    const temporary = self.temporary.allocator();

    const resolved = project.resolveIndexedTarget(.{ .source = temporary, .compiled = self.allocator }, self.ownerPath(), reference, route, self.options, self.scope(), known, &reporter, .{ .start = location.offset, .end = location.offset }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return self.fail(location, reporter.diagnostic.?.message);
    };

    switch (resolved.target) {
        .source => |path| {
            defer temporary.free(path);

            try self.source(path, location, role, resolved.source_row, named);
        },
        .compiled => |compiled| {
            self.modules.items(.compiled_dependency)[self.owner] = true;

            try self.edges.append(self.allocator, .{ .target = .{ .compiled = compiled }, .location = location, .reference = role });
        },
    }
}

pub fn nativeImport(self: *Self, name: []const u8, location: rx.ast.Location, role: model.Reference) Error!void {
    const target: model.Target = .{ .native = try self.allocator.dupe(u8, name) };

    try self.edges.append(self.allocator, .{ .target = target, .location = location, .reference = role });
}

pub const Scan = struct {
    collector: *Self,
    sources: []const project.Source,
    modules: []const rx.ModuleSource,
    stores: []const rx.ModuleSource,
    app_states: []const project.Source = &.{},
    cache: ?*project.ParseCache,
    owns_cache: bool,
    parsed: project.ParseCache.Prefetched = .{},
    reused: usize = 0,
    pub fn deinit(self: *Scan) void {
        self.finish(false);
    }
    pub fn prefetch(self: *Scan) rx.HostError!void {
        const paths = self.collector.modules.items(.path);

        self.parsed = try self.cache.?.prefetchRegistered(self.collector.backing, self.sources, paths[0..self.sources.len]);
    }

    pub fn initPrefetch(self: *Scan) std.mem.Allocator.Error!void {
        const paths = self.collector.modules.items(.path);

        self.parsed = try self.cache.?.initPrefetched(self.collector.backing, self.sources, paths[0..self.sources.len]);
    }
    pub fn prefetchRows(self: *Scan, rows: []const usize) rx.HostError!void {
        try self.cache.?.prefetchSubsetHeaders(&self.parsed, rows);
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
    pub fn collectAppState(self: *Scan, owner: usize, document: project.Source) Error!void {
        const collector = self.collector;
        const imports_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScanAppStateImports", "rx_scan_app_state_imports");

        collector.begin(owner, document.source);

        const scanned = imports_rule.executeCanonical(collector.temporary.allocator(), document.source) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        if (scanned.diagnostic) |issue| {
            collector.issue = .{
                .path = collector.modules.items(.path)[owner],
                .location = rx.sourceLocation(document.source, @intCast(issue.start)),
                .code = try collector.allocator.dupe(u8, issue.code),
                .message = try collector.allocator.dupe(u8, issue.message),
            };

            return error.InvalidGraph;
        }

        try references.scanZx(collector, document.source, scanned.imports, &.{});
    }
    pub fn collectOwner(self: *Scan, owner: usize) Error![]const u64 {
        switch (self.collector.sources.at(owner)) {
            .zx => try self.collectZX(owner),
            .rx => |row| try self.collectRX(owner, self.modules[row]),
            .store => |row| if (row < self.stores.len)
                try self.collectRX(owner, self.stores[row])
            else
                try self.collectAppState(owner, self.app_states[row - self.stores.len]),
        }

        return self.publish(owner);
    }
    pub fn publish(self: *Scan, owner: usize) std.mem.Allocator.Error![]const u64 {
        const collector = self.collector;

        collector.modules.items(.dependencies)[owner] = try collector.edges.toOwnedSlice(collector.allocator);

        _ = collector.temporary.reset(.{ .retain_with_limit = 64 << 10 });

        return collector.targets.items;
    }
};

pub const references = struct {
    const Reference = @import("model.zig").Reference;
    const Edge = @import("model.zig").Edge;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxScanSourceGraph", "rx_scan_source_graph");
    const Input = rule.ValueInput;
    const Imports = zx.facade.DerefOptional(@FieldType(Input, "imports"));
    const XmlInput = zx.facade.DerefOptional(@FieldType(Input, "xml"));
    const Layout = zx.facade.DerefOne(@FieldType(XmlInput, "layout"));
    const IndexedInput = zx.facade.DerefOptional(@FieldType(Input, "indexed"));
    const ScanInput = zx.facade.DerefOne(@FieldType(Input, "scan"));
    const Registry = zx.facade.DerefOptional(@FieldType(ScanInput, "internal"));
    const Registration = zx.facade.DerefOptional(@FieldType(ScanInput, "registration"));
    const Table = zx.facade.DerefOne(@FieldType(Registration, "index"));
    const Scope = zx.facade.DerefOne(@FieldType(Registration, "scope"));
    const Roots = zx.facade.DerefOne(@FieldType(Scope, "roots"));
    const internal_fields = .{ .names = "module", .specifiers = "specifier", .identities = "identity" };
    const Delivery = std.meta.Elem(rule.ValueOutput);
    const Entry = rx.dependency_reference.Entry;
    const missing_attribute: @FieldType(Entry, "attribute") = null;
    const Target = @FieldType(Entry, "target");
    const Role = @FieldType(Entry, "role");
    const Location = rx.ast.Location;

    comptime {
        std.debug.assert(@sizeOf(Target) == 1 and @sizeOf(Role) == 1);
        std.debug.assert(@backingInt(Target.Module) == 0 and @backingInt(Target.Function) == 1 and @backingInt(Target.Store) == 2 and @backingInt(Target.State) == 3);
        std.debug.assert(@backingInt(Role.Dependency) == @backingInt(Reference.dependency));
        std.debug.assert(@backingInt(Role.Call) == @backingInt(Reference.call));
        std.debug.assert(@backingInt(Role.TypeImport) == @backingInt(Reference.type_import));
    }
    fn extractRxLocalPrefixes(allocator: std.mem.Allocator, node: rx.ast.Node) std.mem.Allocator.Error!struct { items: []const project.LocalPrefix, locations: []const Location } {
        var count: usize = 0;

        for (node.children) |child| {
            if (std.mem.eql(u8, child.name, "Prefix")) count += 1;
        }

        if (count == 0) return .{ .items = &.{}, .locations = &.{} };

        const items = try allocator.alloc(project.LocalPrefix, count);
        const locations = try allocator.alloc(Location, count);
        var idx: usize = 0;

        for (node.children) |child| {
            if (!std.mem.eql(u8, child.name, "Prefix")) continue;

            var name: []const u8 = "";
            var target: []const u8 = "";

            for (child.attributes) |attr| {
                if (std.mem.eql(u8, attr.name, "as")) {
                    name = attr.value;
                } else if (std.mem.eql(u8, attr.name, "from")) {
                    target = attr.value;
                }
            }

            items[idx] = .{ .name = name, .target = target };
            locations[idx] = child.location;
            idx += 1;
        }

        return .{ .items = items, .locations = locations };
    }

    fn scopePathPrefixes(collector: anytype) []const project.PathPrefix {
        if (comptime @TypeOf(collector) == *Self) {
            return collector.scope().pathPrefixes(collector.options.path_prefixes);
        }

        if (comptime @hasField(@TypeOf(collector.*), "import_scope") and @hasField(@TypeOf(collector.*), "project")) {
            return collector.import_scope.pathPrefixes(collector.project.path_prefixes);
        }

        return &.{};
    }

    fn collectGenerated(collector: anytype, module: rx.ModuleSource) @TypeOf(collector.*).Error!void {
        const extracted = try extractRxLocalPrefixes(collector.temporary.allocator(), module.node);

        if (extracted.items.len != 0) {
            if (try project.findLocalPrefixIssue(collector.temporary.allocator(), extracted.items, scopePathPrefixes(collector))) |issue| {
                return collector.fail(extracted.locations[issue.bad_index], issue.message);
            }
        }

        const indexed = module.indexedReferences();

        if (indexed != null and indexed.?.len == 0) return;

        const indexed_val: IndexedInput = if (indexed) |entries| .{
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
        } else undefined;

        try execute(collector, .{
            .scan = undefined,
            .xml = .{ .owner = module.path, .directory = std.fs.path.dirname(module.path) orelse ".", .root = aliasAnchor(collector, module.path), .layout = comptime rx.astLayout(Layout) },
            .indexed = if (indexed != null) indexed_val else null,
            .root = if (indexed == null) std.mem.asBytes(&module.node) else null,
            .imports = null,
        }, if (indexed == null) project.intrinsic_import else null, extracted.items);
    }

    fn aliasAnchor(collector: anytype, module_path: []const u8) []const u8 {
        if (comptime @TypeOf(collector) == *Self) {
            return collector.options.aliasRoot(collector.ownerPath(), collector.scope().root(""));
        }

        return collector.aliasRoot(module_path);
    }
    const RegistrationView = struct {
        const Buckets = zx.facade.DerefOne(@FieldType(Table, "buckets"));

        collector: *Self,
        scope: project.ImportScope,
        roots: zx.memory.TextColumn,
        paths: *const project.source_index.Map,
        selected: ?*const project.source_index.Map,
        index_buckets: Buckets,
        alternate_buckets: Buckets,
        fn init(collector: *Self) RegistrationView {
            const boundary_scope = collector.scope();
            const paths = collector.paths;
            const selected = collector.options.source_index.?;

            return .{
                .collector = collector,
                .scope = boundary_scope,
                .roots = zx.memory.borrowTextColumn("root", boundary_scope.scopes),
                .paths = paths,
                .selected = if (selected != paths) selected else null,
                .index_buckets = .{ .values = paths.buckets },
                .alternate_buckets = if (selected != paths) .{ .values = selected.buckets } else undefined,
            };
        }
        fn view(self: *const RegistrationView, boundary: *Scope, roots: *Roots, index_table: *Table, alternate_table: *Table) Registration {
            roots.* = .{ .items = zx.columns.pointer(@FieldType(Roots, "items"), &self.roots), .length = self.roots.count };
            boundary.* = .{ .roots = roots.*, .owner = self.scope.owner, .windows = @import("builtin").os.tag == .windows };
            index_table.* = table(self.paths, &self.index_buckets);

            if (self.selected) |selected| alternate_table.* = table(selected, &self.alternate_buckets);

            return .{
                .index = index_table.*,
                .selection_index = if (self.selected != null) alternate_table.* else null,
                .scope = boundary.*,
                .root = self.collector.options.root_dir,
                .store_start = self.collector.sources.rx_end,
            };
        }
        fn table(index: *const project.source_index.Map, buckets: *const Buckets) Table {
            return .{ .keys = index.keys, .buckets = buckets.*, .capacity = index.buckets.len };
        }
    };

    fn scanZx(collector: anytype, text: []const u8, imports: anytype, local_prefixes: []const project.LocalPrefix) @TypeOf(collector.*).Error!void {
        if (imports.len == 0) return;

        const ImportPrefixSlice = @typeInfo(@FieldType(Imports, "prefixes")).optional.child;

        const imports_val: Imports = .{
            .source = text,
            .rows = zx.columns.slice(@FieldType(Imports, "rows"), imports),
            .prefixes = if (local_prefixes.len != 0) zx.columns.view(ImportPrefixSlice, local_prefixes) else null,
        };

        return execute(collector, .{
            .scan = undefined,
            .xml = null,
            .indexed = null,
            .root = null,
            .imports = imports_val,
        }, project.intrinsic_import, &.{});
    }

    fn execute(collector: anytype, input: Input, intrinsic: ?[]const u8, local_prefixes: []const project.LocalPrefix) @TypeOf(collector.*).Error!void {
        const discovering = @TypeOf(collector) != *Self;
        const internal = internalColumns(if (discovering) &.{} else collector.options.internal_modules);
        const packages = zx.memory.borrowTextColumn("specifier", collector.dependencies());
        const registration = if (discovering) {} else RegistrationView.init(collector);

        const prefix_slice: []const []const u8 = if (comptime !discovering)
            if (registration.scope.scopes.len == 0) collector.options.alias_roots else &.{}

        else
            &.{};

        const package_prefixes = zx.memory.borrowTextSlice(prefix_slice);
        var boundary: Scope = undefined;
        var roots: Roots = undefined;
        var index_table: Table = undefined;
        var alternate_table: Table = undefined;
        const internal_val = if (discovering) undefined else internalView(&internal);
        const reg_val = if (discovering) undefined else registration.view(&boundary, &roots, &index_table, &alternate_table);
        const OwnerOptChild = @typeInfo(@FieldType(ScanInput, "owner")).optional.child;

        const owner_val: zx.facade.DerefOne(OwnerOptChild) = if (discovering or input.imports == null) undefined else .{
            .path = collector.ownerPath(),
            .root = collector.options.aliasRoot(collector.ownerPath(), registration.scope.root(collector.options.root_dir)),
        };

        const PackagesField = @FieldType(ScanInput, "packages");
        const Packages = zx.facade.DerefOne(PackagesField);
        const packages_val: Packages = .{ .items = zx.columns.pointer(@FieldType(Packages, "items"), &packages), .length = packages.count };
        const prefixes_val: Packages = .{ .items = zx.columns.pointer(@FieldType(Packages, "items"), &package_prefixes), .length = package_prefixes.count };

        const path_prefix_slice: []const project.PathPrefix = if (comptime !discovering)
            registration.scope.pathPrefixes(collector.options.path_prefixes)

        else if (comptime @hasField(@TypeOf(collector.*), "import_scope") and @hasField(@TypeOf(collector.*), "project"))
            collector.import_scope.pathPrefixes(collector.project.path_prefixes)
        else
            &.{};

        const PathPrefixSlice = @typeInfo(@FieldType(ScanInput, "path_prefixes")).optional.child;
        const LocalPrefixSlice = @typeInfo(@FieldType(ScanInput, "local_prefixes")).optional.child;

        const scan_val: ScanInput = .{
            .internal = if (discovering) null else internal_val,
            .registration = if (discovering) null else reg_val,
            .owner = if (discovering or input.imports == null) null else owner_val,
            .packages = packages_val,
            .package_prefixes = prefixes_val,
            .path_prefixes = zx.columns.view(PathPrefixSlice, path_prefix_slice),
            .local_prefixes = if (local_prefixes.len != 0) zx.columns.view(LocalPrefixSlice, local_prefixes) else null,
            .intrinsic = intrinsic,
            .discover = discovering,
        };

        var request = input;

        request.scan = scan_val;
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, collector.temporary.allocator());

        const deliveries = rule.executeCanonical(scratch.allocator(), request) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow => return error.InternalOverflow,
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
            .Source => if (comptime discovering)
                if (delivery.member) |member|
                    collector.qualified(delivery.path.?, member, location)
                else
                    collector.local(delivery.path.?, location, role)

            else
                unreachable,
            .Store => if (comptime discovering) collector.store(delivery.path.?, location, delivery.value.?) else unreachable,
            .RegisteredSource => if (comptime discovering)
                unreachable
            else
                collector.sourceEdge(@intCast(delivery.target.?), location, role, delivery.named.?),
            .MissingStore => if (comptime discovering) unreachable else collector.missingStore(delivery.value.?, location),
            .Import => if (comptime discovering)
                collector.import(delivery.value.?, location, role, selection)
            else
                collector.resolveImport(delivery.value.?, location, role, if (delivery.package_route) .Package else .File, selection, delivery.named orelse false),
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

    pub const collect = collectGenerated;

    pub fn collectZx(collector: anytype, parsed: *const project.ParseCache.ModuleResult) @TypeOf(collector.*).Error!void {
        const source_text, const imports, const prefix_count = switch (parsed.*) {
            .native => |*native| .{ native.value.parsed.source, native.value.parsed.output.imports, native.value.parsed.header().prefixCount() },
            .indexed => |*indexed| .{ indexed.source, indexed.output.imports, indexed.header().prefixCount() },
        };

        var local_prefixes: []const project.LocalPrefix = &.{};

        if (prefix_count != 0) {
            const tmp = collector.temporary.allocator();
            const items = try tmp.alloc(project.LocalPrefix, prefix_count);
            const spans = try tmp.alloc(zx.Span, prefix_count);

            for (0..prefix_count) |i| {
                const prefix = switch (parsed.*) {
                    .native => |*native| native.value.parsed.header().prefixAt(i),
                    .indexed => |*indexed| indexed.header().prefixAt(i),
                };

                items[i] = .{ .name = prefix.name.text, .target = prefix.path };
                spans[i] = prefix.span;
            }

            if (try project.findLocalPrefixIssue(tmp, items, scopePathPrefixes(collector))) |issue| {
                return collector.fail(rx.sourceLocation(source_text, spans[issue.bad_index].start), issue.message);
            }

            local_prefixes = items;
        }

        return scanZx(collector, source_text, imports, local_prefixes);
    }

    pub const AppStateImport = struct { path: []const u8, span: zx.Span };

    pub fn collectAppStateSource(collector: anytype, allocator: std.mem.Allocator, text: []const u8) @TypeOf(collector.*).Error!void {
        const imports_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScanAppStateImports", "rx_scan_app_state_imports");

        const scanned = imports_rule.executeCanonical(allocator, text) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        if (scanned.diagnostic != null) return;

        return scanZx(collector, text, scanned.imports, &.{});
    }
    pub fn scanAppStateImports(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const AppStateImport {
        const imports_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScanAppStateImports", "rx_scan_app_state_imports");

        const scanned = imports_rule.executeCanonical(allocator, text) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return &.{},
            else => unreachable,
        };

        if (scanned.diagnostic != null or scanned.imports.len == 0) return &.{};

        const out = try allocator.alloc(AppStateImport, scanned.imports.len);

        for (scanned.imports, out) |imp, *slot| {
            const raw = text[@intCast(imp.path.start)..@intCast(imp.path.end)];
            const unquoted = if (raw.len >= 2 and raw[0] == '"' and raw[raw.len - 1] == '"') raw[1 .. raw.len - 1] else raw;

            slot.* = .{
                .path = unquoted,
                .span = .{ .start = @intCast(imp.span.start), .end = @intCast(imp.span.end) },
            };
        }

        return out;
    }
};
