const std = @import("std");
const generating = @import("genz");
const zig_modules = @import("../modules.zig");
const zig_library = @import("../library.zig");
const zx = @import("zx");
const memory = zx.memory;
const Library = @import("../../../library/root.zig").Result;
const Bundle = zig_library.Bundle;
const File = zig_modules.File;
const InitializerView = zig_modules.InitializerView;
const name_generator = generating.zx.names;

pub const Options = struct { routes: []const Route, listen: []const u8, max_header_bytes: u32, max_body_bytes: u32 };
pub const Route = generating.gateway.Route;

const RouteError = std.mem.Allocator.Error || error{MissingGatewayService};

/// Gateway analysis and library linking both publish services in input order.
pub fn bindRoutes(allocator: std.mem.Allocator, definition: anytype, exports: []const @import("../../../library/root.zig").Export) RouteError![]const Route {
    const rule = @import("generated_gateway_route_publish");
    const rows = definition.routes;
    const Method = @typeInfo(@FieldType(std.meta.Child(@TypeOf(rows)), "method")).optional.child;

    const names = comptime block: {
        const fields = std.meta.fieldNames(Method);
        var result: [fields.len][]const u8 = undefined;

        for (fields) |name| result[@backingInt(@field(Method, name))] = name;

        break :block result;
    };

    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const columns = memory.borrowReadFields(.{ .paths = "path", .services = "service_index" }, rows);
    const methods = memory.borrowOptionalU8Column("method", rows);
    const route_names = memory.borrowTextColumn("service", rows);
    const export_names = memory.borrowTextColumn("name", exports);
    const Input = std.meta.Child(rule.Input);
    var data: std.meta.Child(@FieldType(Input, "routes")) = undefined;

    columns.fill(&data);

    data.methods = @ptrCast(&methods);
    data.method_names = &names;

    const input: Input = .{
        .services = &.{
            .routes = @ptrCast(&route_names),
            .first_routes = definition.service_routes,
            .exports = @ptrCast(&export_names),
            .export_count = exports.len,
        },
        .routes = &data,
    };

    const published = (zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    }) orelse return error.MissingGatewayService;

    const routes = try allocator.alloc(Route, published.len);

    for (published, routes) |item, *route| {
        route.* = .{ .path = item.path, .method = item.method, .service = @intCast(item.service) };
    }

    return routes;
}

pub fn create(result: *const Library, bundle: *zig_library.Bundle, options: Options) !zig_modules.Bundle {
    var frame: Workflow = .{
        .allocator = bundle.arena.allocator(),
        .options = options,
        .library = result,
        .bundle = bundle,
    };

    try frame.build();

    const generated = zig_modules.Bundle{
        .arena = bundle.arena,
        .entry = frame.entry,
        .types = bundle.types,
        .modules = frame.files.items,
        .type_names = bundle.type_names,
        .native_modules = bundle.native_modules,
        .store_initializers = bundle.store_initializers,
    };

    bundle.* = undefined;

    return generated;
}

pub fn empty(allocator: std.mem.Allocator, options: Options) !zig_modules.Bundle {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var frame: Workflow = .{ .allocator = arena.allocator(), .options = options };

    try frame.build();

    return .{ .arena = arena, .entry = frame.entry, .types = "", .modules = frame.files.items };
}

const Workflow = struct {
    const Self = @This();
    allocator: std.mem.Allocator,
    options: Options,
    library: ?*const Library = null,
    bundle: ?*const Bundle = null,
    mapped: BindingResult = .{},
    files: std.ArrayList(File) = .empty,
    state_imports: []const []const u8 = undefined,
    entry: File = undefined,
    pub fn build(self: *Self) !void {
        const bundle = self.bundle;
        const entrypoint = @import("generated_gateway_bundle");

        const input: std.meta.Child(entrypoint.Input) = .{
            .has_library = bundle != null,
            .modules = if (bundle) |value| value.modules.len else 0,
            .public_modules = if (bundle) |value| value.public_modules.len else 0,
            .exports = if (self.library) |value| value.exports.len else 0,
        };

        var scratch = std.heap.ArenaAllocator.init(self.allocator);

        defer scratch.deinit();

        const plan = (zx.columns.invoke(entrypoint.executeValue, scratch.allocator(), &input) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        }) orelse return error.InvalidModule;

        for (plan.steps) |step| switch (step) {
            .BindState => self.mapped = try bindState(self.allocator, self.library.?, bundle.?.*),
            .ReserveFiles => try self.reserveFiles(plan.capacity),
            .AppendModules => self.files.appendSliceAssumeCapacity(bundle.?.modules),
            .AppendFacades => for (bundle.?.public_modules) |module| self.files.appendAssumeCapacity(module.file),
            .PublishContract => try self.publishContract(),
            .PublishState => try self.publishState(),
            .PublishApplication => try self.publishApplication(),
        };
    }
    fn reserveFiles(self: *Self, count: u64) std.mem.Allocator.Error!void {
        const capacity = std.math.cast(usize, count) orelse return error.OutOfMemory;

        try self.files.ensureTotalCapacityPrecise(self.allocator, capacity);
    }
    fn publishContract(self: *Self) std.mem.Allocator.Error!void {
        const prefix = "application=gateway_storage_contract";

        const state_imports = if (self.mapped.object_columns != null)
            try prefixedImportColumns(self.allocator, prefix, self.mapped.object_columns.?.modules, self.mapped.object_columns.?.count)

        else
            try prefixedImports(self.allocator, prefix, "module_name", self.mapped.objects);

        const initial_imports = state_imports[1..];
        const source = try generating.gateway.storage.render(self.allocator, initial_imports);

        self.state_imports = state_imports;

        self.files.appendAssumeCapacity(.{ .name = "gateway_storage_contract", .source = source, .imports = initial_imports });
    }
    fn publishState(self: *Self) std.mem.Allocator.Error!void {
        const state = generating.zx.state;

        const source = if (state.generated and self.mapped.object_columns != null)
            try state.renderColumns(self.allocator, self.mapped.object_columns.?, .{}, false)
        else
            try state.renderStorage(self.allocator, self.mapped.objects);

        self.files.appendAssumeCapacity(.{ .name = "zxc_gateway_state", .source = source, .imports = self.state_imports });
    }
    fn publishApplication(self: *Self) std.mem.Allocator.Error!void {
        const service_files = if (self.bundle) |bundle| self.files.items[bundle.modules.len..][0..bundle.public_modules.len] else &.{};
        const imports = try prefixedImports(self.allocator, "zxc_gateway_state", "name", service_files);
        const renderer = generating.gateway.entry;

        const input: renderer.Options = .{
            .services = self.mapped.services,
            .service_modules = imports[1..],
            .routes = self.options.routes,
            .listen = self.options.listen,
            .max_header_bytes = self.options.max_header_bytes,
            .max_body_bytes = self.options.max_body_bytes,
        };

        const source = if (self.mapped.bound) |bound|
            try renderer.renderBound(self.allocator, input, bound)
        else
            try renderer.render(self.allocator, input);

        self.entry = .{ .name = "application", .imports = imports, .source = source };
    }
    fn prefixedImports(allocator: std.mem.Allocator, prefix: []const u8, comptime field: []const u8, rows: anytype) std.mem.Allocator.Error![]const []const u8 {
        return prefixedImportColumns(allocator, prefix, zx.memory.borrowTextColumn(field, rows), rows.len);
    }
    fn prefixedImportColumns(allocator: std.mem.Allocator, prefix: []const u8, modules: zx.memory.TextColumn, count: usize) std.mem.Allocator.Error![]const []const u8 {
        const rule = @import("generated_gateway_imports");

        const input: std.meta.Child(rule.Input) = .{
            .prefix = prefix,
            .modules = @ptrCast(&modules),
            .count = count,
        };

        return zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};

const BindingResult = struct {
    objects: []const generating.zx.state.Object = &.{},
    object_columns: ?generating.zx.state.ObjectColumns = null,
    services: []const generating.gateway.Service = &.{},
    bound: ?generating.gateway.entry.ServiceColumns = null,
};

const BindingError = name_generator.Error || error{ UnsupportedHostReference, InvalidModule, ConflictingStore, MissingInitializer, InvalidInitializer };

fn bindState(allocator: std.mem.Allocator, library: *const Library, bundle: Bundle) BindingError!BindingResult {
    const independent = try @import("frontend").storesOwnValues(bundle.arena.child_allocator, library.program);
    const identities = try name_generator.create(allocator, bundle.arena.child_allocator, library.program, library.nominal_types);
    const entry = @import("generated_gateway_bindings");
    const Input = std.meta.Child(entry.Input);
    const Members = std.meta.Child(@FieldType(Input, "members"));
    const Types = std.meta.Child(@FieldType(Input, "types"));
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const Initializers = std.meta.Child(@FieldType(Input, "initializers"));
    const initializers = InitializerView.init(bundle.store_initializers);
    const types = zx.ir.TypeTable.borrow(Types, library.program.types);
    const functions = zx.columns.borrow(Functions, &library.program.functions);
    const export_names = memory.borrowTextColumn("name", library.exports);
    const facade_names = memory.borrowTextColumn("name", bundle.public_modules);
    const facade_functions = memory.borrowOptionalU32Column("function", library.exports);
    const facade_io = memory.borrowReadColumn(?bool, "requires_io", bundle.public_modules);
    const facade_process = memory.borrowReadColumn(bool, "requires_process", bundle.public_modules);

    const members: Members = .{
        .export_names = @ptrCast(&export_names),
        .names = @ptrCast(&facade_names),
        .functions = @ptrCast(&facade_functions),
        .requires_io = @ptrCast(&facade_io),
        .requires_process = @ptrCast(&facade_process),
        .count = library.exports.len,
    };

    const input: Input = .{
        .types = &types,
        .type_names = identities.types,
        .functions = &functions,
        .members = &members,
        .initializers = &initializers.input(Initializers),
        .independent = independent,
    };

    const output = zx.columns.invoke(entry.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    switch (output.status) {
        .Valid => {},
        .InvalidModule => return error.InvalidModule,
        .UnsupportedHostReference => return error.UnsupportedHostReference,
        .ConflictingStore => return error.ConflictingStore,
        .MissingInitializer => return error.MissingInitializer,
        .InvalidInitializer => return error.InvalidInitializer,
    }

    const object_columns = if (generating.zx.state.generated)
        generating.zx.state.ObjectColumns.fromBindings(output.modules, output.writable, independent)

    else
        null;

    const objects = if (comptime generating.zx.state.generated)
        &.{}

    else
        try @import("../state.zig").createObjects(allocator, output.modules, output.writable, independent);

    return .{
        .objects = objects,
        .object_columns = object_columns,
        .bound = .{
            .indices = output.indices,
            .writable = output.access,
            .ends = output.ends,
            .requires_io = output.requires_io,
            .requires_process = output.requires_process,
            .types = library.program.types,
            .input_types = output.input_types,
            .output_types = output.output_types,
        },
    };
}
