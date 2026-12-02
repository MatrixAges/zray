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
    pub fn publishRows(allocator: std.mem.Allocator, modules: *ir.NativeModuleStorage, rows: anytype) std.mem.Allocator.Error!void {
        if (rows.len == 0) return;
        try modules.reserve(allocator, rows.len);

        for (rows) |row| {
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

    pub fn restore(self: Installation, origins: *Origins, artifact: *const @import("artifact.zig").Module, declaration: Native, admitted: bool) @import("semantic_cache/native.zig").RestoreError!Result {
        const rule = @import("generated_native_restore");
        const Input = std.meta.Child(rule.Input);
        const Destination = std.meta.Child(@FieldType(Input, "destination"));
        const Staging = std.meta.Child(@FieldType(Destination, "members"));
        const offsets = TypeTail.offsets(self.types);
        var types: TypeTail = undefined;

        types.init(.{ .allocator = self.allocator, .payload = self.allocator, .types = self.types, .origins = &origins.items, .offsets = &offsets });

        const names = ir.Export.borrowNames(artifact.exports);
        const imported = if (admitted) undefined else @import("function_import.zig").borrowColumns(artifact.function_imports);
        const rows = if (admitted) undefined else imported.bind(std.meta.Child(std.meta.Child(@FieldType(Input, "admission"))));

        const published = rule.executeIn(self.allocator, &.{
            .path = artifact.path,
            .has_function = artifact.function != null,
            .dependency_count = artifact.dependencies.len,
            .type_import_count = artifact.type_imports.len,
            .constant_export_count = artifact.constant_exports.len,
            .constant_import_count = artifact.constant_imports.len,
            .store_count = artifact.stores.count(),
            .import_count = artifact.function_imports.len,
            .signatures = &zx.columns.columns(std.meta.Child(@FieldType(Input, "signatures")), artifact.functions),
            .modules = &zx.columns.columns(std.meta.Child(@FieldType(Input, "modules")), artifact.native_modules),
            .exports = &ir.Export.viewNames(std.meta.Child(@FieldType(Input, "exports")), &names),
            .origins = &Origins.Table.borrow(std.meta.Child(@FieldType(Input, "origins")), artifact.nominal_types),
            .declaration = &.{ .identity = declaration.identity, .specifier = declaration.specifier, .path = declaration.path, .import_name = declaration.module, .namespace = declaration.namespace },
            .types = &ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), artifact.types),
            .base = &ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "base")), self.types.view()),
            .base_origins = &Origins.Table.borrow(std.meta.Child(@FieldType(Input, "base_origins")), origins.items.view()),
            .origin_names = artifact.nominal_types.names,
            .admission = if (admitted) null else &rows,
            .scalar_count = std.enums.values(ir.Scalar).len,
            .maximum_count = std.math.maxInt(u32),
            .destination = &.{
                .destination = zx.columns.pointer(@FieldType(Destination, "destination"), @as(*const TypeTail.Target, &types.target)),
                .members = &.{ .first = self.functions.count(), .empty = &@import("artifact.zig").FunctionPublication.Descriptors.emptyBody(std.meta.Child(@FieldType(Staging, "empty"))) },
                .module = @backingInt(self.module),
            },
        }) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => error.InvalidModule,
        };

        return switch (published.status) {
            .Ready => self.publish(&types, published.installation.?),
            .Full => error.OutOfMemory,
            inline else => |failure| @field(@import("semantic_cache/native.zig").RestoreError, @tagName(failure)),
        };
    }
};

pub fn deliver(project: *@import("project.zig").Project, entry: *const Native, module: ir.NativeModuleId, span: zx.Span) zx.Error!Result {
    const generated = @import("generated_native_interface_delivery");
    const Input = std.meta.Child(generated.Input);
    const MembersInput = std.meta.Child(@FieldType(Input, "member_targets"));
    const destination = @import("artifact.zig").FunctionPublication.Descriptors;
    const allocator = project.allocator;
    const owner = project.native_modules.view().at(@backingInt(module)).key();
    var types: TypeTail = undefined;
    const offsets = TypeTail.offsets(&project.types);
    const options: TypeTail.Options = .{ .allocator = allocator, .payload = allocator, .types = &project.types, .origins = &project.nominal_origins.items, .offsets = &offsets, .native_owner = owner };

    types.init(options);

    const input: Input = .{
        .source = entry.source,
        .namespace_bytes = entry.namespace,
        .base = &ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "base")), project.types.view()),
        .origins = &Origins.Table.borrow(std.meta.Child(@FieldType(Input, "origins")), project.nominal_origins.items.view()),
        .owner = &.{ .path = entry.path, .namespace = entry.namespace, .module = @backingInt(module) },
        .types = zx.columns.pointer(@FieldType(Input, "types"), @as(*const TypeTail.Target, &types.target)),
        .member_targets = &.{
            .first = project.functions.count(),
            .empty = &destination.emptyBody(std.meta.Child(@FieldType(MembersInput, "empty"))),
        },
    };

    const delivered = generated.executeIn(allocator, &input) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return project.reporter.fail(.contract, span, try std.fmt.allocPrint(allocator, "{s}:1:1: internal compiler error: generated native delivery failed with {s}", .{ entry.path, @errorName(err) })),
    };

    if (delivered.diagnostic.message.len != 0) return project.reporter.fail(std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), delivered.diagnostic.code) orelse unreachable, span, delivered.diagnostic.message);

    const target: Installation = .{
        .allocator = allocator,
        .types = &project.types,
        .functions = &project.functions,
        .modules = &project.native_modules,
        .module = module,
    };

    return target.publish(&types, delivered.published.?);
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
