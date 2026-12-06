const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Native = @import("interface.zig").Native;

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

pub const PublishedMembers = []const @import("function_import.zig");

pub const Result = struct {
    types: ir.TypeTable,
    exports: []const ir.Export,
    members: PublishedMembers,
};

const Origins = @import("nominal_origins.zig");
const TypeTail = @import("../analysis/semantic/merging/publication/view.zig");

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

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
        try self.functions.appendRows(allocator, published.functions);

        const module = @backingInt(self.module);

        self.modules.type_namespaces.items[module] = published.namespace;
        self.modules.type_names.items[module] = bindings.names;
        self.modules.type_ids.items[module] = bindings.ids;

        return .{ .types = self.types.view(), .exports = exports, .members = members };
    }

    pub fn restore(self: Installation, origins: *Origins, artifact: *const @import("artifact.zig").Module, declaration: Native, admitted: bool) @import("semantic_cache/native.zig").RestoreError!Result {
        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "NativeRestore", "native_restore");
        const Input = rule.ValueInput;
        const Destination = zx.facade.DerefOne(@FieldType(Input, "destination"));
        const Staging = zx.facade.DerefOne(@FieldType(Destination, "members"));
        const offsets = TypeTail.offsets(self.types);
        var types: TypeTail = undefined;

        types.init(.{ .allocator = self.allocator, .payload = self.allocator, .types = self.types, .origins = &origins.items, .offsets = &offsets });

        const names = ir.Export.borrowNames(artifact.exports);
        const imported = if (admitted) undefined else @import("function_import.zig").borrowColumns(artifact.function_imports);
        const rows = if (admitted) undefined else imported.bind(zx.facade.DerefOne(@typeInfo(@FieldType(Input, "admission")).optional.child));
        const Signatures = zx.facade.DerefOne(@FieldType(Input, "signatures"));
        const SignaturesExternal = zx.facade.DerefOne(@FieldType(Signatures, "external"));
        var signatures: Signatures = undefined;
        var signatures_external: SignaturesExternal = undefined;

        ir.SignatureTable.bind(Signatures, &signatures, &signatures_external, &artifact.functions);

        const modules_view = zx.columns.columns(zx.facade.DerefOne(@FieldType(Input, "modules")), artifact.native_modules);
        const exports_view = ir.Export.viewNames(zx.facade.DerefOne(@FieldType(Input, "exports")), &names);
        const origins_view = Origins.Table.borrow(zx.facade.DerefOne(@FieldType(Input, "origins")), artifact.nominal_types);
        const decl_view: zx.facade.DerefOne(@FieldType(Input, "declaration")) = .{ .identity = declaration.identity, .specifier = declaration.specifier, .path = declaration.path, .import_name = declaration.module, .namespace = declaration.namespace };
        const types_view = ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Input, "types")), artifact.types);
        const base_view = ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Input, "base")), self.types.view());
        const base_origins_view = Origins.Table.borrow(zx.facade.DerefOne(@FieldType(Input, "base_origins")), origins.items.view());
        const empty_view = @import("artifact.zig").FunctionPublication.Descriptors.emptyBody(zx.facade.DerefOne(@FieldType(Staging, "empty")));
        const members_view: Staging = .{ .first = self.functions.count(), .empty = ptrOrVal(@FieldType(Staging, "empty"), &empty_view) };

        const dest_view: Destination = .{
            .destination = zx.columns.pointer(@FieldType(Destination, "destination"), @as(*const TypeTail.Target, &types.target)),
            .members = ptrOrVal(@FieldType(Destination, "members"), &members_view),
            .module = @backingInt(self.module),
        };

        const published = rule.executeCanonical(self.allocator, .{
            .path = artifact.path,
            .has_function = artifact.function != null,
            .dependency_count = artifact.dependencies.len,
            .type_import_count = artifact.type_imports.len,
            .constant_export_count = artifact.constant_exports.len,
            .constant_import_count = artifact.constant_imports.len,
            .store_count = artifact.stores.count(),
            .import_count = artifact.function_imports.len,
            .signatures = ptrOrVal(@FieldType(Input, "signatures"), &signatures),
            .modules = ptrOrVal(@FieldType(Input, "modules"), &modules_view),
            .exports = ptrOrVal(@FieldType(Input, "exports"), &exports_view),
            .origins = ptrOrVal(@FieldType(Input, "origins"), &origins_view),
            .declaration = ptrOrVal(@FieldType(Input, "declaration"), &decl_view),
            .types = ptrOrVal(@FieldType(Input, "types"), &types_view),
            .base = ptrOrVal(@FieldType(Input, "base"), &base_view),
            .base_origins = ptrOrVal(@FieldType(Input, "base_origins"), &base_origins_view),
            .origin_names = artifact.nominal_types.names,
            .admission = if (admitted) null else ptrOrVal(@typeInfo(@FieldType(Input, "admission")).optional.child, &rows),
            .scalar_count = std.enums.values(ir.Scalar).len,
            .maximum_count = std.math.maxInt(u32),
            .destination = ptrOrVal(@FieldType(Input, "destination"), &dest_view),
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
    const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "NativeInterfaceDelivery", "native_interface_delivery");
    const Input = generated.ValueInput;
    const MembersInput = zx.facade.DerefOne(@FieldType(Input, "member_targets"));
    const destination = @import("artifact.zig").FunctionPublication.Descriptors;
    const allocator = project.allocator;
    const owner = project.native_modules.view().at(@backingInt(module)).key();
    var types: TypeTail = undefined;
    const offsets = TypeTail.offsets(&project.types);
    const options: TypeTail.Options = .{ .allocator = allocator, .payload = allocator, .types = &project.types, .origins = &project.nominal_origins.items, .offsets = &offsets, .native_owner = owner };

    types.init(options);

    const base_view = ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Input, "base")), project.types.view());
    const origins_view = Origins.Table.borrow(zx.facade.DerefOne(@FieldType(Input, "origins")), project.nominal_origins.items.view());
    const owner_view: zx.facade.DerefOne(@FieldType(Input, "owner")) = .{ .path = entry.path, .namespace = entry.namespace, .module = @backingInt(module) };
    const empty_view = destination.emptyBody(zx.facade.DerefOne(@FieldType(MembersInput, "empty")));

    const members_view: MembersInput = .{
        .first = project.functions.count(),
        .empty = ptrOrVal(@FieldType(MembersInput, "empty"), &empty_view),
    };

    const input: Input = .{
        .source = entry.source,
        .namespace_bytes = entry.namespace,
        .base = ptrOrVal(@FieldType(Input, "base"), &base_view),
        .origins = ptrOrVal(@FieldType(Input, "origins"), &origins_view),
        .owner = ptrOrVal(@FieldType(Input, "owner"), &owner_view),
        .types = zx.columns.pointer(@FieldType(Input, "types"), @as(*const TypeTail.Target, &types.target)),
        .member_targets = ptrOrVal(@FieldType(Input, "member_targets"), &members_view),
    };

    const delivered = generated.executeCanonical(allocator, input) catch |err| switch (err) {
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

pub const Context = struct {
    pub fn copy(allocator: std.mem.Allocator, modules: ir.NativeModuleTable) std.mem.Allocator.Error!ir.NativeModuleTable {
        var result = try storage(allocator, modules);

        return result.view();
    }
    pub fn storage(allocator: std.mem.Allocator, modules: ir.NativeModuleTable) std.mem.Allocator.Error!ir.NativeModuleStorage {
        const entry = zx.facade.Operation(@import("generated_frontend_modules_facade"), "NativeContextCopy", "native_context_copy");
        const source = zx.columns.columns(entry.ValueInput, modules);

        const copied = entry.executeCanonical(allocator, source) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        return zx.columns.storage.adopt(ir.NativeModuleStorage, copied);
    }
};
