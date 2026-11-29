const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Native = @import("interface.zig").Native;
const Types = @import("../analysis/types.zig");

pub const Member = struct {
    name: []const u8,
    signature: ir.Signature,
    pub fn function(self: Member) ir.Function {
        const signature = self.signature;

        return .{
            .file_name = signature.file_name,
            .input_type = signature.input_type,
            .output_type = signature.output_type,
            .output_ownership = signature.output_ownership,
            .external = signature.external,
            .symbols = .{},
            .expressions = .{},
            .body = .{},
        };
    }
};

pub const Publication = struct {
    pub fn copyStrings(allocator: std.mem.Allocator, source: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
        const result = try allocator.alloc([]const u8, source.len);
        var written: usize = 0;

        errdefer allocator.free(result);
        errdefer for (result[0..written]) |text| allocator.free(text);

        for (source, result) |text, *owned| {
            owned.* = try allocator.dupe(u8, text);
            written += 1;
        }

        return result;
    }
    pub fn publish(allocator: std.mem.Allocator, modules: *ir.NativeModuleStorage, row: anytype) std.mem.Allocator.Error!void {
        if (row.reserve_modules) |count| {
            return modules.reserve(allocator, @intCast(count));
        }

        const specifier = try allocator.dupe(u8, row.specifier);

        errdefer allocator.free(specifier);

        const identity = if (row.identity) |text| try allocator.dupe(u8, text) else null;

        errdefer if (identity) |text| allocator.free(text);

        const import_name = try allocator.dupe(u8, row.import_name);

        errdefer allocator.free(import_name);

        const namespace = try copyStrings(allocator, row.namespace);

        errdefer releaseStrings(allocator, namespace);

        const names = try copyStrings(allocator, row.names);

        errdefer releaseStrings(allocator, names);

        const ids = try allocator.dupe(u32, row.ids);

        errdefer allocator.free(ids);

        try modules.append(allocator, .{
            .specifier = specifier,
            .identity = identity,
            .import_name = import_name,
            .type_namespace = namespace,
            .types = .{ .names = names, .type_ids = ids },
        });
    }
    fn releaseStrings(allocator: std.mem.Allocator, values: []const []const u8) void {
        for (values) |text| allocator.free(text);

        allocator.free(values);
    }
};

pub const PublishedMembers = if (@import("parser_options").generated_parser)
    []const @import("function_import.zig")

else
    []const Member;

pub const Result = struct {
    types: ir.TypeTable,
    exports: []const ir.Export,
    members: PublishedMembers,
};

const Origins = @import("nominal_origins.zig");
const TypeTail = @import("../analysis/semantic/merging/publication/view.zig");

pub const Installation = struct {
    allocator: std.mem.Allocator,
    types: *ir.TypeStorage,
    functions: *ir.FunctionStorage,
    modules: *ir.NativeModuleStorage,
    module: ir.NativeModuleId,
    pub fn publish(self: Installation, tail: *TypeTail, published: anytype) std.mem.Allocator.Error!Result {
        const allocator = self.allocator;
        const bindings = published.exports;
        const exports = try allocator.alloc(ir.Export, bindings.names.len);

        errdefer allocator.free(exports);

        for (bindings.names, bindings.ids, exports) |name, id, *slot| {
            slot.* = .{ .name = name, .type_id = @fromBackingInt(id) };
        }

        const members = try @import("function_import.zig").takePublished(allocator, published.members);

        errdefer allocator.free(members);

        try self.functions.reserve(allocator, published.functions.len);
        try tail.commit(published.publication);

        zx.columns.appendColumnsAssumeCapacity(self.functions, published.functions);

        const module = @backingInt(self.module);

        self.modules.type_namespaces.items[module] = published.namespace;
        self.modules.type_names.items[module] = bindings.names;
        self.modules.type_ids.items[module] = bindings.ids;

        return .{ .types = self.types.view(), .exports = exports, .members = members };
    }
};

pub const Declaration = struct {
    const rule = @import("generated_native_interface_load");
    const Input = std.meta.Child(rule.Input);

    owner: []const u8,
    types: ir.TypeTable = .{},
    origins: Origins.Table = .{},
    shared: bool = false,
    base_view: std.meta.Child(@FieldType(Input, "base")) = undefined,
    origin_view: std.meta.Child(@FieldType(Input, "origins")) = undefined,
    pub fn analyze(self: *Declaration, allocator: std.mem.Allocator, entry: *const Native) !rule.Output {
        self.base_view = ir.TypeTable.borrow(@TypeOf(self.base_view), self.types);
        self.origin_view = Origins.Table.borrow(@TypeOf(self.origin_view), self.origins);

        const input: Input = .{
            .source = entry.source,
            .namespace_bytes = entry.namespace,
            .base = &self.base_view,
            .origins = &self.origin_view,
            .owner_key = self.owner,
            .shared = self.shared,
        };

        return rule.executeIn(allocator, &input);
    }
};

pub fn deliver(project: *@import("project.zig").Project, entry: *const Native, module: ir.NativeModuleId, span: zx.Span) zx.Error!Result {
    const generated = @import("generated_native_interface_delivery");
    const Input = std.meta.Child(generated.Input);
    const MembersInput = std.meta.Child(@FieldType(Input, "member_targets"));
    const destination = @import("artifact.zig").FunctionPublication.Descriptors;
    const allocator = project.allocator;
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const temp = scratch.allocator();
    const owner = project.native_modules.view().at(@backingInt(module)).key();

    var declaration: Declaration = .{
        .owner = owner,
        .types = project.types.view(),
        .origins = project.nominal_origins.items.view(),
        .shared = true,
    };

    const loaded = declaration.analyze(temp, entry) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return deliveryFailure(project, entry, span, .contract, 0, try std.fmt.allocPrint(temp, "internal compiler error: generated native analysis failed with {s}", .{@errorName(err)})),
    };

    if (loaded.diagnostic.message.len != 0) return deliveryFailure(project, entry, span, std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), loaded.diagnostic.code) orelse unreachable, @intCast(loaded.diagnostic.start), loaded.diagnostic.message);

    var types: TypeTail = undefined;
    const offsets = TypeTail.offsets(&project.types);
    const options: TypeTail.Options = .{ .allocator = allocator, .payload = allocator, .types = &project.types, .origins = &project.nominal_origins.items, .offsets = &offsets, .native_owner = owner };

    types.init(options);

    const input: Input = .{
        .delta = try zx.columns.bridge(@FieldType(Input, "delta"), temp, loaded.delta),
        .origins = try zx.columns.bridge(@FieldType(Input, "origins"), temp, loaded.origins),
        .exports = try zx.columns.bridge(@FieldType(Input, "exports"), temp, loaded.exports),
        .members = try zx.columns.bridge(@FieldType(Input, "members"), temp, loaded.members),
        .owner = &.{ .path = entry.path, .namespace = entry.namespace, .module = @backingInt(module) },
        .types = zx.columns.pointer(@FieldType(Input, "types"), @as(*const TypeTail.Target, &types.target)),
        .member_targets = &.{
            .first = project.functions.count(),
            .empty = &destination.emptyBody(std.meta.Child(@FieldType(MembersInput, "empty"))),
        },
    };

    const delivered = generated.executeIn(allocator, &input) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return deliveryFailure(project, entry, span, .contract, 0, try std.fmt.allocPrint(temp, "internal compiler error: generated native delivery failed with {s}", .{@errorName(err)})),
    };

    const target: Installation = .{
        .allocator = allocator,
        .types = &project.types,
        .functions = &project.functions,
        .modules = &project.native_modules,
        .module = module,
    };

    return target.publish(&types, delivered);
}

fn deliveryFailure(project: *@import("project.zig").Project, entry: *const Native, span: zx.Span, code: @FieldType(zx.Diagnostic, "code"), offset: usize, cause: []const u8) zx.Error {
    const location = zx.source.locate(entry.source, offset);
    const message = std.fmt.allocPrint(project.allocator, "{s}:{d}:{d}: {s}", .{ entry.path, location.line, location.column, cause }) catch return error.OutOfMemory;

    return project.reporter.fail(code, span, message);
}

pub const Target = struct {
    types: *ir.TypeStorage,
    origins: ?*@import("nominal_origins.zig") = null,
};

pub fn loadSeed(arena: *std.heap.ArenaAllocator, entry: Native, module: ir.NativeModuleId, target: Target, reporter: *zx.Reporter, span: zx.Span) zx.Error!Result {
    const allocator = arena.allocator();
    var local: zx.Reporter = .{};
    var types = Types{ .native_interface = true, .allocator = allocator, .reporter = &local, .declarations = &.{}, .shared = if (target.origins) |items| Types.Shared{ .origins = items, .origin = .{ .native = entry.key() } } else null };

    types.items = target.types.*;
    target.types.* = .{};
    defer target.types.* = types.items;

    return @import("native/seed.zig").analyze(arena, &types, entry, module) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        const issue = local.diagnostic.?;
        const location = zx.source.locate(entry.source, issue.span.start);
        const message = try std.fmt.allocPrint(allocator, "{s}:{d}:{d}: {s}", .{ entry.path, location.line, location.column, issue.message });

        return reporter.fail(issue.code, span, message);
    };
}

pub const Context = struct {
    const generated = @import("parser_options").generated_parser;

    pub fn valid(types: ir.TypeTable, modules: ir.NativeModuleTable) bool {
        if (comptime !generated) return @import("../ir/seed_native_modules.zig").validateContext(types, modules);

        const rule = @import("generated_native_modules");
        const Input = std.meta.Child(rule.Input);
        const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "table")), types);

        const input: Input = .{
            .table = &table,
            .modules = zx.columns.pointer(@FieldType(Input, "modules"), &modules),
        };

        var scratch = std.heap.FixedBufferAllocator.init(&.{});

        return zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;
    }
    pub fn copy(allocator: std.mem.Allocator, modules: ir.NativeModuleTable) std.mem.Allocator.Error!ir.NativeModuleTable {
        var result = try storage(allocator, modules);

        if (comptime generated) return result.view();

        return result.finish(allocator);
    }
    pub fn storage(allocator: std.mem.Allocator, modules: ir.NativeModuleTable) std.mem.Allocator.Error!ir.NativeModuleStorage {
        if (comptime !generated) return storageSeed(allocator, modules);

        const count = modules.count();

        if (count == 0) return .{};
        if (count > std.math.maxInt(u32)) return error.OutOfMemory;

        const entry = @import("generated_native_context_copy");
        const Parameter = @typeInfo(@TypeOf(entry.executeIn)).@"fn".param_types[1].?;
        const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
        const source = zx.columns.columns(Input, modules);

        const copied = entry.executeIn(allocator, if (@typeInfo(Parameter) == .pointer) &source else source) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        return zx.columns.storage.adopt(ir.NativeModuleStorage, copied);
    }
    fn storageSeed(allocator: std.mem.Allocator, modules: ir.NativeModuleTable) std.mem.Allocator.Error!ir.NativeModuleStorage {
        var result: ir.NativeModuleStorage = .{};

        errdefer result.deinit(allocator);

        for (0..modules.count()) |index| {
            var module = modules.at(index);

            module.specifier = try allocator.dupe(u8, module.specifier);
            module.identity = if (module.identity) |identity| try allocator.dupe(u8, identity) else null;
            module.import_name = try allocator.dupe(u8, module.import_name);
            const namespace = try allocator.alloc([]const u8, module.type_namespace.len);

            for (module.type_namespace, namespace) |name, *owned| owned.* = try allocator.dupe(u8, name);

            module.type_namespace = namespace;

            const names = try allocator.alloc([]const u8, module.types.count());
            const ids = try allocator.dupe(u32, module.types.type_ids);

            for (module.types.names, names) |name, *owned| owned.* = try allocator.dupe(u8, name);

            module.types = .{ .names = names, .type_ids = ids };

            try result.append(allocator, module);
        }

        return result;
    }
};
