const std = @import("std");
const model = @import("../../compiled.zig");
const load_model = @import("../../compiled.zig").Loading;
const Destination = load_model.Destination;
const generated = @import("generated_compiled_library");
const generated_publish = @import("generated_compiled_library_publish");
const Input = @import("input.zig");
const zx = @import("zx");
const FunctionStorage = zx.ir.FunctionStorage;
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
                    try self.installation.natives.publish(row);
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

pub fn loadOptions(allocator: std.mem.Allocator, options: load_model.Options) !model.Loaded {
    var types = try @import("../../../analysis/type_table.zig").storage(allocator, options.types);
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
    const native = @import("../../link/native/host.zig");
    const TypeView = @import("../../../analysis/semantic/merging/publication/view.zig");

    functions: function.View,
    offsets: TypeView.Offsets,
    types: TypeView,
    natives: native.View,
    public: InterfacePublication,
    owner: std.mem.Allocator,
    first: usize,
    needs_interface: bool,
    reserve: std.meta.Child(@FieldType(Layout, "reserve")),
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

        self.natives.init(allocator, destination.native_modules, .{}, &.{}, false);

        if (self.needs_interface) self.public.init(input, library.instance, self.first, initializer_tail);

        self.reserve = .{ .current = self.first, .count = source.count() };

        const types: *const TypeView.Target = &self.types.target;

        self.input = .{
            .types = zx.columns.pointer(@FieldType(Layout, "types"), types),
            .reserve = &self.reserve,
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
    types: []ir.Export,
    members: []@import("../../function_import.zig"),
    request: Request,
    borrowed_initializers: bool,
    initializers_written: usize,
    exports_written: usize,
    active_export: ?usize,
    types_written: usize,
    members_written: usize,
    fn init(self: *InterfacePublication, input: *const Input, instance: []const u8, first: usize, initializer_tail: ?[]model.StoreInitializer) void {
        self.exports = &.{};
        self.initializers = initializer_tail orelse &.{};
        self.types = &.{};
        self.members = &.{};
        self.borrowed_initializers = initializer_tail != null;
        self.initializers_written = 0;
        self.exports_written = 0;
        self.active_export = null;
        self.types_written = 0;
        self.members_written = 0;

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
            .AllocateTypes => {
                self.types = try allocator.alloc(ir.Export, @intCast(entry.count.?));
                self.exports[row].types = self.types;
            },
            .AllocateMembers => {
                self.members = try allocator.alloc(@import("../../function_import.zig"), @intCast(entry.count.?));
                self.exports[row].members = self.members;
            },
            .AllocateInitializers => self.initializers = try allocator.alloc(model.StoreInitializer, @intCast(entry.count.?)),
            .Alias => self.exports[row] = self.exports[@intCast(entry.source.?)],
            .Name => {
                self.exports[row].name = try allocator.dupe(u8, entry.text);
                self.exports_written = row + 1;
                self.active_export = null;
            },
            .Header => {
                self.exports[row] = .{
                    .name = &.{},
                    .path = entry.text,
                    .function = if (entry.id) |id| @fromBackingInt(id) else null,
                    .types = &.{},
                };

                self.active_export = row;
                self.types_written = 0;
                self.members_written = 0;
            },
            .Type => {
                self.types[row] = .{
                    .name = try allocator.dupe(u8, entry.text),
                    .type_id = @fromBackingInt(entry.id.?),
                };

                self.types_written = row + 1;
            },
            .Member => {
                self.members[row] = .{
                    .name = try allocator.dupe(u8, entry.text),
                    .id = if (entry.id) |id| @fromBackingInt(id) else null,
                    .input_type = if (entry.input) |id| @fromBackingInt(id) else null,
                    .output_type = if (entry.output) |id| @fromBackingInt(id) else null,
                    .intrinsic = if (entry.intrinsic) |id| @fromBackingInt(id) else null,
                };

                self.members_written = row + 1;
            },
            .Constants => {
                self.exports[row].constants = try @import("../../artifact/surface.zig").ownConstants(allocator, entry.constants.?);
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
            allocator.free(row.name);

            if (selection) |selected| {
                if (selected.first[@intCast(selected.aliases[index])] != index) continue;
            }

            releaseExport(allocator, row, row.types.len, row.members.len, row.constants.len);
        }

        if (self.active_export) |index| {
            releaseExport(allocator, published[index], self.types_written, self.members_written, published[index].constants.len);
        }

        allocator.free(published);

        for (initializers[0..self.initializers_written]) |row| allocator.free(row.identity);
        if (!self.borrowed_initializers) allocator.free(initializers);
    }
};

fn releaseExport(allocator: std.mem.Allocator, row: model.Export, types: usize, members: usize, constants: usize) void {
    allocator.free(row.path);

    for (row.types[0..types]) |value| allocator.free(value.name);
    for (row.members[0..members]) |value| allocator.free(value.name);

    for (row.constants[0..constants]) |value| {
        allocator.free(value.name);

        if (value.value == .string) allocator.free(value.value.string);
    }

    allocator.free(row.types);
    allocator.free(row.members);
    allocator.free(row.constants);
}

pub const FunctionInput = struct {
    const ir = zx.ir;
    const strings = @import("../../native/members.zig").copyStrings;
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
    pub fn copyExternalDetails(allocator: std.mem.Allocator, source: ir.External) std.mem.Allocator.Error!ir.External {
        var result = source;
        result.errors = if (source.errors) |errors| try strings(allocator, errors) else null;

        if (source.input) |input| {
            const names = try allocator.alloc(?[]const u8, input.names.len);

            for (input.names, names) |name, *owned| owned.* = if (name) |text| try allocator.dupe(u8, text) else null;

            result.input = .{ .names = names };
        }

        return result;
    }
};
