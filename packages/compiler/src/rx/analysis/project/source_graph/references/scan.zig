const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const project = @import("frontend").project;
const Collector = @import("../collect.zig");
const Reference = @import("../model.zig").Reference;
const Edge = @import("../model.zig").Edge;
const rule = @import("generated_rx_scan_source_graph");
const Input = std.meta.Child(rule.Input);
const NativeImports = std.meta.Child(std.meta.Child(@FieldType(Input, "native_imports")));
const Scan = std.meta.Child(@FieldType(Input, "scan"));
const Registry = std.meta.Child(@typeInfo(@FieldType(Scan, "internal")).optional.child);
const internal_fields = .{ .names = "module", .specifiers = "specifier", .identities = "identity" };
const Deliveries = @typeInfo(@TypeOf(rule.executeValue(undefined, undefined))).error_union.payload;
const Delivery = std.meta.Elem(Deliveries);
const Cursor = rx.dependency_reference.Tree.Cursor;
const Entry = rx.dependency_reference.Entry;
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

fn collectGenerated(collector: anytype, source: rx.ModuleSource) @TypeOf(collector.*).Error!void {
    const indexed = source.indexedReferences();

    if (indexed != null and indexed.?.len == 0) return;

    const discovering = @TypeOf(collector) != *Collector;
    const internal = internalColumns(if (discovering) &.{} else collector.options.internal_modules);
    const packages = zx.memory.borrowTextColumn("specifier", collector.dependencies());
    const allocator = collector.temporary.allocator();
    var cursor: Cursor = .{};

    defer cursor.deinit(allocator);

    if (indexed == null) cursor.reset(&source.node);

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
            .owner = source.path,
            .directory = std.fs.path.dirname(source.path) orelse ".",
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
    const discovering = @TypeOf(collector) != *Collector;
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

    const deliveries = zx.columns.invoke(rule.executeValue, scratch.allocator(), input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    for (deliveries) |delivery| try apply(collector, delivery);
}

fn apply(collector: anytype, delivery: Delivery) @TypeOf(collector.*).Error!void {
    const discovering = @TypeOf(collector) != *Collector;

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

const generated = @import("rx_options").generated_graph;
pub const collect = if (generated) collectGenerated else @import("../seed.zig").collectSeed;

pub fn collectZx(collector: anytype, parsed: *const project.ParseCache.ModuleResult) @TypeOf(collector.*).Error!void {
    switch (parsed.*) {
        .native => |*native| {
            const program = native.value.parsed.ast;

            if (comptime generated) return collectNativeZx(collector, program.imports);

            return @import("../seed.zig").collectZxSeed(collector, zx.syntax.header.Native{ .program = program });
        },
        .indexed => |*indexed| if (project.ParseCache.indexed_enabled) {
            const header = indexed.header();

            if (comptime generated) return collectIndexedZx(collector, header);

            return @import("../seed.zig").collectZxSeed(collector, header);
        } else unreachable,
    }
}
