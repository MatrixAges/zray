const zx = @import("zx");
const ir = zx.ir;
const std = @import("std");
const Origins = @import("nominal_origins.zig");
pub const Target = struct { instance: []const u8, artifact: []const u8, name: []const u8 };
pub const Export = struct { name: []const u8, path: []const u8, function: ?ir.FunctionId, types: []const ir.Export, constants: []const ir.Constant = &.{}, members: []const @import("function_import.zig") = &.{} };
pub const PublicReference = struct { name: []const u8, module: []const u8 };

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub const InitializerRegistry = struct {
    const Self = @This();
    const fields = .{ .identity = "identity", .schema_version = "schema_version", .function = "function" };
    pub const Range = struct { first: usize = 0, count: usize = 0, prefix: usize = 0 };
    pub const Functions = struct { prefix: *const ir.FunctionTable = &.{}, local: *const ir.FunctionStorage };
    pub const Error = std.mem.Allocator.Error || error{ InvalidModule, ConflictingInitializer };

    rows: std.ArrayList(StoreInitializer) = .empty,
    allocator: std.mem.Allocator = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator,
    buckets: []u32 = &.{},
    pub fn deinit(self: *Self) void {
        self.allocator.free(self.buckets);
    }

    pub fn readRows(values: []const StoreInitializer) zx.memory.ReadFields(fields) {
        return zx.memory.borrowReadFields(fields, values);
    }
    pub fn merge(self: *Self, allocator: std.mem.Allocator, values: []const StoreInitializer, range: Range, functions: *const Functions, own: bool) Error!void {
        if (values.len == 0) return;

        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "InitializerRegistryMerge", "initializer_registry_merge");
        const Input = rule.ValueInput;
        const Columns = zx.facade.DerefOne(@FieldType(Input, "source"));
        const Registry = zx.facade.DerefOne(@FieldType(Input, "registry"));
        const RangeView = zx.facade.DerefOne(@FieldType(Input, "range"));
        const incoming = readRows(values);
        const published = readRows(self.rows.items);
        var table: @import("../ir/compare/function.zig").LinkedView(zx.facade.DerefOne(@FieldType(Input, "functions"))) = undefined;

        table.init(functions.prefix, functions.local);

        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const source_view = incoming.bind(Columns);
        const published_view = published.bind(Columns);
        const registry_view: Registry = .{ .published = ptrOrVal(@FieldType(Registry, "published"), &published_view), .buckets = self.buckets, .capacity = self.buckets.len, .count = self.rows.items.len };
        const range_view: RangeView = .{ .first = range.first, .count = range.count, .prefix = range.prefix, .available = functions.prefix.count() + functions.local.count() };

        const plan = rule.executeCanonical(arena.allocator(), .{
            .source = ptrOrVal(@FieldType(Input, "source"), &source_view),
            .registry = ptrOrVal(@FieldType(Input, "registry"), &registry_view),
            .range = ptrOrVal(@FieldType(Input, "range"), &range_view),
            .functions = ptrOrVal(@FieldType(Input, "functions"), &table.input),
            .end = values.len,
        }) catch |err| return if (err == error.OutOfMemory or err == error.IntegerOverflow) error.OutOfMemory else error.InvalidModule;

        try @import("compiled/host/root.zig").installInitializers(self, allocator, plan, own);

        if (plan.status == .Conflict) return error.ConflictingInitializer;
        if (plan.status == .InvalidModule) return error.InvalidModule;
    }
};

pub const StoreInitializer = struct {
    function: ir.FunctionId,
    identity: []const u8,
    schema_version: u32,
    pub fn jsonStringify(self: @This(), writer: anytype) !void {
        try writer.write(.{ .identity = self.identity, .schema_version = self.schema_version, .function = self.function });
    }
};

pub const Graph = struct { program: ir.Program, exports: []const Export, nominal_types: Origins.Table, store_initializers: []const StoreInitializer = &.{} };

pub const Library = struct {
    instance: []const u8,
    artifact: []const u8,
    program: ir.Program,
    exports: []const Export,
    nominal_types: Origins.Table,
    store_initializers: []const StoreInitializer = &.{},
};

pub const Loaded = struct { types: ir.TypeTable, nominal_types: Origins.Table, exports: []const Export, store_initializers: []const StoreInitializer = &.{} };

pub const resolve = struct {
    pub const Result = union(enum) { found: usize, missing, conflict };

    pub fn cached(libraries: []const Library, target: Target) Result {
        var buffer: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return select(scratch.allocator(), libraries, null, target) catch unreachable;
    }
    pub fn library(allocator: std.mem.Allocator, libraries: []const Library, root: []const u8, target: Target) std.mem.Allocator.Error!Result {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        return select(scratch.allocator(), libraries, root, target);
    }
    fn select(allocator: std.mem.Allocator, libraries: []const Library, root: ?[]const u8, target: Target) std.mem.Allocator.Error!Result {
        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "CompiledImportResolution", "compiled_import_resolution");
        const Input = rule.ValueInput;
        const instances = zx.memory.borrowTextColumn("instance", libraries);
        const artifacts = zx.memory.borrowTextColumn("artifact", libraries);
        const InstancesView = zx.facade.DerefOne(@FieldType(Input, "instances"));
        const instances_view: InstancesView = .{ .items = zx.columns.pointer(@FieldType(InstancesView, "items"), &instances), .length = instances.count };

        const input: Input = .{
            .instances = ptrOrVal(@FieldType(Input, "instances"), &instances_view),
            .artifacts = zx.columns.pointer(@FieldType(Input, "artifacts"), &artifacts),
            .instance = target.instance,
            .root = root,
            .requested = target.artifact,
        };

        const result = rule.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
            else => unreachable,
        };

        if (result.conflict) return .conflict;

        const row = result.row orelse return .missing;

        return .{ .found = @intCast(row) };
    }
};

pub const imports = @import("compiled/imports.zig");
pub const ExportIndex = @import("compiled/imports.zig").ExportIndex;
pub const load = Loading.load;

pub const CallWorkspace = struct {
    const Context = @import("../analysis/analyze.zig").Context;
    const loader = Loading;
    types: ir.TypeStorage,
    origins: Origins,
    natives: ir.NativeModuleStorage,
    checked: bool = false,
    pub fn init(allocator: std.mem.Allocator, context: *const Context) !CallWorkspace {
        const types = try @import("../analysis/semantic/merging/commit.zig").storage(allocator, context.types);
        const origins = try Origins.copy(allocator, context.nominal_types);

        return .{ .types = types, .origins = origins, .natives = try @import("native.zig").Context.storage(allocator, context.native_modules) };
    }
    pub fn link(self: *CallWorkspace, allocator: std.mem.Allocator, library: Library, functions: *ir.FunctionStorage, scratch: loader.CallScratch) !void {
        const destination: loader.Destination = .{ .types = &self.types, .origins = &self.origins, .functions = functions, .native_modules = &self.natives };

        try @import("compiled/host/root.zig").loadCalls(allocator, library, destination, scratch, !self.checked);
    }

    pub fn publish(self: *CallWorkspace, context: *Context) void {
        context.types = self.types.view();
        context.nominal_types = self.origins.items.view();
        context.native_modules = self.natives.view();
        self.checked = true;
    }
};

pub const loadInto = Loading.loadInto;
pub const validateHeader = @import("compiled/host/input.zig").Validation.validateHeader;
pub const validate = @import("compiled/host/input.zig").Validation.validate;
pub const validateIndexed = @import("compiled/host/input.zig").Validation.validateIndexed;
pub const validateLinked = @import("compiled/host/input.zig").Validation.validateLinked;

pub const Loading = struct {
    const model = @import("compiled.zig");

    pub const Options = struct {
        library: model.Library,
        types: ir.TypeTable,
        nominal_types: Origins.Table,
        functions: *ir.FunctionStorage,
        native_modules: *ir.NativeModuleStorage,
        selected: ?[]const model.PublicReference = null,
    };
    pub const Destination = struct {
        types: *ir.TypeStorage,
        origins: *Origins,
        functions: *ir.FunctionStorage,
        native_modules: *ir.NativeModuleStorage,
    };
    pub const CallScratch = struct {
        functions: std.mem.Allocator,
        temporary: std.mem.Allocator,
        export_buckets: ?[]u64 = null,
    };
    pub fn load(allocator: std.mem.Allocator, options: Options) !model.Loaded {
        return @import("compiled/host/root.zig").loadOptions(allocator, options);
    }

    pub fn loadInto(allocator: std.mem.Allocator, library: model.Library, destination: Destination) !model.Loaded {
        return @import("compiled/host/root.zig").load(allocator, library, destination, .{});
    }
};
