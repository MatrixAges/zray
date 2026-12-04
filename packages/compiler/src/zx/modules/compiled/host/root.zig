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

const Options = struct {
    seed: bool = false,
    selected: ?[]const model.PublicReference = null,
    call_scratch: ?load_model.CallScratch = null,
    export_buckets: ?[]u64 = null,
    initializer_tail: ?[]model.StoreInitializer = null,
};

pub fn installInitializers(registry: *model.InitializerRegistry, allocator: std.mem.Allocator, plan: anytype, own: bool) std.mem.Allocator.Error!void {
    try registry.rows.ensureUnusedCapacity(allocator, plan.rows.len);

    const first = registry.rows.items.len;

    errdefer {
        if (own) for (registry.rows.items[first..]) |row| allocator.free(row.identity);

        registry.rows.shrinkRetainingCapacity(first);
    }

    for (plan.rows) |row| {
        registry.rows.appendAssumeCapacity(.{
            .identity = if (own) try allocator.dupe(u8, row.identity) else row.identity,
            .schema_version = row.schema_version,
            .function = @fromBackingInt(row.function),
        });
    }

    if (plan.buckets) |buckets| {
        const replacement = try registry.allocator.dupe(u32, buckets);

        registry.allocator.free(registry.buckets);

        registry.buckets = replacement;
    } else {
        for (plan.rows) |row| registry.buckets[@intCast(row.slot)] = row.index;
    }
}

pub fn loadOptions(allocator: std.mem.Allocator, options: load_model.Options) !model.Loaded {
    var types = try @import("../../../analysis/semantic/merging/commit.zig").storage(allocator, options.types);
    var origins = try @import("../../nominal_origins.zig").copy(allocator, options.nominal_types);

    return load(allocator, options.library, .{
        .types = &types,
        .origins = &origins,
        .functions = options.functions,
        .native_modules = options.native_modules,
    }, .{
        .seed = true,
        .selected = options.selected,
    });
}

pub fn loadCalls(allocator: std.mem.Allocator, library: model.Library, destination: Destination, scratch: load_model.CallScratch, seed: bool) !void {
    _ = try load(allocator, library, destination, .{
        .seed = seed,
        .call_scratch = scratch,
        .export_buckets = scratch.export_buckets,
    });
}

pub fn load(allocator: std.mem.Allocator, library: model.Library, destination: Destination, options: Options) !model.Loaded {
    var arena = std.heap.ArenaAllocator.init(if (options.call_scratch) |scratch| scratch.temporary else allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    var input: Input = undefined;
    var installation: Installation = undefined;

    input.init(&library, library.instance, library.artifact, destination, options.seed, options.selected, options.export_buckets);

    const owner = if (options.call_scratch) |scratch| scratch.functions else allocator;
    const first = destination.functions.count();

    installation.init(allocator, &input, &library, destination, first, options.call_scratch == null, options.initializer_tail);

    const request: std.meta.Child(generated.Input) = .{
        .plan = &input.input,
        .installation = &installation.input,
    };

    const result = generated.executeIn(temporary, &request) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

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

    const publication: std.meta.Child(generated_publish.Input) = .{
        .installation = &installation.input,
        .plan = plan,
    };

    errdefer installation.public.release(owner, plan.selection);

    const published = generated_publish.executeIn(owner, &publication) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    for (published.functions, 0..) |row, index| destination.functions.publishColumns(row, index);
    if (published.functions.len != 0) function_rows.publishLengths(destination.functions, first + published.functions.len);
    if (published.interface) |iface| try installation.public.apply(owner, iface);

    types.publish();

    if (options.export_buckets) |buckets| {
        if (buckets.len != 0) @memcpy(buckets, plan.export_index);
    }

    std.debug.assert(destination.functions.count() == first + function_count);

    return .{
        .types = destination.types.view(),
        .nominal_types = destination.origins.items.view(),
        .exports = installation.public.exports,
        .store_initializers = installation.public.initializers,
    };
}

pub const Layout = std.meta.Child(@FieldType(std.meta.Child(generated.Input), "installation"));

const Installation = struct {
    const TypeView = @import("../../../analysis/semantic/merging/publication/view.zig");
    const Functions = std.meta.Child(@FieldType(Layout, "functions"));

    source: std.meta.Child(@FieldType(Functions, "source")),
    functions: Functions,
    offsets: TypeView.Offsets,
    types: TypeView,
    public: InterfacePublication,
    input: Layout,
    fn init(self: *Installation, allocator: std.mem.Allocator, input: *const Input, library: *const model.Library, destination: Destination, first: usize, interface: bool, tail: ?[]model.StoreInitializer) void {
        self.source = zx.columns.view(@TypeOf(self.source), library.program.functions);
        self.functions = .{ .source = &self.source, .first = first, .instance = library.instance };
        self.offsets = TypeView.offsets(destination.types);

        self.types.init(.{
            .allocator = allocator,
            .payload = allocator,
            .types = destination.types,
            .origins = &destination.origins.items,
            .offsets = &self.offsets,
        });

        self.public.init(input, library.instance, first, tail);

        self.input = .{
            .types = zx.columns.pointer(@FieldType(Layout, "types"), @as(*const TypeView.Target, &self.types.target)),
            .functions = &self.functions,
            .interface = if (interface) &self.public.request else null,
        };
    }
};

const InterfacePublication = struct {
    const ir = zx.ir;
    const Request = std.meta.Child(@typeInfo(@FieldType(Layout, "interface")).optional.child);

    exports: []model.Export,
    initializers: []model.StoreInitializer,
    request: Request,
    borrowed_initializers: bool,
    initializers_written: usize,
    exports_written: usize,
    fn init(self: *InterfacePublication, input: *const Input, instance: []const u8, first: usize, initializer_tail: ?[]model.StoreInitializer) void {
        self.exports = &.{};
        self.initializers = initializer_tail orelse &.{};
        self.borrowed_initializers = initializer_tail != null;
        self.initializers_written = 0;
        self.exports_written = 0;

        self.request = .{
            .exports = zx.columns.pointer(@FieldType(Request, "exports"), &input.graph.exports.input),
            .initializers = zx.columns.pointer(@FieldType(Request, "initializers"), &input.graph.initializers),
            .first = first,
            .instance = instance,
        };
    }
    fn apply(self: *InterfacePublication, allocator: std.mem.Allocator, plan: anytype) std.mem.Allocator.Error!void {
        if (plan.exports.len != 0) {
            self.exports = try allocator.alloc(model.Export, plan.exports.len);

            for (plan.exports, 0..) |entry, row| {
                if (entry.exported) |payload| {
                    var target: model.Export = .{
                        .name = &.{},
                        .path = payload.path,
                        .function = if (payload.function) |id| @fromBackingInt(id) else null,
                        .types = &.{},
                    };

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
        const published = self.exports;
        const initializers = self.initializers;

        for (published[0..self.exports_written], 0..) |row, index| {
            if (selection) |selected| {
                if (selected.first[@intCast(selected.aliases[index])] != index) {
                    allocator.free(row.name);

                    continue;
                }
            }

            releaseExport(allocator, row);
        }

        allocator.free(published);

        for (initializers[0..self.initializers_written]) |row| allocator.free(row.identity);
        if (!self.borrowed_initializers) allocator.free(initializers);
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
