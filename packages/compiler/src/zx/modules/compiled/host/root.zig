const std = @import("std");
const model = @import("../../compiled.zig");
const load_model = @import("../../compiled.zig").Loading;
const Destination = load_model.Destination;
const generated = @import("generated_compiled_library");
const generated_publish = @import("generated_compiled_library_publish");
const Input = @import("input.zig");
const zx = @import("zx");
const FunctionStorage = zx.ir.FunctionStorage;
const function_rows = @import("../../artifact/materializing/publication/host.zig");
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
    completed: u64 = 0,
    storage: *FunctionStorage,
    interface: *@import("interface.zig").View,
    allocator: std.mem.Allocator,
    pub fn commit(self: *PublishStoreHost, pending: anytype) std.mem.Allocator.Error!void {
        if (pending.store_0) |row| {
            self.storage.publishColumns(row.function_row.?, @intCast(row.completed - 1));

            self.completed = row.completed;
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

    input.init(temporary, &graph, library.instance, library.artifact, destination, options.seed, options.selected, options.export_buckets);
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
        defer function_rows.publishLengths(destination.functions, publish_host.completed);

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
    const interface = @import("interface.zig");
    const native = @import("../../link/native/host.zig");
    const TypeView = @import("../../../analysis/semantic/merging/publication/view.zig");

    functions: function.View,
    offsets: TypeView.Offsets,
    types: TypeView,
    natives: native.View,
    public: interface.View,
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

        const exports = if (self.needs_interface) self.public.result() else interface.Interface{};

        return .{ .types = destination.types.view(), .nominal_types = destination.origins.items.view(), .exports = exports.exports, .store_initializers = exports.initializers };
    }
};

pub const FunctionInput = struct {
    const ir = zx.ir;
    const strings = @import("../../native/members.zig").copyStrings;
    const publication = @import("../../artifact/materializing/publication/host.zig");
    const Request = std.meta.Child(@FieldType(@import("root.zig").Layout, "functions"));
    const Source = std.meta.Child(@FieldType(Request, "source"));

    pub const View = struct {
        source: Source,
        input: Request,
        pub fn init(self: *View, source: ir.FunctionTable, first: usize, instance: []const u8) void {
            self.source = publication.viewColumns(Source, source);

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
