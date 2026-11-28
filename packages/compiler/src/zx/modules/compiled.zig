const zx = @import("zx");
const ir = zx.ir;
const generated = @import("parser_options").generated_parser;
const std = @import("std");
const Origins = @import("nominal_origins.zig");
pub const Target = struct { instance: []const u8, artifact: []const u8, name: []const u8 };
pub const Export = struct { name: []const u8, path: []const u8, function: ?ir.FunctionId, types: []const ir.Export, constants: []const ir.Constant = &.{}, members: []const @import("function_import.zig") = &.{} };
pub const PublicReference = struct { name: []const u8, module: []const u8 };
pub const InitializerRegistry = @import("compiled/initializer_registry.zig");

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

pub const identity = struct {
    pub fn scope(allocator: std.mem.Allocator, instance: []const u8, value: []const u8) std.mem.Allocator.Error![]const u8 {
        if (comptime generated) {
            const entry = @import("generated_compiled_scope_identity");
            const input: std.meta.Child(entry.Input) = .{ .instance = instance, .value = value };

            return zx.columns.invoke(entry.executeValue, allocator, &input) catch return error.OutOfMemory;
        }

        return std.fmt.allocPrint(allocator, "library:{d}:{s}:{s}", .{ instance.len, instance, value });
    }
    pub fn store(allocator: std.mem.Allocator, instance: []const u8, path: []const u8) std.mem.Allocator.Error![]const u8 {
        return std.fmt.allocPrint(allocator, "$store.library:{d}:{s}:{s}", .{ instance.len, instance, path["$store.".len..] });
    }

    pub fn nativeKey(allocator: std.mem.Allocator, library: Library, key: []const u8) std.mem.Allocator.Error![]const u8 {
        for (0..library.program.native_modules.count()) |module_row| {
            const module = library.program.native_modules.at(module_row);

            if (std.mem.eql(u8, module.key(), key) and std.mem.startsWith(u8, module.specifier, "std:")) return key;
        }

        return scope(allocator, library.instance, key);
    }
    pub fn nativeName(allocator: std.mem.Allocator, instance: []const u8, name: []const u8) std.mem.Allocator.Error![]const u8 {
        const key = try scope(allocator, instance, name);

        defer allocator.free(key);

        var digest: [32]u8 = undefined;

        zx.Sha256.hash(key, &digest, .{});

        const prefix = if (generated) @import("generated_compiled_identity_constants").@"zx.constants".library_native_prefix else "library_native_";
        const encoded = std.fmt.bytesToHex(digest, .lower);

        return std.mem.concat(allocator, u8, &.{ prefix, &encoded });
    }
};

pub const resolve = struct {
    pub const Result = union(enum) { found: usize, missing, conflict };

    pub fn cached(libraries: []const Library, target: Target) Result {
        var buffer: [256]u8 = undefined;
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
        if (comptime generated) {
            const rule = @import("generated_compiled_import_resolution");
            const instances = zx.memory.borrowTextColumn("instance", libraries);
            const artifacts = zx.memory.borrowTextColumn("artifact", libraries);

            const input: std.meta.Child(rule.Input) = .{
                .instances = &.{ .items = @ptrCast(&instances), .length = instances.count },
                .artifacts = @ptrCast(&artifacts),
                .instance = target.instance,
                .root = root,
                .requested = target.artifact,
            };

            const result = zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
                else => unreachable,
            };

            if (result.conflict) return .conflict;

            const row = result.row orelse return .missing;

            return .{ .found = @intCast(row) };
        }

        const registry = @import("project/target/registry.zig");
        const match = registry.select(libraries, "instance", target.instance, root != null);
        const index = match.first orelse return .missing;

        if (match.duplicate) return .conflict;

        const registered = libraries[index].artifact;
        const path = if (root) |base| try std.fs.path.resolve(allocator, &.{ base, registered }) else registered;

        return if (zx.bytes.equal(path, target.artifact)) .{ .found = index } else .conflict;
    }
};

pub const imports = @import("compiled/imports.zig");
pub const ExportIndex = @import("compiled/imports.zig").ExportIndex;
pub const load = @import("compiled/load.zig").load;

pub const CallWorkspace = struct {
    const Context = @import("../analysis/analyze.zig").Context;
    const loader = @import("compiled/load.zig");
    types: ir.TypeStorage,
    origins: Origins,
    natives: ir.NativeModuleStorage,
    checked: bool = false,
    pub fn init(allocator: std.mem.Allocator, context: *const Context) !CallWorkspace {
        const types = try @import("../analysis/type_table.zig").storage(allocator, context.types);

        var origins: Origins = if (comptime generated)
            try Origins.copy(allocator, context.nominal_types)
        else
            .{ .allocator = allocator };

        if (comptime !generated) try origins.seed(types.view(), context.nominal_types);

        return .{ .types = types, .origins = origins, .natives = try @import("native_context.zig").storage(allocator, context.native_modules) };
    }
    pub fn link(self: *CallWorkspace, allocator: std.mem.Allocator, library: Library, functions: *ir.FunctionStorage, scratch: loader.CallScratch) !void {
        const destination: loader.Destination = .{ .types = &self.types, .origins = &self.origins, .functions = functions, .native_modules = &self.natives };

        if (comptime generated) {
            try @import("compiled/host/root.zig").loadCalls(allocator, library, destination, scratch, !self.checked);
        } else {
            _ = try loader.loadInto(allocator, library, destination);
        }
    }

    pub fn publish(self: *CallWorkspace, context: *Context) void {
        context.types = self.types.view();
        context.nominal_types = self.origins.items.view();
        context.native_modules = self.natives.view();
        self.checked = true;
    }
};

pub const loadInto = @import("compiled/load.zig").loadInto;
pub const validateHeader = @import("compiled/validate.zig").validateHeader;
pub const validate = @import("compiled/validate.zig").validate;
pub const validateIndexed = @import("compiled/validate.zig").validateIndexed;
pub const validateLinked = @import("compiled/validate.zig").validateLinked;

pub fn copyTarget(allocator: std.mem.Allocator, value: Target) std.mem.Allocator.Error!Target {
    return .{
        .instance = try allocator.dupe(u8, value.instance),
        .artifact = try allocator.dupe(u8, value.artifact),
        .name = try allocator.dupe(u8, value.name),
    };
}
