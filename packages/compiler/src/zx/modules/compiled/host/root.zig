const std = @import("std");
const model = @import("../../compiled.zig");
const load_model = @import("../../compiled.zig").Loading;
const Destination = load_model.Destination;
const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "CompiledLibrary", "compiled_library");
const generated_publish = zx.facade.Operation(@import("generated_frontend_modules_facade"), "CompiledLibraryPublish", "compiled_library_publish");
const Input = @import("input.zig");
const zx = @import("zx");
const native = @import("../../native.zig").Publication;
const function_rows = @import("../../artifact.zig").FunctionPublication;
const Options = struct { seed: bool = false, selected: ?[]const model.PublicReference = null, call_scratch: ?load_model.CallScratch = null, export_buckets: ?[]u64 = null, initializer_tail: ?[]model.StoreInitializer = null };

pub fn installInitializers(registry: *model.InitializerRegistry, allocator: std.mem.Allocator, plan: anytype, own: bool) std.mem.Allocator.Error!void {
    try registry.rows.ensureUnusedCapacity(allocator, plan.rows.len);

    const first = registry.rows.items.len;

    errdefer {
        if (own) for (registry.rows.items[first..]) |row| allocator.free(row.identity);

        registry.rows.shrinkRetainingCapacity(first);
    }

    for (plan.rows) |row| registry.rows.appendAssumeCapacity(.{ .identity = if (own) try allocator.dupe(u8, row.identity) else row.identity, .schema_version = row.schema_version, .function = @fromBackingInt(row.function) });

    if (plan.buckets) |buckets| {
        const replacement = try registry.allocator.dupe(u32, buckets);

        registry.allocator.free(registry.buckets);

        registry.buckets = replacement;
    } else for (plan.rows) |row| {
        registry.buckets[@intCast(row.slot)] = row.index;
    }
}

pub fn loadOptions(allocator: std.mem.Allocator, options: load_model.Options) !model.Loaded {
    var types = try @import("../../../analysis/semantic/merging/commit.zig").storage(allocator, options.types);
    var origins = try @import("../../nominal_origins.zig").copy(allocator, options.nominal_types);

    return load(allocator, options.library, .{ .types = &types, .origins = &origins, .functions = options.functions, .native_modules = options.native_modules }, .{ .seed = true, .selected = options.selected });
}

pub fn loadCalls(allocator: std.mem.Allocator, library: model.Library, destination: Destination, scratch: load_model.CallScratch, seed: bool) !void {
    _ = try load(allocator, library, destination, .{ .seed = seed, .call_scratch = scratch, .export_buckets = scratch.export_buckets });
}

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn load(allocator: std.mem.Allocator, library: model.Library, destination: Destination, options: Options) !model.Loaded {
    var arena = std.heap.ArenaAllocator.init(if (options.call_scratch) |scratch| scratch.temporary else allocator);

    defer arena.deinit();

    var input: Input = undefined;
    var installation: Installation = undefined;

    try input.init(arena.allocator(), &library, library.instance, library.artifact, destination, options.seed, options.selected, options.export_buckets);

    const owner = if (options.call_scratch) |scratch| scratch.functions else allocator;
    const first = destination.functions.count();

    try installation.init(allocator, arena.allocator(), &input, &library, destination, first, options.call_scratch == null, options.initializer_tail);

    const result = generated.executeCanonical(arena.allocator(), .{
        .plan = ptrOrVal(@FieldType(generated.ValueInput, "plan"), &input.input),
        .installation = ptrOrVal(@FieldType(generated.ValueInput, "installation"), &installation.input),
    }) catch |err| return if (err == error.OutOfMemory or err == error.IntegerOverflow or err == error.Overflow) error.OutOfMemory else error.InvalidModule;

    const plan = result.plan;

    switch (plan.status) {
        .Ready => {},
        .InvalidLibrary => return error.InvalidLibrary,
        .InvalidModule => return error.InvalidModule,
        .MissingNominalOrigin => return error.MissingNominalOrigin,
        .ConflictingNominalType => return error.ConflictingNominalType,
        .ConflictingInterface => return error.ConflictingInterface,
        .OutOfMemory => return error.OutOfMemory,
        .InvalidNominalTypes => return error.InvalidNominalTypes,
        .MissingPublicModule => return error.MissingPublicModule,
    }

    var types = try installation.types.stage(result.publication.?);

    errdefer types.release();

    if (result.native_rows) |rows| try native.publishRows(allocator, destination.native_modules, rows);

    const function_count = library.program.functions.count();

    if (function_count != 0) try destination.functions.reserve(owner, first + function_count);

    errdefer installation.public.release(owner, plan.selection);

    const published = generated_publish.executeCanonical(owner, .{
        .installation = ptrOrVal(@FieldType(generated_publish.ValueInput, "installation"), &installation.input),
        .plan = ptrOrVal(@FieldType(generated_publish.ValueInput, "plan"), if (comptime @typeInfo(@TypeOf(plan)) == .pointer) plan else &plan),
    }) catch |err| return if (err == error.OutOfMemory or err == error.IntegerOverflow or err == error.Overflow) error.OutOfMemory else error.InvalidModule;

    for (published.functions, 0..) |row, index| try destination.functions.publishColumns(owner, row, index);

    if (published.functions.len != 0) function_rows.publishLengths(destination.functions, first + published.functions.len);
    if (published.interface) |iface| try installation.public.apply(owner, iface);

    types.publish();

    if (options.export_buckets) |buckets| if (buckets.len != 0) @memcpy(buckets, plan.export_index);

    std.debug.assert(destination.functions.count() == first + function_count);

    return .{ .types = destination.types.view(), .nominal_types = destination.origins.items.view(), .exports = installation.public.exports, .store_initializers = installation.public.initializers };
}

pub const Layout = zx.facade.DerefOne(@FieldType(generated.ValueInput, "installation"));

const Installation = struct {
    const TypeView = @import("../../../analysis/semantic/merging/publication/view.zig");
    const Functions = zx.facade.DerefOne(@FieldType(Layout, "functions"));
    const Source = zx.facade.DerefOne(@FieldType(Functions, "source"));
    const SourceExternal = zx.facade.DerefOne(@FieldType(Source, "external"));

    source: Source,
    source_external: SourceExternal,
    functions: Functions,
    offsets: TypeView.Offsets,
    types: TypeView,
    public: InterfacePublication,
    input: Layout,
    fn init(self: *Installation, allocator: std.mem.Allocator, scratch: std.mem.Allocator, input: *const Input, library: *const model.Library, destination: Destination, first: usize, interface: bool, tail: ?[]model.StoreInitializer) std.mem.Allocator.Error!void {
        try zx.ir.FunctionTable.bindAlloc(Source, scratch, &self.source, &self.source_external, &library.program.functions);

        self.functions = .{ .source = ptrOrVal(@FieldType(Functions, "source"), &self.source), .first = first, .instance = library.instance };
        self.offsets = TypeView.offsets(destination.types);

        self.types.init(.{ .allocator = allocator, .payload = allocator, .types = destination.types, .origins = &destination.origins.items, .offsets = &self.offsets });

        self.public = .{
            .exports = &.{},
            .initializers = tail orelse &.{},
            .borrowed_initializers = tail != null,
            .initializers_written = 0,
            .exports_written = 0,
            .request = .{ .exports = zx.columns.pointer(@FieldType(InterfacePublication.Request, "exports"), &input.graph.exports.input), .initializers = zx.columns.pointer(@FieldType(InterfacePublication.Request, "initializers"), &input.graph.initializers), .first = first, .instance = library.instance },
        };

        self.input = .{
            .types = zx.columns.pointer(@FieldType(Layout, "types"), @as(*const TypeView.Target, &self.types.target)),
            .functions = ptrOrVal(@FieldType(Layout, "functions"), &self.functions),
            .interface = if (interface) ptrOrVal(@typeInfo(@FieldType(Layout, "interface")).optional.child, &self.public.request) else null,
        };
    }
};

const InterfacePublication = struct {
    const ir = zx.ir;
    const Request = zx.facade.DerefOne(@typeInfo(@FieldType(Layout, "interface")).optional.child);

    exports: []model.Export,
    initializers: []model.StoreInitializer,
    request: Request,
    borrowed_initializers: bool,
    initializers_written: usize,
    exports_written: usize,
    fn apply(self: *InterfacePublication, allocator: std.mem.Allocator, plan: anytype) std.mem.Allocator.Error!void {
        if (plan.exports.len != 0) {
            self.exports = try allocator.alloc(model.Export, plan.exports.len);

            for (plan.exports, 0..) |entry, row| {
                if (entry.exported) |payload| {
                    var target: model.Export = .{ .name = &.{}, .path = payload.path, .function = if (payload.function) |id| @fromBackingInt(id) else null, .types = &.{} };

                    errdefer releaseExport(allocator, target);

                    target.constants = try @import("../../artifact/surface.zig").Owned.takeConstants(allocator, payload.constants);
                    target.name = try allocator.dupe(u8, entry.text);
                    target.types = try ownRows(ir.Export, allocator, payload.types);
                    target.members = try ownRows(@import("../../function_import.zig"), allocator, payload.members);
                    self.exports[row] = target;
                } else {
                    const name = try allocator.dupe(u8, entry.text);

                    self.exports[row] = self.exports[@intCast(entry.source.?)];
                    self.exports[row].name = name;
                }

                self.exports_written = row + 1;
            }
        }

        if (plan.initializers.len != 0) {
            if (!self.borrowed_initializers) self.initializers = try allocator.alloc(model.StoreInitializer, plan.initializers.len);

            for (plan.initializers, 0..) |entry, row| {
                self.initializers[row] = .{ .identity = entry.identity, .schema_version = entry.schema_version, .function = @fromBackingInt(entry.function) };
                self.initializers_written = row + 1;
            }
        }
    }
    fn release(self: *const InterfacePublication, allocator: std.mem.Allocator, selection: anytype) void {
        for (self.exports[0..self.exports_written], 0..) |row, index| {
            if (selection) |selected| if (selected.first[@intCast(selected.aliases[index])] != index) {
                allocator.free(row.name);

                continue;
            };

            releaseExport(allocator, row);
        }

        allocator.free(self.exports);

        for (self.initializers[0..self.initializers_written]) |row| allocator.free(row.identity);
        if (!self.borrowed_initializers) allocator.free(self.initializers);
    }
};

fn ownRows(comptime Row: type, allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]Row {
    const result = try allocator.alloc(Row, rows.len);
    var copied: usize = 0;

    errdefer {
        for (result[0..copied]) |row| allocator.free(row.name);

        allocator.free(result);
    }

    for (result, rows) |*slot, row| {
        const name = try allocator.dupe(u8, row.name);

        slot.* = if (comptime Row == zx.ir.Export) .{ .name = name, .type_id = @fromBackingInt(row.type_id) } else .{
            .name = name,
            .id = if (row.id) |id| @fromBackingInt(id) else null,
            .input_type = if (row.input_type) |id| @fromBackingInt(id) else null,
            .output_type = if (row.output_type) |id| @fromBackingInt(id) else null,
            .intrinsic = if (row.intrinsic) |id| @fromBackingInt(id) else null,
        };

        copied += 1;
    }

    return result;
}

fn releaseExport(allocator: std.mem.Allocator, row: model.Export) void {
    allocator.free(row.name);
    allocator.free(row.path);

    for (row.types) |value| allocator.free(value.name);
    for (row.members) |value| allocator.free(value.name);

    for (row.constants) |value| {
        allocator.free(value.name);

        if (value.value == .string) allocator.free(value.value.string);
    }

    allocator.free(row.types);
    allocator.free(row.members);
    allocator.free(row.constants);
}
