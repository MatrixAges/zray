const std = @import("std");
const model = @import("../../compiled.zig");
const load_model = @import("../../compiled.zig").Loading;
const Destination = load_model.Destination;
const generated = @import("generated_compiled_library");
const generated_publish = @import("generated_compiled_library_publish");
const Input = @import("input.zig");
const zx = @import("zx");
const FunctionStorage = zx.ir.FunctionStorage;
const native = @import("../../native.zig").Publication;
const function_rows = @import("../../artifact.zig").FunctionPublication;
const StoreState = std.meta.Child(@FieldType(generated.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    installation: *Installation,
    storage: *FunctionStorage,
    pub fn commit(self: *StoreHost, pending: anytype) std.mem.Allocator.Error!void {
        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |name| {
            if (@field(pending, name)) |row| {
                if (comptime function_rows.pendingType(@TypeOf(row))) {
                    try function_rows.commit(self.storage, self.installation.owner, row);
                } else if (comptime @hasField(std.meta.Child(@TypeOf(row)), "preparing")) {
                    self.store_0.* = row;
                } else {
                    try native.publish(self.installation.native_allocator, self.installation.natives, row);
                }
            }
        }
    }
};

const PublishStoreHost = struct {
    visible: ?u64 = null,
    storage: *FunctionStorage,
    interface: *InterfacePublication,
    allocator: std.mem.Allocator,
    pub fn commit(self: *PublishStoreHost, pending: anytype) std.mem.Allocator.Error!void {
        if (pending.store_0) |row| {
            self.storage.publishColumns(row.function_row.?, @intCast(row.row));

            self.visible = row.visible;
        }

        if (pending.store_1) |row| try self.interface.commit(self.allocator, row);
    }
};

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
    const graph = model.Graph{ .program = library.program, .exports = library.exports, .nominal_types = library.nominal_types, .store_initializers = library.store_initializers };
    var input: Input = undefined;
    var installation: Installation = undefined;
    var state_value: std.meta.Child(StoreState) = .{ .preparing = false };
    var state_ptr: StoreState = &state_value;

    input.init(&graph, library.instance, library.artifact, destination, options.seed, options.selected, options.export_buckets);
    installation.init(&allocator, &input, &library, destination, options.call_scratch, options.initializer_tail);

    var host: StoreHost = .{ .store_0 = &state_ptr, .installation = &installation, .storage = destination.functions };
    var publish_host: PublishStoreHost = .{ .storage = destination.functions, .interface = &installation.public, .allocator = installation.owner };

    const request: std.meta.Child(generated.Input) = .{
        .plan = &input.input,
        .installation = &installation.input,
    };

    const result = generated.executeIn(temporary, &request, &host) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return if (state_ptr.preparing) error.OutOfMemory else error.InvalidModule,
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

    const publication: std.meta.Child(generated_publish.Input) = .{
        .installation = &installation.input,
        .plan = plan,
    };

    errdefer if (installation.needs_interface) installation.public.release(installation.owner, plan.selection);

    {
        defer function_rows.publishLengths(destination.functions, publish_host.visible);

        generated_publish.executeIn(installation.owner, &publication, &publish_host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return error.InvalidModule,
        };
    }

    types.publish();

    if (options.export_buckets) |buckets| {
        if (buckets.len != 0) @memcpy(buckets, plan.export_index);
    }

    return installation.result(destination, library.program.functions.count());
}

pub const Layout = std.meta.Child(@FieldType(std.meta.Child(generated.Input), "installation"));

const Installation = struct {
    const function = FunctionInput;
    const TypeView = @import("../../../analysis/semantic/merging/publication/view.zig");

    functions: function.View,
    offsets: TypeView.Offsets,
    types: TypeView,
    natives: *zx.ir.NativeModuleStorage,
    native_allocator: std.mem.Allocator,
    public: InterfacePublication,
    owner: std.mem.Allocator,
    first: usize,
    needs_interface: bool,
    input: Layout,
    pub fn init(self: *Installation, allocator: *const std.mem.Allocator, input: *const Input, library: *const model.Library, destination: Destination, call_scratch: ?load_model.CallScratch, initializer_tail: ?[]model.StoreInitializer) void {
        self.owner = if (call_scratch) |scratch| scratch.functions else allocator.*;
        self.first = destination.functions.count();
        self.needs_interface = call_scratch == null;

        const source = library.program.functions;

        self.functions.init(source, self.first, library.instance);

        self.offsets = TypeView.offsets(destination.types);

        self.types.init(.{
            .allocator = allocator.*,
            .payload = allocator.*,
            .types = destination.types,
            .origins = &destination.origins.items,
            .offsets = &self.offsets,
        });

        self.natives = destination.native_modules;
        self.native_allocator = allocator.*;

        if (self.needs_interface) self.public.init(input, library.instance, self.first, initializer_tail);

        const types: *const TypeView.Target = &self.types.target;

        self.input = .{
            .types = zx.columns.pointer(@FieldType(Layout, "types"), types),
            .functions = &self.functions.input,
            .interface = if (self.needs_interface) &self.public.request else null,
        };
    }

    pub fn result(self: *const Installation, destination: Destination, count: usize) model.Loaded {
        std.debug.assert(destination.functions.count() - self.first == count);

        return .{
            .types = destination.types.view(),
            .nominal_types = destination.origins.items.view(),
            .exports = if (self.needs_interface) self.public.exports else &.{},
            .store_initializers = if (self.needs_interface) self.public.initializers else &.{},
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
            .reuse_initializers = self.borrowed_initializers,
        };
    }
    fn commit(self: *InterfacePublication, allocator: std.mem.Allocator, entry: anytype) std.mem.Allocator.Error!void {
        const row: usize = @intCast(entry.row);

        switch (entry.kind) {
            .AllocateExports => self.exports = try allocator.alloc(model.Export, @intCast(entry.count.?)),
            .AllocateInitializers => self.initializers = try allocator.alloc(model.StoreInitializer, @intCast(entry.count.?)),
            .Alias => {
                const name = try allocator.dupe(u8, entry.text);

                self.exports[row] = self.exports[@intCast(entry.source.?)];
                self.exports[row].name = name;
                self.exports_written = row + 1;
            },
            .Export => {
                const payload = entry.exported.?;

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
                self.exports_written = row + 1;
            },
            .Initializer => {
                self.initializers[row] = .{
                    .identity = entry.text,
                    .schema_version = entry.version.?,
                    .function = @fromBackingInt(entry.id.?),
                };

                self.initializers_written = row + 1;
            },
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
    const target = try allocator.alloc(Row, rows.len);
    var written: usize = 0;

    errdefer {
        for (target[0..written]) |row| allocator.free(row.name);

        allocator.free(target);
    }

    for (rows, target) |row, *slot| {
        const name = try allocator.dupe(u8, row.name);

        slot.* = if (comptime Row == zx.ir.Export) .{
            .name = name,
            .type_id = @fromBackingInt(row.type_id),
        } else .{
            .name = name,
            .id = if (row.id) |id| @fromBackingInt(id) else null,
            .input_type = if (row.input_type) |id| @fromBackingInt(id) else null,
            .output_type = if (row.output_type) |id| @fromBackingInt(id) else null,
            .intrinsic = if (row.intrinsic) |id| @fromBackingInt(id) else null,
        };

        written += 1;
    }

    return target;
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

pub const FunctionInput = struct {
    const ir = zx.ir;
    const Request = std.meta.Child(@FieldType(@import("root.zig").Layout, "functions"));
    const Source = std.meta.Child(@FieldType(Request, "source"));

    pub const View = struct {
        source: Source,
        input: Request,
        pub fn init(self: *View, source: ir.FunctionTable, first: usize, instance: []const u8) void {
            self.source = zx.columns.view(Source, source);

            self.input = .{
                .source = &self.source,
                .first = first,
                .instance = instance,
            };
        }
    };
};
